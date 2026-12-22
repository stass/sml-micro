#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Compiled benchmark programs measured on the Alif DevKit under each dispatch
# strategy: the strategies' firmwares run in turn, ROUNDS times over, then
# the tables of what they measured, medians over the rounds.
#
#   ruby tools/board/alif_hp_programs.rb --config FILE --firmware DIR
#                                        --logs DIR --rounds N NAME...
#
# DIR holds alif_hp_programs_<strategy>.elf and their .build files, built
# from the benchmarks named, in that order (bench/images.rb). A run that fails,
# a wrong result among them, fails the measurement, and no table is printed.

require "optparse"
require_relative "alif_hp_suite"
require_relative "program_figures"

module AlifHpPrograms
  STRATEGIES = %w[switch goto tail].freeze

  # Longer than a run of all the programs, each timed and counted.
  SECONDS = 120

  module_function

  # A round's runs, one strategy after another, each passed run's figures
  # added to figures.
  def cases(round, programs, figures)
    records = ProgramFigures.records(programs, AlifHpSuite::EVENTS)
    STRATEGIES.map do |strategy|
      check = lambda do |report, context|
        AlifHpSuite.measured(records).call(report, context) ||
          figures.add(strategy, AlifHpSuite.outs(report).filter_map { Measurements::Figure.parse(_1) })
      end
      AlifHpSuite.plain_case("programs, dispatch by #{strategy}, round #{round}", "programs_#{strategy}", check, seconds: SECONDS)
    end
  end

  def main(argv)
    options = {}
    OptionParser.new do |o|
      %i[config firmware logs].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } }
      o.on("--rounds N", Integer) { options[:rounds] = _1 }
    end.parse!(argv)
    abort "alif_hp_programs.rb: give --config, --firmware, --logs, --rounds of 1 or more, and names" unless
      options.size == 4 && options[:rounds].positive? && !argv.empty?

    programs = argv.map { _1.tr("-", "_") }
    figures = ProgramFigures.new(programs, STRATEGIES, AlifHpSuite::EVENTS)
    runs = (1..options.delete(:rounds)).flat_map { cases(_1, programs, figures) }
    return 1 unless AlifHpSuite.on_board(runs, **options)

    puts "", AlifHpSuite::BOARD, "", figures
    0
  end
end

exit AlifHpPrograms.main(ARGV) if $PROGRAM_NAME == __FILE__
