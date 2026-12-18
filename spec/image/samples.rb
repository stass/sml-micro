# frozen_string_literal: true

require "strata"

# The images of the form rules (part 3 of image.dl) that decoders are tested
# on. Each is an image whose only nonempty sections are the function table
# and then the code section, so that sections of any size break no
# container rule. test_image.rb asserts each one's verdict; tools/gen/
# vectors.rb writes each, with the verdict its model derives, as a vector
# of the runtime's admission test.
module ImageSamples
  DIR = __dir__
  RULES = File.join(DIR, "image.dl")
  CODE_UNIT = File.join(DIR, "..", "isa", "code_unit.dl")
  OBJECT = File.join(DIR, "..", "layout", "object.dl")

  # By name: the byte count of the code section, the function words as
  # [entry, last slot] pairs, and the byte count of the table when it is not
  # a whole word each. The bounds of 2^24 units and 65,536 words are not
  # here: test_image.rb and the runtime's test state them directly.
  FORMS = {
    one_function: { code_bytes: 2, words: [[0, 0]] },
    last_slot_255: { code_bytes: 2, words: [[0, 255]] },
    no_function_no_code: { code_bytes: 0 },
    code_section_odd: { code_bytes: 3, words: [[0, 0]] },
    # Design 9 "Execution contract": a function table of five bytes.
    table_partial_word: { code_bytes: 2, words: [[0, 0]], table_bytes: 5 },
    first_entry_not_zero: { code_bytes: 4, words: [[1, 0]] },
    # README finding 1: two equal entries name function 1.
    equal_entries: { code_bytes: 4, words: [[0, 0], [0, 0]] },
    # README finding 1: entries 0, 5 and 3 over four units name function 1, whose entry
    # is not below the count; function 2 is not above the one before it.
    entries_in_table_order: { code_bytes: 8, words: [[0, 0], [5, 0], [3, 0]] },
    # README finding 1: one word over no code names function 0, which has no code unit.
    function_over_no_code: { code_bytes: 0, words: [[0, 0]] },
    # Code and no function: the refusal names no function.
    code_without_function: { code_bytes: 2 },
    # The rules are tried in rank order: each image breaks two of them.
    odd_code_partial_table: { code_bytes: 3, words: [[0, 0]], table_bytes: 5 },
    partial_table_bad_entry: { code_bytes: 2, words: [[1, 0]], table_bytes: 5 }
  }.freeze

  module_function

  def program = @program ||= Strata.program(files: [CODE_UNIT, OBJECT, RULES])

  # The facts of image.dl alone, which every sample is laid out by, so that
  # no sample states a size, kind or alignment of its own.
  def facts = @facts ||= program.database.check!

  def layout_bytes(name) = facts.fetch(:layout, name:).bytes

  def kind(name) = facts.fetch(:section_kind, name:).id

  def word_bytes = facts.fetch(:word, name: :function).bytes

  def align(bytes)
    a = facts.fetch(:constant, name: :alignment).value
    (bytes + a - 1) / a * a
  end

  # The shift of each field of a function word, from image.dl's rows, so
  # that no sample packs a word by a layout of its own.
  def shifts = @shifts ||= facts.rows(:word_field, word: :function).to_h { [_1.name, _1.shift] }

  def function_word(entry, last_slot) = (entry << shifts.fetch(:entry)) | (last_slot << shifts.fetch(:last_slot))

  # The image as facts text: words are [entry, last slot] pairs; the table
  # holds them unless table_bytes says otherwise. The directory holds a
  # record of every section that is not optional: the empty ones in the
  # order of their kinds, then the function table, then the code section,
  # then the shape section when shapes gives one (shape_rows).
  def form_image(id, code_bytes:, words: [], table_bytes: word_bytes * words.size, shapes: nil)
    table, code, shape_kind = kind("Functions"), kind("Code"), kind("Shapes")
    placed = shapes ? [table, code, shape_kind] : [table, code]
    empty = facts.rows(:section_kind, optional: 0).map(&:id).sort - placed
    header = layout_bytes(:header)
    dir_end = header + (empty.size + placed.size) * layout_bytes(:directory_record)
    code_at = dir_end + align(table_bytes)
    shapes_at = code_at + align(code_bytes)
    shape_bytes, shape_text = shapes ? shape_rows(**shapes) : [0, ""]
    records = empty.each_with_index.map do |k, x|
      "  record(index: #{x}, kind: #{k}, flags: 0, offset: #{dir_end}, bytes: 0).\n"
    end
    if shapes
      records << "  record(index: #{empty.size + 2}, kind: #{shape_kind}, flags: 0, " \
                 "offset: #{shapes_at}, bytes: #{shape_bytes}).\n"
    end
    rows = words.each_with_index.map do |(entry, last_slot), f|
      "  function_word(fn: #{f}, value: #{function_word(entry, last_slot)}).\n"
    end
    "image(id: :#{id}) {\n" \
      "  image_header(header_bytes: #{header}, total_bytes: #{shapes_at + align(shape_bytes)}, " \
      "directory_offset: #{header}, section_count: #{empty.size + placed.size}).\n" \
      "#{records.join}" \
      "  record(index: #{empty.size}, kind: #{table}, flags: 0, offset: #{dir_end}, bytes: #{table_bytes}).\n" \
      "  record(index: #{empty.size + 1}, kind: #{code}, flags: 0, offset: #{code_at}, bytes: #{code_bytes}).\n" \
      "#{rows.join}#{shape_text}}\n"
  end

  # The database of one image of the form rules, whose id is :f.
  def form_database(**image) = program.database(text: form_image(:f, **image), name: "form")

  # ---- part 4: the shape section ------------------------------------------

  # The shift of each field of the two words of a shape entry, and the id of
  # each kind, from the facts, so that no sample packs an entry by a layout
  # of its own.
  def field_shifts(word) = facts.rows(:word_field, word:).to_h { [_1.name, _1.shift] }
  def kind_id(name) = facts.fetch(:shape_kind, name:).id
  def bound(id) = facts.fetch(:bound, id:).n

  def pack(word, **fields)
    shifts = field_shifts(word)
    fields.sum { |name, value| value << shifts.fetch(name) }
  end

  # One entry as [form, names]: kind is a shape_kind name or, for a kind
  # that object.dl does not have, its number.
  def entry(kind, width: 0, slots: 0, bitmap_index: 0, link: 0)
    k = kind.is_a?(Integer) ? kind : kind_id(kind)
    [pack(:shape_form, kind: k, width:, slots:), pack(:shape_names, bitmap_index:, link:)]
  end

  # The shape ID of the entry at index x.
  def shape_id(index) = index + bound(:builtin_shapes)

  # The section's size and facts: the count in its head (count: nil for a
  # section without one), the entries the case states, and bitmap_words
  # words after them, unless bytes says otherwise.
  def shape_rows(entries: [], count: entries.size, bitmap_words: 0, bytes: nil)
    head = layout_bytes(:shape_head)
    entry_size = facts.fetch(:entry_bytes).bytes
    bytes ||= head + entry_size * entries.size + bound(:word_bytes) * bitmap_words
    rows = entries.each_with_index.map do |(form, names), x|
      "  shape_entry(index: #{x}, form: #{form}, names: #{names}).\n"
    end
    [bytes, "#{"  shape_count(count: #{count}).\n" if count}#{rows.join}"]
  end

  # The images of the shape rules, by name: an image of one function and
  # one code unit, and its shape section. The valid table holds a shape of
  # every kind; each other sample breaks one rule.
  def shapes(**section) = { code_bytes: 2, words: [[0, 0]], shapes: section }

  def shape_samples
    @shape_samples ||= {
      # A record of three words and a cell of one share bitmap word 0; a
      # closure of function 0 with two captures reads word 1; arrays of a
      # run of two slots, of bytes, and of elements of no slot; the vector
      # of the byte array (shape ID 8).
      every_kind: shapes(bitmap_words: 2, entries: [
        entry(:record, slots: 3, link: 1), entry(:cell, slots: 1),
        entry(:closure, slots: 2, bitmap_index: 1, link: 0), entry(:array, slots: 2),
        entry(:array, width: 1), entry(:array, width: 2), entry(:array),
        entry(:vector, link: shape_id(4))
      ]),
      no_shape: shapes(entries: []),
      partial_head: shapes(count: nil, bytes: 2),
      partial_word: shapes(entries: [entry(:array)], bytes: 14),
      entries_past_end: shapes(count: 2, entries: [entry(:array)]),
      kind_unknown: shapes(entries: [entry(5)]),
      width_unknown: shapes(entries: [entry(:array, width: 3)]),
      width_on_record: shapes(entries: [entry(:record, width: 1)]),
      link_on_array: shapes(entries: [entry(:array, link: 1)]),
      slots_on_packed_array: shapes(bitmap_words: 1, entries: [entry(:array, width: 2, slots: 1)]),
      bitmap_without_slots: shapes(bitmap_words: 2, entries: [entry(:record, bitmap_index: 1)]),
      record_too_large: shapes(bitmap_words: 9, entries: [entry(:record, slots: bound(:object_payload_words) + 1)]),
      record_at_limit: shapes(bitmap_words: 8, entries: [entry(:record, slots: bound(:object_payload_words))]),
      run_too_large: shapes(bitmap_words: 2049,
                            entries: [entry(:array, slots: bound(:element_payload_words) + 1)]),
      run_at_limit: shapes(bitmap_words: 2048, entries: [entry(:array, slots: bound(:element_payload_words))]),
      bitmap_outside: shapes(bitmap_words: 1, entries: [entry(:record, slots: 33)]),
      bitmap_index_outside: shapes(bitmap_words: 1, entries: [entry(:cell, slots: 1, bitmap_index: 1)]),
      closure_function_missing: shapes(entries: [entry(:closure, link: 1)]),
      vector_of_byte_string: shapes(entries: [entry(:vector, link: facts.fetch(:builtin_shape, name: :byte_string).id)]),
      vector_of_vector: shapes(entries: [entry(:array), entry(:vector, link: shape_id(0)),
                                         entry(:vector, link: shape_id(1))]),
      vector_of_closure: shapes(entries: [entry(:closure), entry(:vector, link: shape_id(0))]),
      vector_past_table: shapes(entries: [entry(:vector, link: shape_id(1))]),
      # Two rules, the later one at the lesser shape: the first by rank is
      # reported.
      two_rules: shapes(entries: [entry(:record, slots: bound(:object_payload_words) + 1), entry(6)])
    }
  end
end
