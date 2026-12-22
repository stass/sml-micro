# frozen_string_literal: true

# Tests of the run reader and writers (run_format.rb) and the funnel for
# target output (target_text.rb):
#
#   ruby tools/board/test_run_format.rb
#
# The reader reads every vector of spec/run's cases to the model's reading,
# whole and a byte at a time; the writers' lines parse back to their
# values; each way to break a line, applied to a line of every kind, makes
# no line; the console's integrity cases give no result and display
# escaped; two seeded readers, one that skips the checksum and one that
# skips the execution, are caught; and the fuzz target's promises hold
# over its seeds and the committed findings.

require "minitest/autorun"
require_relative "fuzz_run_format"

class TestRunFormat < Minitest::Test
  BUILD = RunFuzz::BUILD
  EXECUTION = RunFuzz::EXECUTION
  VECTORS = RunVectors.all.freeze

  # A sample value of each form.
  SAMPLES = { identifier: "0123456789abcdef", word: "89abcdef", flag: "1", result: "failed",
              refusal: "form", point: "seeded_hang", text: "cycles 412 ok", record: "01ff" }.freeze

  def read(bytes, build: BUILD, execution: EXECUTION, limits: {}, reader: RunFormat::Reader)
    r = reader.new(build:, execution:, limits:)
    r.feed(bytes)
    r.finish
  end

  def values(kind) = kind.fields.reject { _1.name == :checksum }.to_h { [_1.name, SAMPLES.fetch(_1.form)] }

  # A line of every kind, newline excluded, end lines in a block of their own.
  def sample_lines
    RunFormat::KINDS.values.map do |kind|
      text = if kind.checksum == :block
               v = values(kind).merge(result: "passed", status: RunFormat::ZERO_STATUS)
               RunFormat.block(build: BUILD, execution: v[:execution], reasons: "00000000",
                               result: v[:result], status: v[:status]).lines.last
             else
               RunFormat.line(kind.name, **values(kind))
             end
      [kind, text.chomp("\n")]
    end
  end

  def test_checksum_is_the_specified_crc
    assert_equal RunFormat::CONSTANTS.fetch(:crc_check), Zlib.crc32("123456789")
  end

  def test_runner_lines_have_the_specified_length
    length = RunFormat::CONSTANTS.fetch(:runner_line_bytes)
    assert_equal length, RunFormat.line(:reset, reset_value: "0123456789abcdef").bytesize
    assert_equal length, RunFormat.line(:start, execution: EXECUTION).bytesize
  end

  def test_lines_parse_back_to_their_values
    sample_lines.each do |kind, text|
      line = RunFormat.parse(text)
      refute_nil line, text
      assert_equal kind.name, line.kind
      assert_equal values(kind).merge(line.values.slice(:result, :status, :checksum)).compact, line.values.compact
    end
  end

  def test_runner_line_checksum_covers_the_line
    text = RunFormat.line(:start, execution: EXECUTION).chomp("\n")
    head = text.byteslice(0, text.bytesize - 8)
    assert_equal format("%08x", Zlib.crc32(head)), text.byteslice(-8, 8)
  end

  # Each way to break a line, on a line of every kind: nothing parses.
  def test_broken_lines_are_no_lines
    sample_lines.each do |kind, text|
      broken = [" #{text}", "#{text}\r", "#{text}\t", "#{text}\xff".b]
      # Text runs to the line's end, spaces included.
      broken += ["#{text} ", "#{text} 00", *(text.sub(" ", "  ") if text.include?(" "))] unless kind.fields.last.form == :text
      fixed = RunFormat::MODEL.rows(:fixed_bytes, kind: kind.name).any?
      broken << text.byteslice(0, text.bytesize - 1) if fixed
      broken << text.upcase if text.match?(/[a-f]/)
      broken << "x#{text}" unless kind.tag.empty?
      broken.each { |b| assert_nil RunFormat.parse(b), "#{kind.name}: #{b.inspect}" }
    end
  end

  def test_status_of_a_pass_is_zero
    line = "end #{EXECUTION} passed 00000001 00000000"
    assert_nil RunFormat.parse(line)
    refute_nil RunFormat.parse(line.sub("passed", "failed"))
  end

  def test_writer_refuses_a_value_not_of_its_form
    assert_raises(ArgumentError) { RunFormat.line(:start, execution: "0123") }
    assert_raises(ArgumentError) { RunFormat.line(:at, point: "has space") }
    assert_raises(ArgumentError) { RunFormat.line(:ready, build: BUILD, reasons: "00000000") }
  end

  def test_vectors_read_as_the_model_reads_them
    refute_empty VECTORS
    VECTORS.each do |v|
      whole = read(v.bytes, build: v.build, execution: v.execution, limits: v.limits)
      assert_equal v.reading, whole.outcome, v.name
      reader = RunFormat::Reader.new(build: v.build, execution: v.execution, limits: v.limits)
      v.bytes.each_byte { |b| reader.feed(b.chr) }
      assert_equal whole, reader.finish, "#{v.name}, a byte at a time"
    end
  end

  def test_failed_result_carries_its_status
    v = VECTORS.find { _1.name == :fails }
    assert_equal RunFormat::Reading.new(outcome: :failed, status: 0x2a), read(v.bytes)
  end

  # ---- the console's integrity ----------------------------------------------

  def passing_block
    RunFormat.block(build: BUILD, execution: EXECUTION, reasons: "00000004",
                    body: [RunFormat.line(:at, point: "midpoint"), RunFormat.line(:out, text: "cycles 412")],
                    result: "passed")
  end

  def test_passing_block_passes
    assert_equal :passed, read(passing_block).outcome
  end

  def test_damage_gives_no_result
    block = passing_block
    at = block.index("cycles")
    changed = block.dup.tap { _1.setbyte(at, "C".ord) }
    shifted = block.byteslice(0, at) + block.byteslice(at + 1, 4) + "x" + block.byteslice(at + 5..)
    failed = RunFormat.block(build: BUILD, execution: EXECUTION, reasons: "00000004", result: "failed",
                             status: "00000001")
    flipped = failed.sub("failed 00000001", "passed 00000000")
    assert_equal :checksum, read(changed).outcome
    assert_equal :checksum, read(shifted).outcome
    assert_equal :checksum, read(flipped).outcome
    assert_equal :interrupted, read(block.byteslice(0, block.bytesize - 5)).outcome
    assert_equal :malformed, read(block.sub("cycles", "\e[2Jcy")).outcome
    assert_equal :malformed, read(block.sub("cycles", "cy\xc3\x28".b)).outcome
    assert_equal :block_too_large, read(block, limits: { block_bytes: block.bytesize - 1 }).outcome
  end

  def test_lines_display_escaped
    r = RunFormat::Reader.new(build: BUILD, execution: EXECUTION)
    r.feed("out \e[31mred\xE2\x80\xAE\n".b)
    r.finish
    assert_equal ["out \\x1B[31mred\\xE2\\x80\\xAE\\x0A"], r.lines.map(&:escaped)
  end

  # A carriage return before the newline makes no line: CRLF lines are
  # garbled in every place.
  def test_crlf_lines_are_no_lines
    block = passing_block
    assert_equal :no_block, read(block.sub("\n", "\r\n")).outcome
    assert_equal :malformed, read(block.sub("midpoint\n", "midpoint\r\n")).outcome
    assert_equal :malformed, read(block.sub(/\n\z/, "\r\n")).outcome
    ready = "ready #{BUILD} 00000004 0 #{RunFormat::TOKEN_PLACEHOLDER}\r\n"
    assert_equal :passed, read(ready + block).outcome
  end

  def test_reader_holds_one_line_at_most
    r = RunFormat::Reader.new(build: BUILD, execution: EXECUTION)
    assert_equal :line_too_long, r.feed("x" * (RunFormat::CONSTANTS.fetch(:line_bytes) + 1)).outcome
  end

  def test_reader_refuses_an_unknown_bound
    assert_raises(ArgumentError) { RunFormat::Reader.new(build: BUILD, execution: EXECUTION, limits: { lines: 3 }) }
  end

  # ---- seeded readers ---------------------------------------------------------

  # Skips the checksum's comparison: the equal-length change passes.
  class NoChecksum < RunFormat::Reader
    private

    def close(text, parsed, before, reasons)
      super
      reasons.delete(:checksum)
      return unless reasons.empty?

      @reading = RunFormat::Reading.new(outcome: RunFormat::RESULTS.fetch(parsed.values.fetch(:result)).name,
                                        status: nil)
    end
  end

  # Skips the execution's comparison: a stale block passes.
  class NoExecution < RunFormat::Reader
    def initialize(**args) = super(**args.merge(execution: nil))

    private

    def outside(text, parsed, kind, reasons)
      @execution = parsed&.values&.fetch(:execution, nil) if @execution.nil?
      super
    end
  end

  def test_seeded_reader_without_checksum_is_caught
    block = passing_block
    block.setbyte(block.index("cycles"), "C".ord)
    assert_equal :passed, read(block, reader: NoChecksum).outcome
    assert_raises(RunFuzz::Broken) { RunFuzz.earned!(block, RunFormat::Reading.new(outcome: :passed, status: nil)) }
  end

  def test_seeded_reader_without_execution_is_caught
    stale = VECTORS.find { _1.name == :stale_block }
    assert_equal :passed, read(stale.bytes, reader: NoExecution).outcome
    assert_equal :other_execution, read(stale.bytes).outcome
  end

  # ---- the fuzz target --------------------------------------------------------

  def test_fuzz_promises_hold_over_seeds_and_findings
    inputs = RunFuzz.seeds + Dir[File.join(RunFuzz::FINDINGS, "*")].sort.map { File.binread(_1) }
    inputs.each { RunFuzz.check(_1) }
    rng = Random.new(7)
    200.times { RunFuzz.check(RunFuzz.mutate(inputs.sample(random: rng), rng, inputs)) }
  end

  def test_target_text_is_escaped
    assert_equal "a\\x5Cb\\x09\\x00\\x7F", TargetText.new("a\\b\t\x00\x7f").escaped
  end
end
