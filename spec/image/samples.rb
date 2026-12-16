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

  def program = @program ||= Strata.program(files: [CODE_UNIT, RULES])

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
  # order of their kinds, then the function table, then the code section.
  def form_image(id, code_bytes:, words: [], table_bytes: word_bytes * words.size)
    table, code = kind("Functions"), kind("Code")
    empty = facts.rows(:section_kind, optional: 0).map(&:id).sort - [table, code]
    header = layout_bytes(:header)
    dir_end = header + (empty.size + 2) * layout_bytes(:directory_record)
    code_at = dir_end + align(table_bytes)
    records = empty.each_with_index.map do |k, x|
      "  record(index: #{x}, kind: #{k}, flags: 0, offset: #{dir_end}, bytes: 0).\n"
    end
    rows = words.each_with_index.map do |(entry, last_slot), f|
      "  function_word(fn: #{f}, value: #{function_word(entry, last_slot)}).\n"
    end
    "image(id: :#{id}) {\n" \
      "  image_header(header_bytes: #{header}, total_bytes: #{code_at + align(code_bytes)}, " \
      "directory_offset: #{header}, section_count: #{empty.size + 2}).\n" \
      "#{records.join}" \
      "  record(index: #{empty.size}, kind: #{table}, flags: 0, offset: #{dir_end}, bytes: #{table_bytes}).\n" \
      "  record(index: #{empty.size + 1}, kind: #{code}, flags: 0, offset: #{code_at}, bytes: #{code_bytes}).\n" \
      "#{rows.join}}\n"
  end

  # The database of one image of the form rules, whose id is :f.
  def form_database(**image) = program.database(text: form_image(:f, **image), name: "form")
end
