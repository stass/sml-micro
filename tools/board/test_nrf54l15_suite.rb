# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the nRF54L15 board suite's own checks (nrf54l15_suite.rb),
# over reports made from blocks in the run format, with smlm
# replaced by a stand-in: the trace a block carries and its comparison with
# smlm's, the console that answers a firmware's ask, the fault record's
# return address against the ELF's, and the upper RAM's generation across two
# runs. Each comparison has a seed: a case its check must refuse.

require "minitest/autorun"
require "tmpdir"
require_relative "nrf54l15_suite"
require_relative "stand_in"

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

  def context(smlm: nil, earlier: {})
    S::Context.new(earlier:, elf: File.join(@dir, "firmware.elf"), smlm:, logs: @dir)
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

  def test_no_trace_without_a_result
    assert_nil S.device_trace(report(:interrupted, trace_lines(TRACE), result: "passed"))
  end

  # A report's checks read every line of the block and every boot line, and a
  # person reads the first of each and how many the text leaves out.
  def test_a_report_keeps_every_line_and_its_text_says_what_it_leaves_out
    records = Array.new(BoardRun::PRINTED_LINES * 2) { [_1].pack("n") }
    text = RunFormat.block(build: BUILD, execution: EXECUTION, reasons: Nrf54l15::SOFT_RESET, result: "passed", body: trace_lines(records))
    boots = Array.new(BoardRun::PRINTED_LINES + 1) { TargetText.new("ready #{_1}") }
    heard = Conversation::Heard.new(outcome: :passed, status: nil, started: true, unwritten: false, opened: nil, shown: boots,
                                    block: text.lines.map { TargetText.new(_1) })
    r = BoardRun::Report.heard(heard, execution: EXECUTION, session: SESSION)
    assert_equal records.join, S.device_trace(r)
    described = BoardRun.describe_run(r)
    left_out = heard.block.size - BoardRun::PRINTED_LINES
    assert_equal ["  (1 more line not shown)", "  (#{left_out} more lines not shown)"], described.grep(/more line/)
    assert_includes described, "  ready #{BoardRun::PRINTED_LINES - 1}"
    refute_includes described, "  ready #{BoardRun::PRINTED_LINES}"
  end

  def test_every_boot_line_is_kept
    showing = Conversation::Showing.new
    100.times { showing.take("ready #{BUILD} 00000000 0 0000000000000000\n", false) }
    assert_equal 100, showing.lines.size
  end

  def test_a_short_report_leaves_nothing_out
    assert_empty BoardRun.describe_run(report(:passed, trace_lines(TRACE))).grep(/more line/)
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

  # Seeds: a trace smlm did not write, and a refusal of another record.
  def test_empty_traces_are_equal_only_for_the_refusal_named
    r = report(:failed, ["out schedule: refused at record 2: out_of_place\n"], status: 2)
    silent = context(smlm: smlm("", 118))
    speaking = context(smlm: stand_in("smlm", "warn 'smlm: refused at record 2: out_of_place'; exit 118"))
    assert_nil check(S.script("malformed", [:failed, 2], 118, /record 2: out_of_place/), r, speaking)
    assert_match(/refusals are not/, check(S.script("malformed", [:failed, 2], 118, /record 3: out_of_place/), r, speaking))
    assert_match(/wrote no trace/, check(S.script("follow", [:failed, 2], 118), r, silent))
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

  # A context whose ELF gives the undefined instruction this address.
  def at(address)
    elf = File.join(@dir, "fault.elf")
    File.binwrite(elf, StandIn.elf([], symbols: [["smlm_nrf54l15_stack_top", 0x2000_0000, 0], ["smlm_fault_undefined", address, 0]]))
    context.with(elf:)
  end

  def fault_report(pc)
    report(:faulted, ["out fault exception 00000003\n", "out fault cfsr 00010000\n",
                      "out fault hfsr 40000000\n", "out fault sfsr 00000000\n", *("out fault pc #{pc}\n" if pc)])
  end

  def test_fault_at_the_instruction_passes
    assert_nil check(S.method(:fault), fault_report("00001a2c"), at(0x1a2c))
  end

  # Seed: the handler's own stack gives another return address.
  def test_fault_elsewhere_fails
    assert_match(/not the instruction's 00001a2c/, check(S.method(:fault), fault_report("00001a40"), at(0x1a2c)))
    assert_match(/missing/, check(S.method(:fault), fault_report(nil), at(0x1a2c)))
    assert_match(/is absent/, check(S.method(:fault), fault_report("00001a2c"), context.with(elf: File.join(@dir, "none"))))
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
end
