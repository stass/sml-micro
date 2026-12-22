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

require "securerandom"
require_relative "alif_hp_command"
require_relative "conversation"
require_relative "serial_console"

module AlifHp
  DTCM = (0x2000_0000...0x2010_0000).freeze
  TOKEN_FIELD = "smlm_alif_hp_load_token"
  TOKEN_BYTES = 8
  HELD_SECONDS = 2      # the longest the console's held bytes are read
  QUIET = 0.2           # a silence this long means none is left
  BOOT_SECONDS = 3      # from a pulse until the HP can be reached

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
  # built, that field's offset, the build, and what the debugger is started
  # and read by.
  Prepared = Data.define(:image, :token_at, :build, :checked)

  module_function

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

  # One run with everything it touches handed in: beside a command's own,
  # console (SerialConsole's open), clock (seconds, monotonic), random (a
  # fresh 16-hex-digit identifier per call) and pause (waits seconds).
  class Run < Command
    def initialize(elf:, deadline: BoardRun::DEFAULT_DEADLINE, console: SerialConsole.method(:open),
                   clock: ToolRun.method(:now), random: -> { SecureRandom.hex(8) }, pause: Kernel.method(:sleep), **command)
      super(name: elf, **command)
      @elf = elf
      @deadline = deadline
      @open_console = console
      @clock = clock
      @random = random
      @pause = pause
      @conversation = nil
      @loads = []
      @pulse = nil
      @programming = nil
    end

    private

    def work(tool) = run(prepare(tool), tool)

    # Before the first load the board has not been touched.
    def ended(why, running:) = not_run(running || !@loads.empty? ? :needs_hand : :refused, why)

    def with_log(report, path) = report.with(session: report.session.with(debugger_log: path))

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

    def prepare(tool)
      checked = check_host(tool)
      image, token_at = image_of(BoardRun.elf(@elf))
      Prepared.new(image:, token_at:, build: BoardRun.build_of(@elf), checked:)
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
        File.binwrite(File.join(dir, JLink::SETUP), prepared.checked.setup)
        @loads << JLink::Reading::UNKNOWN
        @programming = :unknown
        @config.jlink.load(serial: @config.probe, dir:, tool:).tap { read_load(_1, prepared.checked.qualification, dir, image) }
      end
      if outcome.missing
        @loads.pop
        @programming = @loads.empty? ? nil : :unknown
        raise Refusal, NOT_STARTED
      end
      @transcript.say "load with token #{@token}: #{AlifHp.reading_text(@loads.last)}; programming #{@programming}"
    end

    def read_load(outcome, qualification, dir, image)
      @loads[-1] = reading_of(outcome, qualification)
      @programming = compare(File.join(dir, JLink::READ_BACK), image) if @loads.last.clean?
    end

    def unverified
      if @loads.last.clean?
        why = @programming == :failed ? "the bytes read back are not the image loaded" : "the debugger saved no whole read-back"
        return not_run(state_after_load, why)
      end

      not_run(:needs_hand, AlifHp.cause(@loads.last))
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
  end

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
