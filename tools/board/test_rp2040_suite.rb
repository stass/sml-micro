# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the RP2040 suite's own checks (rp2040_suite.rb), over reports
# made for them: the record of a firmware with no console, the way back and its
# window, a run that must hang, and a board that is not back.

require "minitest/autorun"
require_relative "rp2040_suite"

class TestRp2040Suite < Minitest::Test
  S = Rp2040Suite
  WITNESS = Rp2040Host::Witness.new(starts: 1, progress: 1, sent_for: S::FORCED, value: 0)

  def report(outcome = :not_run, body: nil, state: :bootsel, why: nil, back: :unasked, seconds: 0.6, witness: WITNESS)
    block = body ? RunFormat.block(build: "1a8460bb", execution: "0123456789abcdef", reasons: "00000001", result: "passed", body:) : ""
    BoardRun::Report.new(outcome:, status: nil, shown: [], block: block.lines[0...-1].map { TargetText.new(_1) }, execution: nil,
                         session: Rp2040::Session.new(state:, why:, back:, back_seconds: seconds, failed: [], witness:))
  end

  def wrong(name, report) = S::CASES.find { _1.name == name }.expect.call(report, nil)

  def test_the_record_and_the_way_back_of_a_fault
    assert_nil wrong("fault", report)
    assert_match(/progress 2, not 1/, wrong("fault", report(witness: WITNESS.with(progress: 2))))
    assert_match(/reset reason 1, not 2/, wrong("fault", report(witness: WITNESS.with(sent_for: 1))))
    assert_match(/reset reason nil, not 2/, wrong("fault", report(witness: WITNESS.with(sent_for: nil))))
    assert_match(/starts 2, not 1/, wrong("fault", report(witness: WITNESS.with(starts: 2))))
    assert_match(/after 9\.0 s, not within/, wrong("fault", report(seconds: 9.0)))
    assert_match(/only when asked/, wrong("fault", report(back: :asked)))
  end

  def test_a_board_not_back_is_wrong_whatever_the_result
    assert_match(/not in BOOTSEL: needs_hand: gone/, wrong("console", report(:passed, state: :needs_hand, why: "gone")))
    assert_equal "the record in SRAM was not read", wrong("fault", report(why: "the record in SRAM was not read", witness: nil))
    assert_nil wrong("console", report(:passed, back: :asked))
  end

  def test_a_case_that_should_be_asked_back_and_was_not
    assert_match(/back with no request/, wrong("line truncated", report(:no_block, back: :unasked)))
    assert_match(/healthy|after 9/, wrong("healthy to its run deadline", report(witness: WITNESS.with(sent_for: S::EXPIRED), seconds: 9.0)))
    assert_match(/interrupted, not failed/, wrong("clock, seed: a lap unseen", report(:interrupted, body: ["out started\n"])))
  end

  def test_a_run_that_must_hang
    name = "compiled programs, seed: the engine hangs"
    assert_nil wrong(name, report(:interrupted, body: ["out list ok\n"], seconds: 10.0))
    assert_match(/never wrote/, wrong(name, report(:interrupted, body: ["out list: ok\n"], seconds: 10.0)))
    assert_match(/passed, not interrupted/, wrong(name, report(:passed, body: ["out list ok\n"], seconds: 10.0)))
    assert_match(/not within/, wrong(name, report(:interrupted, body: ["out list ok\n"], seconds: 60.0)))
  end

  def test_the_clocks_cross_check
    at = ->(v) { report(seconds: 12, witness: WITNESS.with(progress: 2, sent_for: S::EXPIRED, value: v)) }
    assert_nil wrong("clock rate", at.call(1_250_125))
    assert_match(/value/, wrong("clock rate", at.call(1_250_126)))
  end
end
