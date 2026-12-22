#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Tests of the tables of compiled programs' figures (program_figures.rb).
#
#   ruby tools/board/test_program_figures.rb

require "minitest/autorun"
require_relative "program_figures"

class TestProgramFigures < Minitest::Test
  STEPS = 100

  # The figure a run writes for name: cycles a step, one sample.
  def figure(name, each, steps: STEPS)
    count = each * steps
    text = format("figure %s cycles %08x %08x %08x %08x %016x", name, 1, steps, count, count, count)
    Measurements::Figure.parse(text) or flunk "#{text}: no figure"
  end

  # Every figure of a run whose programs p and q take these cycles a step.
  def run_of(p, q, steps: STEPS)
    names = ProgramFigures.records(%w[p q], %w[instructions]).grep(/\Afigure /).map { _1.delete_prefix("figure ") }
    names.map { |n| figure(n, n.start_with?("p_") ? p : q, steps:) }
  end

  def test_the_records_of_a_program_in_order
    assert_equal ["window p_step_turn", "figure p_step_turn", "window p_step_whole", "figure p_step_whole", "figure p_step_collections", "figure p_step_missed",
                  "window p_block_turn", "figure p_block_turn", "window p_block_whole", "figure p_block_whole", "figure p_block_collections", "figure p_block_missed"],
                 ProgramFigures.records(%w[p], %w[missed])
  end

  def test_medians_changes_and_geometric_mean
    figures = ProgramFigures.new(%w[p q], %w[switch tail], %w[instructions])
    [[40, 10], [44, 10], [40, 10]].each { |p, q| figures.add("switch", run_of(p, q)) }
    3.times { figures.add("tail", run_of(20, 80)) }
    table = figures.to_s

    assert_includes table, "runs: switch 3, tail 3"
    assert_includes table, "| p | 40.00 | 20.00 (-50.0%) |"
    assert_includes table, "| q | 10.00 | 80.00 (+700.0%) |"
    assert_includes table, "| geometric mean | 20.00 | 40.00 (+100.0%) |"
    assert_includes table, "step_turn, cycles per step, farthest from the median 10.000%"
  end

  def test_a_run_of_other_programs_is_refused_whole
    figures = ProgramFigures.new(%w[p q], %w[switch], %w[instructions])
    assert_nil figures.add("switch", run_of(40, 10))
    assert_match(/steps are/, figures.add("switch", run_of(80, 80, steps: 200)))
    assert_includes figures.to_s, "runs: switch 1"
    assert_in_delta 40, figures.median("switch", "p_step_turn")
  end

  def test_an_even_number_of_rounds_takes_the_middle_two
    figures = ProgramFigures.new(%w[p], %w[switch], [])
    [10, 20, 40, 50].each { |p| figures.add("switch", [figure("p_step_turn", p)]) }
    assert_in_delta 30, figures.median("switch", "p_step_turn")
  end

  def test_a_strategy_never_run_has_no_median
    assert_raises(KeyError) { ProgramFigures.new(%w[p], %w[switch], []).median("switch", "p_step_turn") }
  end
end
