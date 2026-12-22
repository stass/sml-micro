# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require_relative "soak"

# The soak run's reading of its programs, each stood in for by a Ruby one.
class TestSoak < Minitest::Test
  LINES = 20_000

  # Writes LINES long lines as fast as it can, its two streams in turn,
  # then the summary line of a fuzzer.
  LOUD = <<~RUBY
    $stdout.sync = $stderr.sync = true
    #{LINES}.times do |i|
      (i.even? ? $stdout : $stderr).write("line \#{i} \#{'x' * 200}\\n")
    end
    $stderr.write("Done 5 runs in 1 second(s)\\n")
  RUBY

  def test_a_loud_program_is_read_whole
    in_dir do |target, log|
      ended, echo = run_ruby(LOUD, log:)
      expected = (0...LINES).map { "line #{_1} #{'x' * 200}" }
      assert_equal expected, ended.lines[0...-1]
      assert_includes echo, File.binread(log)
      assert verdict(ended, target).passed
    end
  end

  # The seeded fault: the file loses its end before it is read.
  def test_a_truncated_file_is_refused
    in_dir do |target, log|
      ended, = run_ruby("#{LOUD}File.truncate(ARGV[0], 1000)", log, log:)
      refused = verdict(ended, target)
      refute refused.passed
      assert_includes refused.report, "exited with status 0 without its " \
                                      "summary line; no verdict"
      assert_includes refused.report, log
    end
  end

  def test_a_program_past_its_deadline_is_killed_and_read
    in_dir do |target, log|
      ended, = run_ruby("$stdout.puts 'begun'; $stdout.flush; sleep", log:,
                        deadline: 5)
      assert_nil ended.status
      assert_equal ["begun"], ended.lines
      assert_includes verdict(ended, target).report, "cut short at its deadline"
    end
  end

  def test_a_signal_is_reported_and_any_byte_is_read
    in_dir do |target, log|
      script = "$stdout.binmode.write(255.chr); $stdout.flush; " \
               "Process.kill('KILL', Process.pid)"
      ended, = run_ruby(script, log:)
      assert_equal ["\xFF".b], ended.lines
      assert_includes verdict(ended, target).report, "was killed by signal 9"
    end
  end

  private

  def in_dir
    Dir.mktmpdir do |dir|
      target = Soak::Target.new(name: "stand_in", fuzzer: "fuzzer",
                                seeds: "seeds", dir:)
      Dir.mkdir(target.corpus_dir)
      yield target, File.join(dir, "fuzz.log")
    end
  end

  # How the program ended, and what the run wrote to its own output.
  def run_ruby(script, *args, log:, deadline: 60)
    ended = nil
    echo, = capture_io do
      $stdout.set_encoding(Encoding::BINARY)
      ended = Soak.run([RbConfig.ruby, "-e", script, *args], log:, deadline:)
    end
    [ended, echo.b]
  end

  def verdict(ended, target)
    Soak.fuzz_verdict(ended, target, Soak::Shell.new({}))
  end
end
