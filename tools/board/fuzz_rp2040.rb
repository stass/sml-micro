#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The fuzz target of what the RP2040's runner reads besides the run's block:
# the console before its start line (Rp2040::Opening) and the host tools'
# output and the record in SRAM (rp2040_host.rb). It promises, for any bytes:
#
#   - a console gives the same start line, or the same reason for none, cut
#     in any pieces;
#   - a start line rests on what this file finds by its own reading: the
#     first ready line names the build, with no refused line and no line past
#     the bound before it;
#   - each reader of the host returns a value of its form or nothing, and
#     never raises, and a device it counts stands in the text.
#
#   ruby tools/board/fuzz_rp2040.rb --time SECONDS --seed N --dir DIR
#
# as fuzz_run_format.rb: findings go to DIR/findings, and one is committed
# by hand to tools/board/fuzz/rp2040/, whose files test_rp2040.rb replays in
# the gate.

require_relative "fuzz_run_format"
require_relative "rp2040"

module Rp2040Fuzz
  BUILD = "1234abcd"
  EXECUTION = "fedcba9876543210"
  LINE_BYTES = 64
  RUN_BYTES = 600
  FINDINGS = File.join(__dir__, "fuzz", "rp2040")
  Broken = RunFuzz::Broken

  module_function

  def ready(build = BUILD) = "ready #{build} 00000001 0 #{RunFormat::TOKEN_PLACEHOLDER}\n"

  def device(product, vendor: 11_914, session: 7, location: 34_603_008)
    "+-o RP2 Boot@02100000  <class IOUSBHostDevice>\n    {\n      \"sessionID\" = #{session}\n" \
      "      \"idProduct\" = #{product}\n      \"idVendor\" = #{vendor}\n      \"locationID\" = #{location}\n    }\n    \n"
  end

  def seeds
    [ready, "x\n#{ready}", ready("99999999") + ready, "refused form\n#{ready}", "#{'x' * 70}\n#{ready}",
     device(3), device(3) + device(10), device(3) + device(10, location: 1), device(5, vendor: 1452),
     "#{device(10)}  | \"IOCalloutDevice\" = \"/dev/cu.usbmodem21101\"\n",
     "picotool v2.3.1 (Darwin)\n", [0x534D_5701, 1, 1, 2, 3, 0x534D_5742, 2, 0, 0, 0].pack("V*")].map(&:b)
  end

  # opening: the class read, replaced only by a test's seeded one.
  def open(chunks, opening)
    opening = opening.new(build: BUILD, execution: EXECUTION, run_bytes: RUN_BYTES)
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

  def check(input, rng = Random.new(1), opening: Rp2040::Opening)
    whole = open([input], opening)
    cuts = (0...input.bytesize).select { rng.rand(8).zero? }
    pieces = ([0] + cuts + [input.bytesize]).uniq.each_cons(2).map { input.byteslice(_1..._2) }
    split = open(pieces, opening)
    raise Broken, "#{whole.inspect} whole, #{split.inspect} split" unless whole == split

    sent, _, started = whole
    raise Broken, "started without a start line" unless started == (sent.size == 1)
    raise Broken, "sent #{sent.size} lines" if sent.size > 1

    earned!(input, sent[0][1]) if started
    host!(input)
  end

  def earned!(input, start_at)
    before = input.b.lines[0..start_at]
    raise Broken, "a start on #{before.last.inspect}" unless
      before.last.match?(/\Aready #{BUILD} [0-9a-f]{8} [01] [0-9a-f]{16}\n\z/)
    raise Broken, "a start after another ready line" if before[0...-1].any?(/\Aready [0-9a-f]{8} [0-9a-f]{8} [01] [0-9a-f]{16}\n\z/)
    raise Broken, "a start after a refused line" if before.any?(/\Arefused (checksum|form|watchdog)\n\z/)
    raise Broken, "a start after a line past the bound" if before.any? { _1.bytesize > LINE_BYTES }
    raise Broken, "a start past the run's bound" if before.sum(&:bytesize) > RUN_BYTES
  end

  def host!(input)
    outcome = ToolRun::Outcome.new(argv: [], status: 0, timed_out: false, missing: false, output: input, truncated: false)
    found = Rp2040Host.devices(outcome)
    raise Broken, "devices #{found.inspect}" unless found.nil? || found.size <= input.scan(/"idVendor" = 11914$/n).size

    path = Rp2040Host.console(outcome)
    raise Broken, "console #{path.inspect}" unless path.nil? || path.match?(%r{\A/dev/cu\.[A-Za-z0-9._-]+\z})
    raise Broken, "version_fits? not a boolean" unless [true, false].include?(Rp2040Host.version_fits?(input))

    witness = Rp2040Host.witness(input)
    raise Broken, "a record of #{input.bytesize} bytes" unless witness.nil? || input.bytesize == Rp2040Host::WITNESS_BYTES
  end
end

exit RunFuzz.campaign(ARGV, Rp2040Fuzz, "fuzz_rp2040.rb") if $PROGRAM_NAME == __FILE__
