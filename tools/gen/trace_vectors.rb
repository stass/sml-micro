#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The test vectors of the trace reader, from spec/trace's cases:
#
#   ruby tools/gen/trace_vectors.rb DIR    smlm_trace_vectors.h
#
# Each vector is a case's records encoded as bytes, with the reading the
# checked model gives for it: complete, partial, or refused with its
# sequence number and rule. The cases are those of spec/trace/cases/*.dl
# written in the binary form, and edits of them made here: every record's
# zero byte, sequence number, length, kind and read values changed, the
# trace cut after each record or inside it, and each limit set just below
# what the case needs. The model judges every edit; an edit the model has
# findings on is not a well-formed case and is left out, and the vectors
# must reach every refusal rule but the text reader's own (`text_only`)
# and every reading, or the generator fails.
#
# The encoder reads the layout from spec/trace's `field` and `scalar` rows
# by its own path, laying fields end to end, and not through tables.rb, so
# an offset the table generator gets wrong shows as a difference in the
# reader's tests.

$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require "strata"
require "fileutils"

module TraceVectors
  ROOT = File.expand_path("../..", __dir__)
  RULES = File.join(ROOT, "spec/trace/trace.dl")
  CASES = Dir[File.join(ROOT, "spec/trace/cases/*.dl")].sort.freeze
  PROGRAM = Strata.program(files: [RULES])
  FORMAT = PROGRAM.database.check!
  # A code no kind has, for a record whose kind has no row.
  UNKNOWN_CODE = 0xEE

  Vector = Data.define(:name, :facts, :bytes, :reading, :refusal)

  module_function

  # Each field of a layout as [name, offset, size], size nil for carried
  # bytes, offsets summed from the widths in index order.
  def fields(layout)
    offset = 0
    FORMAT.rows(:field, layout:).sort_by(&:index).map do |f|
      size = f.type == :bytes ? nil : FORMAT.rows(:scalar, type: f.type).first.bytes
      entry = [f.name, offset, size]
      offset += size || 0
      entry
    end
  end

  def code(kind) = FORMAT.rows(:kind, name: kind).first&.code || UNKNOWN_CODE

  def le(value, size) = Array.new(size) { (value >> (8 * _1)) & 0xFF }

  # The bytes of a checked case database's records, then its trailing
  # bytes (zeros).
  def encode(model, id)
    header = fields(:header).to_h { |name, offset, size| [name, [offset, size]] }
    recs = model.rows(:rec, trace: id).sort_by(&:index)
    bytes = recs.flat_map do |rec|
      head = Array.new(header.values.sum { _2 }, 0)
      { kind: code(rec.kind), zero: rec.zero, length: rec.length,
        sequence: rec.sequence, fuel: rec.fuel }.each do |name, value|
        offset, size = header.fetch(name)
        head[offset, size] = le(value, size)
      end
      payload = Array.new(rec.length, 0)
      values = model.rows(:value, trace: id, index: rec.index).to_h { [_1.field, _1.value] }
      fields(rec.kind).each do |name, offset, size|
        next unless size && values.key?(name) && offset + size <= rec.length

        payload[offset, size] = le(values.fetch(name), size)
      end
      head + payload
    end
    bytes + Array.new(model.rows(:trailing, trace: id).first&.bytes || 0, 0)
  end

  # The case's database, and its vector when the model has no finding.
  def vector(name, text)
    database = PROGRAM.database(text:, name:)
    return nil unless database.check.findings.empty?

    model = database.check!
    id = model.rows(:trace).first.id
    refusal = model.rows(:refusal, trace: id).first
    Vector.new(name:, facts: model, bytes: encode(model, id),
               reading: model.rows(:reading, trace: id).first.outcome,
               refusal: refusal && [refusal.rule, refusal.sequence])
  end

  # Edits of a case's text, each [name, text].
  def edits(base, text)
    recs = text.scan(/^rec\(trace: :\w+, index: (\d+), kind: :(\w+), .*length: (\d+),/)
    out = []
    recs.each do |index, kind, length|
      i = index.to_i
      line = text[/^rec\(trace: :\w+, index: #{i}, .*\n/]
      out << ["zero#{i}", text.sub(line, line.sub("zero: 0", "zero: 1"))]
      out << ["seq#{i}", text.sub(line, line.sub("sequence: #{i},", "sequence: #{i + 7},"))]
      out << ["long#{i}", text.sub(line, line.sub("length: #{length},", "length: #{length.to_i + 4},"))]
      out << ["cut#{i}", cut(text, i + 1)]
      out << ["mid#{i}", cut(text, i) + "trailing(trace: :#{base}, bytes: 5).\n"]
      out << ["unknown#{i}", without_values(text, i).sub(line, line.sub("kind: :#{kind}", "kind: :nothing"))]
      %i[result return observe stop overflow start].each do |other|
        next if other == kind.to_sym

        fixed = FORMAT.rows(:fixed_bytes, layout: other).first.bytes
        swapped = line.sub("kind: :#{kind}", "kind: :#{other}").sub("length: #{length},", "length: #{fixed},")
        values = other == :result ? "value(trace: :#{base}, index: #{i}, field: :code, value: 0).\n" : ""
        out << ["#{other}#{i}", without_values(text, i).sub(line, swapped + values)]
      end
      text.scan(/^value\(trace: :\w+, index: #{i}, field: :(\w+), value: (\d+)\)/).each do |field, value|
        vline = "value(trace: :#{base}, index: #{i}, field: :#{field}, value: #{value})."
        [0, value.to_i + 1, value.to_i + 9].uniq.each do |v|
          out << ["#{field}#{i}_#{v}", text.sub(vline, vline.sub("value: #{value})", "value: #{v})"))]
        end
      end
    end
    text.scan(/^limit\(trace: :\w+, name: :(\w+), value: (\d+)\)/).each do |name, value|
      out << ["limit_#{name}", text.sub(/name: :#{name}, value: #{value}\)/, "name: :#{name}, value: #{limit_below(text, name)})")]
    end
    out
  end

  # Every line about records at index from or later removed.
  def cut(text, from)
    text.lines.reject { _1 =~ /index: (\d+),/ && Regexp.last_match(1).to_i >= from }.join
  end

  def without_values(text, index)
    text.lines.reject { _1.start_with?("value(") && _1.include?("index: #{index},") }.join
  end

  # A limit just below what the whole case needs.
  def limit_below(text, name)
    recs = text.scan(/length: (\d+)/).flatten.map(&:to_i)
    case name
    when "records" then recs.size - 1
    when "bytes" then recs.sum { _1 + 16 } - 1
    when "memory" then text[/requires\(trace: :\w+, bytes: (\d+)\)/, 1].to_i - 1
    when "fuel" then [text.scan(/field: :fuel, value: (\d+)/).flatten.sum(&:to_i) - 1, 0].max
    end
  end

  # A case of the binary form, the one this reader reads.
  def binary?(name, text) = PROGRAM.database(text:, name:).check!.rows(:written_in).first.form == :binary

  def vectors
    CASES.flat_map do |path|
      base = File.basename(path, ".dl")
      text = File.read(path)
      next [] unless binary?(base, text)

      [vector(base, text), *edits(base, text).map { |n, t| vector("#{base}_#{n}", t) }]
    end.compact
  end

  def check_coverage(vectors)
    rules = FORMAT.rows(:refusal_rule).map(&:name) - FORMAT.rows(:text_only).map(&:rule)
    reached = vectors.filter_map { _1.refusal&.first }.uniq
    missing = rules - reached
    readings = %i[complete partial refused] - vectors.map(&:reading).uniq
    return if missing.empty? && readings.empty?

    raise "the vectors reach no case of #{(missing + readings).join(', ')}"
  end

  def c_vector(v)
    m = v.facts
    id = m.rows(:trace).first.id
    engine = m.rows(:engine, trace: id).first
    limits = m.rows(:limit, trace: id).to_h { [_1.name, _1.value] }
    rule, sequence = v.refusal || [nil, 0]
    bytes = v.bytes.each_slice(12).map { "\t\t#{_1.map { |b| format('0x%02X', b) }.join(', ')}," }
    <<~C
      static const uint8_t vector_#{v.name}[] = {
      #{bytes.empty? ? "\t\t0x00, /* unused */" : bytes.join("\n")}
      };
    C
      .then do |array|
        [array, <<~C]
          \t{
          \t\t.name = "#{v.name}",
          \t\t.mode = SMLM_TRACE_MODE_#{m.rows(:trace).first.mode.upcase},
          \t\t.bytes = vector_#{v.name},
          \t\t.size = #{v.bytes.size},
          \t\t.limits = { .bytes = #{limits[:bytes]}, .records = #{limits[:records]},
          \t\t    .memory = #{limits[:memory]}, .fuel = #{limits[:fuel]} },
          \t\t.cost_profile = #{engine.cost_profile},
          \t\t.event_bytes = #{engine.event_bytes},
          \t\t.requires = #{m.rows(:requires, trace: id).first&.bytes || 0},
          \t\t.reading = SMLM_TRACE_STATUS_#{v.reading.upcase},
          \t\t.rule = #{rule ? "SMLM_TRACE_REFUSAL_RULE_#{rule.upcase}" : '0'},
          \t\t.sequence = #{sequence},
          \t},
        C
      end
  end

  def render(vectors)
    parts = vectors.map { c_vector(_1) }
    <<~C
      /*
       * SPDX-License-Identifier: BSD-2-Clause
       *
       * Generated by tools/gen/trace_vectors.rb from spec/trace and its
       * cases.  Do not edit: the build regenerates this file.
       */

      #ifndef SMLM_TRACE_VECTORS_H
      #define\tSMLM_TRACE_VECTORS_H

      #include "trace_vectors.h"

      #{parts.map(&:first).join("\n")}
      static const smlm_trace_vector_t smlm_trace_vectors[] = {
      #{parts.map(&:last).join}};

      #define\tSMLM_TRACE_VECTOR_COUNT\t#{vectors.size}

      #endif /* !SMLM_TRACE_VECTORS_H */
    C
  end

  def main(argv)
    dir = argv.fetch(0)
    all = vectors
    check_coverage(all)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "smlm_trace_vectors.h")
    text = render(all)
    return 0 if File.file?(path) && File.binread(path) == text

    File.binwrite("#{path}.tmp", text)
    File.rename("#{path}.tmp", path)
    0
  end
end

exit TraceVectors.main(ARGV) if $PROGRAM_NAME == __FILE__
