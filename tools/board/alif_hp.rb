#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The Alif DevKit's runner: one run of one test firmware on the HP core of
# the board a host's board configuration names, through SEGGER's J-Link
# software and the console, on macOS.
#
#   ruby tools/board/alif_hp.rb --config FILE --elf ELF [--elf ELF ...] --logs DIR
#       [--deadline S]
#
# A run, in order, each step ending it at its first failure:
#
#   1. refuse, before touching the board, when another command holds the
#      probe or the bridge; when the configuration, its qualification
#      record, the J-Link software, the setup file, the probe, the bridge
#      or the log directory is missing or not what it must be; or when the
#      ELF loads anything outside ITCM or has no field for the load token;
#   2. open the console and drop what it held;
#   3. load: one debugger process halts the core, writes the whole of ITCM
#      with a fresh token in the image, saves it as read back, resets the
#      core and lets it run. The process has exited before the next step,
#      and no debugger operation follows;
#   4. verify: only when the debugger's output reads clean, compare the
#      saved bytes with the image;
#   5. on a ready line that names the build and carries this load's token,
#      send one start line with a fresh execution identifier;
#   6. read the console until the block gives a result or the deadline
#      passes;
#   7. report, after writing the transcript and the debugger's output, both
#      escaped, into the log directory.
#
# A load whose output does not read clean may have reset the whole chip, by
# the debugger's own doing. The report says so, and no start line is sent.
# One such load has a remedy: a connect that failed on the expected debug
# port, which is an HP that cannot be reached. The runner then pulses the
# reset line once, which cold-boots the chip, and repeats the run from step
# 2 with a fresh token. After any other, and after a second, the board needs
# a hand, and the runs left of this invocation are not started. So a run
# makes at most two connect attempts and one pulse. A clean reading says
# that the debugger's output names no reset, and no more. What the debugger
# printed goes to its log alone, never into the report or the transcript.
#
# A command marks the probe's lock as begun before its first debugger
# process and clears the mark once its report is written and the debugger
# has exited, so the report after a command that was killed says so.
#
# The two cores' access ports identify alike: the HP is known by its port's
# address, which the setup file states, so the runner starts no debugger
# but with the setup file its qualification record names by SHA-256.

require "digest"
require "securerandom"
require "tmpdir"
require_relative "board_locks"
require_relative "board_run"
require_relative "conversation"
require_relative "jlink"
require_relative "serial_console"
require_relative "tool_run"

module AlifHp
  Refusal = BoardRun::Refusal

  ITCM = (0x0000_0000...0x0004_0000).freeze
  DTCM = (0x2000_0000...0x2010_0000).freeze
  SETUP_FILE = File.join(BoardRun::TREE, "runtime/ports/alif-hp/hp_setup.jlinkscript")
  SETUP_BYTES = 65_536
  TOKEN_FIELD = "smlm_alif_hp_load_token"
  TOKEN_BYTES = 8
  CONSOLE_CHANNEL = 3   # the bridge's second channel, by its device's last digit
  HELD_SECONDS = 2      # the longest the console's held bytes are read
  QUIET = 0.2           # a silence this long means none is left
  BOOT_SECONDS = 3      # from a pulse until the HP can be reached
  NOT_STARTED = "the J-Link software could not be started"
  LIST_SECONDS = 20
  LIST_PROBES = %w[ioreg -r -n J-Link -d 1 -l -w0].freeze

  # probe: its serial number; bridge: the USB bridge, as the name macOS
  # gives its devices less the channel's digit; jlink: the JLink there, nil
  # when none; qualification: the record's path. The console is always the
  # bridge's second channel, so no configuration can name the first, which
  # is the Secure Enclave's. The probe comes first of the devices: its lock
  # file carries the mark of a begun command.
  Config = Data.define(:probe, :bridge, :jlink, :qualification) do
    def console = "/dev/cu.#{bridge}#{CONSOLE_CHANNEL}"
    def devices = ["probe-#{probe}", "bridge-#{bridge}"]
  end

  # What a run may go through, as seen attended: the J-Link release, the
  # probe's firmware and the setup file.
  Qualification = Data.define(:release, :firmware, :setup_sha256)
  FINDINGS = %w[failed-connect address check-before-write pulse].freeze

  # The board session: :ready, :refused, :recovered (a pulse that was made,
  # then a clean and verified load) or :needs_hand; why (nil when there is
  # nothing to say); predecessor, whether an earlier command left its mark;
  # loads, the JLink::Reading of each load's process, in order; pulse
  # (:made, :attempted when its completion is unknown, or nil); the
  # programming (:verified, :failed, :unknown, or nil when the run ended
  # before it), and the log of the debugger's output.
  Session = Data.define(:state, :why, :predecessor, :loads, :pulse, :programming, :debugger_log) do
    def self.refused(why)
      new(state: :refused, why:, predecessor: false, loads: [], pulse: nil, programming: nil, debugger_log: nil)
    end
  end

  # What step 1 made ready: the image with the token's field still as
  # built, that field's offset, the build, the setup file's bytes as
  # checked, and the qualification.
  Prepared = Data.define(:image, :token_at, :build, :setup, :qualification)

  module_function

  # The configuration: the lines "probe SERIAL", "bridge usbmodemNAME",
  # "jlink /PATH" and "qualification /PATH".
  def config(text)
    path = %r{\A/[A-Za-z0-9._/-]{1,512}\z}n
    values = BoardRun.values(text, { "probe" => /\A[1-9][0-9]{0,11}\z/n, "bridge" => /\Ausbmodem[0-9A-Za-z]{1,32}\z/n,
                                     "jlink" => path, "qualification" => path }, what: "the board configuration")
    Config.new(probe: values["probe"], bridge: values["bridge"], jlink: JLink.at(values["jlink"]),
               qualification: values["qualification"])
  end

  # The qualification record's lines: release, probe-firmware and
  # setup-file, and each of the four findings, whose only value is "shown".
  def qualification(text)
    values = BoardRun.values(text, { "release" => /\AV\d{1,3}\.\d\d[a-z]?\z/n, "probe-firmware" => /\A[ -~]{1,80}\z/n,
                                     "setup-file" => /\A[0-9a-f]{64}\z/n, **FINDINGS.to_h { [_1, /\Ashown\z/n] } },
                             what: "the qualification record")
    Qualification.new(release: values["release"], firmware: values["probe-firmware"], setup_sha256: values["setup-file"])
  end

  # Whether the host's list of attached J-Link probes names this serial
  # number, which the list pads to twelve digits.
  def attached?(list, serial)
    line = format("\"USB Serial Number\" = \"%s\"", serial.rjust(12, "0"))
    list.b.each_line.any? { _1.strip == line }
  end

  # The console before the start line. The first ready line decides: one
  # that carries this load's token and names the build gets the start line,
  # and any other ends the run, since it comes from bytes this load did not
  # write or from another board.
  class Opening < Conversation::Opening
    def initialize(build:, token:, execution:, **bounds)
      super(:await_ready, **bounds)
      @build = build
      @token = token
      @execution = execution
    end

    def timeout_reason = :no_ready

    private

    def step(line)
      return nil unless line.kind == :ready
      return fail_with(:other_token) unless line.values[:token] == @token
      return fail_with(:other_build) unless line.values[:build] == @build

      @state = :started
      RunFormat.line(:start, execution: @execution)
    end
  end

  # One run with everything it touches handed in: tool (ToolRun's run),
  # console (SerialConsole's open), clock (seconds, monotonic), random (a
  # fresh 16-hex-digit identifier per call), pause (waits seconds), locks
  # (their directory) and setup_file.
  class Run
    def initialize(config:, elf:, logs:, deadline: BoardRun::DEFAULT_DEADLINE, tool: ToolRun.method(:run),
                   console: SerialConsole.method(:open), clock: ToolRun.method(:now),
                   random: -> { SecureRandom.hex(8) }, pause: Kernel.method(:sleep),
                   locks: BoardLocks::DIR, setup_file: SETUP_FILE)
      @config = config
      @elf = elf
      @logs = logs
      @deadline = deadline
      @tool = tool
      @open_console = console
      @clock = clock
      @random = random
      @pause = pause
      @locks = locks
      @setup_file = setup_file
      @transcript = BoardRun::Transcript.new
      @debugger = []
      @predecessor = false
      @interrupt = nil
      @debugging = false
      @conversation = nil
      @loads = []
      @pulse = nil
      @programming = nil
    end

    # Yields the report once, and returns it. A command that touched the
    # board yields it with the locks still held: the mark that it has begun
    # is cleared only once the report is written and every debugger process
    # has been seen to exit. An interrupted run reports as any other, and
    # then the interrupt is raised again.
    def call(&publish)
      BoardRun.logs_checked(@logs)
      BoardLocks.hold(@config.devices, dir: @locks) do |held|
        @mark = held.first
        @predecessor = BoardLocks.begun?(@mark)
        report = report_to(publish, board_session(held))
        BoardLocks.finish(@mark) unless @debugging
        raise @interrupt if @interrupt

        report
      end
    rescue Refusal => e
      report_to(publish, not_run(:refused, e.message))
    end

    private

    # Writes the logs and hands on the report that names them.
    def report_to(publish, report)
      full = report.with(session: report.session.with(debugger_log: write_logs))
      publish.call(full)
      full
    end

    def board_session(held)
      tool = ->(argv, seconds, **options) { @tool.call(argv, seconds, inherit: held, **options) }
      run(prepare(tool), tool)
    rescue Refusal => e
      not_run(untouched_or(:needs_hand), e.message)
    rescue SignalException => e
      @interrupt = e
      interrupted
    rescue ToolRun::Unreaped => e
      @interrupt = e.cause if e.cause.is_a?(SignalException)
      not_run(:needs_hand, "a tool did not exit: #{e.message}")
    rescue SystemCallError, IOError => e
      not_run(untouched_or(:needs_hand), "the console, a file or a tool failed: #{e.message}")
    end

    # The report of an interrupted run, with what the board had shown.
    def interrupted
      state = @loads.empty? ? :refused : state_after_load
      return not_run(state, "the run was interrupted") if @conversation.nil?

      BoardRun::Report.heard(@conversation.heard, outcome: :runner_interrupted, execution: @execution,
                                                  session: session(state, "the run was interrupted"))
    end

    # The board session after the last load, by its reading: recovered needs
    # a pulse that completed and then a clean and verified load.
    def state_after_load
      return :needs_hand unless @loads.last.clean?

      @pulse == :made && @programming == :verified ? :recovered : :ready
    end

    # Before the first load the board has not been touched.
    def untouched_or(state) = @loads.empty? ? :refused : state

    def prepare(tool)
      qualification = AlifHp.qualification(read(@config.qualification, "the qualification record", BoardRun::CONFIG_BYTES))
      check_debugger(qualification)
      setup = read(@setup_file, "the setup file", SETUP_BYTES)
      raise Refusal, "the setup file is not the one the qualification record names" unless
        Digest::SHA256.hexdigest(setup) == qualification.setup_sha256

      check_attached(tool)
      image, token_at = image_of(BoardRun.elf(@elf))
      Prepared.new(image:, token_at:, build: BoardRun.build_of(@elf), setup:, qualification:)
    end

    # At most one byte past the bound, which the file's reader or checksum
    # then refuses.
    def read(path, what, bound)
      raise Refusal, "#{what} #{path} is absent" unless File.file?(path)

      File.binread(path, bound + 1) || ""
    end

    def check_debugger(qualification)
      raise Refusal, "the J-Link software is missing" if @config.jlink.nil?

      release = @config.jlink.release
      return if release == qualification.release

      found = release || "of no release that could be read"
      raise Refusal, "the J-Link software is #{found}, not the qualified #{qualification.release}"
    end

    def check_attached(tool)
      list = tool.call(LIST_PROBES, LIST_SECONDS)
      raise Refusal, "the host's J-Link probes could not be listed" unless list.ok? && !list.truncated
      raise Refusal, "the probe #{@config.probe} is not attached" unless AlifHp.attached?(list.output, @config.probe)
      raise Refusal, "the bridge's console #{@config.console} is absent" unless File.exist?(@config.console)
    end

    # The whole of ITCM as the ELF loads it, and the token's place in it.
    def image_of(elf)
      stray = elf.stray(loads: [ITCM], runs: [ITCM, DTCM])
      raise Refusal, "the ELF #{@elf}: #{stray} lies outside ITCM, or runs outside ITCM and DTCM" if stray

      image = elf.loaded(ITCM)
      token_at = elf.load_address(TOKEN_FIELD, TOKEN_BYTES) - ITCM.begin
      raise Refusal, "the ELF #{@elf}: #{TOKEN_FIELD} does not hold the placeholder" unless
        image.byteslice(token_at, TOKEN_BYTES) == token_bytes(RunFormat::TOKEN_PLACEHOLDER)

      [image, token_at]
    rescue ElfImage::Malformed => e
      raise Refusal, "the ELF #{@elf}: #{e.message}"
    end

    def token_bytes(token) = [token.to_i(16)].pack("Q<")

    def fresh_token
      token = @random.call
      token = @random.call while token == RunFormat::TOKEN_PLACEHOLDER
      token
    end

    def run(prepared, tool)
      console = @open_console.call(@config.console, tool:)
      begin
        drop_held(console)
        load(prepared, tool)
        recover(prepared, tool, console) if @loads.last.unreachable?
        return unverified unless @programming == :verified

        converse(console, prepared.build)
      ensure
        console.close
      end
    end

    # The one pulse and the one more load. What the console holds from the
    # first load is dropped after the boot, so it cannot answer the second.
    def recover(prepared, tool, console)
      outcome = debug("pulse") do |dir|
        @pulse = :attempted
        @config.jlink.pulse(serial: @config.probe, dir:, tool:)
      end
      if outcome.missing
        @pulse = nil
        raise Refusal, NOT_STARTED
      end
      @pulse = :made if outcome.ok?
      @transcript.say "pulse of the reset line: #{@pulse}"
      @pause.call(BOOT_SECONDS)
      drop_held(console)
      load(prepared, tool)
    end

    # One debugger process in a directory of its own, marked as begun first,
    # and its outcome, logged. @debugging stays set when the process was not
    # seen to exit, and then its output is in no log.
    def debug(name)
      BoardLocks.begin(@mark)
      @transcript.say "starting the debugger for a #{name}, which may reset the chip"
      @debugger << "starting the debugger for a #{name}"
      @debugging = true
      outcome = Dir.mktmpdir("#{name}-", @logs) { |dir| yield(dir) }
      @debugging = false
      log_debugger(outcome)
      outcome
    end

    # Reads and drops what an earlier boot left, until a silence.
    def drop_held(console)
      ends = @clock.call + HELD_SECONDS
      loop do
        bytes = console.read(QUIET)
        raise Refusal, "the console #{@config.console} went away" if bytes.nil?
        break if bytes.empty? || @clock.call >= ends
      end
    end

    # One debugger process, and from its files and output the reading and
    # the programming. Until the output has been read the chip may have been
    # reset, so that is what a load cut short leaves.
    def load(prepared, tool)
      @token = fresh_token
      image = prepared.image.dup
      image[prepared.token_at, TOKEN_BYTES] = token_bytes(@token)
      outcome = debug("load") do |dir|
        File.binwrite(File.join(dir, JLink::IMAGE), image)
        File.binwrite(File.join(dir, JLink::SETUP), prepared.setup)
        @loads << JLink::Reading::UNKNOWN
        @programming = :unknown
        @config.jlink.load(serial: @config.probe, dir:, tool:).tap { read_load(_1, prepared.qualification, dir, image) }
      end
      if outcome.missing
        @loads.pop
        @programming = @loads.empty? ? nil : :unknown
        raise Refusal, NOT_STARTED
      end
      @transcript.say "load with token #{@token}: #{AlifHp.reading_text(@loads.last)}; programming #{@programming}"
    end

    def read_load(outcome, qualification, dir, image)
      @loads[-1] = JLink::Reading.of(outcome, release: qualification.release, firmware: qualification.firmware,
                                              serial: @config.probe)
      @programming = compare(File.join(dir, JLink::READ_BACK), image) if @loads.last.clean?
    end

    def compare(path, image)
      saved = File.file?(path) ? File.binread(path, image.bytesize + 1) : nil
      return :unknown unless saved&.bytesize == image.bytesize

      saved == image ? :verified : :failed
    end

    def unverified
      if @loads.last.clean?
        why = @programming == :failed ? "the bytes read back are not the image loaded" : "the debugger saved no whole read-back"
        return not_run(state_after_load, why)
      end

      not_run(:needs_hand, @loads.last.unreachable? ? <<~WHY.tr("\n", " ").strip : "the cause is unknown")
        the HP did not answer on the expected debug port: no boot entry may
        release it, or the probe's cable or the board's power may be at fault
      WHY
    end

    def converse(console, build)
      @execution = @random.call
      @conversation = Conversation.new(opening: opening(build:, token: @token, execution: @execution), build:,
                                       execution: @execution, transcript: @transcript)
      heard = @conversation.hold(console, clock: @clock, seconds: @deadline)
      session = heard.unwritten ? session(:needs_hand, "the console did not take a line") : session(state_after_load, nil)
      BoardRun::Report.heard(heard, execution: @execution, session:)
    end

    def opening(**names) = Opening.new(**names)

    def not_run(state, why) = BoardRun::Report.not_run(session(state, why))

    def session(state, why)
      Session.new(state:, why:, predecessor: @predecessor, loads: @loads.dup, pulse: @pulse,
                  programming: @programming, debugger_log: nil)
    end

    # The debugger's output whole, up to what ToolRun keeps, a line of the
    # log for each line of it.
    def log_debugger(outcome)
      ending = if outcome.missing then "not started"
               elsif outcome.timed_out then "stopped at its deadline"
               else "exit #{outcome.status.inspect}"
               end
      @debugger.push("$ #{outcome.argv.join(' ')}", *outcome.output.each_line.map { "  #{TargetText.new(_1).escaped}" },
                   *("  (output past #{ToolRun::OUTPUT_BYTES} bytes dropped)" if outcome.truncated), "  #{ending}")
      @transcript.say "debugger: #{ending}"
    end

    # Writes both logs and returns the path of the debugger's, nil when no
    # debugger process ended.
    def write_logs
      stem = BoardRun.log_stem(@elf)
      BoardRun.write_log(@logs, "#{stem}.log", @transcript.lines)
      BoardRun.write_log(@logs, "#{stem}.debugger.log", @debugger) unless @debugger.empty?
    end
  end

  def reading_text(reading)
    reading.clean? ? "clean, the debugger's output names no reset" : "the chip may have been reset"
  end

  PREDECESSOR = "an earlier command left no report, or did not see its debugger exit: the chip may have been reset by it, " \
                "or by the release of a reset line it left low"
  PULSES = { made: "made, which cold-boots the chip", attempted: "attempted, its completion unknown" }.freeze

  # The report as text: the result, what the board showed, the board
  # session. Board text appears only escaped, and debugger text not at all.
  def describe(report)
    out = BoardRun.describe_run(report)
    s = report.session
    state = { ready: "ready for the next run", recovered: "recovered, ready for the next run", refused: "refused",
              needs_hand: "needs a hand" }.fetch(s.state)
    out << "session: #{state}#{": #{s.why}" if s.why}"
    out << PREDECESSOR if s.predecessor
    out << "load: no debugger process was started" if s.loads.empty?
    s.loads.each.with_index(1) { |reading, n| out << "load #{n}: #{AlifHp.reading_text(reading)}" }
    out << "pulse of the reset line: #{PULSES.fetch(s.pulse)}" if s.pulse
    out << "programming: #{s.programming || 'not reached'}"
    out << "debugger's output: #{s.debugger_log}" if s.debugger_log
    out.join("\n")
  end

  # Writes the report out before it returns, so a report that cannot be
  # written raises here and not after the run has been marked finished.
  def print_report(report, out: $stdout)
    out.puts describe(report)
    out.flush
  end

  # The runs of one invocation, in order: run is given each ELF and returns
  # its report. A board that needs a hand gets no further run. Returns
  # whether every ELF was run and passed.
  def run_all(elfs, out: $stdout, &run)
    reports = []
    elfs.each do |elf|
      reports << run.call(elf)
      break if reports.last.session.state == :needs_hand
    end
    left = elfs.drop(reports.size)
    out.puts "not run, since the board needs a hand: #{left.join(', ')}" unless left.empty?
    left.empty? && reports.all?(&:passed?)
  end

  def main(argv)
    options = BoardRun.options(argv, "alif_hp.rb")
    config = AlifHp.config(BoardRun.config_text(options[:config]))
    passed = run_all(options[:elfs]) do |elf|
      Run.new(config:, elf:, logs: options[:logs], deadline: options[:deadline]).call { print_report(_1) }
    end
    passed ? 0 : 1
  rescue Refusal, Errno::ENOENT, Errno::EACCES, Errno::EISDIR => e
    print_report(BoardRun::Report.not_run(Session.refused(e.message)))
    1
  end
end

exit AlifHp.main(ARGV) if $PROGRAM_NAME == __FILE__
