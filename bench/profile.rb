#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The profile a build of the runtime lays its code out by.
#
#   ruby bench/profile.rb --smlmc PROGRAM --build DIR --out DIR STRATEGY...
#
# For each dispatch strategy, runs the runtime's own source, built for this
# host with a counter in every block, over two parts, and writes
# STRATEGY.profdata in the directory --out, the merge of what the counters
# held:
#
# * each tuning program of bench/README.md but TOO_LONG below, at its
#   smallest workload, under the engine (runtime/test/engine_runner.c). A
#   held-out program is never run. Each program weighs the same, whatever its
#   length: its counts are multiplied by the inverse of the steps the bench
#   counter gives.
# * once, each process of the instruction set's specification that ends
#   without a fault (runtime/test/profile_steps.c), so that a step no tuning
#   program takes is not taken for one that never runs.
#
# --build is the host build that holds the runners; its compiler's own
# llvm-profdata merges. A profile is written only when every program gave its
# check value, and only when it changes, so nothing is built again by the same
# profile.

require 'fileutils'
require 'optparse'
require_relative 'images'

module Profile
  SECONDS = 300
  # The steps that each program counts as.
  PROGRAM_STEPS = 1_000_000_000
  # What the counts of the specification's processes are multiplied by.
  STEPS_WEIGHT = 1_000
  # Programs whose smallest workload runs for a minute here; their kind has others.
  TOO_LONG = %w[tak].freeze
  # A grant that ends no run before its program.
  GRANT = '2000000000'
  # The least memory of a process, a board's; a program that needs more is
  # given twice as much until it ends.
  HEAP_BYTES = 128 * 1024
  STACK_BYTES = 8 * 1024
  DOUBLINGS = 8

  Error = BenchRun::Error
  Part = Data.define(:raw, :weight)

  module_function

  def manifest(times)
    <<~TOML
      [app]
      max_message_bytes = 64

      [[process]]
      name = "bench"
      entry = "main"
      start = 1
      on_fault = "stop"
      stack_bytes = #{STACK_BYTES * times}
      heap_space_bytes = #{HEAP_BYTES * times}
      scratch_bytes = 4096
    TOML
  end

  # A run of argv in a directory of its own, where its counters are left.
  def recorded(name, argv, tools)
    dir = File.join(tools[:work], name)
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    ran = BenchRun.attempt(BenchRun::Command.new(argv:, chdir: dir), log: File.join(dir, 'run'), timeout: SECONDS)
    raise Error, "#{name}: the runner failed (logs #{dir}/run.*)" unless ran.status&.success?

    [ran.stdout.to_s, File.join(dir, 'default.profraw')]
  end

  def program_part(program, tools)
    bench = BenchImages.program(program.name)
    count = bench.workload.smallest
    counted = BenchImages.counted(bench, count, tools, tools[:work])
    returned = format("returned %08x\n", counted.word)
    DOUBLINGS.times do |power|
      out, raw = recorded(bench.stem, [tools[:images], image(bench, 2**power, tools), GRANT, '0'], tools)
      return Part.new(raw:, weight: [PROGRAM_STEPS / counted.steps, 1].max) if out == returned
      raise Error, "#{bench.name}: under the engine it gave #{out.inspect}" unless out.start_with?('faulted ')
    end
    raise Error, "#{bench.name}: no heap was large enough"
  end

  def image(bench, times, tools)
    stem = File.join(tools[:work], bench.stem)
    File.write("#{stem}.toml", manifest(times))
    made = BenchRun.build_step([tools[:smlmc], 'build', "#{stem}.toml", "#{stem}.sml", "#{stem}-app.img"], "#{stem}-app.img",
                               timeout: SECONDS)
    made.is_a?(String) ? made : raise(Error, "#{bench.name}: #{made.inspect}")
  end

  def steps_part(tools)
    _, raw = recorded('steps', [tools[:steps]], tools)
    Part.new(raw:, weight: STEPS_WEIGHT)
  end

  def ran(name, argv, tools)
    run = BenchRun.attempt(BenchRun::Command.new(argv:, chdir: tools[:work]), log: File.join(tools[:work], name), timeout: SECONDS)
    run.status&.success? ? run.stdout.to_s : raise(Error, "#{argv.first} failed (log #{tools[:work]}/#{name}.err)")
  end

  def merge(parts, tools)
    profdata = ran('profdata', [tools[:cc], '-print-prog-name=llvm-profdata'], tools).chomp
    made = File.join(tools[:work], 'merged')
    ran('merge', [profdata, 'merge', '-o', made, *parts.map { "-weighted-input=#{_1.weight},#{_1.raw}" }], tools)
    FileUtils.cp(made, tools[:out]) unless File.exist?(tools[:out]) && FileUtils.identical?(made, tools[:out])
  end

  def tuning
    BenchRun.selected_programs({ group: ['tuning'] }, BenchRun.groups(File.read(BenchRun::LIST))).reject { TOO_LONG.include?(_1.name) }
  end

  # The compiler that built the runners, as the build recorded it.
  def compiler(build)
    File.read(File.join(build, 'CMakeCache.txt'))[/^CMAKE_C_COMPILER:\w+=(.+)$/, 1] or raise Error, "#{build} names no compiler"
  end

  def write(strategy, options)
    out = File.join(options[:out], "#{strategy}.profdata")
    tests = File.join(options[:build], 'test')
    tools = { smlmc: options[:smlmc], counter: "#{tests}/bench_counter", images: "#{tests}/profile_images_#{strategy}",
              steps: "#{tests}/profile_steps_#{strategy}", cc: compiler(options[:build]), out:, work: "#{out}.work" }
    FileUtils.mkdir_p(tools[:work])
    parts = tuning.map { |program| Thread.new { program_part(program, tools) } }.map(&:value) << steps_part(tools)
    merge(parts, tools)
    puts "#{out}: #{parts.size - 1} programs and the specification's processes, #{File.size(out)} bytes"
  end

  def main(argv)
    options = {}
    names = %i[smlmc build out]
    OptionParser.new { |o| names.each { |name| o.on("--#{name} VALUE") { options[name] = File.expand_path(_1) } } }.parse!(argv)
    raise Error, 'give --smlmc, --build, --out and a strategy' unless options.size == names.size && !argv.empty?

    argv.each { write(_1, options) }
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    Profile.main(ARGV)
  rescue BenchRun::Error, OptionParser::ParseError => e
    warn "bench/profile.rb: #{e.message}"
    exit 2
  end
end
