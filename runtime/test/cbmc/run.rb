# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The bounded checks of make check-cbmc: each harness of
# this directory under CBMC, which must verify it, and each seeded fault,
# which must make CBMC report the property it breaks.
#
#   ruby runtime/test/cbmc/run.rb DIR
#
# CBMC is cbmc in PATH or $CBMC.  A release older than MIN_VERSION is
# refused.  The checks run at once, each one CBMC process with its output
# in DIR/<name>.log.  A run's limit is in seconds of processor time, so a
# loaded host fails no check; one that STALLED times as long on the clock has
# not ended is killed.  Either fails, and an interrupted runner kills every run
# it started.  Exits 1 when any check
# failed, 2 when none could run.
require "fileutils"

module CbmcChecks
  Error = Class.new(StandardError)

  # 6.6.0 is the first release whose front end reads C23 (--c23), which the
  # runtime's sources need: CBMC's CHANGELOG, section "CBMC 6.6.0", "This
  # release adds C17 and C23 support to our C front-end" (the CHANGELOG
  # shipped with 6.11.0, SHA-256
  # 72c6b3ecc307abcde0c2eadca752696c20d378a3362b7bd667b173944468098e).
  MIN_VERSION = Gem::Version.new("6.6.0")

  HERE = __dir__
  SRC = File.expand_path("../../src", HERE)
  INCLUDE = File.expand_path("../../include", HERE)

  # The checks CBMC applies to every harness besides its defaults (bounds,
  # pointers, division by zero, signed overflow, shifts): unsigned
  # arithmetic that wraps is the failure these harnesses exist to catch.
  # --unwinding-assertions makes a loop that needs more than the harness's
  # unwind fail the check instead of cutting it short.
  FLAGS = %w[--c23 --unsigned-overflow-check --unwinding-assertions].freeze

  # A harness, its loop bound, and its limit in seconds; a seeded fault
  # adds the -D that plants it and the property CBMC must find broken, as
  # CBMC names it in its FAILURE line.
  Check = Data.define(:name, :source, :unwind, :limit, :seed, :breaks)
  # Limits of a run that has not ended on the clock.
  STALLED = 6

  def self.harness(name)
    Check.new(name: name, source: "#{name}.c", unwind: 4, limit: 600,
              seed: nil, breaks: nil)
  end

  def self.seed(harness, name, macro, breaks)
    Check.new(name: "#{harness}.#{name}", source: "#{harness}.c", unwind: 4,
              limit: 600, seed: macro, breaks: breaks)
  end

  CHECKS = [
    harness("sched_books"),
    # init accepts a Q x SMLM_SCHED_WEIGHT_MAX + MAXSTEP past 2^32, so a
    # round's refill wraps.
    seed("sched_books", "seed_no_bound", "SMLM_SCHED_SEED_NO_BOUND",
         "arithmetic overflow on unsigned + in " \
         "a->deficit + s->config.quantum * a->weight"),
    # The service turn is offered Q whatever its allowance, which wraps it.
    seed("sched_books", "seed_service_uncapped",
         "SMLM_SCHED_SEED_SERVICE_UNCAPPED",
         "arithmetic overflow on unsigned - in svc->allowance - credit"),
    # The hand-out ignores the turn's credit.
    seed("sched_books", "seed_beyond_credit", "SMLM_SCHED_SEED_BEYOND_CREDIT",
         "a hand-out is 1 or more, within what is left and a turn's credit"),
    # A worker that becomes ready is left out of the count of all the rotations.
    seed("sched_books", "seed_wake_uncounted", "SMLM_SCHED_SEED_WAKE_UNCOUNTED",
         "an observation and a plan keep the state well formed and the books " \
         "bounded"),
    harness("period"),
    # The first value past a period counts as in it.
    seed("period", "seed_end_late", "SMLM_PERIOD_SEED_END_LATE",
         "the current period holds the reading"),
    harness("ring_indices"),
    # The full test is off by one: a ring holding capacity records has room.
    seed("ring_indices", "seed_full_late", "SMLM_RING_SEED_FULL_LATE",
         "a full ring is not read as empty nor an empty one as full"),
    # The slot is index & capacity, not index & (capacity - 1).
    seed("ring_indices", "seed_mask_capacity", "SMLM_RING_SEED_MASK_CAPACITY",
         "the slot an index names is in the ring")
  ].freeze

  # A check under way: its process, log, and when it started.
  Run = Struct.new(:check, :pid, :log, :started, :status, :signal, :took)

  module_function

  def cbmc = ENV.fetch("CBMC", "cbmc")

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def check_version
    out = IO.popen([cbmc, "--version"], err: [:child, :out], &:read)
    version = out[/\A(\d+\.\d+\.\d+)/, 1]
    unless version
      raise Error, "#{cbmc} --version: no version in #{out.inspect}"
    end
    return if Gem::Version.new(version) >= MIN_VERSION

    raise Error, "#{cbmc} is #{version}; CBMC #{MIN_VERSION} or later is needed"
  rescue SystemCallError => e
    raise Error, "#{cbmc}: #{e.message}; install CBMC #{MIN_VERSION} or " \
                 "later, or set CBMC="
  end

  def start(check, dir)
    log = File.join(dir, "#{check.name}.log")
    argv = [cbmc, *FLAGS, "--unwind", check.unwind.to_s, "-I", SRC,
            "-I", INCLUDE, File.join(HERE, check.source)]
    argv += ["-D", check.seed] if check.seed
    pid = Process.spawn(*argv, in: File::NULL, out: log, err: [:child, :out],
                               pgroup: true, rlimit_cpu: check.limit)
    Run.new(check, pid, log, now, nil, nil)
  end

  # Waits for every run, killing one that has stalled (status nil).
  def wait_all(runs)
    pending = runs.dup
    until pending.empty?
      pending.reject! do |run|
        _, status = Process.wait2(run.pid, Process::WNOHANG)
        if status
          run.status = status.exitstatus
          run.signal = status.termsig
        elsif now - run.started > run.check.limit * STALLED
          kill(run)
        else
          next false
        end
        run.took = now - run.started
        true
      end
      sleep 0.2 unless pending.empty?
    end
  end

  def kill(run)
    Process.kill("KILL", -run.pid)
    Process.wait(run.pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  # A harness passes when CBMC verified it; a seed when CBMC failed it on
  # the property the seed breaks.
  def verdict(run)
    check = run.check
    if run.signal == Signal.list["XCPU"]
      return "past its limit of #{check.limit} s of processor time"
    end
    return "ended by signal #{run.signal}" if run.signal
    return "not ended after #{check.limit * STALLED} s" if run.status.nil?

    text = File.read(run.log)
    if check.seed.nil?
      return nil if run.status.zero? && text.include?("VERIFICATION SUCCESSFUL")

      return "not verified (status #{run.status})"
    end
    failed = text.lines.grep(/: FAILURE$/)
    caught = failed.any? { |line| line.include?(check.breaks) }
    return nil if run.status == 10 && caught

    "the seed did not break #{check.breaks.inspect} (status #{run.status})"
  end

  def main(argv)
    raise Error, "usage: run.rb DIR" unless argv.size == 1

    dir = argv.first
    FileUtils.mkdir_p(dir)
    check_version
    runs = []
    # A wrapper's deadline sends TERM (or HUP); raise, so ensure kills the
    # runs, each in its own process group.
    %w[TERM HUP].each { |name| trap(name) { raise Interrupt } }
    begin
      CHECKS.each { |check| runs << start(check, dir) }
      wait_all(runs)
    ensure
      runs.each { |run| kill(run) if run.status.nil? && run.took.nil? }
    end
    failures = runs.count do |run|
      problem = verdict(run)
      puts format("%-4s %s (%.0f s)%s", problem ? "FAIL" : "ok",
                  run.check.name, run.took,
                  problem ? ": #{problem}; see #{run.log}" : "")
      problem
    end
    exit(failures.zero? ? 0 : 1)
  rescue Error => e
    warn "run.rb: #{e.message}"
    exit 2
  end
end

CbmcChecks.main(ARGV) if $PROGRAM_NAME == __FILE__
