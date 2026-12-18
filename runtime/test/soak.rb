# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The soak run of make soak (docs/implementation-plan.md section 2), in two
# parts driven by one seed:
#
#   fuzz       each fuzz target (--fuzz NAME:FUZZER:SEEDS) under libFuzzer
#              for SOAK_TIME seconds, from its seed corpus, written afresh
#              into DIR/NAME/seeds, and the corpus earlier runs grew
#              (DIR/NAME/corpus);
#              libFuzzer writes each finding into DIR/NAME/findings
#   schedules  test_schedules over SOAK_SEEDS seeds from the seed on, where
#              the gate runs seeds 1 to 2,000
#
# The seed is SOAK_SEED, or a random one when it is empty; it is printed
# first, with the make command that reruns it.  The schedules part reruns
# exactly; the fuzz part from the same seed and corpus, but how far a timed
# run gets varies.
#
# A part passes only when it ran to its end and reported nothing: a finding,
# a failure, a nonzero status, a missing summary and a run cut short at its
# deadline each fail it, and the run exits 1 when either part failed.  Each
# finding is printed with the commands that replay and minimize it, under
# the sanitizer options it was found under; a minimized finding is committed
# by hand to runtime/test/fuzz/NAME/, which the gate replays.
#
# CMake (test/CMakeLists.txt, target soak) starts this file with the
# sanitizer options of the tests in the environment, the three programs and
# DIR as options, and make soak's SOAK_TIME, SOAK_SEEDS and SOAK_SEED in the
# environment.  Two runs at once in one DIR share its corpus and seeds, and
# are not supported.
require "fileutils"
require "open3"
require "optparse"
require "shellwords"

module Soak
  Error = Class.new(StandardError)

  # The bounds of a run, from the environment.
  Settings = Data.define(:time, :count, :seed)

  # The programs and the directory of a run.
  Paths = Data.define(:targets, :schedules, :dir)

  # A fuzz target: its name (the directory of its committed findings under
  # runtime/test/fuzz/), its libFuzzer binary, its seed writer, and the
  # directory of its run under the run's.
  Target = Data.define(:name, :fuzzer, :seeds, :dir) do
    def seed_dir = File.join(dir, "seeds")
    def corpus_dir = File.join(dir, "corpus")
    def findings_dir = File.join(dir, "findings")
  end

  # A command line for the reader to paste, with the sanitizer options of
  # the run, and any variables also given, in front.
  Shell = Data.define(:env) do
    def command(*argv, also: {})
      env.merge(also)
         .map { |name, value| "#{name}=#{Shellwords.escape(value)}" }
         .push(Shellwords.join(argv))
         .join(" ")
    end
  end

  # How a program ended: its status (nil when it was killed at its
  # deadline) and every line it wrote, as bytes.
  Ended = Data.define(:status, :lines)

  # A part's verdict and the lines that report it.
  Verdict = Data.define(:passed, :report)

  SANITIZER_OPTIONS = %w[ASAN_OPTIONS UBSAN_OPTIONS].freeze

  # libFuzzer's limit on one input, in seconds, far above what an input
  # of any target takes: the container target reads at most 4 KiB once;
  # the admission target makes at most SMLM_FUZZ_MAX_CALLS calls of at most
  # SMLM_FUZZ_MAX_QUANTUM fuel, and support.h's watchdog aborts a call that
  # runs a second.  An input past it is a timeout finding.
  INPUT_TIMEOUT = 10

  # How long a part may run past its own bound before it is killed and
  # reported cut short: libFuzzer reads the corpus before its timed run and
  # prints its summary after it.
  FUZZ_GRACE = 120

  # A deadline for the schedules part: seeds at a rate far below the
  # fuzzing build's (above 500 a second on a development host), plus a
  # margin.
  SCHEDULE_SEEDS_PER_SECOND = 50
  SCHEDULE_GRACE = 60

  # How long a program killed at its deadline has to end after SIGTERM
  # before SIGKILL.
  TERM_GRACE = 10

  # The largest SOAK_TIME: libFuzzer reads -max_total_time as an int.
  LONGEST_TIME = 2**31 - 1

  # The seeds test_schedules takes start at 1 and stay below 2^32.
  LARGEST_SEED = 2**32 - 1

  module_function

  def main(argv, env)
    $stdout.sync = true
    paths = parse_paths(argv)
    settings = parse_settings(env)
    shell = Shell.new(env.to_h.slice(*SANITIZER_OPTIONS))
    puts "make soak: seed #{settings.seed}; rerun with make soak " \
         "SOAK_SEED=#{settings.seed} SOAK_TIME=#{settings.time} " \
         "SOAK_SEEDS=#{settings.count}"
    verdicts = [*paths.targets.map { fuzz(_1, settings, shell) },
                schedules(paths, settings, shell)]
    puts "", "make soak: summary"
    verdicts.each { |verdict| puts verdict.report }
    verdicts.all?(&:passed) ? 0 : 1
  rescue Error => e
    warn "make soak: #{e.message}"
    2
  end

  def parse_paths(argv)
    names = %i[schedules dir]
    options = {}
    fuzz = []
    OptionParser.new do |parser|
      names.each { |name| parser.on("--#{name} PATH") { options[name] = _1 } }
      parser.on("--fuzz NAME:FUZZER:SEEDS") { fuzz << _1.split(":", 3) }
    end.parse!(argv.dup)
    missing = names - options.keys
    raise Error, "soak.rb needs --#{missing.join(', --')}" if missing.any?
    raise Error, "soak.rb needs --fuzz" if fuzz.empty?
    if (bad = fuzz.find { _1.size != 3 || _1.any?(&:empty?) })
      raise Error, "--fuzz #{bad.join(':')} is not NAME:FUZZER:SEEDS"
    end

    targets = fuzz.map do |name, fuzzer, seeds|
      Target.new(name:, fuzzer:, seeds:, dir: File.join(options[:dir], name))
    end
    Paths.new(targets:, **options)
  end

  # SOAK_TIME: from 1 (libFuzzer reads 0 as no limit) to LONGEST_TIME;
  # SOAK_SEEDS: from 1; SOAK_SEED: empty, or a seed from 1 whose range of
  # SOAK_SEEDS seeds ends at LARGEST_SEED at most.
  def parse_settings(env)
    time = positive(env, "SOAK_TIME")
    raise Error, "SOAK_TIME is above #{LONGEST_TIME}" if time > LONGEST_TIME

    count = positive(env, "SOAK_SEEDS")
    raise Error, "SOAK_SEEDS is above #{LARGEST_SEED}" if count > LARGEST_SEED

    seed = env.fetch("SOAK_SEED", "").then do |text|
      if text.empty? then Random.rand(1..(LARGEST_SEED - count + 1))
      else number(text, "SOAK_SEED")
      end
    end
    raise Error, "SOAK_SEED is 0; the seeds start at 1" if seed.zero?
    if seed + count - 1 > LARGEST_SEED
      raise Error, "SOAK_SEED plus SOAK_SEEDS passes #{LARGEST_SEED}, " \
                   "the last seed test_schedules takes"
    end

    Settings.new(time:, count:, seed:)
  end

  def positive(env, name)
    text = env.fetch(name) do
      raise Error, "#{name} is not set (make soak sets it)"
    end
    value = number(text, name)
    raise Error, "#{name} is 0; it must be at least 1" if value.zero?

    value
  end

  def number(text, name)
    unless text.match?(/\A\d{1,10}\z/)
      raise Error, "#{name} is not a decimal number: #{text.inspect}"
    end

    Integer(text, 10)
  end

  # The fuzz part of one target: its seeds written afresh, then one
  # libFuzzer run.
  def fuzz(target, settings, shell)
    FileUtils.rm_rf(target.seed_dir)
    [target.seed_dir, target.corpus_dir, target.findings_dir]
      .each { FileUtils.mkdir_p(_1) }
    seeded = run([target.seeds, target.seed_dir], deadline: FUZZ_GRACE)
    unless seeded.status&.success?
      return Verdict.new(false, "fuzz #{target.name}: FAILED, the seed " \
                                "writer #{describe(seeded)}")
    end

    puts "fuzz #{target.name}: " \
         "#{Dir.children(target.seed_dir).size} seeds in " \
         "#{target.seed_dir}"
    ended = run([target.fuzzer, "-seed=#{settings.seed}",
                 "-max_total_time=#{settings.time}",
                 "-timeout=#{INPUT_TIMEOUT}", "-print_final_stats=1",
                 "-artifact_prefix=#{target.findings_dir}/",
                 target.corpus_dir, target.seed_dir],
                deadline: settings.time + FUZZ_GRACE)
    fuzz_verdict(ended, target, shell)
  end

  # The verdict of a libFuzzer run, from how it ended and what it wrote.
  def fuzz_verdict(ended, target, shell)
    findings = ended.lines.filter_map { _1[/Test unit written to (\S+)/, 1] }
    done = ended.lines.filter_map { _1.match(/\ADone (\d+) runs in (\d+) s/) }
                .last
    part = "fuzz #{target.name}"
    if findings.any?
      reports = findings.flat_map { finding_report(_1, target, shell) }
      Verdict.new(false, ["#{part}: FAILED, #{findings.size} finding(s)",
                          *reports])
    elsif !ended.status&.success?
      Verdict.new(false, "#{part}: FAILED, libFuzzer #{describe(ended)} " \
                         "without writing a finding; see its output above")
    elsif done.nil?
      Verdict.new(false, "#{part}: FAILED, libFuzzer ended without its " \
                         "summary line; no verdict")
    else
      edges = ended.lines.filter_map { _1[/\bcov: (\d+)/, 1] }.last || "unknown"
      Verdict.new(true, "#{part}: passed, #{done[1]} inputs in #{done[2]} s, " \
                        "#{edges} edges covered, " \
                        "#{Dir.children(target.corpus_dir).size} inputs in " \
                        "#{target.corpus_dir}")
    end
  end

  def finding_report(finding, target, shell)
    minimized = "#{finding}.min"
    ["  #{finding}",
     "    replay:   #{shell.command(target.fuzzer, finding)}",
     "    minimize: #{shell.command(target.fuzzer, '-minimize_crash=1',
                                    '-runs=100000',
                                    "-exact_artifact_path=#{minimized}",
                                    finding)}",
     "    commit the minimized input under " \
     "runtime/test/fuzz/#{target.name}/ with its fix"]
  end

  # The schedules part: every case of test_schedules, its random ones over
  # the run's seeds.
  def schedules(paths, settings, shell)
    last = settings.seed + settings.count - 1
    puts "", "schedules: seeds #{settings.seed} to #{last}"
    ended = run([paths.schedules],
                env: { "SMLM_SEED" => "#{settings.seed}-#{last}" },
                deadline: settings.count / SCHEDULE_SEEDS_PER_SECOND +
                          SCHEDULE_GRACE)
    if ended.status&.success?
      Verdict.new(true, "schedules: passed, seeds #{settings.seed} to #{last}")
    else
      rerun = shell.command(paths.schedules, also: { "SMLM_SEED" => "SEED" })
      Verdict.new(false, ["schedules: FAILED, test_schedules " \
                          "#{describe(ended)}; a failing seed is named " \
                          "above; rerun it as SEED with",
                          "    #{rerun}"])
    end
  end

  def describe(ended)
    status = ended.status
    if status.nil? then "was cut short at its deadline"
    elsif status.signaled? then "was killed by signal #{status.termsig}"
    else "exited with status #{status.exitstatus}"
    end
  end

  # Runs argv, never through a shell, echoing its output as it comes, and
  # kills it once deadline seconds have passed.  The output is read as
  # bytes, so no byte a program writes can stop the run.
  def run(argv, deadline:, env: {})
    puts "$ #{Shellwords.join(argv)}"
    lines = []
    cut_short = false
    program = [argv.first, argv.first]
    Open3.popen2e(env, program, *argv.drop(1)) do |stdin, output, waiter|
      stdin.close
      output.binmode
      killer = Thread.new do
        sleep(deadline)
        if waiter.alive?
          cut_short = true
          kill(waiter.pid)
        end
      end
      output.each_line do |line|
        print line
        lines << line.chomp
      end
      status = waiter.value
      killer.kill
      Ended.new(cut_short ? nil : status, lines.freeze)
    end
  end

  def kill(pid)
    Process.kill("TERM", pid)
    sleep(TERM_GRACE)
    Process.kill("KILL", pid)
  rescue Errno::ESRCH
    nil
  end
end

exit(Soak.main(ARGV, ENV)) if $PROGRAM_NAME == __FILE__
