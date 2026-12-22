#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The fuzz target of the nRF54L15 runner's readers of board output: any
# bytes, read as the console before the start line (Nrf54l15::Opening over
# Conversation::Lines, bounds lowered so that short inputs reach them) and as
# probe-rs's output (ProbeRs). It checks what they promise:
#
#   - the opening's decisions (the lines it sends and its reason) do not
#     depend on how the bytes were split as they arrived;
#   - it sends at most one reset line and at most one start line, the
#     reset line first;
#   - a start line rests on what this file finds by its own reading of
#     the lines: a ready line of the build, an acknowledgment of the reset
#     value after it, and as the first ready line after that one of the
#     build reporting a soft reset alone and no watchdog, with no refused
#     line after the reset line (one before it is an earlier boot's) and
#     no line past the bound before it;
#   - each probe-rs reader returns a value of its form or nothing, and
#     never raises.
#
#   ruby tools/board/fuzz_nrf54l15.rb --time SECONDS --seed N --dir DIR
#
# as fuzz_run_format.rb: findings go to DIR/findings, and one is committed
# by hand to tools/board/fuzz/nrf54l15/, whose files test_nrf54l15.rb
# replays in the gate.

require "optparse"
require_relative "fuzz_run_format"
require_relative "nrf54l15"

module Nrf54l15Fuzz
  BUILD = "1234abcd"
  RESET_VALUE = "0123456789abcdef"
  EXECUTION = "fedcba9876543210"
  NO_TOKEN = RunFormat::TOKEN_PLACEHOLDER
  LINE_BYTES = 64
  RUN_BYTES = 600
  FINDINGS = File.join(__dir__, "fuzz", "nrf54l15")
  Broken = RunFuzz::Broken

  module_function

  def ready(reasons, watchdog = 0, build = BUILD, token = NO_TOKEN) = "ready #{build} #{reasons} #{watchdog} #{token}\n"

  def seeds
    ack = "ack #{RESET_VALUE}\n"
    [ready("00000001") + ack + ready("00000040"),
     ready("00000040") + ready("00000040") + ack + ready("00000040"),
     ready("00000040", 1) + ack + ready("00000040", 1) + ready("00000004"),
     ready("00000040") + ack + ready("00000080"),
     ready("00000040", 0, "99999999") + ready("00000040") + "ack 1111111111111111\n" + ack + ready("00000040"),
     ready("00000040") + "refused form\n",
     "probe-rs 0.32.0 (git commit: crates.io)\n",
     "[1]: J-Link -- 1366:1069:001057752740 (J-Link)\n",
     "00ffc304: d17205cd fd39d464\n",
     "Verification successful\n",
     "Verification failed: contents do not match\n"].map(&:b)
  end

  # opening: the class read, replaced only by a test's seeded one.
  def open(chunks, opening)
    opening = opening.new(build: BUILD, reset_value: RESET_VALUE, execution: EXECUTION, run_bytes: RUN_BYTES)
    split = Conversation::Lines.new(LINE_BYTES)
    sent = []
    taken = 0
    chunks.each do |chunk|
      split.feed(chunk) do |text, long|
        line = opening.take(text, long)
        sent << [line, taken] if line
        taken += 1
      end
    end
    [sent, opening.reason, opening.started?]
  end

  def check(input, rng = Random.new(1), opening: Nrf54l15::Opening)
    whole = open([input], opening)
    cuts = (0...input.bytesize).select { rng.rand(8).zero? }
    pieces = ([0] + cuts + [input.bytesize]).uniq.each_cons(2).map { input.byteslice(_1..._2) }
    split = open(pieces, opening)
    raise Broken, "#{whole.inspect} whole, #{split.inspect} split" unless whole == split

    sent, _, started = whole
    kinds = sent.map { RunFormat.parse(_1[0].delete_suffix("\n"))&.kind }
    raise Broken, "sent #{kinds.inspect}" unless [[], [:reset], %i[reset start]].include?(kinds)
    raise Broken, "started without a start line" unless started == (kinds.size == 2)

    earned!(input, sent[0][1], sent[1][1]) if started
    probe_rs!(input)
  end

  # reset_at, start_at: the indexes of the lines on which the opening sent
  # the reset line and the start line.
  def earned!(input, reset_at, start_at)
    lines = input.b.lines
    at = lines.index { _1 == ready_of(_1) && _1.split[1] == BUILD } or raise Broken, "a start with no ready line"
    raise Broken, "a reset line sent on line #{reset_at}, not #{at}" unless reset_at == at

    ack = (at + 1...lines.size).find { lines[_1] == "ack #{RESET_VALUE}\n" } or raise Broken, "a start with no ack"
    after = (ack + 1...lines.size).find { ready_of(lines[_1]) } or raise Broken, "a start with no ready line after the ack"
    raise Broken, "a start line sent on line #{start_at}, not #{after}" unless start_at == after
    # This runner loads no token, so the ready line's token decides nothing.
    raise Broken, "a start after #{lines[after].inspect}" unless lines[after] == ready("00000040", 0, BUILD, lines[after].split[4])

    before = lines[0..after]
    refusals = lines[at..after].count { _1.match?(/\Arefused (checksum|form|watchdog)\n\z/) }
    raise Broken, "a start after a refused line" if refusals.positive?
    raise Broken, "a start after a line past the bound" if before.any? { _1.bytesize > LINE_BYTES }
    raise Broken, "a start past the run's bound" if before.sum(&:bytesize) > RUN_BYTES
  end

  def ready_of(line) = line.match?(/\Aready [0-9a-f]{8} [0-9a-f]{8} [01] [0-9a-f]{16}\n\z/) ? line : nil

  def probe_rs!(input)
    version = ProbeRs.version(input)
    raise Broken, "version #{version.inspect}" unless version.nil? || (version.size == 3 && version.all?(Integer))

    words = ProbeRs.words(input, Nrf54l15::DEVICE_ID, 2)
    raise Broken, "words #{words.inspect}" unless words.nil? || (words.size == 2 && words.all? { _1.match?(/\A[0-9a-f]{8}\z/) })

    verdict = ProbeRs.verify_verdict(input)
    raise Broken, "verdict #{verdict.inspect}" unless %i[match mismatch none].include?(verdict)
    raise Broken, "listed? not a boolean" unless [true, false].include?(ProbeRs.listed?(input, "1366:1069:001057752740"))
  end

  def main(argv)
    time = nil
    seed = nil
    dir = nil
    OptionParser.new do |o|
      o.on("--time SECONDS", Integer) { time = _1 }
      o.on("--seed N", String) { seed = _1 }
      o.on("--dir DIR", String) { dir = _1 }
    end.parse!(argv)
    abort "fuzz_nrf54l15.rb: --time and --dir are required" unless time && dir

    seed = seed.to_s.empty? ? Random.new_seed % (2**32) : Integer(seed, 10)
    rng = Random.new(seed)
    corpus = seeds
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + time
    runs = 0
    found = 0
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      input = RunFuzz.mutate(corpus.sample(random: rng), rng, corpus)
      begin
        check(input, Random.new(runs))
      rescue StandardError => e
        found += 1
        warn "fuzz_nrf54l15.rb: #{e.class}: #{e.message}; kept as #{RunFuzz.write_finding(File.join(dir, 'findings'), input)}"
      end
      runs += 1
    end
    puts "fuzz_nrf54l15.rb: seed #{seed}, #{runs} inputs, #{found} findings"
    found.zero? ? 0 : 1
  end
end

exit Nrf54l15Fuzz.main(ARGV) if $PROGRAM_NAME == __FILE__
