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
#
# The text vectors are the cases written in the text form and edits of
# them, as lines: every limit set just below what the case needs,
# the trace cut after a line or inside one, a record's kind or value
# changed, comment and empty lines added (`skipped_line`, written here as
# bytes no record line holds), and a line replaced by one that is the text of no record. Such a
# line is a sample of one way to break a line (a mark, a name, an order, a
# value's form, a byte no line holds); the model is given its first word
# and its length (`bad_line`) and judges the rest. Each line written from a
# record must have the length the model derives for it (`line_bytes`), or
# the generator fails; the text vectors must reach the text reader's own
# refusals and every reading.

$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require "strata"
require "fileutils"

module TraceVectors
  ROOT = File.expand_path("../..", __dir__)
  RULES = File.join(ROOT, "spec/trace/trace.dl")
  CASES = Dir[File.join(ROOT, "spec/trace/cases/*.dl")].sort.freeze
  USES = [File.join(ROOT, "spec/budget/policy.dl"), File.join(ROOT, "spec/image/entry.dl")].freeze
  PROGRAM = Strata.program(files: [*USES, RULES])
  FORMAT = PROGRAM.database.check!
  # A code no kind has, for a record whose kind has no row.
  UNKNOWN_CODE = 0xEE

  # line: the line limit of a text vector, nil for a binary one.
  Vector = Data.define(:name, :facts, :bytes, :reading, :refusal, :line)
  # The bytes of an edit's lines the model is not given: each bad line's,
  # by index, and those of a last line without its newline.
  Planted = Data.define(:bad, :tail)
  NOTHING_PLANTED = Planted.new(bad: {}.freeze, tail: "".b)

  module_function

  # Each field of a layout as [name, offset, size], size nil for carried
  # bytes, offsets summed from the widths in index order.
  def fields(layout)
    offset = 0
    FORMAT.rows(:field, layout:).sort_by(&:index).map do |f|
      size = f.type == :bytes ? nil : FORMAT.rows(:width, type: f.type).first.bytes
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

  # The case's database, and its vector when the model has no finding: its
  # records as bytes, or in the text form as lines with planted's bytes.
  def vector(name, text, planted = nil)
    database = PROGRAM.database(text:, name:)
    return nil unless database.check.findings.empty?

    model = database.check!
    id = model.rows(:trace).first.id
    refusal = model.rows(:refusal, trace: id).first
    Vector.new(name:, facts: model,
               bytes: planted ? encode_text(model, id, planted) : encode(model, id),
               reading: model.rows(:reading, trace: id).first.outcome,
               refusal: refusal && [refusal.rule, refusal.sequence],
               line: planted && model.rows(:limit, trace: id, name: :line).first.value)
  end

  # ---- The text form ----------------------------------------------------

  # The line of a record of a text case, without its newline: its kind's
  # name, then for each field text_field gives the kind the separator, its
  # text name, the assign mark and its value in its form. Carried byte j is
  # 0x11 * j, as test_trace.rb's lines have it.
  def line(model, id, rec)
    values = model.rows(:value, trace: id, index: rec.index).to_h { [_1.field, _1.value] }
    fields = FORMAT.rows(:text_field, kind: rec.kind).sort_by(&:position).map do |f|
      " #{f.name}=#{spelling(f, rec, values)}"
    end
    line = "#{rec.kind}#{fields.join}".b
    want = model.rows(:line_bytes, trace: id, index: rec.index).first.bytes
    raise "#{id} line #{rec.index}: #{line.bytesize} bytes, the model says #{want}" unless line.bytesize == want

    line
  end

  def spelling(f, rec, values)
    return rec.to_h.fetch(f.field).to_s if f.layout == :header

    case FORMAT.rows(:field_form, layout: f.layout, field: f.field).first.form
    in :decimal then values.fetch(f.field).to_s
    in :enumerated
      v = values.fetch(f.field)
      FORMAT.rows(:enum_value, layout: f.layout, field: f.field, code: v).first&.name&.to_s || v.to_s
    in :hex if FORMAT.rows(:carry, layout: f.layout, field: f.field).none?
      size = FORMAT.rows(:width, type: FORMAT.rows(:field, layout: f.layout, name: f.field).first.type).first.bytes
      le(values.fetch(f.field), size).map { format("%02x", _1) }.join
    in :hex
      fixed = FORMAT.rows(:fixed_bytes, layout: rec.kind).first.bytes
      Array.new(rec.length - fixed) { format("%02x", (0x11 * _1) & 0xFF) }.join
    end
  end

  # The lines of a text case in order, each record's or each bad line's
  # planted bytes with its newline, each skipped line before what is read
  # at its index, then the planted tail.
  def encode_text(model, id, planted)
    lines = model.rows(:rec, trace: id).map { [[_1.index, 1], line(model, id, _1)] }
    lines += model.rows(:bad_line, trace: id).map do |bad|
      bytes = planted.bad.fetch(bad.index)
      raise "#{id} bad line #{bad.index}: planted #{bytes.bytesize} bytes, stated #{bad.bytes}" unless bytes.bytesize == bad.bytes

      [[bad.index, 1], bytes]
    end
    lines += model.rows(:skipped_line, trace: id).map { [[_1.index, 0, _1.nth], comment(_1.bytes)] }
    tail = model.rows(:trailing, trace: id).first&.bytes || 0
    raise "#{id}: planted a tail of #{planted.tail.bytesize} bytes, stated #{tail}" unless planted.tail.bytesize == tail

    (lines.sort_by(&:first).map { "#{_2}\n".b }.join + planted.tail).bytes
  end

  # A skipped line of `bytes` bytes: empty, or the comment mark and bytes
  # no record line may hold, which the reader does not read.
  COMMENT = "# run at=0 fuel=1 \r\t\xFF\0".b.freeze

  def comment(bytes) = "".b.ljust(bytes, COMMENT)

  # Ways to break a line, each giving the broken line, or nil where it does
  # not apply: a mark, a field's name, its order or presence, a value
  # outside its form, a byte no line holds.
  BREAKS = {
    missing_field: ->(l) { l.count(" ") >= 1 ? l.sub(/ [^ ]*\z/, "") : nil },
    extra_field: ->(l) { "#{l} extra=1" },
    swapped_fields: ->(l) { (w = l.split(" ")).size >= 3 ? [w[0], w[2], w[1], *w[3..]].join(" ") : nil },
    misnamed: ->(l) { l.sub(" at=", " au=") },
    colon_mark: ->(l) { l.sub("=", ":") },
    two_spaces: ->(l) { l.sub(" ", "  ") },
    trailing_space: ->(l) { "#{l} " },
    carriage_return: ->(l) { "#{l}\r" },
    leading_zero: ->(l) { l.sub(" at=", " at=0") },
    plus_sign: ->(l) { l.sub(" at=", " at=+") },
    empty_value: ->(l) { l.sub(/ at=\d+/, " at=") },
    beyond_u64: ->(l) { l.sub(/ at=\d+/, " at=18446744073709551616") },
    many_digits: ->(l) { l.sub(/ at=\d+/, " at=#{'9' * 40}") },
    nul_byte: ->(l) { l.sub(" at=", " at=\0") },
    high_byte: ->(l) { l.sub(" at=", " at=\xFF".b) },
    beyond_u32: ->(l) { l.start_with?("run ") ? l.sub(/ fuel=\d+/, " fuel=4294967296") : nil },
    named_code_as_decimal: ->(l) { l.sub("cause=yield", "cause=1") },
    unknown_code_name: ->(l) { l.sub("cause=yield", "cause=yields") },
    uppercase_code_name: ->(l) { l.sub("cause=yield", "cause=YIELD") },
    unnamed_code_leading_zero: ->(l) { l.sub("verdict=7", "verdict=07") },
    hex_odd: ->(l) { l.start_with?("record ") ? l.chop : nil },
    hex_uppercase: ->(l) { l.sub(/(?<=event=)\h+/, &:upcase) },
    hex_not_a_digit: ->(l) { l.sub("event=00", "event=0g") },
    octets_short: ->(l) { l.sub(/(?<=manifest_digest=)\h\h/, "0") },
    octets_long: ->(l) { l.sub(/(?<=manifest_digest=)\h+/) { "#{_1}00" } },
    octets_uppercase: ->(l) { l.sub(/(?<=manifest_digest=)\h/, "A") },
    octets_not_a_digit: ->(l) { l.sub(/(?<=manifest_digest=)\h/, "g") },
    octets_empty: ->(l) { l.sub(/(?<=manifest_digest=)\h+/, "") },
    tab_mark: ->(l) { l.sub(" ", "\t") },
    capital_kind: ->(l) { l.capitalize },
    space_line: ->(_) { " " }
  }.freeze

  # A line that stands where record index was, for the model: its first
  # word (up to the first separator) as the kind it names, or :nothing.
  def bad_line(base, index, bytes)
    word = bytes[/\A[^ ]*/]
    kinds = FORMAT.rows(:kind).map(&:name)
    named = kinds.find { _1.to_s.b == word } || :nothing
    "bad_line(trace: :#{base}, index: #{index}, word: :#{named}, bytes: #{bytes.bytesize}).\n"
  end

  def without_rec(text, index)
    without_values(text, index).lines.reject { _1 =~ /\Arec\(trace: :\w+, index: #{index},/ }.join
  end

  # Edits of a text case, each [name, text, Planted].
  def text_edits(base, text)
    model = PROGRAM.database(text:, name: base).check!
    recs = model.rows(:rec, trace: base.to_sym).sort_by(&:index)
    lines = recs.map { line(model, base.to_sym, _1) }
    total = lines.sum { _1.bytesize + 1 }
    out = []
    recs.each do |rec|
      i = rec.index
      rline = text[/^rec\(trace: :\w+, index: #{i}, .*\n/]
      out << ["cut#{i}", cut(text, i + 1), NOTHING_PLANTED]
      out << ["mid#{i}", "#{cut(text, i)}trailing(trace: :#{base}, bytes: 5).\n",
              Planted.new(bad: {}, tail: lines[i][0, 5])]
      out << ["nothing#{i}", without_rec(text, i) + bad_line(base, i, "nothing at=0"),
              Planted.new(bad: { i => "nothing at=0".b }, tail: "".b)]
      text_swaps(base, text, rec, rline).each { out << [_1, _2, NOTHING_PLANTED] }
      if FORMAT.rows(:carry, layout: rec.kind).any?
        fixed = FORMAT.rows(:fixed_bytes, layout: rec.kind).first.bytes
        [rec.length + 4, fixed].each do |l|
          out << ["length#{i}_#{l}", text.sub(rline, rline.sub("length: #{rec.length},", "length: #{l},")), NOTHING_PLANTED]
        end
      end
      text.scan(/^value\(trace: :\w+, index: #{i}, field: :(\w+), value: (\d+)\)/).each do |field, value|
        vline = "value(trace: :#{base}, index: #{i}, field: :#{field}, value: #{value})."
        type = FORMAT.rows(:field, layout: rec.kind, name: field.to_sym).first.type
        # An octets field has no largest value a case can state.
        max = FORMAT.rows(:scalar_max, type:).first&.value
        [0, value.to_i + 1, value.to_i + 9, max].compact.uniq.each do |v|
          out << ["#{field}#{i}_#{v}", text.sub(vline, vline.sub("value: #{value})", "value: #{v})")), NOTHING_PLANTED]
        end
      end
    end
    BREAKS.each do |name, break_line|
      i = lines.index { (b = break_line.(_1)) && b != _1 }
      raise "#{base}: the break #{name} applies to no line" unless i

      bytes = break_line.(lines[i]).b
      out << ["#{name}#{i}", without_rec(text, i) + bad_line(base, i, bytes),
              Planted.new(bad: { i => bytes }, tail: "".b)]
    end
    longest = lines.map(&:bytesize).max
    { records: recs.size - 1, bytes: total - 1, memory: model.rows(:requires, trace: base.to_sym).first.bytes - 1,
      fuel: [model.rows(:value, trace: base.to_sym, field: :fuel).sum(&:value) - 1, 0].max, line: longest - 1 }.each do |name, v|
      out << ["limit_#{name}", set_limit(text, name, v), NOTHING_PLANTED]
    end
    # The first longest line as a last line without its newline, longer
    # than the limit, which every line before it is within.
    last = recs.size - 1
    long = lines.index { _1.bytesize == longest }
    out << ["tail_long", "#{set_limit(cut(text, long), :line, longest - 1)}" \
                         "trailing(trace: :#{base}, bytes: #{longest}).\n",
            Planted.new(bad: {}, tail: lines[long])]
    out << ["tail_bytes", "#{set_limit(cut(text, last), :bytes, total - 2)}" \
                          "trailing(trace: :#{base}, bytes: #{lines[last].bytesize}).\n",
            Planted.new(bad: {}, tail: lines[last])]
    out << ["records_before_line", set_limit(set_limit(text, :records, 0), :line, lines[0].bytesize - 1),
            NOTHING_PLANTED]
    # The line limit's boundary, and line_too_long ranked before
    # limit_bytes, both at a line and at the end.
    before = lines[0, long].sum { _1.bytesize + 1 }
    tail = "#{cut(text, long)}trailing(trace: :#{base}, bytes: #{longest}).\n"
    tail_planted = Planted.new(bad: {}, tail: lines[long])
    out << ["line_at_limit", set_limit(text, :line, longest), NOTHING_PLANTED]
    out << ["tail_at_limit", set_limit(tail, :line, longest), tail_planted]
    out << ["long_and_bytes", set_limit(set_limit(text, :line, longest - 1), :bytes, before + longest),
            NOTHING_PLANTED]
    out << ["tail_long_and_bytes", set_limit(set_limit(tail, :line, longest - 1), :bytes, before + longest - 1),
            tail_planted]
    out + skipped_edits(base, text, lines)
  end

  # Edits with comment and empty lines (skipped_line): before the first
  # record, between two and at the end, with the record limit at the
  # records and a comment at the line limit, read as the text without
  # them; a comment past the line limit, before a record or at the end, and
  # before a record past the record limit; the limit on bytes reached by
  # skipped lines; only comments; a comment as a last line without its
  # newline.
  def skipped_edits(base, text, lines)
    n = lines.size
    limit = PROGRAM.database(text:, name: base).check!.rows(:limit, trace: base.to_sym, name: :line).first.value
    skip = ->(index, nth, bytes) { "skipped_line(trace: :#{base}, index: #{index}, nth: #{nth}, bytes: #{bytes}).\n" }
    total = lines.sum { _1.bytesize + 1 }
    through3 = lines.take(4).sum { _1.bytesize + 1 }
    edits = [["comments", set_limit(text, :records, n) + skip.(0, 0, 30) + skip.(0, 1, 0) + skip.(5, 0, limit) + skip.(n, 0, 0)],
             ["comment_long", text + skip.(3, 0, limit + 1)],
             ["comment_long_last", text + skip.(n, 0, limit + 1)],
             ["comment_past_records", set_limit(text, :records, 3) + skip.(3, 0, limit + 1)],
             ["comment_bytes", set_limit(text, :bytes, total + 19) + skip.(n, 0, 9) + skip.(n, 1, 9)],
             ["comment_bytes_early", set_limit(text, :bytes, through3 + 9) + skip.(3, 0, 9)],
             ["only_comments", cut(text, 0) + skip.(0, 0, 12) + skip.(0, 1, 0)]].map { [*_1, NOTHING_PLANTED] } +
            [["comment_cut", "#{text}trailing(trace: :#{base}, bytes: 5).\n", Planted.new(bad: {}, tail: comment(5))]]
    # vector() drops a case the model finds fault with; these must all stand.
    edits.each do |name, t, _|
      raise "#{base}: the edit #{name} is no valid case" unless PROGRAM.database(text: t, name:).check.findings.empty?
    end
    edits
  end

  def set_limit(text, name, value) = text.sub(/name: :#{name}, value: \d+\)/, "name: :#{name}, value: #{value})")

  # Record index's kind changed to each other kind, with every payload field
  # that kind's line writes at 0.
  def text_swaps(base, text, rec, rline)
    %i[result return observe stop overflow start].filter_map do |other|
      next if other == rec.kind

      fixed = FORMAT.rows(:fixed_bytes, layout: other).first.bytes
      swapped = rline.sub("kind: :#{rec.kind}", "kind: :#{other}").sub("length: #{rec.length},", "length: #{fixed},")
      values = FORMAT.rows(:field, layout: other).map do
        "value(trace: :#{base}, index: #{rec.index}, field: :#{_1.name}, value: 0).\n"
      end
      ["#{other}#{rec.index}", without_values(text, rec.index).sub(rline, swapped + values.join)]
    end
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
      %i[result return observe stop overflow start left_out].each do |other|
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
    # The limit on loads has edits of its own below: a case with no load
    # has no limit for it to bite.
    text.scan(/^limit\(trace: :\w+, name: :(\w+), value: (\d+)\)/).each do |name, value|
      next if name == "loads"

      out << ["limit_#{name}", text.sub(/name: :#{name}, value: #{value}\)/, "name: :#{name}, value: #{limit_below(text, name)})")]
    end
    # A load in place of a start: past a limit of none it is refused by
    # the limit, counted by its header's kind; within the limit by its
    # length, which no load's payload has.
    start = /^rec\(trace: :\w+, index: \d+, kind: :start, zero: 0, length: 0,/
    if (line = text[start])
      load = text.sub(line, line.sub("kind: :start", "kind: :load"))
      out << ["load_past_limit", load.sub(/name: :loads, value: \d+\)/, "name: :loads, value: 0)")]
      out << ["load_within_limit", load.sub(/name: :loads, value: \d+\)/, "name: :loads, value: 1)")]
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

  def form(name, text) = PROGRAM.database(text:, name:).check!.rows(:written_in).first.form

  # The vectors of the cases written in form.
  def vectors(form)
    CASES.flat_map do |path|
      base = File.basename(path, ".dl")
      text = File.read(path)
      next [] unless form(base, text) == form

      if form == :text
        [vector(base, text, NOTHING_PLANTED),
         *text_edits(base, text).map { |n, t, planted| vector("#{base}_#{n}", t, planted) }]
      else
        [vector(base, text), *edits(base, text).map { |n, t| vector("#{base}_#{n}", t) }]
      end
    end.compact
  end

  # The binary vectors reach every rule but the text reader's own; the text
  # vectors reach those two; both reach every reading.
  def check_coverage(vectors, form)
    text_only = FORMAT.rows(:text_only).map(&:rule)
    rules = form == :text ? text_only : FORMAT.rows(:refusal_rule).map(&:name) - text_only
    reached = vectors.filter_map { _1.refusal&.first }.uniq
    missing = rules - reached
    readings = %i[complete partial refused] - vectors.map(&:reading).uniq
    return if missing.empty? && readings.empty?

    raise "the #{form} vectors reach no case of #{(missing + readings).join(', ')}"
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
          \t\t    .memory = #{limits[:memory]}, .fuel = #{limits[:fuel]},
          \t\t    .loads = #{limits[:loads]} },
          \t\t.cost_profile = #{engine.cost_profile},
          \t\t.event_bytes = #{engine.event_bytes},
          \t\t.requires = #{m.rows(:requires, trace: id).first&.bytes || 0},
          \t\t.reading = SMLM_TRACE_STATUS_#{v.reading.upcase},
          \t\t.rule = #{rule ? "SMLM_TRACE_REFUSAL_RULE_#{rule.upcase}" : '0'},
          \t\t.sequence = #{sequence},
          \t\t.line = #{v.line || 0},
          \t},
        C
      end
  end

  def render(binary, text)
    parts = binary.map { c_vector(_1) }
    text_parts = text.map { c_vector(_1) }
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

      #{(parts + text_parts).map(&:first).join("\n")}
      /* The cases written in the binary form, and their edits. */
      static const smlm_trace_vector_t smlm_trace_vectors[] = {
      #{parts.map(&:last).join}};

      #define\tSMLM_TRACE_VECTOR_COUNT\t#{binary.size}

      /* The cases written in the text form, and their edits. */
      static const smlm_trace_vector_t smlm_trace_text_vectors[] = {
      #{text_parts.map(&:last).join}};

      #define\tSMLM_TRACE_TEXT_VECTOR_COUNT\t#{text.size}

      #endif /* !SMLM_TRACE_VECTORS_H */
    C
  end

  def main(argv)
    dir = argv.fetch(0)
    binary = vectors(:binary)
    text = vectors(:text)
    check_coverage(binary, :binary)
    check_coverage(text, :text)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "smlm_trace_vectors.h")
    text = render(binary, text)
    return 0 if File.file?(path) && File.binread(path) == text

    File.binwrite("#{path}.tmp", text)
    File.rename("#{path}.tmp", path)
    0
  end
end

exit TraceVectors.main(ARGV) if $PROGRAM_NAME == __FILE__
