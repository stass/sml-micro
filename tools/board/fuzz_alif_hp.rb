#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The fuzz target of the Alif DevKit runner's readers: any bytes, read as
# the console before the start line, as a debugger process's output, as the
# host's list of probes, as an ELF, and as the configuration and the
# qualification record. It checks what they promise:
#
#   - the opening's decisions do not depend on how the bytes were split as
#     they arrived; it sends at most one line, the start line, and only on
#     the first ready line, which carries this load's token and the build,
#     with no line past the bound before it;
#   - a debugger's output reads clean only when, by this file's own look at
#     its lines, it holds one identification that passed, no refusal, no
#     word of a failed connect, and the end of the command file, and as a
#     check's only when it holds no load and no reset either; reads
#     unreachable only when it holds two refused attempts and no core; and
#     a process that failed never reads clean;
#   - each other reader returns a value of its form or refuses, and raises
#     nothing else.
#
#   ruby tools/board/fuzz_alif_hp.rb --time SECONDS --seed N --dir DIR
#
# Findings go to DIR/findings; one is committed by hand to the directory
# FINDINGS names, whose files the runner's host cases replay.

require_relative "alif_hp"
require_relative "fuzz_run_format"
require_relative "stand_in"

module AlifHpFuzz
  BUILD = "1234abcd"
  TOKEN = "0123456789abcdef"
  EXECUTION = "fedcba9876543210"
  LINE_BYTES = 64
  RUN_BYTES = 600
  NAMES = { release: "V10.14", firmware: "J-Link V12 compiled Dec 15 2026 09:51:07", serial: "852002742" }.freeze
  TRANSCRIPTS = File.join(__dir__, "transcripts")
  LOADED = File.binread(File.join(TRANSCRIPTS, "alif_hp_load.txt")).freeze
  CHECKED = File.binread(File.join(TRANSCRIPTS, "alif_hp_check.txt")).freeze
  FAILED = File.binread(File.join(TRANSCRIPTS, "alif_hp_failed_connect.txt")).freeze
  # What a process is read as: a load, and a check of 70 bytes.
  FORMS = [{}, { checked: 70 }].freeze
  RECORD = <<~TEXT
    release V10.14
    probe-firmware J-Link V12 compiled Dec 15 2026 09:51:07
    setup-file #{'0' * 64}
    failed-connect shown
    address shown
    check-before-write shown
    pulse shown
  TEXT
  FINDINGS = File.join(__dir__, "fuzz", "alif_hp")
  Broken = RunFuzz::Broken

  module_function

  def ready(token = TOKEN, build = BUILD) = "ready #{build} 00000001 0 #{token}\n"

  def seeds
    [ready, "\0\n#{ready}", ready("1" * 16) + ready, ready(TOKEN, "99999999"), "refused form\n#{ready}",
     LOADED, CHECKED, FAILED, RECORD, "    \"USB Serial Number\" = \"000852002742\"\n",
     "probe 852002742\nbridge usbmodem220\njlink /none\nqualification /none\n",
     StandIn.elf([[0, 0, 8, 8]], contents: ["\0" * 8], symbols: [[AlifHp::TOKEN_FIELD, 0, 8]])].map(&:b)
  end

  # opening and form: the parts read, replaced only by a test's seeded ones.
  def check(input, rng = Random.new(1), opening: AlifHp::Opening, reading: JLink::Reading)
    whole = open([input], opening)
    cuts = (0...input.bytesize).select { rng.rand(8).zero? }.first(200)
    split = open(([0] + cuts + [input.bytesize]).uniq.each_cons(2).map { input.byteslice(_1..._2) }, opening)
    raise Broken, "#{whole.inspect} whole, #{split.inspect} split" unless whole == split

    earned!(input, whole)
    debugger!(input, reading)
    files!(input)
  end

  def open(chunks, opening)
    opening = opening.new(build: BUILD, token: TOKEN, execution: EXECUTION, run_bytes: RUN_BYTES)
    split = Conversation::Lines.new(LINE_BYTES)
    sent = []
    chunks.each { |chunk| split.feed(chunk) { |text, long| sent << opening.take(text, long) } }
    [sent.compact, opening.reason, opening.started?]
  end

  def earned!(input, (sent, _, started))
    raise Broken, "started #{started}, sent #{sent.inspect}" unless sent.size == (started ? 1 : 0)
    return unless started
    raise Broken, "sent #{sent.first.inspect}" unless RunFormat.parse(sent.first.chomp)&.then { [_1.kind, _1.values[:execution]] } == [:start, EXECUTION]

    lines = input.b.lines
    at = lines.index { _1.match?(/\Aready [0-9a-f]{8} [0-9a-f]{8} [01] [0-9a-f]{16}\n\z/) } or raise Broken, "a start with no ready line"
    _, build, _, _, token = lines[at].split
    raise Broken, "a start on #{lines[at].inspect}" unless [build, token] == [BUILD, TOKEN]
    raise Broken, "a start past a bound" if lines[0..at].any? { _1.bytesize > LINE_BYTES } || lines[0..at].sum(&:bytesize) > RUN_BYTES
  end

  def outcome(output, status) = ToolRun::Outcome.new(argv: [], status:, timed_out: false, missing: false, output:, truncated: false)

  def debugger!(input, reading) = FORMS.each { |form| read!(input, reading, **NAMES, **form) }

  def read!(input, reading, **names)
    raise Broken, "a failed process read clean" if reading.of(outcome(input, 1), **names).clean?

    lines = input.b.lines.map(&:chomp)
    count = ->(line) { lines.count(line) }
    if reading.of(outcome(input, 0), **names).clean?
      wrong = lines.grep(/refused|failed|trying again|Error occurred/n)
      raise Broken, "clean over #{wrong.first.inspect}" unless wrong.empty?
      raise Broken, "clean without its parts" unless
        [count["hp_setup: identification passed"], count["J-Link>exit"], count["Script processing completed."]] == [1, 1, 1]
      raise Broken, "a clean check that wrote or reset" if names.key?(:checked) && lines.any? { _1.match?(/loadbin|\AReset|J-Link>r\z/n) }
    end
    return unless reading.of(outcome(input, 1), **names).unreachable?
    raise Broken, "unreachable without its parts" unless
      count["hp_setup: refused: the HP access port does not answer as expected"] == 2 && lines.none? { _1.include?("Core found") }
  end

  def files!(input)
    raise Broken, "attached? not a boolean" unless [true, false].include?(AlifHp.attached?(input, "852002742"))

    refusing { AlifHp.config(input) }
    refusing { AlifHp.qualification(input) }
    refusing do
      elf = ElfImage.new(input)
      elf.load_address(AlifHp::TOKEN_FIELD, 8)
      size = elf.loaded(AlifHp::ITCM).bytesize
      raise Broken, "an image of #{size} bytes" unless size == AlifHp::ITCM.size
    end
  end

  def refusing
    yield
  rescue BoardRun::Refusal, ElfImage::Malformed
    nil
  end
end

exit RunFuzz.campaign(ARGV, AlifHpFuzz, "fuzz_alif_hp.rb") if $PROGRAM_NAME == __FILE__
