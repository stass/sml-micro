#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Tests of the programs' measurement on a board (programs.rb): which runs' figures reach the tables.
#
#   ruby tools/board/test_programs.rb

require "minitest/autorun"
require_relative "programs"

class TestPrograms < Minitest::Test
  BUILD = "01234567"
  EXECUTION = "0123456789abcdef"

  # The board after a run that went well: the KB2040 came back when asked.
  SESSIONS = Hash.new(AlifHp::Session.refused(nil).with(state: :ready))
                 .merge(Rp2040Suite => Rp2040::Session.refused(nil).with(state: :bootsel, back: :asked)).freeze

  # A block with a line for each record, and whatever else is given.
  def report(suite, outcome, records, extra: [])
    lines = records.map do |record|
      record.start_with?("window") ? "#{record} 00000064 00000064" : format("%s %s", record.include?("turn") || record.include?("whole") ? "#{record} cycles" : "#{record} events", "00000001 00000064 00000064 00000064 0000000000000064")
    end
    text = RunFormat.block(build: BUILD, execution: EXECUTION, reasons: "00000000", result: "passed",
                           body: (lines + extra).map { "out #{_1}\n" })
    BoardRun::Report.new(outcome:, status: nil, shown: [], block: text.lines.map { TargetText.new(_1) },
                         session: SESSIONS[suite], execution: EXECUTION)
  end

  # What the first case's check says of a report, and what the tables got.
  def judged(suite, report)
    added = []
    figures = Object.new
    figures.define_singleton_method(:add) { |strategy, got| added << [strategy, got.size] && nil }
    kase = Programs.cases(suite, 1, %w[p], figures).first
    verdict = nil
    capture_io { verdict = kase.expect.call(report, nil) }
    [verdict, added]
  end

  def records(suite) = ProgramFigures.records(%w[p], suite::EVENTS)

  def test_a_passed_run_is_added
    Programs::BOARDS.each_value do |suite|
      all = records(suite)
      assert_equal [nil, [["switch", all.grep(/\Afigure/).size]]], judged(suite, report(suite, :passed, all))
    end
  end

  def test_a_failed_or_incomplete_run_adds_nothing
    Programs::BOARDS.each_value do |suite|
      all = records(suite)
      [report(suite, :failed, all, extra: ["the program's result is wrong"]), report(suite, :interrupted, all.first(5)),
       report(suite, :passed, all.drop(2))].each do |bad|
        verdict, added = judged(suite, bad)
        refute_nil verdict
        assert_empty added
      end
    end
  end
end
