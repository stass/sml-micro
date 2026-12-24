#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Which executed steps of the tuning programs did work that need not be done,
# for a person who looks for the next optimization:
#   ruby tools/avoidable-work/avoidable_work.rb BUILD OUT [--before DIR] [NAME...]
# Each program named, or every tuning program but tak, is built and run once by the
# bench tracer (runtime/test/step_trace.c), which puts its steps into classes.
# OUT/report.md then holds the share of each class and the places that carry
# most of it, and OUT/classes.tsv the counts, for a later run to be given OUT
# as DIR and to report what changed.  BUILD is make's build directory, holding
# what make avoidable-work-tools builds.  A held-out program is refused, and
# nothing reads the report but a person.

require 'digest'
require 'optparse'
require_relative '../../bench/starts'

module AvoidableWork
  # The classes in the order of the tracer's columns, each with what a step in
  # it is.
  CLASSES = {
    dead: 'nothing the program needed read its result',
    known: 'its result was loaded or computed near before',
    settled: 'constants or the same test near before fixed its outcome',
    tested: 'tests an object made or tested near before (the test alone could go)',
    constant: 'loads a constant that was loaded near before'
  }.freeze

  # The tuning programs that take more steps than a trace holds: tak takes
  # thousands of millions at its smallest count.
  TOO_LONG = %w[tak].freeze

  # How many places a report holds for each class.
  PLACES = 10

  # One instruction of a program: the text of its place in the source, and how
  # many of its starts are in each class.
  Step = Data.define(:instruction, :place, :counts)

  # A traced program: a digest of its source, and the starts of all its
  # instructions (:starts) and those in each class.
  Program = Data.define(:name, :source, :steps, :totals) do
    def share(kind) = Rational(totals.fetch(kind), totals.fetch(:starts))
  end

  module_function

  # The instructions of the tracer's listing of the program name, whose starts
  # add up to steps: each line is the counter's, then a count for each class.
  def steps(name, listing, steps, places)
    halves = listing.lines.map do |line|
      line.match(/\A(.+?)((?: \d+){#{CLASSES.size}})\n\z/)&.captures or raise BenchRun::Error, "#{name}: a malformed line: #{line.inspect}"
    end
    BenchStarts.read(name, halves.map { "#{_1.first}\n" }.join, steps).zip(halves).map do |instruction, (_, counts)|
      place = places.fetch(instruction.pc) { raise BenchRun::Error, "#{name}: no place of PC #{instruction.pc}" }
      Step.new(instruction:, place:, counts: CLASSES.keys.zip(counts.split.map { Integer(_1, 10) }).to_h)
    end
  end

  # The place of each PC, from the lines "PC PLACE" that the traced build
  # writes beside an image.
  def places(file) = File.foreach(file, chomp: true).to_h { _1.split(' ', 2).then { |pc, place| [Integer(pc, 10), place] } }

  def program(name, source, steps)
    counts = CLASSES.keys.to_h { |kind| [kind, steps.sum { _1.counts.fetch(kind) }] }
    Program.new(name:, source: Digest::SHA256.hexdigest(source), steps:, totals: { starts: steps.sum { _1.instruction.starts }, **counts })
  end

  # A traced run of bench, built into out.
  def traced(bench, tools, out)
    run = BenchImages.counted(bench, bench.workload.smallest, tools, out, '--starts')
    program(bench.name, File.read(File.join(out, "#{bench.stem}.sml")), steps(bench.name, run.listing, run.steps, places("#{run.image}.places")))
  end

  def tools(build)
    { smlmc: File.join(build, 'compiler/default/compiler/test/avoidable_work/traced_build.exe'),
      counter: File.join(build, 'runtime/plain/test/bench_tracer') }
  end

  # The counts of programs as a table, for a later run.
  def table(programs)
    rows = programs.map { |program| [program.name, program.source, *program.totals.values] }
    [['program', 'source', 'starts', *CLASSES.keys], *rows].map { "#{_1.join("\t")}\n" }.join
  end

  # The totals in a table, by the name and source of their program.  Nothing
  # else of the file comes into a report, so no other program can.
  def earlier(file)
    header, *rows = File.readlines(file, chomp: true).map { _1.split("\t") }
    rows.to_h do |cells|
      row = header.zip(cells).to_h
      totals = [:starts, *CLASSES.keys].to_h { [_1, Integer(row[_1.to_s], 10)] }
      raise ArgumentError unless totals.fetch(:starts).positive?

      [row.values_at('program', 'source'), totals]
    end
  rescue SystemCallError, ArgumentError, TypeError, NoMethodError
    raise BenchRun::Error, "#{file}: not the counts of an earlier report"
  end

  # What a program gained or lost, in all and in each class, as shares of the
  # steps that it took before.
  def change(before, now) = now.to_h { |kind, count| [kind, Rational(count - before.fetch(kind), before.fetch(:starts))] }

  # The text of a report.
  module Report
    module_function

    def text(programs, before:, commit:, not_counted:)
      <<~MARKDOWN
        # Avoidable work of the tuning programs

        Commit #{commit}; the compiler's switches as `smlmc build` sets them. #{programs.size} programs traced.
        #{"Not counted: #{not_counted.join(', ')}." unless not_counted.empty?}

        A share is of the steps of a program, as a mean over the programs. *Near before* is in
        the same call and not before the last run but one of the same instruction there.

        - **Classes overlap**, so they are never added up.
        - **A share is what these runs did not need.** It is no saving: a compiler must know it
          beforehand, and to avoid the work may cost a slot, a move or a test.

        #{classes(programs)}
        #{changes(programs, before) if before}
        #{CLASSES.keys.map { places(programs, _1) }.join("\n")}
      MARKDOWN
    end

    def classes(programs)
      rows = CLASSES.map do |kind, meaning|
        shares = programs.to_h { [_1.name, _1.share(kind)] }
        [kind, meaning, percent(mean(shares)), shares.count { |_, share| share > 1/100r }, most(shares) { percent(_1) }]
      end
      BenchRun.markdown(['Class', 'A step in it', 'Mean, %', 'Programs over 1%', 'Most, %'], rows)
    end

    # The places that carry most of the class kind.
    def places(programs, kind)
      sites = programs.flat_map do |program|
        program.steps.map { |step| [Rational(step.counts.fetch(kind), program.totals.fetch(:starts) * programs.size), program.name, step] }
      end
      rows = sites.reject { |carried,| carried.zero? }.min_by(PLACES) { |carried, name, step| [-carried, name, step.instruction.pc] }.map do |carried, name, step|
        [percent(carried, 3), name, step.instruction.pc, step.instruction.mnemonic, step.place, "#{step.counts.fetch(kind)} of #{step.instruction.starts}"]
      end
      "## #{kind.capitalize}: where\n\n#{BenchRun.markdown(['Of the mean, points', 'Program', 'PC', 'Instruction', 'Place', 'Steps in the class'], rows)}"
    end

    # A program is compared with the earlier report where its source is the same.
    def changes(programs, before)
      same, other = programs.partition { before.key?([_1.name, _1.source]) }
      changed = same.to_h { [_1.name, AvoidableWork.change(before.fetch([_1.name, _1.source]), _1.totals)] }
      rows = [:starts, *CLASSES.keys].map do |kind|
        shares = changed.transform_values { _1.fetch(kind) }
        [kind == :starts ? 'all steps' : kind, points(mean(shares)), most(shares.reject { |_, share| share.zero? }) { points(_1) }]
      end
      <<~MARKDOWN
        ## Since the report before

        Steps gained or lost, as a share of the steps that the program took before; a mean over
        the #{same.size} programs that the report before holds with the same source.
        #{"Not compared: #{other.map(&:name).join(', ')}." unless other.empty?}

        #{BenchRun.markdown(['Class', 'Change, points', 'Most, points'], rows)}
      MARKDOWN
    end

    def mean(shares) = shares.empty? ? 0r : shares.values.sum(0r) / shares.size

    # The three programs with the largest shares, of either sign.
    def most(shares) = shares.min_by(3) { |name, share| [-share.abs, name] }.map { |name, share| "#{name} #{yield share}" }.join(', ')

    def percent(share, digits = 2) = format("%.#{digits}f", (share * 100).round(digits))
    def points(share) = format('%+.2f', (share * 100).round(2))
  end

  def main(argv)
    before = nil
    names = OptionParser.new { |o| o.on('--before DIR') { before = earlier(File.join(_1, 'classes.tsv')) } }.parse(argv)
    build, out = names.shift(2).map { File.expand_path(_1) }
    raise BenchRun::Error, 'usage: ruby tools/avoidable-work/avoidable_work.rb BUILD OUT [--before DIR] [NAME...]' unless out

    BenchRun.outside_tree!(out)
    group_of = BenchRun.groups(File.read(BenchRun::LIST))
    benches = BenchStarts.programs(names, group_of).map { BenchRun.benchmark(_1) }
    benches.reject! { TOO_LONG.include?(_1.name) } if names.empty?
    report, counts = %w[report.md classes.tsv].map { File.join(out, _1) }
    FileUtils.rm_f([report, counts])

    programs = benches.map { traced(_1, tools(build), out) }
    File.write(counts, table(programs))
    File.write(report, Report.text(programs, before:, commit: BenchRun.commit, not_counted: group_of.select { |_, group| group == 'tuning' }.keys - programs.map(&:name)))
    puts report
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    AvoidableWork.main(ARGV)
  rescue BenchRun::Error, OptionParser::ParseError => e
    warn "avoidable_work.rb: #{e.message}"
    exit 2
  end
end
