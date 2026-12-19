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
  # then the shape section when shapes gives one (shape_rows), then the
  # constant section when constants gives one (constant_rows), then the
  # root-map table when root_maps gives one (root_map_rows).
  def form_image(id, code_bytes:, words: [], table_bytes: word_bytes * words.size, shapes: nil,
                 constants: nil, root_maps: nil)
    table, code = kind("Functions"), kind("Code")
    after = []
    after << [kind("Shapes"), *shape_rows(**shapes)] if shapes
    after << [kind("Constants"), *constant_rows(**constants)] if constants
    after << [kind("Root maps"), *root_map_rows(**root_maps)] if root_maps
    placed = [table, code] + after.map(&:first)
    empty = facts.rows(:section_kind, optional: 0).map(&:id).sort - placed
    header = layout_bytes(:header)
    dir_end = header + (empty.size + placed.size) * layout_bytes(:directory_record)
    code_at = dir_end + align(table_bytes)
    at = code_at + align(code_bytes)
    records = empty.each_with_index.map do |k, x|
      "  record(index: #{x}, kind: #{k}, flags: 0, offset: #{dir_end}, bytes: 0).\n"
    end
    texts = after.each_with_index.map do |(k, bytes, text), x|
      records << "  record(index: #{empty.size + 2 + x}, kind: #{k}, flags: 0, offset: #{at}, bytes: #{bytes}).\n"
      at += align(bytes)
      text
    end
    rows = words.each_with_index.map do |(entry, last_slot), f|
      "  function_word(fn: #{f}, value: #{function_word(entry, last_slot)}).\n"
    end
    "image(id: :#{id}) {\n" \
      "  image_header(header_bytes: #{header}, total_bytes: #{at}, " \
      "directory_offset: #{header}, section_count: #{empty.size + placed.size}).\n" \
      "#{records.join}" \
      "  record(index: #{empty.size}, kind: #{table}, flags: 0, offset: #{dir_end}, bytes: #{table_bytes}).\n" \
      "  record(index: #{empty.size + 1}, kind: #{code}, flags: 0, offset: #{code_at}, bytes: #{code_bytes}).\n" \
      "#{rows.join}#{texts.join}}\n"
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
    [pack(:shape_form, kind: k, width:, bitmap_index:), pack(:shape_names, slots:, link:)]
  end

  # The shape ID of the entry at index x.
  def shape_id(index) = index + bound(:builtin_shapes)

  # The section's size and facts: the count in its head (count: nil for a
  # section without one), the entries the case states, and bitmap_words
  # words after them, the first of them the values in bitmap, unless bytes
  # says otherwise.
  def shape_rows(entries: [], count: entries.size, bitmap_words: 0, bitmap: [], bytes: nil)
    head = layout_bytes(:shape_head)
    entry_size = facts.fetch(:entry_bytes).bytes
    bytes ||= head + entry_size * entries.size + bound(:word_bytes) * [bitmap_words, bitmap.size].max
    rows = entries.each_with_index.map do |(form, names), x|
      "  shape_entry(index: #{x}, form: #{form}, names: #{names}).\n"
    end
    bits = bitmap.each_with_index.reject { |v, _| v.zero? }.map do |v, x|
      "  shape_bitmap(index: #{x}, value: #{v}).\n"
    end
    [bytes, "#{"  shape_count(count: #{count}).\n" if count}#{rows.join}#{bits.join}"]
  end

  # The images of the shape rules, by name: an image of one function and
  # one code unit, and its shape section. The valid table holds a shape of
  # every kind; each other sample breaks one rule.
  def shapes(**section) = { code_bytes: 2, words: [[0, 0]], shapes: section }

  def shape_samples
    @shape_samples ||= {
      # A constructor shape of three words and a cell of one share bitmap word 0; a
      # closure of function 0 with two captures reads word 1; arrays of a
      # run of two slots, of bytes, and of elements of no slot; the vector
      # of the byte array (shape ID 8).
      every_kind: shapes(bitmap_words: 2, entries: [
        entry(:constructor, slots: 3, link: 1), entry(:cell, slots: 1),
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
      width_on_constructor: shapes(entries: [entry(:constructor, width: 1)]),
      link_on_array: shapes(entries: [entry(:array, link: 1)]),
      slots_on_packed_array: shapes(bitmap_words: 1, entries: [entry(:array, width: 2, slots: 1)]),
      bitmap_without_slots: shapes(bitmap_words: 2, entries: [entry(:constructor, bitmap_index: 1)]),
      constructor_too_large: shapes(bitmap_words: 9, entries: [entry(:constructor, slots: bound(:object_payload_words) + 1)]),
      constructor_at_limit: shapes(bitmap_words: 8, entries: [entry(:constructor, slots: bound(:object_payload_words))]),
      run_at_limit: shapes(bitmap_words: 1, entries: [entry(:array, slots: bound(:element_words))]),
      run_too_large: shapes(bitmap_words: 1, entries: [entry(:array, slots: bound(:element_words) + 1)]),
      bitmap_outside: shapes(bitmap_words: 1, entries: [entry(:constructor, slots: 33)]),
      bitmap_index_outside: shapes(bitmap_words: 1, entries: [entry(:cell, slots: 1, bitmap_index: 1)]),
      closure_function_missing: shapes(entries: [entry(:closure, link: 1)]),
      vector_of_byte_string: shapes(entries: [entry(:vector, link: facts.fetch(:builtin_shape, name: :byte_string).id)]),
      vector_of_vector: shapes(entries: [entry(:array), entry(:vector, link: shape_id(0)),
                                         entry(:vector, link: shape_id(1))]),
      vector_of_closure: shapes(entries: [entry(:closure), entry(:vector, link: shape_id(0))]),
      vector_past_table: shapes(entries: [entry(:vector, link: shape_id(1))]),
      # Two rules, the later one at the lesser shape: the first by rank is
      # reported.
      two_rules: shapes(entries: [entry(:constructor, slots: bound(:object_payload_words) + 1), entry(6)])
    }
  end

  # ---- part 5: the constant section ---------------------------------------

  # A header and an image reference, packed by object.dl's bounds.
  def header(shape, size) = (shape << bound(:object_header_shape_shift)) | size
  def ref(offset) = (1 << bound(:image_reference_bit)) | offset

  # One constant as [header, size, payload words]: size is the payload's
  # unless given, for a large object whose words past the payload given are
  # zero.
  def object(shape, payload = [], size: payload.size) = [header(shape, size), size, payload]
  def builtin(name) = facts.fetch(:builtin_shape, name:).id

  # The section's size and facts: the objects one after the other, unless
  # bytes says otherwise. Only the words that are not zero are stated.
  def constant_rows(objects: [], bytes: nil)
    at = 0
    rows = []
    objects.each do |head, size, payload|
      [head, *payload].each_with_index do |v, x|
        rows << "  constant_word(index: #{at + x}, value: #{v}).\n" unless v.zero?
      end
      at += 1 + size
    end
    [bytes || bound(:word_bytes) * at, rows.join]
  end

  # The shape table of every constant sample, by shape ID: a constructor shape of two
  # words whose first is a reference (4), a closure of function 0 with one
  # captured reference (5), an array of bytes (6) and its vector (7), an
  # array of a run of two slots whose first is a reference (8) and its vector
  # (9), an array of elements of no slot (10) and its vector (11), a cell
  # (12), a constructor shape of no word with tag 2, as the singleton of a nullary
  # constructor (13), and an array of two-byte elements (14) and its vector
  # (15).
  def constant_shapes
    { bitmap: [0b01, 0b1, 0b01], entries: [
      entry(:constructor, slots: 2, bitmap_index: 0, link: 1), entry(:closure, slots: 1, bitmap_index: 1),
      entry(:array, width: 1), entry(:vector, link: 6),
      entry(:array, slots: 2, bitmap_index: 2), entry(:vector, link: 8),
      entry(:array), entry(:vector, link: 10),
      entry(:cell, slots: 1, bitmap_index: 1), entry(:constructor, link: 2),
      entry(:array, width: 2), entry(:vector, link: 14)
    ] }
  end

  def with_constants(*objects, bytes: nil, shapes: constant_shapes)
    { code_bytes: 2, words: [[0, 0]], shapes:, constants: { objects:, bytes: } }
  end

  # The constant section at its bound: byte strings of the largest size,
  # then one a word shorter, filling max_constant_bytes exactly.
  def constants_at_bound
    words = bound(:max_constant_bytes) / bound(:word_bytes)
    largest = bound(:element_payload_words)
    full, rest = words.divmod(1 + largest)
    bytes = ->(size) { object(builtin(:byte_string), [bound(:word_bytes) * (size - 1)], size:) }
    with_constants(*Array.new(full) { bytes.(largest) }, bytes.(rest - 1))
  end

  def constant_samples
    bytes, bits = builtin(:byte_string), builtin(:bit_string)
    @constant_samples ||= {
      # One constant of every shape a constant may have; the byte string at
      # 0 and the constructor object at 32 are each named by two references.
      every_constant: with_constants(
        object(bytes, [3, 0x636261]),                 # 0: "abc"
        object(bits, [33, 0xffffffff, 1]),            # 12: 33 bits
        object(13),                                   # 28: a nullary constructor
        object(4, [ref(0), ref(4)]),                  # 32: the second word is no reference
        object(5, [ref(32)]),                         # 44: a closure
        object(7, [5, 0x04030201, 5]),                # 52: five bytes
        object(9, [ref(0), 7, ref(32), 0]),           # 68: two elements
        object(11, [bound(:max_count)]),              # 88: a unit vector of the largest count
        object(15, [3, 0x00020001, 3]),               # 96: three u16
        object(bytes, [0])                            # 112: no byte
      ),
      # Several references name one object, and a constant names itself or
      # one that names it back.
      shared: with_constants(object(bytes, [1, 0x41]), object(4, [ref(0), 0]), object(4, [ref(0), 0]),
                        object(9, [ref(0), 0, ref(0), 0])),
      cycle: with_constants(object(4, [ref(0), 0]), object(4, [ref(24), 0]), object(4, [ref(12), 0])),
      # Null in every reference slot.
      nulls: with_constants(object(4, [0, 0]), object(5, [0]), object(9, [0, 0, 0, 0])),
      # Nonzero padding, which no step reads and neither checker checks (design
      # 6 "References and views"): "abc" with a fourth byte, 33 bits with
      # every bit of the last word set, and three u16 with a fourth.
      nonzero_padding: with_constants(object(bytes, [3, 0xff636261]), object(bits, [33, 0, 0xffffffff]),
                                      object(15, [3, 0x00020001, 0xffff0003])),
      no_constant: with_constants,
      partial_word: with_constants(bytes: 6),
      past_bound: with_constants(bytes: bound(:max_constant_bytes) + bound(:word_bytes)),
      incomplete: with_constants(object(bytes, [8], size: 3), bytes: 12),
      # The count word of an incomplete object would lie at the end of the section.
      incomplete_count_word: with_constants(object(bytes, [0]), object(bytes, [], size: 2), bytes: 12),
      shape_past_table: with_constants(object(16)),
      header_clear_bit_set:
        with_constants([1 << bound(:object_header_clear_bit), 0, []]),
      cell: with_constants(object(12, [0])),
      array: with_constants(object(6, [1, 0x41])),
      loan_descriptor: with_constants(object(builtin(:loan_descriptor))),
      writer_record: with_constants(object(builtin(:writer_record))),
      # The count past max_count, in the size of the admitted unit vector.
      count_past_int: with_constants(object(11, [bound(:max_count) + 1])),
      record_size: with_constants(object(4, [0])),
      byte_string_size: with_constants(object(bytes, [9, 0])),
      bit_string_size: with_constants(object(bits, [33, 0])),
      no_count_word: with_constants(object(7)),
      part_of_element: with_constants(object(9, [0, 0, 0])),
      reference_inside: with_constants(object(bytes, [3, 0x636261]), object(4, [ref(8), 0])),
      reference_unaligned: with_constants(object(bytes, [0]), object(4, [ref(2), 0])),
      reference_to_process: with_constants(object(4, [8, 0])),
      reference_past_section: with_constants(object(4, [ref(12), 0])),
      reference_in_element: with_constants(object(bytes, [0]), object(9, [ref(0), 0, ref(4), 0])),
      # Two rules, the later one at the lesser offset: the first by rank is
      # reported.
      two_rules: with_constants(object(16), object(bytes, [16], size: 5), bytes: 12),
      # A verifier rule broken at 0 and an admission rule at 12: admission's
      # is reported, since the verifier tries its own on admitted code only.
      verifier_and_admission: with_constants(object(4, [8, 0]), object(11, [bound(:max_count) + 1])),
      # A closure shape that names no function is the shape rules' refusal.
      closure_function_missing: with_constants(object(4, [0, 0]), shapes: { entries: [entry(:closure, link: 1)] })
    }
  end

  # ---- part 6: the root-map table -------------------------------------------

  # A key word from its PC and window, by the fields' shifts.
  def map_key(pc, window) = pack(:root_map_key, map_pc: pc, map_window: window)

  # The table's size and facts: one entry for each [key, bits], unless bytes
  # says otherwise. Only the entries with a word that is not zero are stated.
  def root_map_rows(entries: [], bytes: nil)
    rows = entries.each_with_index.filter_map do |(key, bits), x|
      "  root_map_entry(index: #{x}, key: #{key}, bits: #{bits}).\n" unless key.zero? && bits.zero?
    end
    [bytes || facts.fetch(:constant, name: :root_map_entry_bytes).value * entries.size, rows.join]
  end

  def with_maps(*entries, bytes: nil, constants: { objects: [] })
    { code_bytes: 2, words: [[0, 0]], shapes: constant_shapes, constants:, root_maps: { entries:, bytes: } }
  end

  def root_map_samples
    @root_map_samples ||= {
      # Slots 0, 2, 33 and 255 at PC 0, slot 0 at PC 2, a PC past the code
      # and the largest key, whose PC no code reaches.
      every_window: with_maps([map_key(0, 0), 0b101], [map_key(0, 1), 0b10], [map_key(0, 7), 1 << 31],
                              [map_key(2, 0), 1], [map_key(1000, 0), 1 << 31], [0xffffffff, 1]),
      no_map: with_maps,
      part_of_entry: with_maps([map_key(0, 0), 1], bytes: 12),
      part_of_word: with_maps(bytes: 6),
      duplicate_key: with_maps([map_key(0, 0), 1], [map_key(2, 0), 1], [map_key(2, 0), 2]),
      descending: with_maps([map_key(2, 0), 1], [map_key(0, 0), 1], [map_key(0, 1), 1]),
      unstated_entries: with_maps([0, 0], [0, 0]),
      after_constant_refusal: with_maps([map_key(2, 0), 1], [map_key(0, 0), 1],
                                        constants: { objects: [object(16)] }),
      before_constant_verifier_rule: with_maps([map_key(2, 0), 1], [map_key(0, 0), 1],
                                               constants: { objects: [object(4, [8, 0])] })
    }
  end
end
