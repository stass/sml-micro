# frozen_string_literal: true

# Admission of the schema section against spec/codec.
#
#   ruby -I tools/strata/lib schema_admission.rb VERDICTS [COUNT [SEED]]
#   ruby -I tools/strata/lib schema_admission.rb --seeds DIR
#
# VERDICTS is the program schema_verdicts. Three sets of sections go through
# it: the tables of spec/codec's cases, each admitted; a forbidden sample of
# each of spec/image's schema rules, refused by that rule; and COUNT tables made
# at random, most of them then broken in a place or two. For each of the last
# the verdict is that of the specification: spec/bytes/schema_decoder.rb reads
# the section as facts of spec/codec, and the section is admitted exactly when
# the decoder reads it and the specification finds nothing. A refusal by a
# rule of spec/codec must name one of its findings, and one by a rule of the
# layout alone must be of a section that the decoder refuses.
#
# --seeds writes the first two sets into DIR as frames of fuzz_tables.h.

require "open3"
require "strata"
require_relative "schema_tables"
require_relative "../../spec/bytes/schema_decoder"

class SchemaAdmission
  include SchemaTables

  SPEC = File.join(__dir__, "../../spec")
  IMAGE = Strata.program(files: %w[isa/code_unit.dl layout/object.dl image/entry.dl image/image.dl]
                                .map { File.join(SPEC, _1) }).database(text: [], name: []).check!
  CODEC = Strata.program(files: [File.join(SPEC, "codec/codec.dl")])
  RULES = IMAGE.rows(:schema_rule).sort_by(&:rank).map(&:name)
  # The rules that are the layout's, which spec/codec does not have.
  LAYOUT = RULES.take(RULES.index(:end_action_differs))
  BATCH = 60

  # An app's message limit and its sections, the schema section in words and
  # the bytes after them.
  Sample = Data.define(:limit, :shapes, :constants, :words, :tail) do
    def initialize(tail: "", **) = super

    # The sample as fuzz_tables.h frames it.
    def frame
      [limit - 1, shapes.bytesize, constants.bytesize].pack("Cvv") + shapes + constants + words.pack("V*") + tail
    end

    # The frame as schema_verdicts reads it.
    def sized = [frame.bytesize].pack("V") + frame
  end

  # What the specification says of a sample: nil for a section the decoder
  # refuses, else the names of its findings and the figures it derives.
  Judged = Data.define(:findings, :figures)

  def initialize(verdicts)
    @verdicts = verdicts
    @failures = 0
  end

  def sample(run, limit: 64, figures: [0] * 5)
    writer = Writer.new(IMAGE)
    words = writer.schemas([writer.table(run)], [figures])
    Sample.new(limit:, shapes: writer.shapes, constants: writer.constants, words:)
  end

  def verdicts(samples)
    out, status = Open3.capture2e(@verdicts, stdin_data: samples.map(&:sized).join, binmode: true)
    abort "schema_verdicts failed:\n#{out}" unless status.success? && out.lines.length == samples.length
    out.lines(chomp: true)
  end

  # Figures no table has, one for each column, by which a finding tells which
  # figure it is about.
  ASKED = { slots: 100_001, objects: 100_002, words: 100_003, smallest: 100_004, largest: 100_005 }.freeze

  def judge(samples)
    texts = samples.each_with_index.map { |s, i| facts(s, "a#{i}") }
    read = samples.each_index.select { texts[_1] }
    found = Hash.new { |h, k| h[k] = [] }
    read.each_slice(BATCH) { |batch| check(batch, texts, found) }
    samples.each_index.map { |i| judged(found[i]) if texts[i] }
  end

  # Findings that name no table, as of a value out of its column's range, are
  # told apart by checking the batch one by one.
  def check(batch, texts, found)
    findings = CODEC.database(text: batch.map { texts[_1] }.join("\n"), name: "tables").check.findings
    owners = findings.map { |finding| finding.to_s[/\ba(\d+)(?:_|\b)/, 1]&.to_i }
    if batch.length > 1 && (owners.include?(nil) || findings.any? { !_1.is_a?(Strata::Violation) })
      return batch.each { check([_1], texts, found) }
    end
    findings.zip(owners) { |finding, owner| found[owner || batch.first] << finding }
  end

  def facts(sample, name)
    section = SchemaDecoder::Section.new(schemas: sample.words.pack("V*"), shapes: sample.shapes,
                                         constants: sample.constants)
    lines = SchemaDecoder.new(IMAGE).facts(name, section).map do |line|
      line.sub(/(?<=, slots: )\d+/, ASKED[:slots].to_s)
          .sub(/^figures\(.*/) { |row| row.gsub(/(\w+): \d+/) { "#{$1}: #{ASKED.fetch($1.to_sym)}" } }
    end
    "app(id: :#{name}, limit: #{sample.limit}).\n#{lines.join("\n")}"
  rescue SchemaDecoder::Refused
    nil
  end

  def judged(findings)
    figures = {}
    names = findings.filter_map do |finding|
      next :unstated unless finding.is_a?(Strata::Violation)

      values = finding.bindings
      asked = finding.label == :figure_differs && ASKED.key(values[:k] || values[:n])
      next finding.label unless asked

      figures[asked] = values[:j] || values.fetch(:s).length
      nil
    end
    Judged.new(findings: names.uniq, figures: ASKED.keys.map { figures[_1] })
  end

  def fail(what, sample, *more)
    @failures += 1
    puts "schema_admission: #{what}", *more, "  #{sample.inspect}" if @failures <= 10
  end

  # The sample with the figures the specification derives, each more by off.
  def stated(sample, figures, off = [0] * 5)
    slots, objects, words, smallest, largest = figures.zip(off).map { |f, o| [f.to_i + o, 0].max }
    changed = sample.words.dup
    changed[2] = (slots & 255) | ((objects & 255) << 8) | ((words & 65_535) << 16)
    changed[3] = (smallest & 65_535) | ((largest & 65_535) << 16)
    sample.with(words: changed)
  end
end

require_relative "schema_samples"
return unless $PROGRAM_NAME == __FILE__

if ARGV.first == "--seeds"
  SchemaAdmission::Runs.new(nil).write_seeds(ARGV.fetch(1))
else
  exit SchemaAdmission::Runs.new(ARGV.fetch(0)).all(Integer(ARGV.fetch(1, "1500")), Integer(ARGV.fetch(2, "1")))
end
