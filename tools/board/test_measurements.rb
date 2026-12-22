# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the measurement checks (measurements.rb), over reports made
# from blocks in the run format. Each comparison has a seed: a block its check
# must refuse.

require "minitest/autorun"
require_relative "measurements"

class TestMeasurements < Minitest::Test
  M = Measurements

  def report(outcome, body, status: nil)
    text = RunFormat.block(build: "e45ae48c", execution: "0123456789abcdef", reasons: "00000000",
                           result: outcome.to_s, body:, status: format("%08x", status || 0))
    BoardRun::Report.new(outcome:, status:, shown: [], block: text.lines.map { TargetText.new(_1) },
                         session: nil, execution: "0123456789abcdef")
  end

  WINDOW = "out window wait 000003e8 0001f400\n"
  FIGURE = "out figure step cycles 00000002 0000000a 000000c8 000000d2 000000000000019a\n"

  def measured(body, outcome: :passed, expected: ["window wait", "figure step"])
    result = nil
    @printed, = capture_io { result = M.measured("a board", expected).call(report(outcome, body), nil) }
    result
  end

  def test_figures_of_a_passed_block_are_accepted
    assert_nil measured([WINDOW, FIGURE])
    assert_equal "a board window wait: 1000 ticks, 128000 cycles\n" \
                 "a board step: min 200, mean 205.0, max 210 cycles over 2 samples; 20.500 per unit of 10\n", @printed
    assert_equal "step: min 200, mean 205.0, max 210 cycles over 2 samples; 20.500 per unit of 10",
                 M::Figure.parse(FIGURE[4..].chomp).to_s
  end

  def test_the_loop_records_follow_the_firmware
    assert_equal ["window step_charged_ram", "figure step_charged_ram", "figure step_charged_ram_branches",
                  "window block_charged_ram", "figure block_charged_ram", "figure block_charged_ram_branches",
                  "figure stack_admit", "figure stack_interpret"], M.loops("ram", events: ["branches"])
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
    refusal = M.method(:refused_window)
    first = "out window wait_1ms refused 000003e8 00000000\n"
    refused = "out window refused\n"
    assert_nil refusal.call(report(:failed, [first, refused], status: 3), nil)
    assert_match(/another window/, refusal.call(report(:failed, [WINDOW, first, refused], status: 3), nil))
    assert_match(/a figure was reported/, refusal.call(report(:failed, [FIGURE, refused], status: 3), nil))
    assert_match(/not \[:failed, 3\]/, refusal.call(report(:passed, [refused]), nil))
    assert_match(/the last line/, refusal.call(report(:failed, [WINDOW], status: 3), nil))
  end
end
