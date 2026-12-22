# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the nRF54L15 board suite's own checks (nrf54l15_suite.rb),
# over reports made from blocks in the run format, with smlm and llvm-nm
# replaced by stand-ins: the trace a block carries and its comparison with
# smlm's, the console that answers a firmware's ask, the fault record's
# return address against the ELF's, the upper RAM's generation across two
# runs, and the measurement records. Each comparison has a seed: a case its
# check must refuse.

require "minitest/autorun"
require "tmpdir"
require_relative "nrf54l15_suite"

class TestNrf54l15Suite < Minitest::Test
  S = Nrf54l15Suite
  BUILD = "e45ae48c"
  EXECUTION = "0123456789abcdef"
  SESSION = Nrf54l15::Session.new(state: :ready, why: nil, programming: nil, load_attempted: true)

  def setup
    @dir = Dir.mktmpdir("test_nrf54l15_suite")
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def report(outcome, body, result: outcome.to_s, status: nil)
    text = RunFormat.block(build: BUILD, execution: EXECUTION, reasons: Nrf54l15::SOFT_RESET,
                           result:, body:, status: format("%08x", status || 0))
    BoardRun::Report.new(outcome:, status:, shown: [], block: text.lines.map { TargetText.new(_1) },
                         session: SESSION, execution: EXECUTION)
  end

  # An executable Ruby script in the test's directory standing in for a tool.
  def stand_in(name, body)
    path = File.join(@dir, name)
    File.write(path, "#!/usr/bin/env ruby\n#{body}\n")
    File.chmod(0o755, path)
    path
  end

  # A stand-in smlm that writes trace as its trace and exits with status.
  def smlm(trace, status)
    stand_in("smlm", "File.binwrite(ARGV[ARGV.index('--trace') + 1], #{trace.b.inspect}); exit #{status}")
  end

  def context(smlm: nil, nm: nil, earlier: {})
    S::Context.new(earlier:, elf: File.join(@dir, "firmware.elf"), smlm:, nm:, logs: @dir)
  end

  def quietly = capture_io { yield }.then { nil }

  def check(check, report, context)
    result = nil
    quietly { result = check.call(report, context) }
    result
  end

  # ---- the scripted mode ----------------------------------------------------

  TRACE = ["\x01\x02\x03".b, "\xff\x00".b].freeze

  def trace_lines(records) = records.map { "#{_1.unpack1('H*')}\n" }

  def test_trace_is_the_untagged_lines_in_order
    r = report(:passed, ["out schedule: followed\n", *trace_lines(TRACE)])
    assert_equal TRACE.join, S.device_trace(r)
  end

  def test_no_trace_without_a_result_or_from_a_cut_block
    assert_nil S.device_trace(report(:interrupted, trace_lines(TRACE), result: "passed"))
    long = report(:passed, trace_lines(TRACE * BoardRun::BLOCK_LINES))
    assert_nil S.device_trace(long.with(block: long.block.first(BoardRun::BLOCK_LINES)))
  end

  def test_an_escaped_byte_is_no_record
    r = report(:passed, ["01\x0202\n", *trace_lines(TRACE)])
    assert_equal TRACE.join, S.device_trace(r)
  end

  REPLAYED = "out schedule: replayed\n"

  def test_equal_traces_pass
    r = report(:failed, [REPLAYED, *trace_lines(TRACE)], status: 2)
    assert_nil check(S.script("follow", [:failed, 2], 118), r, context(smlm: smlm(TRACE.join, 118)))
  end

  # An empty trace on both sides proves the replay ran only by its line.
  def test_a_replay_without_its_line_fails
    r = report(:failed, [], status: 2)
    assert_match(/no schedule: line/, check(S.script("malformed", [:failed, 2], 118), r, context(smlm: smlm("", 118))))
  end

  # Seed: one byte changed at equal length.
  def test_a_changed_byte_fails
    r = report(:passed, [REPLAYED, *trace_lines(TRACE)])
    changed = TRACE.join.dup.tap { _1.setbyte(0, 9) }
    assert_match(/traces differ/, check(S.script("follow", [:passed, nil], 0), r, context(smlm: smlm(changed, 0))))
    assert_match(/traces differ/, check(S.script("follow", [:passed, nil], 0), r, context(smlm: smlm(TRACE[0], 0))))
  end

  def test_statuses_are_checked
    r = report(:passed, trace_lines(TRACE))
    assert_match(/not \[:failed, 2\]/, check(S.script("follow", [:failed, 2], 118), r, context(smlm: smlm(TRACE.join, 118))))
    assert_match(/smlm ended with 0/, check(S.script("follow", [:passed, nil], 118), r, context(smlm: smlm(TRACE.join, 0))))
  end

  def test_the_seed_counts_only_when_the_traces_differ
    r = report(:passed, trace_lines(TRACE))
    assert_nil check(S.method(:script_seed), r, context(smlm: smlm(TRACE[0], 0)))
    assert_match(/equals smlm's/, check(S.method(:script_seed), r, context(smlm: smlm(TRACE.join, 0))))
    assert_match(/smlm ended/, check(S.method(:script_seed), r, context(smlm: smlm("", 0))))
    assert_match(/smlm ended/, check(S.method(:script_seed), r, context(smlm: smlm(TRACE[0], 1))))
    failed = report(:failed, trace_lines(TRACE), status: 2)
    assert_match(/failed, not passed/, check(S.method(:script_seed), failed, context(smlm: smlm(TRACE[0], 0))))
  end

  def test_lines_before_the_begin_line_are_left_out
    r = report(:passed, trace_lines(TRACE))
    early = r.with(block: [TargetText.new("0102\n"), *r.block])
    assert_equal TRACE.join, S.device_trace(early)
  end

  # ---- the answering console --------------------------------------------------

  class FakeConsole
    attr_reader :written

    def initialize(chunks)
      @chunks = chunks
      @written = []
    end

    def read(_seconds) = @chunks.shift
    def write(bytes) = @written << bytes
    def close = nil
  end

  def test_answers_its_ask_once
    fake = FakeConsole.new(["out dma", " send\nout dma send\n", "out dma sendx\n", nil])
    console = S::Answering.new(fake, "dma send", S::ANSWER)
    4.times { console.read(1) }
    console.write("start\n")
    assert_equal [S::ANSWER, "start\n"], fake.written
  end

  def test_answers_no_other_line
    fake = FakeConsole.new(["out quiet send\n", "dma send\n", "out dma send #{'x' * 300}\n"])
    console = S::Answering.new(fake, "dma send", S::ANSWER)
    3.times { console.read(1) }
    assert_empty fake.written
    refute console.answered?
  end

  # Seed: an ask that never comes leaves the case failed, not passed.
  def test_an_unanswered_case_fails
    c = S.answering_case("dma", "dma", "dma send", S.outcome(:passed))
    assert_match(/went unanswered/, c.expect.call(report(:passed, []), context))
  end

  # ---- faults -----------------------------------------------------------------

  def nm(address) = stand_in("nm", "puts '20000000 B smlm_nrf54l15_stack_top'; puts '#{address} T smlm_nrf54l15_undefined'")

  def fault_report(pc)
    report(:faulted, ["out fault exception 00000003\n", "out fault cfsr 00010000\n",
                      "out fault hfsr 40000000\n", "out fault sfsr 00000000\n", *("out fault pc #{pc}\n" if pc)])
  end

  def test_fault_at_the_instruction_passes
    assert_nil check(S.method(:fault), fault_report("00001a2c"), context(nm: nm("00001a2c")))
  end

  # Seed: the handler's own stack gives another return address.
  def test_fault_elsewhere_fails
    assert_match(/not the instruction's 00001a2c/, check(S.method(:fault), fault_report("00001a40"), context(nm: nm("00001a2c"))))
    assert_match(/missing/, check(S.method(:fault), fault_report(nil), context(nm: nm("00001a2c"))))
    assert_match(/no address/, check(S.method(:fault), fault_report("00001a2c"), context(nm: stand_in("nm", "exit 1"))))
  end

  # ---- upper RAM across runs ------------------------------------------------------

  # Seed: a whole loss of the range, which the second run takes for a fresh start.
  def test_kept_must_be_what_the_run_before_wrote
    first = report(:passed, ["out upper ram kept 00000001\n", "out upper ram wrote 00000002\n"])
    kept = report(:passed, ["out upper ram kept 00000002\n", "out upper ram wrote 00000003\n"])
    fresh = report(:passed, ["out upper ram fresh\n", "out upper ram wrote 00000001\n"])
    check = S.upper_ram_kept("upper ram")
    assert_nil check.call(kept, context(earlier: { "upper ram" => first }))
    assert_match(/kept nil, the run before wrote 2/, check.call(fresh, context(earlier: { "upper ram" => first })))
  end

  # ---- measurements ---------------------------------------------------------------

  WINDOW = "out window wait 000003e8 0001f400\n"
  FIGURE = "out figure step cycles 00000002 0000000a 000000c8 000000d2 000000000000019a\n"

  def measured(body, outcome: :passed, expected: ["window wait", "figure step"])
    check(S.measured(expected), report(outcome, body), context)
  end

  def test_figures_of_a_passed_block_are_accepted
    assert_nil measured([WINDOW, FIGURE])
    assert_equal "nRF54L15 step: min 200, mean 205.0, max 210 cycles over 2 samples; 20.500 per unit of 10",
                 S::Figure.parse(FIGURE[4..].chomp).to_s
  end

  # Seeds: a failed run, a record cut short, one whose sum its bounds
  # exclude, one missing, one given twice, and one of another kind.
  def test_other_figures_are_refused
    assert_match(/failed, not passed/, measured([WINDOW, FIGURE], outcome: :failed))
    assert_match(/not a measurement record/, measured([WINDOW, FIGURE.sub("0000019a", "019a")]))
    assert_match(/not a measurement record/, measured([WINDOW, FIGURE.sub("0000019a", "0000119a")]))
    assert_match(/not a measurement record/, measured(["out window wait refused 000003e8 00000000\n", FIGURE]))
    assert_match(/the records are/, measured([WINDOW]))
    assert_match(/the records are/, measured([WINDOW, FIGURE, FIGURE]))
    assert_match(/the records are/, measured([WINDOW, WINDOW.sub("wait", "step")]))
  end

  def test_a_refused_window_reports_no_figure
    refusal = S.method(:refused_window)
    first = "out window wait_1ms refused 000003e8 00000000\n"
    refused = "out window refused\n"
    assert_nil refusal.call(report(:failed, [first, refused], status: 3), nil)
    assert_match(/another window/, refusal.call(report(:failed, [WINDOW, first, refused], status: 3), nil))
    assert_match(/a figure was reported/, refusal.call(report(:failed, [FIGURE, refused], status: 3), nil))
    assert_match(/not \[:failed, 3\]/, refusal.call(report(:passed, [refused]), nil))
    assert_match(/the last line/, refusal.call(report(:failed, [WINDOW], status: 3), nil))
  end
end
