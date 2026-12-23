#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Ranks short instruction patterns over the tuning programs, for a person who
# looks for the next instruction or for work that the compiler could remove:
#   ruby tools/isa-search/isa_search.rb BUILD OUT [NAME...]
# Each program named, or every tuning program, is built and counted as
# bench/starts.rb does it. A pattern is two or three consecutive instructions
# that share slots (patterns.rb). OUT/report.md then holds the patterns that
# could remove the most instruction starts, as a mean over the programs. BUILD
# is make's build directory, holding what make image-tools builds.
# A held-out program is refused, and nothing reads the report but a person.

require_relative 'patterns'

module IsaSearch
  # How many rows a report holds.
  ROWS = 20
  # The instructions that a better choice of slots or a better place for a
  # constant removes with no new opcode.
  PLACING = %w[MOV LI LIH].freeze

  # The counts of one program: its family, its instructions with their
  # starts, all of these together, and the runs of each pattern in its code.
  Program = Data.define(:name, :family, :instructions, :starts, :runs) do
    def runs_of(pattern) = runs.fetch(pattern, [])
    def starts_of(pattern) = runs_of(pattern).sum { _1.first.starts }

    # The runs of the pattern that one instruction each could replace: every
    # run but one that overlaps an earlier run kept. The runs of a pattern are
    # in the order of the PC.
    def disjoint_runs_of(pattern)
      runs_of(pattern).each_with_object([]) do |run, kept|
        kept << run if kept.empty? || kept.last.last.pc < run.first.pc
      end
    end

    # The pattern's starts, the starts that it could remove at most, and the
    # instructions it holds, as parts of all.
    def share(pattern) = Rational(starts_of(pattern), starts)
    def removable(pattern) = Rational(disjoint_runs_of(pattern).sum { _1.first.starts } * pattern.removable, starts)
    def code_share(pattern) = Rational(runs_of(pattern).flatten.uniq.size, instructions.size)
  end

  # A pattern's place: the run that starts most.
  Place = Data.define(:program, :pc)

  # One row of the report. The shares and removable are means over the
  # programs, without is the share with the programs of the family strongest
  # left out, and resting says that the row is not among the report's without
  # them. constants are the least and the greatest number that the pattern
  # loads, nil when it loads none.
  Row = Data.define(:pattern, :share, :removable, :code_share, :programs, :families, :strongest, :without, :resting, :constants, :place) do
    def placing = pattern.members.map(&:mnemonic).tally.slice(*PLACING)
  end

  module_function

  def program(name, family, instructions, opcodes)
    Program.new(name:, family:, instructions:, starts: instructions.sum(&:starts), runs: Patterns.of(instructions, opcodes))
  rescue Patterns::Unreadable => e
    raise BenchRun::Error, "#{name}: #{e.message}"
  end

  # The mean share of the pattern: each program weighs the same, and one
  # without the pattern counts as zero.
  def share(pattern, programs) = mean(programs) { _1.share(pattern) }
  def removable(pattern, programs) = mean(programs) { _1.removable(pattern) }

  def mean(programs, &) = programs.empty? ? 0r : programs.sum(&) / programs.size

  # The patterns of the programs, first the one that could remove the most.
  def ranked(programs)
    programs.flat_map { _1.runs.keys }.uniq.sort_by { [-removable(_1, programs), _1.to_s] }
  end

  # The programs without those of family.
  def without(family, programs) = programs.reject { _1.family == family }

  # The family in whose programs the pattern could remove the most.
  def strongest(pattern, programs)
    programs.group_by(&:family).min_by { |family, members| [-members.sum { _1.removable(pattern) }, family] }.first
  end

  # The first limit rows of the programs.
  def rows(programs, limit: ROWS)
    left_out = Hash.new { |kept, family| kept[family] = ranked(without(family, programs)).first(limit) }
    ranked(programs).first(limit).map do |pattern|
      family = strongest(pattern, programs)
      row(pattern, programs, strongest: family, resting: !left_out[family].include?(pattern))
    end
  end

  def row(pattern, programs, strongest:, resting:)
    holding = programs.reject { _1.runs_of(pattern).empty? }
    loaded = holding.flat_map { _1.runs_of(pattern) }.flat_map { constants(_1) }
    Row.new(pattern:, share: share(pattern, programs), removable: removable(pattern, programs),
            code_share: mean(programs) { _1.code_share(pattern) },
            programs: holding.size, families: holding.map(&:family).uniq.size,
            strongest:, without: share(pattern, without(strongest, programs)), resting:,
            constants: loaded.empty? ? nil : loaded.minmax, place: place(pattern, holding))
  end

  # The numbers that the run loads: LI gives a word, and an LIH right after it
  # in the run replaces the word's high half.
  def constants(run)
    [*run, nil].each_cons(2).filter_map do |load, after|
      next unless load.mnemonic == 'LI'
      next load.imm unless after&.mnemonic == 'LIH' && after.a == load.a

      BenchRun.signed32((after.imm << 16) | load.imm)
    end
  end

  def place(pattern, holding)
    program = holding.max_by { _1.share(pattern) }
    Place.new(program: program.name, pc: program.runs_of(pattern).map(&:first).max_by(&:starts).pc)
  end

  # The text of a report.
  module Report
    HEADER = ['#', 'Pattern', 'In words', 'Starts, %', 'Could remove at most, %', 'Starts without its strongest family, %',
              'Moves and constant loads', 'Programs', 'Families', 'Of the code, %', 'Constants', 'Seen at'].freeze

    module_function

    def text(programs, rows, commit:, not_counted:)
      counted = programs.map { [_1.name, _1.family, _1.instructions.size, _1.starts] }
      <<~MARKDOWN
        # Instruction patterns of the tuning programs

        Commit #{commit}; the compiler's switches as `smlmc build` sets them.
        #{not_counted.empty? ? 'Every tuning program is counted.' : "Not counted: #{not_counted.join(', ')}."}

        A pattern is two or three consecutive instructions that share slots, which the
        letters name in order; `#` is a number. Shares are of the instruction starts of a
        program, or of the instructions of its code, as a mean over the #{programs.size} programs
        counted, of #{programs.map(&:family).uniq.size} families.

        - **Each row stands alone.** Rows overlap, so they are never added up.
        - **What a row could remove is a bound**, one instruction in place of the pattern
          at every start but one that overlaps an earlier start that counts, as in a run of
          loads from one object. A word written inside the pattern may be read
          later, and then its instruction stays.
        - **A count is not a speed**, and it accepts no instruction.
        - Moves and constant loads are weighed first: the compiler may remove them with no
          new instruction.
        - A row marked *one family* is not among the first #{ROWS} without the programs of its
          strongest family.

        #{BenchRun.markdown(HEADER, rows.each.with_index(1).map { |row, rank| cells(row, rank) })}
        ## Programs

        #{BenchRun.markdown(['Program', 'Family', 'Instructions', 'Starts'], counted)}
      MARKDOWN
    end

    def cells(row, rank)
      members = row.pattern.members.size
      placing = row.placing.map { |mnemonic, count| "#{count} #{mnemonic}" }
      [rank, "`#{row.pattern}`", row.pattern.words, percent(row.share), percent(row.removable),
       "#{percent(row.without)} (#{row.strongest})#{' *one family*' if row.resting}",
       "#{row.placing.values.sum} of #{members}#{": #{placing.join(', ')}" unless placing.empty?}", row.programs, row.families,
       percent(row.code_share), row.constants&.uniq&.join(' to ') || 'none', "#{row.place.program}, PC #{row.place.pc}"]
    end

    def percent(share) = format('%.2f', (share * 100).round(2))
  end

  def main(argv)
    build, out, *names = argv
    raise BenchRun::Error, 'usage: ruby tools/isa-search/isa_search.rb BUILD OUT [NAME...]' unless out

    build, out = [build, out].map { File.expand_path(_1) }
    BenchRun.outside_tree!(out)
    report = File.join(out, 'report.md')
    FileUtils.rm_f(report)

    list = File.read(BenchRun::LIST)
    family_of = BenchRun.families(list).flat_map { |family| family.names.map { [_1, family.names.join('+')] } }.to_h
    group_of = BenchRun.groups(list)
    benches = BenchStarts.programs(names, group_of).map { BenchRun.benchmark(_1) }
    opcodes, tools = IsaSearch.opcodes, BenchStarts.tools(build)
    programs = benches.map do |bench|
      program(bench.name, family_of.fetch(bench.name), BenchStarts.count(bench, tools, out), opcodes)
    end
    tuning = group_of.select { |_, group| group == 'tuning' }.keys
    File.write(report, Report.text(programs, rows(programs), commit: BenchRun.commit, not_counted: tuning - programs.map(&:name)))
    puts report
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    IsaSearch.main(ARGV)
  rescue Strata::Rejected => e
    e.findings.each { warn _1 }
    exit 1
  rescue BenchRun::Error => e
    warn "isa_search.rb: #{e.message}"
    exit 2
  end
end
