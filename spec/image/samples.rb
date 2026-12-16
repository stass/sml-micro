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
  # four bytes a word. The bounds of 2^24 units and 65,536 words are not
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

  # The end of a directory of seven records: header, then 12 bytes a record.
  DIR_END = 32 + 7 * 12

  module_function

  def program = @program ||= Strata.program(files: [CODE_UNIT, RULES])

  def align(bytes) = (bytes + 3) / 4 * 4

  # The shift of each field of a function word, from image.dl's rows, so
  # that no sample packs a word by a layout of its own.
  def shifts = @shifts ||= program.database.check!.rows(:word_field, word: :function).to_h { [_1.name, _1.shift] }

  def function_word(entry, last_slot) = (entry << shifts.fetch(:entry)) | (last_slot << shifts.fetch(:last_slot))

  # The image as facts text: words are [entry, last slot] pairs; the table
  # holds them unless table_bytes says otherwise.
  def form_image(id, code_bytes:, words: [], table_bytes: 4 * words.size)
    code_at = DIR_END + align(table_bytes)
    records = (3..7).each_with_index.map do |kind, x|
      "  record(index: #{x}, kind: #{kind}, flags: 0, offset: #{DIR_END}, bytes: 0).\n"
    end
    rows = words.each_with_index.map do |(entry, last_slot), f|
      "  function_word(fn: #{f}, value: #{function_word(entry, last_slot)}).\n"
    end
    "image(id: :#{id}) {\n" \
      "  image_header(header_bytes: 32, total_bytes: #{code_at + align(code_bytes)}, directory_offset: 32, " \
      "section_count: 7).\n" \
      "#{records.join}" \
      "  record(index: 5, kind: 2, flags: 0, offset: #{DIR_END}, bytes: #{table_bytes}).\n" \
      "  record(index: 6, kind: 1, flags: 0, offset: #{code_at}, bytes: #{code_bytes}).\n" \
      "#{rows.join}}\n"
  end

  # The database of one image of the form rules, whose id is :f.
  def form_database(**image) = program.database(text: form_image(:f, **image), name: "form")
end
