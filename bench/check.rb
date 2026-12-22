#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks the result of every benchmark program, both groups:
#
#   ruby bench/check.rb BUILD CLANG [NAME...]
#
# For each program (or each one named), at the smallest count its harness
# line allows, the reference evaluator, the compiled image and the C version
# must each give the check value of its ORIGIN.md; tak runs at smaller
# arguments, which give the same value. BUILD is make's build directory, holding what
# make check-bench-programs builds. It prints no time, count or fuel, so it
# says nothing about speed and may run on the held-out programs at any time.
# Artifacts and logs go to BUILD/bench-check; an image's log holds the fuel
# its run spent.

require_relative 'run'

module BenchCheck
  # One run's deadline in seconds: the evaluator is the slowest of the three.
  TIMEOUT = 300

  # The evaluator reads the source the image was built from, beside it.
  IMPLS = [
    BenchRun.c_impl('c-native', :native),
    BenchRun.smlmicro_impl('smlmicro', :runner_goto),
    BenchRun::Impl.new(name: 'evaluator', reads: :evaluator, artifact: :image, needs: [:evaluate], probe_of: nil,
                       argv: ->(tools, image, _bench, _count) { [tools.fetch(:evaluate), image.sub(/\.img\z/, '.sml')] })
  ].freeze

  # A program whose smallest run is long, with the text that sets its size in
  # each source and a smaller size of the same check value to put there.
  SMALLER = {
    'tak' => { 'tak.sml' => ['val result = tak (33, 22, 11)', 'val result = tak (23, 22, 12)'],
               'tak.c' => ['x0 = 33, y0 = 22, z0 = 11;', 'x0 = 23, y0 = 22, z0 = 12;'] }
  }.freeze

  module_function

  def tools(build, clang)
    { clang: BenchRun.program(clang) || raise(BenchRun::Error, 'the C compiler is not found'),
      smlmc: BenchRun.executable(File.join(build, 'bin', 'smlmc')),
      runner_goto: BenchRun.executable(File.join(build, 'runtime', 'plain', 'test', 'bench_runner_goto')),
      evaluate: BenchRun.executable(File.join(build, 'compiler', 'default', 'compiler', 'test', 'evaluate.exe')) }
  end

  # The directory of the sources to check bench from: its own, or one in dir
  # with its smaller copies.
  def sources(bench, dir)
    edits = SMALLER[bench.name] or return BenchRun.source_dir(bench)

    smaller = File.join(dir, 'smaller')
    FileUtils.mkdir_p(smaller)
    edits.each do |file, (size, small)|
      text = File.read(File.join(BenchRun.source_dir(bench), file))
      raise BenchRun::Error, "#{file}: not one \"#{size}\"" unless text.scan(size).size == 1

      File.write(File.join(smaller, file), text.sub(size, small))
    end
    smaller
  end

  # The implementations of bench that did not give its check value, each as
  # a line; a missing tool is a failure too.
  def failures(bench, tools, dir)
    count = bench.workload.smallest
    sweep = BenchRun::Sweep.new(pin: [], counter: nil, timeout: TIMEOUT, tools: tools)
    artifacts = BenchRun.artifacts(bench, tools, dir, awfy_dir: nil, bg_dir: nil, timeout: TIMEOUT,
                                                        source_dir: sources(bench, dir))
    IMPLS.filter_map do |impl|
      subject = BenchRun::Subject.new(impl: impl, bench: bench, sweep: sweep, artifacts: artifacts, log_dir: dir)
      case subject.run(count, 'check')
      in BenchRun::Pass then nil
      in BenchRun::TimedOut(seconds:) then "#{impl.name}: timed out after #{seconds.round}s"
      in outcome then "#{impl.name}: #{outcome.reason}"
      end
    end
  end

  def main(argv)
    build, clang, *names = argv
    raise BenchRun::Error, 'usage: ruby bench/check.rb BUILD CLANG [NAME...]' unless clang

    unknown = names - BenchRun::PROGRAMS.map(&:name)
    raise BenchRun::Error, "no benchmark #{unknown.join(', ')}" unless unknown.empty?

    build = File.expand_path(build)
    work = File.join(build, 'bench-check')
    BenchRun.outside_tree!(work)
    tools = tools(build, clang)
    failed = 0
    BenchRun::PROGRAMS.each do |program|
      next unless names.empty? || names.include?(program.name)

      found = failures(BenchRun.benchmark(program), tools, File.join(work, program.name))
      failed += 1 unless found.empty?
      puts "#{program.name}: #{found.empty? ? 'ok' : found.join('; ')}"
    end
    raise BenchRun::Error, "#{failed} programs failed (logs in #{work})" unless failed.zero?
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    BenchCheck.main(ARGV)
  rescue BenchRun::Error => e
    warn "bench/check.rb: #{e.message}"
    exit 1
  end
end
