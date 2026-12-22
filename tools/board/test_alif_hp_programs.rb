#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Tests of the programs' measurement on the Alif DevKit
# (alif_hp_programs.rb): which runs' figures reach the tables.
#
#   ruby tools/board/test_alif_hp_programs.rb

require "minitest/autorun"
require_relative "alif_hp_programs"

class TestAlifHpPrograms < Minitest::Test
  BUILD = "01234567"
  EXECUTION = "0123456789abcdef"

  # A block with a line for each record, and whatever else is given.
  def report(outcome, records, extra: [])
    lines = records.map do |record|
      record.start_with?("window") ? "#{record} 00000064 00000064" : format("%s %s", record.include?("turn") || record.include?("whole") ? "#{record} cycles" : "#{record} events", "00000001 00000064 00000064 00000064 0000000000000064")
    end
    text = RunFormat.block(build: BUILD, execution: EXECUTION, reasons: "00000000", result: "passed",
                           body: (lines + extra).map { "out #{_1}\n" })
    BoardRun::Report.new(outcome:, status: nil, shown: [], block: text.lines.map { TargetText.new(_1) },
                         session: AlifHp::Session.refused(nil).with(state: :ready), execution: EXECUTION)
  end

  # What the first case's check says of a report, and what the tables got.
  def judged(report)
    added = []
    figures = Object.new
    figures.define_singleton_method(:add) { |strategy, got| added << [strategy, got.size] && nil }
    kase = AlifHpPrograms.cases(1, %w[p], figures).first
    verdict = nil
    capture_io { verdict = kase.expect.call(report, nil) }
    [verdict, added]
  end

  RECORDS = ProgramFigures.records(%w[p], AlifHpSuite::EVENTS)

  def test_a_passed_run_is_added
    assert_equal [nil, [["switch", RECORDS.grep(/\Afigure/).size]]], judged(report(:passed, RECORDS))
  end

  def test_a_failed_or_incomplete_run_adds_nothing
    [report(:failed, RECORDS, extra: ["the program's result is wrong"]), report(:interrupted, RECORDS.first(5)),
     report(:passed, RECORDS.drop(2))].each do |bad|
      verdict, added = judged(bad)
      refute_nil verdict
      assert_empty added
    end
  end
end
