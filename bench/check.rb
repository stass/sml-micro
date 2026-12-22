#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks the result of every benchmark program, both groups:
#
#   ruby bench/check.rb BUILD CLANG [NAME...]
#
# For each program (or each one named), at the smallest count its harness
# line allows, the reference evaluator, the compiled image and the C version
# must each give the check value of its ORIGIN.md; a program too long for the
# evaluator is reported so. BUILD is make's build directory, holding what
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

  # Programs whose smallest run takes the evaluator longer than TIMEOUT. The
  # ORIGIN.md of each says at which sizes the evaluator checked it.
  TOO_LONG_TO_EVALUATE = %w[tak].freeze

  module_function

  def tools(build, clang)
    { clang: BenchRun.program(clang) || raise(BenchRun::Error, 'the C compiler is not found'),
      smlmc: BenchRun.executable(File.join(build, 'bin', 'smlmc')),
      runner_goto: BenchRun.executable(File.join(build, 'runtime', 'plain', 'test', 'bench_runner_goto')),
      evaluate: BenchRun.executable(File.join(build, 'compiler', 'default', 'compiler', 'test', 'evaluate.exe')) }
  end

  # The implementations of bench that did not give its check value, each as
  # a line; a missing tool is a failure too.
  def failures(bench, tools, dir)
    count = bench.workload.smallest
    sweep = BenchRun::Sweep.new(pin: [], counter: nil, timeout: TIMEOUT, tools: tools)
    artifacts = BenchRun.artifacts(bench, tools, dir, awfy_dir: nil, bg_dir: nil, timeout: TIMEOUT)
    IMPLS.filter_map do |impl|
      next if impl.name == 'evaluator' && TOO_LONG_TO_EVALUATE.include?(bench.name)

      subject = BenchRun::Subject.new(impl: impl, bench: bench, sweep: sweep, artifacts: artifacts, log_dir: dir)
      case subject.run(count, 'check')
      in BenchRun::Pass then nil
      in BenchRun::TimedOut(seconds:) then "#{impl.name}: timed out after #{seconds.round}s"
      in outcome then "#{impl.name}: #{outcome.reason}"
      end
    end
  end

  def verdict(program, failures)
    return failures.join('; ') unless failures.empty?

    TOO_LONG_TO_EVALUATE.include?(program.name) ? 'ok, the evaluator not run: too long at this size' : 'ok'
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
      puts "#{program.name}: #{verdict(program, found)}"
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
