#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The fuzz target of the run reader (run_format.rb): any bytes, read as
# what a board sent after the start line, under bounds lowered so that
# short inputs reach them. It checks what the reader promises of every
# reading:
#
#   - there is one, and how the bytes were split as they arrived does not
#     change it;
#   - a result rests on a block this file finds by its own reading of the
#     bytes: the first begin line after the start names the run's build and
#     execution, the first end line after it names the execution and holds
#     the CRC-32 of every byte from the begin line to its checksum's
#     digits, no ready line stands between them, and the result is the end
#     line's;
#   - every line it took, escaped, is printable ASCII.
#
# A broken promise is a finding.
#
#   ruby tools/board/fuzz_run_format.rb --time SECONDS --seed N --dir DIR
#
# runs mutations of the seed corpus, spec/run's cases as bytes, for
# SECONDS from seed N (a random seed when N is empty, printed so the run can
# be repeated), writes each finding into DIR/findings, and exits 1 if there
# was one. A finding is committed by hand to tools/board/fuzz/run_format/,
# whose files test_run_format.rb replays in the gate.

require "digest"
require "fileutils"
require "optparse"
require_relative "run_vectors"

module RunFuzz
  BUILD = "1234abcd"
  EXECUTION = "00112233445566ff"
  LIMITS = { line_bytes: 96, block_bytes: 400, run_bytes: 1200 }.freeze
  FINDINGS = File.join(__dir__, "fuzz", "run_format")

  class Broken < StandardError; end

  module_function

  # The seed corpus: every vector.
  def seeds = RunVectors.all.map(&:bytes).uniq

  def read(input, chunks)
    reader = RunFormat::Reader.new(build: BUILD, execution: EXECUTION, limits: LIMITS)
    chunks.each { |c| break if reader.feed(c) }
    [reader.finish, reader.lines]
  end

  # Raises Broken when a promise does not hold for input; rng splits it.
  def check(input, rng = Random.new(1))
    whole, lines = read(input, [input])
    cuts = (0...input.bytesize).select { rng.rand(8).zero? }
    pieces = ([0] + cuts + [input.bytesize]).uniq.each_cons(2).map { input.byteslice(_1..._2) }
    split, = read(input, pieces)
    raise Broken, "#{whole.inspect} whole, #{split.inspect} split" unless whole == split
    raise Broken, "no reading" if whole.nil?

    lines.each do |line|
      raise Broken, "escaped line #{line.escaped.inspect}" unless line.escaped.match?(/\A[\x20-\x7e]*\z/)
    end
    earned!(input, whole) if whole.result?
  end

  def earned!(input, reading)
    lines = input.b.lines
    open = lines.index { _1.match?(/\Abegin [0-9a-f]{8} [0-9a-f]{16} [0-9a-f]{8}\n\z/) } or
      raise Broken, "a result with no begin line"
    _, build, execution = lines[open].split
    raise Broken, "a result of build #{build}" unless build == BUILD
    raise Broken, "a result of execution #{execution}" unless execution == EXECUTION

    pattern = /\Aend ([0-9a-f]{16}) ([a-z]+) ([0-9a-f]{8}) ([0-9a-f]{8})\n\z/
    close = (open + 1...lines.size).find { lines[_1].match?(pattern) } or
      raise Broken, "a result with no end line"
    _, ended, word, _status, crc = lines[close].match(pattern).to_a
    raise Broken, "an end line of execution #{ended}" unless ended == EXECUTION
    raise Broken, "#{reading.outcome} from an end line saying #{word}" unless reading.outcome.to_s == word
    raise Broken, "a ready line inside the block" if lines[open...close].any? { _1.start_with?("ready ") }

    covered = lines[open...close].join + lines[close].byteslice(0, lines[close].bytesize - 9)
    raise Broken, "a result whose checksum is not the block's" unless format("%08x", Zlib.crc32(covered)) == crc
  end

  BYTES = ["\n", " ", "0", "f", "\x00", "\x1b", "\x7f", "\xff", "begin ", "end ", "ready ", "\r"].map(&:b).freeze

  def mutate(input, rng, corpus)
    bytes = input.b.dup
    rng.rand(1..4).times do
      at = bytes.empty? ? 0 : rng.rand(bytes.bytesize)
      case rng.rand(7)
      when 0 then bytes.setbyte(at, rng.rand(256)) unless bytes.empty?
      when 1 then bytes.insert(at, BYTES.sample(random: rng))
      when 2 then bytes.slice!(at, rng.rand(1..8))
      when 3 then bytes = bytes.byteslice(0, at)
      when 4 then bytes << corpus.sample(random: rng)
      when 5
        lines = bytes.lines
        lines.insert(rng.rand(lines.size + 1), lines.sample(random: rng) || "")
        bytes = lines.join.b
      else
        lines = bytes.lines.shuffle(random: rng)
        bytes = lines.join.b
      end
    end
    bytes
  end

  def write_finding(dir, input)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "#{Digest::SHA256.hexdigest(input)[0, 16]}.bin")
    File.binwrite(path, input)
    path
  end

  # A campaign of target (its seeds and check) from a command line: each
  # finding is kept in DIR/findings. Returns the exit status.
  def campaign(argv, target, program)
    time = nil
    seed = nil
    dir = nil
    OptionParser.new do |o|
      o.on("--time SECONDS", Integer) { time = _1 }
      o.on("--seed N", String) { seed = _1 }
      o.on("--dir DIR", String) { dir = _1 }
    end.parse!(argv)
    abort "#{program}: --time and --dir are required" unless time && dir

    seed = seed.to_s.empty? ? Random.new_seed % (2**32) : Integer(seed, 10)
    rng = Random.new(seed)
    corpus = target.seeds
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + time
    runs = 0
    found = 0
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      input = mutate(corpus.sample(random: rng), rng, corpus)
      begin
        target.check(input, Random.new(runs))
      rescue StandardError => e
        found += 1
        warn "#{program}: #{e.class}: #{e.message}; kept as #{write_finding(File.join(dir, 'findings'), input)}"
      end
      runs += 1
    end
    puts "#{program}: seed #{seed}, #{runs} inputs, #{found} findings"
    found.zero? ? 0 : 1
  end
end

exit RunFuzz.campaign(ARGV, RunFuzz, "fuzz_run_format.rb") if $PROGRAM_NAME == __FILE__
