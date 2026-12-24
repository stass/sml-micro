#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Compiled benchmark programs measured on one board under each dispatch
# strategy: the strategies' firmwares run in turn, ROUNDS times over, then
# the tables of what they measured, medians over the rounds.
#
#   ruby tools/board/programs.rb --board BOARD --config FILE --firmware DIR
#                                --logs DIR --rounds N NAME...
#
# BOARD is alif_hp, nrf54l15 or rp2040, and FILE its runner's configuration. DIR
# holds BOARD_programs_<strategy>.elf and their .build files, built
# from the benchmarks named, in that order (bench/images.rb). A run that fails,
# a wrong result among them, fails the measurement, and no table is printed.

require "optparse"
require_relative "alif_hp_suite"
require_relative "nrf54l15_suite"
require_relative "program_figures"
require_relative "rp2040_suite"

module Programs
  # Each board's suite, which gives its label, its dispatch strategies, its
  # events, a case and a run.
  BOARDS = { "alif_hp" => AlifHpSuite, "nrf54l15" => Nrf54l15Suite, "rp2040" => Rp2040Suite }.freeze

  # Longer than a run of all the programs, each timed and counted.
  SECONDS = 600

  module_function

  # A round's runs, one strategy after another, each passed run's figures
  # added to figures.
  def cases(suite, round, programs, figures)
    records = ProgramFigures.records(programs, suite::EVENTS)
    suite::STRATEGIES.map do |strategy|
      check = lambda do |report, context|
        suite.measured(records).call(report, context) ||
          figures.add(strategy, suite.outs(report).filter_map { Measurements::Figure.parse(_1) })
      end
      suite.plain_case("programs, dispatch by #{strategy}, round #{round}", "programs_#{strategy}", check, seconds: SECONDS)
    end
  end

  def main(argv)
    options = {}
    OptionParser.new do |o|
      %i[board config firmware logs].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } }
      o.on("--rounds N", Integer) { options[:rounds] = _1 }
    end.parse!(argv)
    abort "programs.rb: give --board, --config, --firmware, --logs, --rounds of 1 or more, and names" unless
      options.size == 5 && BOARDS.key?(options[:board]) && options[:rounds].positive? && !argv.empty?

    suite = BOARDS.fetch(options.delete(:board))
    programs = argv.map { _1.tr("-", "_") }
    figures = ProgramFigures.new(programs, suite::STRATEGIES, suite::EVENTS)
    runs = (1..options.delete(:rounds)).flat_map { cases(suite, _1, programs, figures) }
    return 1 unless suite.on_board(runs, **options)

    puts "", suite::BOARD, "One link of each firmware: no spread below covers where its code lies.", "", figures
    0
  end
end

exit Programs.main(ARGV) if $PROGRAM_NAME == __FILE__
