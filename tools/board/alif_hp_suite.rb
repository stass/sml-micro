#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The Alif DevKit's board cases: each one run of the runner (alif_hp.rb)
# with the report the case expects, in order, since a case may rely on the
# image or the report the one before it left.
#
#   ruby tools/board/alif_hp_suite.rb --config FILE --firmware DIR --logs DIR
#                                     --smlm PROGRAM
#
# DIR holds the port's test firmwares (alif_hp_<case>.elf and their .build
# files). Every report is printed; the suite exits 1 when one is not what
# its case expects. A board that needs a hand gets no further run, whatever
# its case expected.
#
# The start's cases compare the stack pointer and the entry a firmware
# found at its first instruction with the vector table of the ELF that was
# loaded. Their seeds run the runner with the load's reset replaced
# by commands of the seed's own.
#
# The line cases run the runner over a console that damages its start line,
# so what a case sees is the firmware's own check of the line; their seeds
# are firmwares built without a part of that check.
#
# The clock's cases read what the firmwares found, but for the rate, which
# compares the clock with this host's across the arrival of two marks.
#
# The scripted cases compare the trace a block carries with the one smlm
# (PROGRAM, built for this host) writes for the same schedule.
#
# The measurement cases print the figures of a block that passed, each
# labeled with the board and its part; no other run's figures are printed.

require "optparse"
require_relative "alif_hp"
require_relative "board_suite"
require_relative "measurements"
require_relative "scripted_replay"

module AlifHpSuite
  extend BoardSuite
  extend ScriptedReplay
  SCRIPTS = ScriptedReplay::SCRIPTS

  # A run's deadline when its case gives none: those firmwares end their
  # block in well under a second, and a refused line keeps the runner
  # listening until then.
  DEADLINE = 5

  # run: what makes the run from the runner's arguments; console: nil for
  # the runner's own, else a lambda from the console's path to the console
  # the run uses; expect: a check of the report and the Context; seconds:
  # the run's deadline.
  Case = Data.define(:name, :firmware, :run, :console, :expect, :seconds) do
    def initialize(seconds: DEADLINE, **rest) = super
  end

  # What a case's check may use besides its report: the reports of the
  # cases before it by name, its firmware's ELF, the firmware's directory,
  # smlm for this host, and the directory where smlm's traces are kept.
  Context = Data.define(:earlier, :elf, :firmware, :smlm, :logs)

  # Longer than the firmware waits for the rest of a line it has begun.
  SPLIT_SECONDS = 0.5

  # The console that stops partway through each runner line and sends the
  # rest once the firmware's wait for it is over.
  class Splitting
    def initialize(console, pause: Kernel.method(:sleep))
      @console = console
      @pause = pause
    end

    def read(seconds) = @console.read(seconds)
    def close = @console.close

    def write(bytes)
      half = bytes.bytesize / 2
      @console.write(bytes.byteslice(0, half))
      @pause.call(SPLIT_SECONDS)
      @console.write(bytes.byteslice(half..))
    end
  end

  # The console that keeps every whole line the board sent and this host's
  # time at its end, for the check of the same case. Each run opens it anew.
  class Heard
    attr_reader :lines

    def initialize(open: SerialConsole.method(:open), clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @open = open
      @clock = clock
      @lines = []
    end

    def open(path, **options)
      @console = @open.call(path, **options)
      @lines = []
      @rest = "".b
      self
    end

    def read(seconds)
      @console.read(seconds).tap { |got| take(got) if got }
    end

    def write(bytes) = @console.write(bytes)
    def close = @console.close

    # The times of the block's marks.
    def marks = @lines.filter_map { |line, at| at if line.match?(/\Aout mark \h{16}\z/) }

    private

    def take(bytes)
      return if bytes.empty?

      now = @clock.call
      *ended, @rest = (@rest + bytes).split("\n", -1)
      @lines.concat(ended.map { [_1, now] })
    end
  end

  # A seeded runner: its load has no reset, and instead either nothing,
  # which starts the core with what it was halted with, or commands that set
  # the entry the vector table names and a stack a number of bytes below the
  # table's. When the debugger printed exactly what those commands print,
  # the output is read as if the reset had printed its lines there, so the
  # run goes on to the start line and only the case's check can find the
  # start wrong; any other output is read as it is. The log keeps it as it was.
  class OtherStart < AlifHp::Run
    RESET = "r\n"
    PRINTED = "J-Link>r\nReset delay: 0 ms\n#{JLink::CORE_RESET}".freeze
    SAVED = "bytes from addr 0x00000000 into file...O.K.\n"
    GO = "J-Link>go\n"

    # below: the bytes from the table's stack to the one set, nil to set
    # nothing.
    def initialize(below:, **run)
      super(**run)
      @below = below
    end

    private

    def work(tool)
      commands, @printed = instead(*AlifHpSuite.vectors(@elf))
      super(lambda do |argv, seconds, **options|
        file = File.join(options[:chdir], "load.jlink") if options[:chdir]
        File.write(file, File.read(file).sub(/^#{RESET}/o, commands)) if file && File.file?(file)
        tool.call(argv, seconds, **options)
      end)
    end

    # The commands in the reset's place, and what the debugger prints of them.
    def instead(sp, entry)
      return ["", ""] if @below.nil?

      sp -= @below
      [format("wreg MSP, 0x%08x\nsetpc 0x%08x\n", sp, entry),
       format("J-Link>wreg MSP, 0x%08x\nMSP = %08X\nJ-Link>setpc 0x%08x\n", sp, sp, entry)]
    end

    def reading_of(outcome, *rest, **named)
      output = outcome.output.sub([SAVED, @printed, GO].join.b, [SAVED, PRINTED, GO].join.b)
      super(outcome.with(output:), *rest, **named)
    end
  end

  module_function

  def other_start(below: nil) = ->(**run) { OtherStart.new(below:, **run) }

  # The first two words of the table the ELF loads at the base of ITCM: the
  # initial stack pointer and the entry, whose low bit only says Thumb.
  def vectors(elf)
    sp, entry = BoardRun.elf(elf).loaded(AlifHp::ITCM).unpack("V2")
    [sp, entry & ~1]
  end

  def hex(words) = words.map { _1 ? format("%08x", _1) : "missing" }.join(", ")

  # The stack and the entry the firmware found at its first instruction.
  def begun(report) = [word(report, "start sp"), word(report, "start pc")]

  def began_with(report, want)
    outcome(:passed).call(report) ||
      (begun(report) == want ? nil : "the core began with stack and entry #{hex(begun(report))}, not #{hex(want)}")
  end

  # The core began with the stack and at the entry its image's table names.
  def started_from_table(report, context) = began_with(report, vectors(context.elf))

  # The same, for the second image of the pair, whose table must name
  # another stack and another entry than the first's for the pair to show
  # anything.
  def started_from_another_table(report, context)
    first = vectors(File.join(context.firmware, "alif_hp_start.elf"))
    return "the two images start alike" if first.zip(vectors(context.elf)).any? { _1 == _2 }

    started_from_table(report, context)
  end

  # A seed's run began with the stack and at the entry the seed gives, by a
  # lambda from the context, and the check of the start finds them wrong.
  def seeded_start(want)
    lambda do |report, context|
      began_with(report, want.call(context)) ||
        (started_from_table(report, context) ? nil : "the seed went unnoticed")
    end
  end

  SEED_BELOW = 256 # bytes

  STACK_SET = lambda do |context|
    sp, entry = vectors(context.elf)
    [sp - SEED_BELOW, entry]
  end

  # The first image's stack, which the core was halted with, and the entry
  # its no-ops lead to in the second.
  HALTED_WITH = ->(context) { [vectors(File.join(context.firmware, "alif_hp_start.elf"))[0], vectors(context.elf)[1]] }

  # The same ELF run again: both runs passed, each showing a token of its
  # own.
  def another_token(first)
    lambda do |report, context|
      runs = [context.earlier.fetch(first), report]
      tokens = runs.map { shown(_1).last&.values&.fetch(:token) }
      runs.filter_map { outcome(:passed).call(_1) }.first ||
        (tokens.compact.uniq.size == 2 ? nil : "the runs showed the tokens #{tokens.inspect}")
    end
  end

  def token_refused(report, _context = nil)
    outcome(:other_token).call(report) || (report.execution ? "a start line was sent" : nil)
  end

  # How far the two clocks may differ over a run's marks: far more than the
  # console's jitter, far less than a lost period or a wrong rate.
  RATE_TOLERANCE = 0.01

  # The seconds between the block's two marks by the board's clock and by
  # this host's, or nil when either has not two.
  def marked(report, heard)
    ticks = outs(report).filter_map { _1[/\Amark (\h{16})\z/, 1]&.hex }
    hz = word(report, "tick hz")
    marks = heard.marks
    return unless hz && ticks.size == 2 && marks.size == 2

    [(ticks[1] - ticks[0]).fdiv(hz), marks[1] - marks[0]]
  end

  def agree?(board, host) = (board - host).abs <= host * RATE_TOLERANCE

  def rate(report, heard)
    outcome(:passed).call(report) || marked(report, heard).then do |board, host|
      next "the block has not two marks" if board.nil?

      agree?(board, host) ? nil : format("%.3f s by the board's clock, %.3f s by the host's", board, host)
    end
  end

  # A seed of the rate: both marks came, and the clocks disagree.
  def rate_off(report, heard)
    outcome(:passed).call(report) || marked(report, heard).then do |board, host|
      next "the block has not two marks" if board.nil?

      agree?(board, host) ? "the seed went unnoticed" : nil
    end
  end

  # No ready line came, and the firmware said why.
  def standing_counter(report, heard)
    not_run(:no_ready).call(report) ||
      (heard.lines.any? { |line, _| line == "out the counter stands still" } ? nil : "the firmware did not say why")
  end

  # A case whose check takes the lines heard beside the report.
  def heard_case(name, firmware, check, seconds: DEADLINE)
    heard = Heard.new
    Case.new(name:, firmware:, run: AlifHp::Run.method(:new), console: heard.method(:open), seconds:,
             expect: ->(report, _) { check.call(report, heard) })
  end

  # A seeded firmware's own test failed, at the line this names.
  def failed_at(line)
    ->(r, _ = nil) { outcome(:failed).call(r) || (word(r, line) ? nil : "it failed at another line than #{line}") }
  end

  # The block began and never ended, and its last line is this one: the
  # firmware waits for good in the check after it.
  def waits_after(line)
    lambda do |r, _ = nil|
      outcome(:interrupted).call(r) || (outs(r).last == line ? nil : "it stopped after #{outs(r).last.inspect}")
    end
  end

  # A shared port test's seed: the check of this name failed, and every one
  # before it passed.
  def check_failed(name)
    lambda do |r, _ = nil|
      wrong = outs(r).grep_v(/ ok\z/).first
      outcome(:failed).call(r) || (wrong&.start_with?("#{name}: ") ? nil : "it failed at #{wrong.inspect}")
    end
  end

  # The records each measurement firmware writes, a window before the figures
  # taken in it.
  COSTS = ["window wait_1ms", "window wait_50ms", "window wait_1s",
           "window readings", "figure timestamp", "figure now",
           "window masked", "figure alarm_far", "figure alarm_near", "figure alarm_due", "figure alarm_never",
           "figure idle_rung", "figure idle_due",
           "window entry", "figure pend_to_handler", "figure handler",
           "window compare", "figure compare_to_handler", "figure handler_deadline", "figure edge_late",
           "figure idle_wake"].freeze
  EVENTS = %w[instructions branches branches_missed frontend_stalls backend_stalls data_refills].freeze
  DISPATCH = Measurements.loops("itcm", "dtcm", events: EVENTS).freeze

  BOARD = "Alif DevKit-E7 (AE302F80F55D5LE, M55-HP)"

  def measured(expected) = Measurements.measured(BOARD, expected)

  # A seed's first window was refused, and for the seed's own reason, by a
  # check of the window's ticks and cycles.
  def refused_for(reason)
    lambda do |report, context|
      Measurements.refused_window(report, context) || begin
        ticks, cycles = outs(report).filter_map { _1.match(/\Awindow wait_1ms refused (\h{8}) (\h{8})\z/)&.captures&.map(&:hex) }.first
        reason.call(ticks, cycles) ? nil : "refused with #{ticks} ticks and #{cycles} cycles"
      end
    end
  end

  # The counter lost some of the window's cycles, but ran for most of it.
  PAUSED = ->(ticks, cycles) { (ticks - cycles).between?(128, ticks / 2) }

  # The counter ran throughout, a cycle a tick, where the port states two.
  HALF_RATE = ->(ticks, cycles) { (ticks - cycles).abs < 64 }

  def dispatch_case(strategy) = plain_case("measurements, dispatch by #{strategy}", "dispatch_#{strategy}", measured(DISPATCH))

  SPLIT = ->(path, **options) { Splitting.new(SerialConsole.open(path, **options)) }

  def line_case(name, console, firmware: "frame", expect: not_run(:refused))
    Case.new(name: "line #{name}", firmware:, run: AlifHp::Run.method(:new), console:, expect:)
  end

  def damaged(damage) = replacing(:start, BoardSuite::DAMAGE.fetch(damage))

  def plain_case(name, firmware, expect, seconds: DEADLINE)
    Case.new(name:, firmware:, run: AlifHp::Run.method(:new), console: nil, expect:, seconds:)
  end

  def start_seed(name, firmware, run, expect) = Case.new(name:, firmware:, run:, console: nil, expect:)

  CASES = [
    plain_case("load token", "frame", outcome(:passed)),
    plain_case("load token, the same ELF again", "frame", another_token("load token")),
    plain_case("load token, seed: a constant in its place", "frame_seed_token", method(:token_refused)),
    line_case("truncated", damaged(:truncated)),
    line_case("with a wrong CRC-32", damaged(:wrong_crc)),
    line_case("second in its boot", damaged(:second_line)),
    line_case("after stale bytes", damaged(:stale_bytes)),
    line_case("in two parts, the second late", SPLIT),
    line_case("with a wrong CRC-32, seed: unchecked", damaged(:wrong_crc), firmware: "frame_seed_line_unchecked",
                                                                          expect: seed(not_run(:refused))),
    line_case("in two parts, seed: no bound", SPLIT, firmware: "frame_seed_no_bound", expect: seed(not_run(:refused))),
    plain_case("start from the vector table", "start", method(:started_from_table)),
    plain_case("start from another image's table", "start_moved", method(:started_from_another_table)),
    start_seed("start, seed: the runner sets the stack and the entry", "start",
               other_start(below: SEED_BELOW), seeded_start(STACK_SET)),
    start_seed("start, seed: no reset after the load", "start_moved", other_start, seeded_start(HALTED_WITH)),
    heard_case("counter, seed: the clock never started", "frame_seed_no_clock", method(:standing_counter)),
    plain_case("startup quiescence", "quiet", outcome(:passed)),
    plain_case("startup quiescence, seed: the timer not stopped", "quiet_seed_keep_timer",
               failed_at("lines pending")),
    plain_case("memory regions", "regions", outcome(:passed)),
    plain_case("memory regions, seed: MRAM's left out", "regions_seed_no_mram_region", failed_at("mram not read-only")),
    plain_case("memory regions, seed: the registers' left out", "regions_seed_no_register_region",
               failed_at("not a register region")),
    plain_case("memory regions, seed: not in fault handlers", "regions_seed_regions_not_in_handlers",
               failed_at("mram in a handler")),
    plain_case("memory regions, seed: the store goes to DTCM", "regions_seed_store_dtcm", failed_at("no fault")),
    plain_case("clock and alarm", "clock", outcome(:passed), seconds: 35),
    plain_case("clock and alarm, seed: no delta and no exit test", "clock_seed_no_delta", failed_at("near")),
    plain_case("idle", "idle", outcome(:passed), seconds: 15),
    plain_case("idle, seed: no deadline set", "idle_seed_no_deadline", failed_at("a millisecond ahead"), seconds: 15),
    plain_case("fault", "fault", method(:fault)),
    plain_case("fault, seed: the frame read from the handler's stack", "fault_seed_own_stack",
               seed(method(:fault), /not the instruction's/)),
    plain_case("fault outside the main stack", "fault_outside", method(:frame_outside)),
    plain_case("fault outside the main stack, seed: no range check", "fault_outside_seed_no_range",
               seed(method(:frame_outside), /not reported missing/)),
    plain_case("stack limit", "stack_limit", method(:stack_limit)),
    plain_case("stack limit, seed: no limit set", "stack_limit_seed_no_limit", method(:overwritten)),
    plain_case("host loop", "loop", outcome(:passed)),
    plain_case("host loop, seed: the doorbell looked at before the sleep alone", "loop_seed_doorbell_once",
               waits_after("idle_rung_returns ok")),
    plain_case("compiled programs", "app", outcome(:passed), seconds: 15),
    plain_case("compiled programs, seed: another word expected", "app_seed_wrong_word", failed_at("richards: returned")),
    plain_case("compiled programs, seed: the apps never started", "app_seed_no_start", failed_at("richards: not ended")),
    plain_case("compiled programs, seed: a heap with room enough", "app_seed_room_enough",
               failed_at("heap_limit_beside_return: ended by"), seconds: 15),
    plain_case("posting", "post", outcome(:passed)),
    plain_case("posting, seed: the record dropped", "post_seed_dropped", check_failed("admitted_at_next_observation")),
    plain_case("posting, seed: a source not refused", "post_seed_init_unchecked", check_failed("init_refuses_enabled_source")),
    plain_case("posting, seed: the clock left off by the quiesce", "post_seed_quiesce_stops_clock",
               check_failed("quiesce_forgets_engine")),
    *SCRIPTS.map { |name, *ends| plain_case("scripted #{name}", "script_#{name}", script(name, *ends)) },
    plain_case("scripted, seed: one record changed", "script_seed_changed", method(:script_seed)),
    heard_case("clock rate, across wraps", "rate", method(:rate), seconds: 35),
    heard_case("clock rate, seed: no interrupt without a deadline", "rate_seed_deadline_only", method(:rate_off), seconds: 35),
    heard_case("clock rate, seed: the tick rate halved", "rate_seed_half_rate", method(:rate_off), seconds: 10),
    plain_case("measurements, costs", "costs", measured(COSTS), seconds: 10),
    dispatch_case("switch"),
    dispatch_case("goto"),
    dispatch_case("tail"),
    plain_case("measurements, seed: the counter off inside a window", "costs_seed_counter_paused",
               refused_for(PAUSED)),
    plain_case("measurements, seed: the tick rate halved", "costs_seed_half_rate", refused_for(HALF_RATE))
  ].freeze

  # An ELF a check could not read is that case's own failure.
  def judge(kase, report, context)
    kase.expect.call(report, context)
  rescue AlifHp::Refusal, ElfImage::Malformed => e
    e.message
  end

  # Runs the cases in order, run giving each one's report, until one leaves
  # a board that needs a hand; returns whether every case was as expected.
  def run_cases(cases, firmware:, smlm: nil, logs: nil, out: $stdout)
    reports = {}
    failures = 0
    cases.each do |c|
      elf = File.join(firmware, "alif_hp_#{c.firmware}.elf")
      report = reports[c.name] = yield(c, elf)
      wrong = judge(c, report, Context.new(earlier: reports, elf:, firmware:, smlm:, logs:))
      failures += 1 if wrong
      out.puts verdict(c.name, wrong)
      break if report.session.state == :needs_hand
    end
    left = cases.drop(reports.size).map(&:name)
    out.puts "not run, since the board needs a hand: #{left.join('; ')}" unless left.empty?
    out.puts "#{reports.size - failures} of #{cases.size} cases as expected"
    failures.zero? && left.empty?
  end

  def main(argv)
    options = {}
    OptionParser.new do |o|
      %i[config firmware logs smlm].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } }
    end.parse!(argv)
    abort "alif_hp_suite.rb: give --config, --firmware, --logs and --smlm" unless options.size == 4

    on_board(CASES, **options) ? 0 : 1
  end

  # The cases run on the board config names; whether each was as expected.
  def on_board(cases, config:, firmware:, logs:, smlm: nil)
    config = AlifHp.config(BoardRun.config_text(config))
    run_cases(cases, firmware:, smlm:, logs:) do |c, elf|
      c.run.call(config:, elf:, logs:, deadline: c.seconds, console: c.console || SerialConsole.method(:open))
       .call { AlifHp.print_report(_1) }
    end
  rescue AlifHp::Refusal, Errno::ENOENT, Errno::EACCES, Errno::EISDIR => e
    AlifHp.print_report(BoardRun::Report.not_run(AlifHp::Session.refused(e.message)))
    false
  end
end

exit AlifHpSuite.main(ARGV) if $PROGRAM_NAME == __FILE__
