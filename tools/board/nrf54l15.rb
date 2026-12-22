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

require "securerandom"
require_relative "board_run"
require_relative "conversation"
require_relative "probe_rs"
require_relative "serial_console"
require_relative "tool_run"

module Nrf54l15
  CHIP = %w[--chip nRF54L15].freeze
  RRAM = (0x0000_0000...0x0017_D000).freeze
  RAM = (0x2000_0000...0x2004_0000).freeze
  DEVICE_ID = 0x00FF_C304   # FICR INFO.DEVICEID[0], DEVICEID[1] follows
  SOFT_RESET = "00000040"   # RESETREAS with the SYSRESETREQ bit alone

  # Seconds each probe-rs step may take.
  STEP = { version: 20, list: 20, read: 30, verify: 90, download: 180, reset: 30 }.freeze

  Config = Data.define(:probe, :device, :console)

  # The board session: :ready, :refused or :needs_hand, why (nil when
  # ready), the programming (:verified, :failed, :unknown, or nil when the
  # run ended before it), and whether this run attempted a load.
  Session = Data.define(:state, :why, :programming, :load_attempted)

  Refusal = BoardRun::Refusal

  module_function

  # The configuration: three lines "probe VID:PID:SERIAL", "device
  # 16-hex-digits" and "console /dev/NAME", each once, in any order.
  def config(text)
    values = BoardRun.values(text, { "probe" => /\A[0-9a-f]{4}:[0-9a-f]{4}:[0-9A-Za-z]{1,64}\z/n,
                                     "device" => /\A[0-9a-f]{16}\z/n,
                                     "console" => %r{\A/dev/[A-Za-z0-9._-]{1,64}\z}n }, what: "the board configuration")
    Config.new(probe: values["probe"], device: values["device"], console: values["console"])
  end

  # The console before the start line: when to send the reset line and the
  # start line, or the reason the run ends with neither. take is given each
  # whole line and returns the line to send or nil; reason is set once the
  # opening has failed. Ready lines before the acknowledgment start
  # nothing, whatever they report; only the first ready line after it can.
  class Opening < Conversation::Opening
    def initialize(build:, reset_value:, execution:, **bounds)
      super(:await_ready, **bounds)
      @build = build
      @reset_value = reset_value
      @execution = execution
    end

    # The reason when the deadline passes first.
    def timeout_reason
      { await_ready: :no_ready, await_ack: :no_ack, await_ready_after_ack: :no_ready_after_ack }.fetch(@state)
    end

    private

    def step(line)
      # A refused line before the runner has sent one is an earlier boot's.
      return fail_with(:refused) if line.kind == :refused && @state != :await_ready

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
  end

  # One run with everything it touches handed in: tool (ToolRun's run),
  # console (SerialConsole's open), clock (seconds, monotonic), random
  # (a fresh 16-hex-digit identifier per call).
  class Run
    def initialize(config:, elf:, logs:, deadline: BoardRun::DEFAULT_DEADLINE, tool: ToolRun.method(:run),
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
      @transcript = BoardRun::Transcript.new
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
      BoardRun.write_log(@logs, "#{BoardRun.log_stem(@elf)}.log", @transcript.lines)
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
      BoardRun.logs_checked(@logs)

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
      stray = BoardRun.elf(@elf).stray(loads: [RRAM, RAM], runs: [RRAM, RAM])
      raise Refusal, "the ELF #{@elf}: #{stray} lies outside RRAM and RAM" if stray

      BoardRun.build_of(@elf)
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
      heard = Conversation.new(opening:, build:, execution:, transcript: @transcript)
                          .hold(console, clock: @clock, seconds: @deadline)
      report(heard, execution)
    end

    # A result stands only when the block's begin line reports a soft reset
    # alone, as the ready line before the start line did.
    def report(heard, execution)
      why = "the console did not take a line" if heard.unwritten
      outcome = heard.result? && begin_reasons(heard) != SOFT_RESET ? :begin_not_soft_reset : heard.outcome
      BoardRun::Report.heard(heard, outcome:, execution:,
                             session: Session.new(state: why ? :needs_hand : :ready, why:, programming: @programming,
                                                  load_attempted: @load_attempted))
    end

    def begin_reasons(heard) = heard.opened&.values&.fetch(:reasons)

    def step(name, argv)
      outcome = @tool.call(argv, STEP.fetch(name))
      @transcript.say "$ #{argv.join(' ')}"
      kept = ProbeRs.lines(outcome.output)
      kept.each { @transcript.say "  #{TargetText.new(_1).escaped}" }
      dropped = outcome.output.b.each_line.count - kept.size
      @transcript.say "  (#{dropped} lines of probe-rs output dropped: past #{ProbeRs::LINES} lines or #{ProbeRs::LINE_BYTES} bytes)" if dropped.positive?
      @transcript.say "  (output past #{ToolRun::OUTPUT_BYTES} bytes dropped)" if outcome.truncated
      @transcript.say "  #{ending(outcome)}"
      outcome
    end

    def ending(outcome)
      return "not started" if outcome.missing
      return "stopped at its deadline" if outcome.timed_out

      "exit #{outcome.status.inspect}"
    end

    def ended(state, why)
      @ended = BoardRun::Report.not_run(Session.new(state:, why:, programming: @programming,
                                                    load_attempted: @load_attempted))
      false
    end
  end

  # The report as text: the result, what the board showed, the board
  # session. Board text appears only escaped.
  def describe(report)
    out = BoardRun.describe_run(report)
    s = report.session
    state = { ready: "ready for the next run", refused: "refused", needs_hand: "needs a hand" }.fetch(s.state)
    out << "session: #{state}#{": #{s.why}" if s.why}"
    out << "programming: #{s.programming || 'not reached'}; load attempted: #{s.load_attempted ? 'yes' : 'no'}"
    out.join("\n")
  end

  def main(argv)
    options = BoardRun.options(argv, "nrf54l15.rb")
    abort "nrf54l15.rb: give one --elf" unless options[:elfs].size == 1
    report = begin
      config = Nrf54l15.config(BoardRun.config_text(options[:config]))
      Run.new(config:, elf: options[:elfs].first, logs: options[:logs], deadline: options[:deadline]).call
    rescue Refusal, SystemCallError => e
      BoardRun::Report.not_run(Session.new(state: :refused, why: e.message, programming: nil, load_attempted: false))
    end
    puts describe(report)
    report.passed? ? 0 : 1
  end
end

exit Nrf54l15.main(ARGV) if $PROGRAM_NAME == __FILE__
