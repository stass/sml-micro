# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Tests of the bench tracer's classes and of the report over them:
#
#   BUILD=DIR ruby tools/avoidable-work/test_avoidable_work.rb
#
# DIR is make's build directory, holding what make check C=avoidable-work builds.
# The tracer's images (runtime/test/traced_images.c) are a few instructions
# each, with the steps of one class counted by hand; the tracer that has the
# fault of that class must count them otherwise.

require 'minitest/autorun'
require 'fileutils'
require 'open3'
require 'tmpdir'
require_relative 'avoidable_work'

class TestAvoidableWork < Minitest::Test
  CLASSES = AvoidableWork::CLASSES.keys
  Error = BenchRun::Error

  def build = ENV.fetch('BUILD') { flunk 'BUILD names no build directory: run make check C=avoidable-work' }

  # The instructions that the tracer lists of image, each with its steps in
  # the classes, by PC.
  def trace(image, tracer: 'bench_tracer')
    output, errors, status = Open3.capture3(File.join(build, 'runtime/plain/test', tracer), '--starts', image)
    assert status.success?, "#{tracer}: #{output.lines.first}#{errors}"
    listing = output.partition("\n").last
    steps = output[/ steps (\d+)$/, 1].to_i
    AvoidableWork.steps(File.basename(image), listing, steps, listing.scan(/^\d+/).to_h { [_1.to_i, 'nowhere'] })
  end

  def in_class(steps, kind) = steps.sum { _1.counts.fetch(kind) }

  # The steps in its class of each hand-made program, and what the tracer with
  # the fault of that class makes of them.  The program of near is about the
  # class known.
  COUNTS = { dead: [7, 2], known: [3, 4], settled: [3, 5], tested: [4, 5], constant: [2, 5], near: [2, 6] }.freeze

  def test_the_steps_of_each_class
    assert_equal [*CLASSES, :near], COUNTS.keys
    Dir.mktmpdir do |dir|
      assert system(File.join(build, 'runtime/plain/test/traced_images'), dir), 'no traced images'
      COUNTS.each do |kind, (steps, faulted)|
        image = File.join(dir, "#{kind}.img")
        counted = kind == :near ? :known : kind
        assert_equal steps, in_class(trace(image), counted), kind
        assert_equal faulted, in_class(trace(image, tracer: "bench_tracer_seed_#{kind}"), counted), "#{kind}, seeded"
      end
    end
  end

  # The other hand-made programs, in the classes that they are about.
  def test_wide_elements_equal_constants_and_regions
    Dir.mktmpdir do |dir|
      assert system(File.join(build, 'runtime/plain/test/traced_images'), dir), 'no traced images'
      { 'wide' => { known: 2 }, 'equals' => { known: 2, settled: 2, constant: 1 }, 'regions' => { known: 4 },
        'sums' => { dead: 2, known: 1 } }.each do |name, counts|
        steps = trace(File.join(dir, "#{name}.img"))
        assert_equal counts, counts.keys.to_h { [_1, in_class(steps, _1)] }, name
      end
    end
  end

  # Reads two elements of an array and multiplies them three times in each
  # round.  With the pass on that reuses values, it does so once.
  SUMS = <<~SML
    fun product (a, i) = Array.sub (a, i) * Array.sub (a, i + 1)
    fun loop (0, _, total) = total
      | loop (n, a, total) =
          loop (n - 1, a, (total + product (a, n mod 7) + product (a, n mod 7) + product (a, n mod 7)) mod 1000)
    fun main () = loop (100, Array.tabulate (8, fn i => i + 3), 0)
  SML

  def test_a_pass_that_is_off_shows_in_its_class
    Dir.mktmpdir do |dir|
      source = File.join(dir, 'sums.sml')
      File.write(source, SUMS)
      on, off = %w[build build-computing-again].map do |mode|
        image = File.join(dir, "#{mode}.img")
        assert system(File.join(build, 'compiler/default/compiler/test/avoidable_work/traced_build.exe'), mode, source, image), mode
        steps = trace(image)
        assert_equal steps.map { _1.instruction.pc }, AvoidableWork.places("#{image}.places").keys
        AvoidableWork.program('sums', SUMS, steps).totals
      end
      change = AvoidableWork.change(on, off)
      assert_operator change.fetch(:starts), :>, 1/20r
      assert_operator change.fetch(:known), :>, 1/20r
      assert_operator change.fetch(:known), :>, change.except(:starts, :known, :tested).values.sum
    end
  end

  LISTING = "0 LI 0 0 1 0 20 0 0 0 0 19\n4 LDF 1 2 3 0 10 5 2 0 10 0\n10 RET 0 1 0 0 1 0 0 0 0 0\n"
  PLACES = "0 tak.sml:1:1 in f\n4 tak.sml:2:2 in g\n10 tak.sml:3:3 in f\n"

  # Runs the report over what make's build directory would hold, with a
  # compiler that writes the places given and a tracer that prints output.
  def report(output, *arguments, places: PLACES, dir: nil)
    return Dir.mktmpdir { report(output, *arguments, places:, dir: File.realpath(_1)) } unless dir

    tools = AvoidableWork.tools(File.join(dir, 'build'))
    { smlmc: ": > \"$3\"\ncat > \"$3.places\" <<'END'\n#{places}END", counter: "cat <<'END'\n#{output}END" }.each do |tool, body|
      FileUtils.mkdir_p(File.dirname(tools.fetch(tool)))
      File.write(tools.fetch(tool), "#!/bin/sh\n#{body}\n")
      File.chmod(0o755, tools.fetch(tool))
    end
    out = File.join(dir, 'out')
    FileUtils.mkdir_p(out)
    File.write(File.join(out, 'report.md'), 'of an earlier run')
    begin
      capture_io { AvoidableWork.main([File.join(dir, 'build'), out, *arguments]) }
    rescue Error
      refute_path_exists File.join(out, 'report.md') unless arguments.include?('--before') || arguments.include?('deltablue')
      raise
    end
    %w[report.md classes.tsv].map { File.read(File.join(out, _1)) }
  end

  # The tracer's output for a run of tak that gave its check value.
  def tak(listing = LISTING, steps: 31)
    value = BenchRun.benchmark(BenchRun::PROGRAMS.find { _1.name == 'tak' }).workload.check_value(1)
    format("returned %08x fuel 1 heap_bytes 1 steps %d\n%s", value % 2**32, steps, listing)
  end

  def test_the_report
    text, table = report(tak, 'tak')
    assert_includes text, '| known | its result was loaded or computed near before | 6.45 | 1 | tak 6.45 |'
    assert_includes text, '| 16.129 | tak | 4 | LDF | tak.sml:2:2 in g | 5 of 10 |'
    assert_includes text, '| 32.258 | tak | 4 | LDF | tak.sml:2:2 in g | 10 of 10 |'
    refute_match(/deltablue|Since the report/, text)
    assert_match(/^tak\t\h{64}\t31\t5\t2\t0\t10\t19$/, table)
  end

  # The report on tak beside an earlier one of the rows.
  def compared(rows)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'classes.tsv'), "#{AvoidableWork.table([])}#{rows}")
      report(tak, '--before', dir, 'tak').first
    end
  end

  def test_what_changed
    source = report(tak, 'tak').last[/\h{64}/]
    text = compared("tak\t#{source}\t40\t5\t12\t0\t10\t19\ndeltablue\t#{source}\t9\t1\t1\t1\t1\t1\n")
    assert_includes text, '| all steps | -22.50 | tak -22.50 |'
    assert_includes text, '| known | -25.00 | tak -25.00 |'
    assert_includes text, '| dead | +0.00 |  |'
    refute_match(/deltablue|Not compared/, text)
    assert_includes compared("tak\t#{'0' * 64}\t40\t5\t12\t0\t10\t19\n"), 'Not compared: tak.'
  end

  def test_an_earlier_report_that_cannot_be_read
    ["tak\t1\n", "tak\xff\t1\n", "tak\t1\t0\t0\t0\t0\t0\t0\n", "tak\t1\t9\tx\t0\t0\t0\t0\n"].each do |rows|
      assert_match(/not the counts of an earlier report/, assert_raises(Error) { compared(rows) }.message)
    end
    assert_raises(Error) { report(tak, '--before', '/nowhere', 'tak') }
  end

  def test_runs_that_are_refused
    { tak(steps: 32) => /31 starts listed, not the 32/, tak(LISTING.sub(' 19', '')) => /a malformed line/, 'returned' => /no counted result/ }.each do |output, message|
      assert_match message, assert_raises(Error) { report(output, 'tak') }.message
    end
    assert_match(/no place of PC 10/, assert_raises(Error) { report(tak, 'tak', places: PLACES.lines.first(2).join) }.message)
    assert_match(/held out/, assert_raises(Error) { report(tak, 'deltablue') }.message)
  end
end
