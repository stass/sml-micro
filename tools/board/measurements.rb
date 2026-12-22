# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "board_suite"

# The checks of the boards' measurement cases: the figure and window lines a
# measurement firmware writes (runtime/ports/arm-m/measure.h), and the runs of
# its seeds. A check is given a run's report and the suite's context, and
# returns nil or what was wrong. The figures of a block that passed are
# printed, each labeled with its board; no other run's figures are.
module Measurements
  extend BoardSuite

  module_function

  # A figure line's fields: samples counts, each the cost of per units of
  # work, in unit; sum is over the samples.
  Figure = Data.define(:name, :unit, :samples, :per, :min, :max, :sum) do
    def self.parse(text)
      m = /\Afigure (\w+) (cycles|ticks|bytes|events)((?: \h{8}){4}) (\h{16})\z/.match(text)
      return nil if m.nil?

      samples, per, min, max = m[3].split.map(&:hex)
      figure = new(name: m[1], unit: m[2], samples:, per:, min:, max:, sum: m[4].hex)
      figure.sound? ? figure : nil
    end

    def sound? = samples.positive? && per.positive? && sum.between?(min * samples, max * samples)

    def to_s
      each = per == 1 ? "" : format("; %.3f per unit of %d", sum.fdiv(samples * per), per)
      format("%s: min %d, mean %.1f, max %d %s over %d samples%s", name, min, sum.fdiv(samples), max, unit, samples, each)
    end
  end

  # A window's line: the clock's ticks and the counter's cycles across it.
  Window = Data.define(:name, :ticks, :cycles) do
    def self.parse(text)
      m = /\Awindow (\w+) (\h{8}) (\h{8})\z/.match(text)
      m && new(name: m[1], ticks: m[2].hex, cycles: m[3].hex)
    end

    def to_s = "window #{name}: #{ticks} ticks, #{cycles} cycles"
  end

  MEASURED = { "figure" => Figure, "window" => Window }.freeze

  # The records of the timed loop's firmware: for each placement of the
  # bytecode, fuel by step and by block, each a window, its figure and the
  # figures of the events counted beside it; then the stack's growth.
  def loops(*placements, events: [])
    names = placements.flat_map { ["step_charged_#{_1}", "block_charged_#{_1}"] }
    names.flat_map { |n| ["window #{n}", "figure #{n}", *events.map { "figure #{n}_#{_1}" }] } +
      ["figure stack_admit", "figure stack_interpret"]
  end

  # A passed run whose figure and window lines are the expected ones, each
  # given as its kind and name, in order and well formed.
  def measured(board, expected)
    lambda do |report, _context|
      wrong = outcome(:passed).call(report)
      return wrong if wrong

      lines = outs(report).select { MEASURED.key?(_1[/\A\w+/]) }
      records = lines.map { MEASURED.fetch(_1[/\A\w+/]).parse(_1) }
      bad = lines.zip(records).find { |_, record| record.nil? }
      return "not a measurement record: #{bad.first}" if bad

      names = lines.map { _1.split.first(2).join(" ") }
      return "the records are #{names}, not #{expected}" if names != expected

      puts(records.map { "#{board} #{_1}" })
      nil
    end
  end

  # A seed's run that ends failed with status, its last line what, and
  # reports no figure.
  def refused(status, what)
    lambda do |report, _context|
      lines = outs(report)
      return "#{[report.outcome, report.status]}, not #{[:failed, status]}" if [report.outcome, report.status] != [:failed, status]
      return "the last line is #{lines.last.inspect}, not #{what.inspect}" if lines.last != what

      lines.any? { _1.start_with?("figure ") } ? "a figure was reported" : nil
    end
  end

  # A seed of the cycle counter: the first window is the one refused.
  def refused_window(report, _context = nil)
    refused(3, "window refused").call(report, nil) ||
      (outs(report).grep(/\Awindow /).first&.start_with?("window wait_1ms refused ") ? nil : "another window was refused")
  end
end
