# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "measurements"

# The figures of compiled programs on one board (runtime/ports/arm-m/
# measure_programs.h), taken over several rounds under each dispatch
# strategy, and their tables: cycles per step under each strategy with the
# change against the first, for each quantum;
# then what the board's events count per step. The figures of one board alone
# go into one of these, and every run's must be of the same programs: a
# program whose steps differ from an earlier run's is refused.
class ProgramFigures
  QUANTA = %w[turn whole].freeze

  # The records one run writes, in order, as Measurements.measured wants them.
  def self.records(programs, events)
    programs.flat_map do |program|
      timed = QUANTA.map { "#{program}_#{_1}" }
      timed.flat_map { ["window #{_1}", "figure #{_1}"] } + ["collections", "fuel", *events].map { "figure #{program}_#{_1}" }
    end
  end

  def initialize(programs, strategies, events)
    @programs = programs
    @strategies = strategies
    @events = events
    @samples = Hash.new { |all, key| all[key] = [] }
    @steps = {}
    @rounds = Hash.new(0)
  end

  # Takes the figures of one passed run under strategy, or none of them and
  # returns what is wrong: its programs' steps are not an earlier run's.
  def add(strategy, figures)
    steps = @programs.to_h { |p| [p, figures.find { _1.name == "#{p}_turn" }.per] }
    @steps = steps if @steps.empty?
    return "the programs' steps are #{steps}, not #{@steps}" if steps != @steps

    figures.each { |f| @samples[[strategy, f.name]] << f.sum.fdiv(f.samples * f.per) }
    @rounds[strategy] += 1
    nil
  end

  def median(strategy, name)
    sorted = @samples.fetch([strategy, name]).sort
    (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2
  end

  # The most any figure of a quantum's differs from its median over the rounds.
  def spread(quantum)
    @strategies.product(@programs).map do |strategy, program|
      name = "#{program}_#{quantum}"
      middle = median(strategy, name)
      @samples.fetch([strategy, name]).map { (_1 - middle).abs / middle }.max
    end.max
  end

  def geometric_mean(values) = Math.exp(values.sum { Math.log(_1) } / values.size)

  def to_s = [workload, *QUANTA.map { timing(_1) }, events].join("\n")

  private

  def workload
    lines = @programs.map { |p| "| #{p} | #{@steps.fetch(p)} | #{%w[fuel collections].map { |n| format('%d', median(@strategies.first, "#{p}_#{n}")) }.join(' | ')} |" }
    rounds = @strategies.map { "#{_1} #{@rounds[_1]}" }.join(", ")
    ["runs: #{rounds}", header(%w[program steps fuel collections]), *lines, ""].join("\n")
  end

  def timing(quantum)
    rows = @programs.to_h { |p| [p, @strategies.map { |s| median(s, "#{p}_#{quantum}") }] }
    rows["geometric mean"] = rows.values.transpose.map { geometric_mean(_1) }
    lines = rows.map do |name, (base, *others)|
      cells = others.map { format("%.2f (%+.1f%%)", _1, 100 * (_1 / base - 1)) }
      "| #{name} | #{format('%.2f', base)} | #{cells.join(' | ')} |"
    end
    ["#{quantum}, cycles per step, farthest from the median #{format('%.3f%%', 100 * spread(quantum))}",
     header(["program", *@strategies]), *lines, ""].join("\n")
  end

  def events
    lines = @strategies.product(@programs).map do |strategy, program|
      "| #{program} | #{strategy} | #{@events.map { format('%.3f', median(strategy, "#{program}_#{_1}")) }.join(' | ')} |"
    end
    ["turn, events per step", header(["program", "strategy", *@events]), *lines, ""].join("\n")
  end

  def header(names) = "| #{names.join(' | ')} |\n|#{'---|' * names.size}"
end
