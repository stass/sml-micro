#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The RP2040's runner: one run of one test firmware on the one RP2040 board
# attached to this host, through picotool and the board's USB console.
#
#   ruby tools/board/rp2040.rb --config FILE --elf ELF --logs DIR [--deadline S]
#
# A run, in order, each step ending it at its first failure:
#
#   1. refuse, before touching the board, a configuration out of form, a
#      picotool missing or older than the floor, a log directory inside the
#      tree, or an ELF with a loadable segment outside flash and SRAM;
#   2. take the lock of the host's RP2040 board, or refuse; count the host's devices that picotool could select, which must be
#      the one board, before every command that changes it; a board that runs
#      a firmware is asked into BOOTSEL first;
#   3. load the ELF, verified, and start it;
#   4. find the console of the one running device, open it, and on the ready
#      line naming the ELF's build send one start line with a fresh execution
#      identifier;
#   5. read the console until the block gives a result, the console is lost
#      or the deadline passes;
#   6. bring the board back: ask for BOOTSEL, unless the console was lost or
#      the run was to come back by itself, which it is given the longest run
#      deadline to do before it is asked after all;
#   7. report, after writing the transcript, escaped, into the log directory.
#
# A firmware with no console (witness: true) is loaded after its record in
# SRAM has been cleared, comes back by itself, and leaves the record as what
# it did.
#
# Every command has a deadline and none is repeated. The report keeps three
# things apart: the result, the way back, and the board's state at the end. A
# command that failed is named there, with nothing inferred from it: what the
# board did is what the host's list of devices then shows.

require "securerandom"
require "tmpdir"
require_relative "board_locks"
require_relative "board_run"
require_relative "conversation"
require_relative "rp2040_host"
require_relative "serial_console"
require_relative "tool_run"

module Rp2040
  FLASH = (0x1000_0000...0x1080_0000).freeze
  SRAM = (0x2000_0000...0x2004_2000).freeze

  # Seconds each command may take.
  STEP = { version: 20, list: 10, reboot: 15, load: 90, save: 20 }.freeze

  START_SECONDS = 15   # from a load to the console: boot and enumeration
  # From the end of the feeding to BOOTSEL: the watchdog's longest period, 19.5 s
  # on the ring oscillator's tick, the boot ROM's own reboot and enumeration.
  RETURN_SECONDS = 30
  # The longest run deadline a test firmware is built with, and the way back.
  UNASKED_SECONDS = 600 + RETURN_SECONDS
  LOST_SECONDS = 3     # a device the host is slow to drop from its list
  SETTLE_SECONDS = 5   # the host's list, while a device in it is enumerated
  POLL = 0.1

  # The one lock of the RP2040 board a host has: every command that drives it
  # holds this, and so does each tool it starts.
  LOCK = "board-rp2040"

  Config = Data.define(:picotool)

  # state: :bootsel, :needs_hand, :refused or :unknown at the run's end; why:
  # what ended it early or was wrong, or nil; back: :asked, :unasked or nil;
  # back_seconds: from the load to BOOTSEL; failed: the commands that failed,
  # as text; witness: the record of a firmware with no console.
  Session = Data.define(:state, :why, :back, :back_seconds, :failed, :witness) do
    def self.refused(why) = new(state: :refused, why:, back: nil, back_seconds: nil, failed: [], witness: nil)
  end

  # The host's list no longer shows the one board: no further command.
  class SelectionLost < StandardError; end

  module_function

  # The configuration: one line "picotool PATH".
  def config(text)
    values = BoardRun.values(text, { "picotool" => %r{\A/[A-Za-z0-9._/+-]{1,200}\z}n }, what: "the board configuration")
    Config.new(picotool: values["picotool"])
  end

  # The console before the start line: the first ready line starts the run
  # when it names the loaded build.
  class Opening < Conversation::Opening
    def initialize(build:, execution:, **bounds)
      super(:await_ready, **bounds)
      @build = build
      @execution = execution
    end

    # The reason when the deadline passes first.
    def timeout_reason = :no_ready

    private

    def step(line)
      return fail_with(:refused) if line.kind == :refused
      return nil unless line.kind == :ready
      return fail_with(:other_build) unless line.values[:build] == @build

      @state = :started
      RunFormat.line(:start, execution: @execution)
    end
  end

  # One run with everything it touches handed in, as Nrf54l15::Run's: tool,
  # console, clock, random; and sleep.
  class Run
    def initialize(config:, elf:, logs:, deadline: BoardRun::DEFAULT_DEADLINE, unasked: false, witness: false,
                   tool: ToolRun.method(:run), console: SerialConsole.method(:open), clock: ToolRun.method(:now),
                   random: -> { SecureRandom.hex(8) }, sleep: Kernel.method(:sleep), locks: BoardLocks::DIR)
      @picotool = config.picotool
      @elf = elf
      @logs = logs
      @deadline = deadline
      @unasked = unasked
      @witness = witness
      @tool = tool
      @open_console = console
      @clock = clock
      @random = random
      @sleep = sleep
      @locks = locks
      @held = []
      @transcript = BoardRun::Transcript.new
      @failed = []
      @heard = nil
      @back = @back_at = @loaded_at = @record = nil
      @changed = false
    end

    def call
      build = refusal_checks
      BoardLocks.hold([LOCK], dir: @locks) do |held|
        @held = held
        on_board(build)
      end
    rescue SelectionLost => e
      ended(:unknown, "the board is no longer the one device: #{e.message}")
    rescue ToolRun::Unreaped => e
      # It may still be driving the board, so no other command may start.
      ended(:needs_hand, "a command did not exit: #{e.message}")
    rescue BoardRun::Refusal, SystemCallError => e
      @changed ? ended(:unknown, e.message) : report(Session.refused(e.message))
    ensure
      BoardRun.write_log(@logs, "#{BoardRun.log_stem(@elf)}.log", @transcript.lines)
    end

    private

    def refusal_checks
      BoardRun.logs_checked(@logs)
      version = run_tool(:version, [@picotool, "version"])
      raise BoardRun::Refusal, "picotool is missing" if version.missing
      raise BoardRun::Refusal, "picotool is older than #{Rp2040Host::FLOOR.join('.')} or did not say its version" unless
        version.ok? && Rp2040Host.version_fits?(version.output)

      stray = BoardRun.elf(@elf).stray(loads: [FLASH], runs: [FLASH, SRAM])
      raise BoardRun::Refusal, "the ELF #{@elf}: #{stray} lies outside flash and SRAM" if stray

      BoardRun.build_of(@elf)
    end

    def on_board(build)
      board = one_board
      unless board.bootsel?
        ask
        return ended(:needs_hand, "the firmware the board ran did not give it up") unless wait_for_bootsel(board, RETURN_SECONDS)
      end
      return come_back(board, "the record in SRAM was not cleared") if @witness && !clear_witness

      board = one_board
      @loaded_at = @clock.call
      return come_back(board, "the load failed") unless command(:load, "load", "-v", "-x", @elf)

      @loaded_at = @clock.call
      converse(board, build) unless @witness
      come_back(board)
    end

    # ---- the host's list --------------------------------------------------

    # The settled list, read again while the host is still at work on it.
    def devices
      ends = @clock.call + SETTLE_SECONDS
      loop do
        outcome = tool(Rp2040Host::LIST, STEP.fetch(:list))
        found = Rp2040Host.devices(outcome)
        return found if found

        if @clock.call >= ends
          @transcript.tool(outcome)
          lost("the host's list of USB devices could not be read")
        end
        @sleep.call(POLL)
      end
    end

    def the_board?(found) = found.size == 1 && (found.first.bootsel? || found.first.running?)

    # The one board, before a command that changes it.
    def one_board
      found = devices
      the_board?(found) ? found.first : lost(described(found))
    end

    def described(found)
      "the host lists #{found.count(&:bootsel?)} in BOOTSEL, #{found.count(&:running?)} running and " \
        "#{found.count { !_1.bootsel? && !_1.running? }} other devices of Raspberry Pi's, not one RP2040"
    end

    # A refusal while this run has sent no command that changes the board.
    def lost(why) = raise(@changed ? SelectionLost : BoardRun::Refusal, why)

    # Polls the list until the block takes the one device in it. None for a
    # while is a board that restarts; any other list is not this board alone.
    def wait_for_device(seconds)
      ends = @clock.call + seconds
      loop do
        found = devices
        lost(described(found)) unless found.empty? || the_board?(found)
        return found.first if found.first && yield(found.first)
        return nil if @clock.call >= ends

        @sleep.call(POLL)
      end
    end

    # The board in BOOTSEL again: an attachment other than the one given.
    def wait_for_bootsel(from, seconds)
      wait_for_device(seconds) { _1.bootsel? && _1.session != from.session }
    end

    # ---- commands ---------------------------------------------------------

    def tool(argv, seconds) = @tool.call(argv, seconds, inherit: @held)

    def run_tool(name, argv)
      outcome = tool(argv, STEP.fetch(name))
      @transcript.tool(outcome)
      outcome
    end

    # A picotool command that may change the board; whether it succeeded.
    def command(name, *args)
      @changed = true
      outcome = run_tool(name, [@picotool, *args])
      @failed << "picotool #{args.first} #{outcome.timed_out ? 'was stopped at its deadline' : 'failed'}" unless outcome.ok?
      outcome.ok?
    end

    # The request of a running board into BOOTSEL. Whether it was granted is
    # what the list shows.
    def ask
      @transcript.say "asking for BOOTSEL"
      command(:reboot, "reboot", "-f", "-u")
    end

    def clear_witness
      with_file("\0" * Rp2040Host::WITNESS_BYTES) do |path|
        command(:load, "load", "-v", "-o", format("0x%x", Rp2040Host::WITNESS), path)
      end
    end

    def read_witness
      with_file("") do |path|
        from = Rp2040Host::WITNESS
        command(:save, "save", "-r", format("0x%x", from), format("0x%x", from + Rp2040Host::WITNESS_BYTES), path) or return nil
        Rp2040Host.witness(File.binread(path, Rp2040Host::WITNESS_BYTES + 1))
      end
    end

    def with_file(bytes)
      Dir.mktmpdir("rp2040") do |dir|
        path = File.join(dir, "witness.bin")
        File.binwrite(path, bytes)
        yield path
      end
    end

    # ---- the console ------------------------------------------------------

    # The console from the load to the block's end. No console, or one that
    # fails, leaves a run with no result; the way back is the same.
    def converse(from, build)
      path = console_path(from) or return @transcript.say("no console")
      execution = @random.call
      talk = Conversation.new(opening: Opening.new(build:, execution:), build:, execution:, transcript: @transcript)
      console = @open_console.call(path, tool: method(:tool))
      begin
        @heard = talk.hold(console, clock: @clock, seconds: @deadline)
      ensure
        console.close
        @execution = execution
      end
    rescue SystemCallError, IOError, BoardRun::Refusal => e
      @transcript.say "the console failed: #{e.message}"
    end

    # The path of the running board's console; nil when none comes, or the
    # board is in BOOTSEL again first.
    def console_path(from)
      path = nil
      wait_for_device(START_SECONDS) do |device|
        next true if device.bootsel? && device.session != from.session
        next false unless device.running?

        path = Rp2040Host.console(tool(Rp2040Host::CONSOLE, STEP.fetch(:list)))
      end
      path
    end

    # ---- the way back -----------------------------------------------------

    # Brings the board back from what the attachment from ran, if anything.
    # failure: the command that ended the run early, whose device may have
    # started all the same.
    def come_back(from, failure = nil)
      alone = !failure && (@unasked || @witness || @heard&.lost)
      return returned(:unasked, failure) if alone && wait_for_bootsel(from, UNASKED_SECONDS)

      @transcript.say "the board did not come back by itself" if alone
      # The list may show for a moment that the board has not left yet.
      board = wait_for_device(LOST_SECONDS) { _1.session != from.session } || wait_for_device(0) { true }
      return returned(:unasked, failure) if board&.bootsel? && board.session != from.session
      return ended(:bootsel, failure || "the loaded firmware never started: the board stayed in BOOTSEL") if board&.bootsel?

      ask if board
      return returned(:asked, failure) if wait_for_bootsel(from, RETURN_SECONDS)

      ended(:needs_hand, [failure, "the board did not come back to BOOTSEL: press BOOT and RST"].compact.join("; "))
    end

    def returned(way, failure)
      @back = way
      @back_at = @clock.call
      @record = read_witness if @witness && !failure
      ended(:bootsel, failure || ("the record in SRAM was not read" if @witness && @record.nil?))
    end

    # ---- the report -------------------------------------------------------

    def ended(state, why)
      seconds = @back_at && @loaded_at && (@back_at - @loaded_at)
      report(Session.new(state:, why:, back: @back, back_seconds: seconds, failed: @failed, witness: @record))
    end

    def report(session)
      @transcript.say "session: #{session.state}#{": #{session.why}" if session.why}"
      return BoardRun::Report.heard(@heard, execution: @execution, session:) if @heard

      BoardRun::Report.not_run(session)
    end
  end

  STATES = { bootsel: "in BOOTSEL", needs_hand: "needs a hand", refused: "refused", unknown: "unknown" }.freeze
  WAYS = { asked: "after the runner's request", unasked: "with no request", nil => "not seen" }.freeze

  # The report as text: the result, what the board showed, the way back and
  # the board's state. Board text appears only escaped.
  def describe(report)
    s = report.session
    out = s.witness ? witnessed(s.witness) : BoardRun.describe_run(report)
    out << "way back: #{WAYS.fetch(s.back)}#{format(', %.1f s after the load', s.back_seconds) if s.back_seconds}"
    out.concat(s.failed.map { "command: #{_1}" })
    out << "board: #{STATES.fetch(s.state)}#{": #{s.why}" if s.why}"
    out.join("\n")
  end

  def witnessed(w)
    ["record in SRAM: #{w.starts} #{w.starts == 1 ? 'start' : 'starts'}, progress #{w.progress}, value #{format('%08x', w.value)}, " \
     "#{w.sent_for ? format('sent to BOOTSEL for reset reason %08x', w.sent_for) : 'not sent to BOOTSEL by the watchdog rule'}"]
  end

  def main(argv)
    options = BoardRun.options(argv, "rp2040.rb")
    abort "rp2040.rb: give one --elf" unless options[:elfs].size == 1
    report = begin
      config = Rp2040.config(BoardRun.config_text(options[:config]))
      Run.new(config:, elf: options[:elfs].first, logs: options[:logs], deadline: options[:deadline]).call
    rescue BoardRun::Refusal, SystemCallError => e
      BoardRun::Report.not_run(Session.refused(e.message))
    end
    puts describe(report)
    report.passed? && report.session.state == :bootsel ? 0 : 1
  end
end

exit Rp2040.main(ARGV) if $PROGRAM_NAME == __FILE__
