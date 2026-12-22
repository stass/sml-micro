#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The nRF54L15-PDK's runner: one run of one test firmware on the one board
# a host's board configuration names, through probe-rs and the console.
#
#   ruby tools/board/nrf54l15.rb --config FILE --elf ELF --logs DIR [--deadline S]
#
# A run, in order, each step ending it at its first failure:
#
#   1. refuse, before touching the board, a configuration out of form, a
#      probe-rs missing or older than the floor, the configured probe not
#      attached, the console device absent, a log directory inside the
#      tree, or an ELF with a loadable segment outside RRAM and RAM;
#   2. identify: read the chip's device identifier through the probe; none,
#      or another than the configured one, ends the run before any
#      programming, erase or start, with the board needing a hand;
#   3. open the console, which asserts DTR;
#   4. verify the image the board holds, and load and verify only when it
#      is not this ELF's; then reset by probe-rs. Every probe-rs call has
#      exited before the next step: no debugger operation follows;
#   5. on a ready line naming the ELF's build, send the reset line with a
#      fresh value;
#   6. on the ready line after the firmware's acknowledgment of that value,
#      naming the build, reporting a soft reset alone and no watchdog
#      running, send one start line with a fresh execution identifier;
#   7. read the console after the start line by RunFormat::Reader until it
#      has a reading or the deadline passes; with no result, keep showing
#      what the board sends until the deadline;
#   8. report, after writing the transcript, escaped, into the log
#      directory.
#
# Nothing is sent twice and nothing is retried. The report keeps three
# things apart: the result, what the board showed, and the board session
# (with the programming as verified, failed or unknown, and whether this
# run attempted a load). The runner never erases: a chip with debug closed
# is recovered by a person, by probe-rs's erase of the whole chip.
#
# The ELF's build identifier is the eight hex digits in the file ELF.build
# beside it, which the firmware's build writes.

require "optparse"
require "securerandom"
require_relative "probe_rs"
require_relative "run_format"
require_relative "target_text"
require_relative "tool_run"

module Nrf54l15
  TREE = File.expand_path("../..", __dir__)

  CHIP = %w[--chip nRF54L15].freeze
  RRAM = (0x0000_0000...0x0017_D000).freeze
  RAM = (0x2000_0000...0x2004_0000).freeze
  DEVICE_ID = 0x00FF_C304   # FICR INFO.DEVICEID[0], DEVICEID[1] follows
  SOFT_RESET = "00000040"   # RESETREAS with the SYSRESETREQ bit alone
  BAUD = "115200"

  # Seconds each probe-rs step may take.
  STEP = { version: 20, list: 20, read: 30, verify: 90, download: 180, reset: 30 }.freeze
  CONFIG_BYTES = 4096
  ELF_BYTES = 16 * 1024 * 1024
  SHOWN_LINES = 64      # boot lines the report lists
  BLOCK_LINES = 200     # block lines the report lists
  READ_BYTES = 4096
  DEFAULT_DEADLINE = 20 # seconds from the reset to the run's end
  DEADLINES = (1..3600).freeze

  Config = Data.define(:probe, :device, :console)

  # The board session: :ready, :refused or :needs_hand, why (nil when
  # ready), the programming (:verified, :failed, :unknown, or nil when the
  # run ended before it), and whether this run attempted a load.
  Session = Data.define(:state, :why, :programming, :load_attempted)

  # outcome: a result's name, or the reason there is none; status: the
  # firmware's for a failed result; shown: the boot lines the board sent,
  # as TargetText; block: the lines read after the start line.
  Report = Data.define(:outcome, :status, :shown, :block, :session, :execution) do
    def passed? = outcome == :passed
  end

  class Refusal < StandardError; end

  module_function

  # The configuration: three lines "probe VID:PID:SERIAL", "device
  # 16-hex-digits" and "console /dev/NAME", each once, in any order.
  def config(text)
    raise Refusal, "the board configuration is larger than #{CONFIG_BYTES} bytes" if text.bytesize > CONFIG_BYTES

    forms = { "probe" => /\A[0-9a-f]{4}:[0-9a-f]{4}:[0-9A-Za-z]{1,64}\z/n,
              "device" => /\A[0-9a-f]{16}\z/n,
              "console" => %r{\A/dev/[A-Za-z0-9._-]{1,64}\z}n }
    pairs = text.b.lines.map(&:strip).reject(&:empty?).map { _1.split(" ", 2) }
    pairs.each do |key, value|
      raise Refusal, "the board configuration has a line #{TargetText.new(key.to_s).escaped} that is not one of #{forms.keys.join(', ')}" unless forms.key?(key)
      raise Refusal, "the board configuration's #{key} is not of its form" unless value&.match?(forms.fetch(key))
    end
    keys = pairs.map(&:first)
    raise Refusal, "the board configuration names each of #{forms.keys.join(', ')} once" unless keys.sort == forms.keys.sort

    values = pairs.to_h
    Config.new(probe: values["probe"], device: values["device"], console: values["console"])
  end

  # Why the ELF may not be loaded, or nil: a 32-bit little-endian Arm ELF
  # whose every loadable segment lies, where it is loaded and where it
  # runs, wholly within RRAM or wholly within RAM.
  def elf_refusal(bytes)
    return "the ELF is larger than #{ELF_BYTES} bytes" if bytes.bytesize > ELF_BYTES
    return "not a 32-bit little-endian ELF" unless bytes.byteslice(0, 6) == "\x7fELF\x01\x01".b && bytes.bytesize >= 52
    return "not an Arm ELF" unless bytes.byteslice(18, 2).unpack1("v") == 40

    offset, = bytes.byteslice(28, 4).unpack("V")
    size, count = bytes.byteslice(42, 4).unpack("vv")
    return "program headers of #{size} bytes" unless size == 32
    return "program headers past the file's end" if offset + (count * size) > bytes.bytesize

    count.times do |i|
      type, _, vaddr, paddr, filesz, memsz = bytes.byteslice(offset + (i * size), 24).unpack("V6")
      next unless type == 1 # PT_LOAD
      next if within?(paddr, filesz) && within?(vaddr, memsz)

      return format("segment %d (at 0x%08x, loaded at 0x%08x) lies outside RRAM and RAM", i, vaddr, paddr)
    end
    nil
  end

  def outside_tree?(dir)
    !File.join(File.realpath(dir), "").start_with?(File.join(File.realpath(TREE), ""))
  end

  def within?(start, size)
    size.zero? || [RRAM, RAM].any? { _1.cover?(start) && start + size <= _1.end }
  end

  # The lines of console bytes, each at most line_bytes with its newline. A
  # longer line yields its first line_bytes marked long, and the rest of it
  # is dropped up to its newline.
  class Lines
    def initialize(line_bytes)
      @limit = line_bytes
      @pending = "".b
      @skipping = false
    end

    # The bytes of an unfinished line, which no newline has ended yet.
    def rest = @pending.dup

    def feed(bytes)
      bytes.b.each_line do |piece|
        if @skipping
          @skipping = !piece.end_with?("\n")
          next
        end
        @pending << piece
        if @pending.bytesize > @limit
          yield @pending.byteslice(0, @limit), true
          @skipping = !@pending.end_with?("\n")
          @pending = "".b
        elsif @pending.end_with?("\n")
          yield @pending, false
          @pending = "".b
        end
      end
    end
  end

  # The console before the start line: when to send the reset line and the
  # start line, or the reason the run ends with neither. take is given each
  # whole line and returns the line to send or nil; reason is set once the
  # opening has failed. Ready lines before the acknowledgment start
  # nothing, whatever they report; only the first ready line after it can.
  class Opening
    attr_reader :reason

    def initialize(build:, reset_value:, execution:, run_bytes: RunFormat::CONSTANTS.fetch(:run_bytes))
      @build = build
      @reset_value = reset_value
      @execution = execution
      @run_bytes = run_bytes
      @bytes = 0
      @state = :await_ready
      @reason = nil
    end

    def started? = @state == :started
    def over? = started? || !@reason.nil?

    # The reason when the deadline passes first.
    def timeout_reason
      { await_ready: :no_ready, await_ack: :no_ack, await_ready_after_ack: :no_ready_after_ack }.fetch(@state)
    end

    def take(text, long)
      return nil if over?

      @bytes += text.bytesize
      return fail_with(:line_too_long) if long
      return fail_with(:run_too_large) if @bytes > @run_bytes

      line = RunFormat.parse(text.delete_suffix("\n"))
      return nil if line.nil?
      # A refused line before the runner has sent one is an earlier boot's.
      return fail_with(:refused) if line.kind == :refused && @state != :await_ready

      step(line)
    end

    private

    def step(line)
      values = line.values
      case [@state, line.kind]
      in [:await_ready, :ready] if values[:build] == @build
        @state = :await_ack
        RunFormat.line(:reset, reset_value: @reset_value)
      in [:await_ack, :ack] if values[:reset_value] == @reset_value
        @state = :await_ready_after_ack
        nil
      in [:await_ready_after_ack, :ready]
        start_after(values)
      else
        nil
      end
    end

    def start_after(values)
      return fail_with(:other_build) unless values[:build] == @build
      return fail_with(:not_soft_reset) unless values[:reasons] == SOFT_RESET
      return fail_with(:watchdog_running) unless values[:watchdog] == "0"

      @state = :started
      RunFormat.line(:start, execution: @execution)
    end

    def fail_with(reason)
      @reason = reason
      nil
    end
  end

  # What the board showed: every boot line (ready, ack, refused), as it
  # arrived, the first SHOWN_LINES of them.
  class Showing
    attr_reader :lines

    def initialize
      @lines = []
      @split = Lines.new(RunFormat::CONSTANTS.fetch(:line_bytes))
    end

    def feed(bytes)
      @split.feed(bytes) do |text, long|
        next if long || @lines.size >= SHOWN_LINES

        line = RunFormat.parse(text.delete_suffix("\n"))
        @lines << TargetText.new(text.delete_suffix("\n")) if line && RunFormat::KINDS.fetch(line.kind).place == :boot
      end
    end
  end

  # The serial console: opened read-write without becoming the controlling
  # terminal (opening asserts DTR), then set raw at BAUD by stty. A write
  # that cannot finish within write_seconds raises IOError.
  class SerialConsole
    WRITE_SECONDS = 2

    def self.open(path)
      io = File.open(path, File::RDWR | File::NOCTTY | File::NONBLOCK)
      flag = RUBY_PLATFORM.include?("linux") ? "-F" : "-f"
      outcome = ToolRun.run(["stty", flag, path, BAUD, "raw", "-echo", "cs8", "-cstopb", "-parenb", "clocal"], 10)
      unless outcome.ok?
        io.close
        raise Refusal, "stty could not set the console #{path} raw at #{BAUD} baud"
      end
      new(io)
    end

    def initialize(io, write_seconds: WRITE_SECONDS)
      @io = io
      @write_seconds = write_seconds
    end

    # Bytes that arrived within seconds, "" when none did, nil when the
    # device went away.
    def read(seconds)
      return "".b unless @io.wait_readable(seconds)

      got = @io.read_nonblock(READ_BYTES, exception: false)
      got == :wait_readable ? "".b : got
    rescue SystemCallError, IOError
      nil
    end

    def write(bytes)
      ends = ToolRun.now + @write_seconds
      rest = bytes.b
      until rest.empty?
        wrote = @io.write_nonblock(rest, exception: false)
        if wrote == :wait_writable
          left = ends - ToolRun.now
          raise IOError, "the console took no bytes for #{@write_seconds} s" unless left.positive? && @io.wait_writable(left)
        else
          rest = rest.byteslice(wrote..)
        end
      end
    end

    # Closing a console that went away has nothing left to report.
    def close
      @io.close
    rescue SystemCallError, IOError
      nil
    end
  end

  # One run with everything it touches handed in: tool (ToolRun's run),
  # console (SerialConsole's open), clock (seconds, monotonic), random
  # (a fresh 16-hex-digit identifier per call).
  class Run
    def initialize(config:, elf:, logs:, deadline: DEFAULT_DEADLINE, tool: ToolRun.method(:run),
                   console: SerialConsole.method(:open), clock: ToolRun.method(:now),
                   random: -> { SecureRandom.hex(8) })
      @config = config
      @elf = elf
      @logs = logs
      @deadline = deadline
      @tool = tool
      @open_console = console
      @clock = clock
      @random = random
      @transcript = []
      @programming = nil
      @load_attempted = false
    end

    def call
      build = refusal_checks
      identify or return @ended
      console = open_console
      begin
        load_and_reset or return @ended
        converse(console, build)
      rescue SystemCallError, IOError => e
        board_failed("the console or a tool failed: #{e.message}")
      ensure
        console.close
      end
    rescue Refusal => e
      ended(:refused, e.message)
      @ended
    rescue ToolRun::Unreaped => e
      board_failed("a tool did not exit: #{e.message}")
    ensure
      write_transcript
    end

    private

    def probe(*args) = [*args, *CHIP, "--probe", @config.probe]

    def open_console
      @open_console.call(@config.console)
    rescue SystemCallError => e
      raise Refusal, "the console #{@config.console} could not be opened: #{e.message}"
    end

    # A failure once the board may have been touched: it needs a hand, and
    # a load cut short leaves the programming unknown.
    def board_failed(why)
      @programming ||= :unknown if @load_attempted
      ended(:needs_hand, why)
      @ended
    end

    def refusal_checks
      raise Refusal, "the log directory #{@logs} does not exist" unless File.directory?(@logs)
      raise Refusal, "the log directory #{@logs} is inside the tree" unless Nrf54l15.outside_tree?(@logs)

      version = step(:version, ["probe-rs", "--version"])
      raise Refusal, "probe-rs is missing" if version.missing
      raise Refusal, "probe-rs is older than #{ProbeRs::FLOOR.join('.')} or did not say its version" unless
        version.ok? && ProbeRs.version_fits?(version.output)

      list = step(:list, ["probe-rs", "list"])
      raise Refusal, "the probe #{@config.probe} is not attached" unless list.ok? && ProbeRs.listed?(list.output, @config.probe)
      raise Refusal, "the console #{@config.console} is absent" unless File.exist?(@config.console)

      elf_checks
    end

    def elf_checks
      raise Refusal, "the ELF #{@elf} is absent" unless File.file?(@elf)
      raise Refusal, "the ELF #{@elf} is larger than #{ELF_BYTES} bytes" if File.size(@elf) > ELF_BYTES

      why = Nrf54l15.elf_refusal(File.binread(@elf))
      raise Refusal, "the ELF #{@elf}: #{why}" if why

      build = File.file?("#{@elf}.build") && File.binread("#{@elf}.build", 64)&.chomp
      raise Refusal, "#{@elf}.build does not hold the ELF's eight-digit build identifier" unless
        build.is_a?(String) && build.match?(/\A[0-9a-f]{8}\z/n)

      build
    end

    # Identification: the chip's device identifier, read through the probe,
    # is the configured one; else the board needs a hand.
    def identify
      read = step(:read, ["probe-rs", "read", *probe, "b32", format("0x%08X", DEVICE_ID), "2"])
      words = read.ok? ? ProbeRs.words(read.output, DEVICE_ID, 2) : nil
      return ended(:needs_hand, "no device identifier read through the probe: debug closed, or the probe gone") if words.nil?

      found = words.join
      return true if found == @config.device

      ended(:needs_hand, "the probe reaches chip #{found}, not the configured #{@config.device}")
    end

    # The image held verified, or loaded and verified; then probe-rs's reset.
    def load_and_reset
      held = step(:verify, ["probe-rs", "verify", *probe, @elf])
      return probe_lost(held) if held.timed_out

      if ProbeRs.verify_verdict(held.output) == :match
        @programming = :verified
      else
        load or return false
      end
      reset = step(:reset, ["probe-rs", "reset", *probe])
      return true if reset.ok?

      ended(:needs_hand, reset.timed_out ? "probe-rs reset passed its deadline" : "probe-rs reset failed")
    end

    # The download, then the verify, whose verdict alone gives the
    # programming, also after a download that failed: probe-rs's exit
    # status is no evidence of what RRAM holds.
    def load
      @load_attempted = true
      written = step(:download, ["probe-rs", "download", "--disable-double-buffering", *probe, @elf])
      return probe_lost(written) if written.timed_out

      verified = step(:verify, ["probe-rs", "verify", *probe, @elf])
      return probe_lost(verified) if verified.timed_out

      @programming = { match: :verified, mismatch: :failed, none: :unknown }.fetch(ProbeRs.verify_verdict(verified.output))
      return ended(:needs_hand, "probe-rs download failed") unless written.ok?
      return true if @programming == :verified

      ended(:needs_hand, "the load did not verify")
    end

    def probe_lost(outcome)
      @programming = :unknown
      ended(:needs_hand, "probe-rs #{outcome.argv[1]} passed its deadline")
    end

    # The console from the reset to the run's end.
    def converse(console, build)
      reset_value = @random.call
      execution = @random.call
      opening = Opening.new(build:, reset_value:, execution:)
      split = Lines.new(RunFormat::CONSTANTS.fetch(:line_bytes))
      reader = RunFormat::Reader.new(build:, execution:)
      showing = Showing.new
      heard = Lines.new(RunFormat::CONSTANTS.fetch(:line_bytes))
      after = Lines.new(RunFormat::CONSTANTS.fetch(:line_bytes))
      opened = nil
      lost = false
      ends = @clock.call + @deadline
      read_bytes = 0
      while (left = ends - @clock.call).positive? && read_bytes <= 2 * RunFormat::CONSTANTS.fetch(:run_bytes)
        bytes = console.read([left, 0.2].min)
        lost = bytes.nil?
        break if lost

        read_bytes += bytes.bytesize
        heard.feed(bytes) { |text, long| note(long ? "< (cut)" : "<", text) }
        showing.feed(bytes)
        if opening.started?
          reader.feed(bytes) unless reader.reading
          after.feed(bytes) { |text, _| opened ||= begin_line(text) }
        else
          split.feed(bytes) do |text, long|
            sent = opening.take(text, long)
            next unless sent

            note(">", sent)
            console.write(sent)
          end
        end
        break if reader.reading&.result?
      end
      note("< (unended)", heard.rest) unless heard.rest.empty?
      reading = opening.started? ? reader.finish : nil
      report(opening, reader, reading, showing, execution, opened, lost)
    end

    def begin_line(text)
      line = RunFormat.parse(text.delete_suffix("\n"))
      line if line&.kind == :begin
    end

    # A result stands only when the block's begin line reports a soft reset
    # alone, as the ready line before the start line did.
    def report(opening, reader, reading, showing, execution, opened, lost)
      outcome = reading ? reading.outcome : (opening.reason || (lost ? :console_lost : opening.timeout_reason))
      outcome = :begin_not_soft_reset if reading&.result? && opened&.values&.fetch(:reasons) != SOFT_RESET
      Report.new(outcome:, status: outcome == :failed ? reading.status : nil, shown: showing.lines,
                 block: reader.lines.first(BLOCK_LINES), execution: opening.started? ? execution : nil,
                 session: Session.new(state: :ready, why: nil, programming: @programming,
                                      load_attempted: @load_attempted))
    end

    def step(name, argv)
      outcome = @tool.call(argv, STEP.fetch(name))
      @transcript << "$ #{argv.join(' ')}"
      kept = ProbeRs.lines(outcome.output)
      kept.each { @transcript << "  #{TargetText.new(_1).escaped}" }
      dropped = outcome.output.b.each_line.count - kept.size
      @transcript << "  (#{dropped} lines of probe-rs output dropped: past #{ProbeRs::LINES} lines or #{ProbeRs::LINE_BYTES} bytes)" if dropped.positive?
      @transcript << "  (output past #{ToolRun::OUTPUT_BYTES} bytes dropped)" if outcome.truncated
      @transcript << "  #{ending(outcome)}"
      outcome
    end

    def ending(outcome)
      return "not started" if outcome.missing
      return "stopped at its deadline" if outcome.timed_out

      "exit #{outcome.status.inspect}"
    end

    # A line of the transcript: one console line, escaped whole, newline
    # included, so a line of the log is a line of the board's.
    def note(direction, bytes) = @transcript << "#{direction} #{TargetText.new(bytes).escaped}"

    def ended(state, why)
      @ended = Report.new(outcome: :not_run, status: nil, shown: [], block: [], execution: nil,
                          session: Session.new(state:, why:, programming: @programming,
                                               load_attempted: @load_attempted))
      false
    end

    # The transcript, under a name of its own: an existing file is never
    # overwritten. A transcript that cannot be written is warned of; the
    # report stands.
    def write_transcript
      return unless @logs && File.directory?(@logs) && Nrf54l15.outside_tree?(@logs)

      name = "#{File.basename(@elf.to_s, '.elf')}-#{Time.now.utc.strftime('%Y%m%dT%H%M%S.%N')}.log"
      File.open(File.join(@logs, name), File::WRONLY | File::CREAT | File::EXCL) do |file|
        file.write(@transcript.map { "#{_1}\n" }.join)
      end
    rescue SystemCallError, IOError => e
      warn "nrf54l15.rb: the transcript #{name} was not written: #{e.message}"
    end
  end

  # The report as text: the result, what the board showed, the board
  # session. Board text appears only escaped.
  def describe(report)
    out = []
    result = case report.outcome
             when :passed, :faulted then report.outcome.to_s
             when :failed then format("failed, status %08x", report.status)
             when :not_run then "none: the run ended before a result could be read"
             else "none: #{report.outcome}"
             end
    out << "result: #{result}"
    out << "execution: #{report.execution}" if report.execution
    out << "board showed:#{' nothing' if report.shown.empty?}"
    report.shown.each { out << "  #{_1.escaped}" }
    unless report.block.empty?
      out << "after the start line:"
      report.block.each { out << "  #{_1.escaped}" }
    end
    s = report.session
    state = { ready: "ready for the next run", refused: "refused", needs_hand: "needs a hand" }.fetch(s.state)
    out << "session: #{state}#{": #{s.why}" if s.why}"
    out << "programming: #{s.programming || 'not reached'}; load attempted: #{s.load_attempted ? 'yes' : 'no'}"
    out.join("\n")
  end

  def main(argv)
    options = { deadline: DEFAULT_DEADLINE }
    OptionParser.new do |o|
      o.on("--config FILE") { options[:config] = _1 }
      o.on("--elf ELF") { options[:elf] = _1 }
      o.on("--logs DIR") { options[:logs] = _1 }
      o.on("--deadline SECONDS") { options[:deadline] = Integer(_1, 10, exception: false) }
    end.parse!(argv)
    abort "nrf54l15.rb: --deadline is whole seconds in #{DEADLINES}" unless DEADLINES.cover?(options[:deadline])
    missing = %i[config elf logs].reject { options.key?(_1) }
    abort "nrf54l15.rb: give --#{missing.join(', --')}" unless missing.empty?

    report = begin
      config = Nrf54l15.config(File.binread(options[:config], CONFIG_BYTES + 1) || "")
      Run.new(config:, elf: options[:elf], logs: options[:logs], deadline: options[:deadline]).call
    rescue Refusal, SystemCallError => e
      Report.new(outcome: :not_run, status: nil, shown: [], block: [], execution: nil,
                 session: Session.new(state: :refused, why: e.message, programming: nil, load_attempted: false))
    end
    puts describe(report)
    report.passed? ? 0 : 1
  end
end

exit Nrf54l15.main(ARGV) if $PROGRAM_NAME == __FILE__
