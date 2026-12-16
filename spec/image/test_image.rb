# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/image/test_image.rb
require "minitest/autorun"
require "strata"

class TestImage < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "image.dl")
  CODE_UNIT = File.join(DIR, "..", "isa", "code_unit.dl")
  PROGRAM = Strata.program(files: [CODE_UNIT, RULES])

  def case_file(name) = File.join(DIR, "cases", "#{name}.dl")

  # Cases state image, image_header, record and function_word, which image.dl
  # does not state, so they are loaded as facts sources.
  def db(*names, patch: nil)
    program = patch ? Strata.program(files: [CODE_UNIT], text: patch.call(File.read(RULES))) : PROGRAM
    program.database(files: names.map { case_file(_1) })
  end

  # A broken image: the text of cases/base.dl with its image renamed to `id`
  # and each [from, to] edit applied once; an edit that finds nothing fails.
  def derived(id, *edits)
    text = File.read(case_file("base")).gsub(":base", ":#{id}")
    edits.each do |from, to|
      raise "no #{from.inspect} in base.dl" unless text.include?(from)

      text = text.sub(from, to)
    end
    PROGRAM.database(text: text, name: "base+#{id}")
  end

  def derived_findings(id, *edits) = derived(id, *edits).check.findings.map { summary(_1) }

  def summary(finding)
    case finding
    when Strata::Violation then [:violation, finding.label, finding.bindings]
    when Strata::Duplicate then [:duplicate, finding.relation, finding.key]
    when Strata::Missing then [:missing, finding.relation, finding.key]
    when Strata::Misfit then [:misfit, finding.row.to_h, finding.column]
    when Strata::Dangling then [:dangling, finding.row.to_h, *finding.columns]
    else finding
    end
  end


  def assert_derived(expected, id, *edits)
    assert_equal expected.sort_by(&:to_s), derived_findings(id, *edits).sort_by(&:to_s)
  end

  def findings(*names, **opts) = db(*names, **opts).check.findings.map { summary(_1) }

  # Complete list, compared without regard to the order of the findings.
  def assert_findings(expected, *names, **opts)
    assert_equal expected.sort_by(&:to_s), findings(*names, **opts).sort_by(&:to_s)
  end

  # ---- part 1: the format -------------------------------------------------

  def test_format_is_clean
    assert_equal [], findings
  end

  def test_header_fields
    m = db.check!
    fields = m.rows(:field, layout: :header).sort_by(&:offset).map { [_1.offset, _1.size, _1.name] }
    assert_equal [[0, 4, :magic], [4, 1, :major], [5, 1, :minor], [6, 2, :header_bytes],
                  [8, 4, :total_bytes], [12, 4, :required_features], [16, 4, :directory_offset],
                  [20, 2, :section_count], [22, 2, :cost_profile], [24, 2, :process_class_count],
                  [26, 2, :import_abi], [28, 4, :crc32]], fields
    assert_equal 32, fields.sum { _1[1] }
    rec = m.rows(:field, layout: :directory_record).sort_by(&:offset).map { [_1.offset, _1.size, _1.name] }
    assert_equal [[0, 2, :kind], [2, 2, :flags], [4, 4, :offset], [8, 4, :bytes]], rec
    assert_equal 12, rec.sum { _1[1] }
  end

  def test_section_kinds
    m = db.check!
    assert_equal (1..8).to_a, m.rows(:section_kind).map(&:id).sort
    assert_equal [8], m.rows(:section_kind, optional: 1).map(&:id)
  end

  def test_header_gap_and_overlap
    patch = ->(t) { t.sub("name: :required_features, offset: 12", "name: :required_features, offset: 13") }
    assert_findings [[:violation, :field_gap, { l: :header, a: :total_bytes, oa: 8, sa: 4, e: 12, n: 32 }],
                     [:violation, :field_gap, { l: :header, a: :required_features, oa: 13, sa: 4, e: 17, n: 32 }],
                     [:violation, :field_overlap, { l: :header, a: :required_features, oa: 13, sa: 4,
                                                    b: :directory_offset, ob: 16 }]],
                    patch: patch
  end

  def test_header_size_mismatch
    patch = ->(t) { t.sub("name: :crc32, offset: 28, size: 4", "name: :crc32, offset: 28, size: 2") }
    assert_findings [[:violation, :field_size_not_type_size, { l: :header, n: :crc32, t: :u32, s: 2, z: 4 }],
                     [:violation, :field_gap, { l: :header, a: :crc32, oa: 28, sa: 2, e: 30, n: 32 }],
                     [:violation, :layout_size_mismatch, { l: :header, n: 32, t: 30 }]],
                    patch: patch
  end

  def test_directory_record_size
    patch = ->(t) { t.sub("layout(name: :directory_record, bytes: 12)", "layout(name: :directory_record, bytes: 16)") }
    assert_findings [[:violation, :field_gap, { l: :directory_record, a: :bytes, oa: 8, sa: 4, e: 12, n: 16 }],
                     [:violation, :layout_size_mismatch, { l: :directory_record, n: 16, t: 12 }]],
                    patch: patch
  end

  def test_layout_not_from_zero
    patch = ->(t) { t.sub(/^ *field\(name: :kind,.*\n/, "") }
    labels = findings(patch: patch).select { _1[0] == :violation }.map { _1[1] }
    assert_includes labels, :layout_not_from_zero
  end

  def test_kind_gap
    patch = ->(t) { t.sub(/^section_kind\(id: 4,.*\n/, "") }
    assert_equal [[:violation, :kind_gap, { k: 5, j: 4 }]], findings(patch: patch)
  end

  def test_kinds_not_from_one
    patch = ->(t) { t.sub(/^section_kind\(id: 1,.*\n/, "") }
    assert_findings [[:violation, :kinds_not_from_one, {}], [:violation, :kind_gap, { k: 2, j: 1 }]],
                    patch: patch
  end

  def test_two_optional_kinds
    patch = ->(t) { t.sub('name: "Root maps", optional: 0', 'name: "Root maps", optional: 1') }
    assert_findings [[:violation, :optional_kind_count, { n: 2 }],
                     [:violation, :optional_kind_not_debug, { k: 7, m: "Root maps" }]],
                    patch: patch
  end

  def test_optional_kind_must_be_debug
    patch = lambda { |t|
      t.sub('name: "Root maps", optional: 0', 'name: "Root maps", optional: 1')
       .sub('name: "Debug metadata", optional: 1', 'name: "Debug metadata", optional: 0')
    }
    assert_equal [[:violation, :optional_kind_not_debug, { k: 7, m: "Root maps" }]], findings(patch: patch)
  end

  # ---- part 2: images -----------------------------------------------------
  # Cases that are a small edit of cases/base.dl are derived (see `derived`).

  # A file case's images are also admitted by the form rules.
  def assert_admitted(model, *images)
    assert_equal images.sort, model.rows(:well_formed).map(&:image).sort
    assert_equal [], model.rows(:breach).to_a
  end

  def test_valid_image
    assert_equal [], findings("valid")
    m = db("valid").check!
    assert_admitted m, :valid
    assert_equal [[:valid, 224]], m.rows(:expected_total).map { [_1.image, _1.bytes] }
    assert_equal 128, m.fetch(:dir_end, image: :valid).offset
  end

  # Kinds 1 to 7 present, all empty: the image is the header and the directory.
  def test_valid_empty_image
    assert_equal [], findings("valid_empty")
    m = db("valid_empty").check!
    assert_admitted m, :empty
    assert_equal [[:empty, 116]], m.rows(:expected_total).map { [_1.image, _1.bytes] }
  end

  # The records list the kinds in any order.
  def test_valid_kinds_in_any_order
    assert_equal [], findings("valid_shuffled")
    m = db("valid_shuffled").check!
    assert_admitted m, :shuffled
    assert_equal [5, 3, 7, 1, 2, 6, 4], m.rows(:record).sort_by(&:index).map(&:kind)
    assert_equal [[:shuffled, 188]], m.rows(:expected_total).map { [_1.image, _1.bytes] }
  end

  def test_base_image
    assert_equal [], derived_findings(:base)
    m = derived(:base).check!
    assert_equal [[:base, 188]], m.rows(:expected_total).map { [_1.image, _1.bytes] }
    assert_admitted m, :base
  end

  def test_header_without_undeclared_image
    assert_equal [[:dangling, { image: :ghost, header_bytes: 32, total_bytes: 32, directory_offset: 32,
                                section_count: 0 }, :image]],
                 findings("header_without_image")
  end

  # `image_header` is `one per image`: a declared image with no header is a Missing finding.
  def test_header_missing
    assert_derived [[:missing, :image_header, { image: :nohdr }]], :nohdr,
                   ["  image_header(header_bytes: 32, total_bytes: 188, directory_offset: 32, section_count: 7).\n", ""]
  end

  def test_record_index_negative
    assert_findings [[:violation, :record_index_negative, { i: :negidx, x: -1 }]], "record_index_negative"
  end

  def test_missing_required_kind
    assert_equal [[:violation, :missing_required_kind, { i: :missing_kind, k: 5 }]], findings("missing_kind")
  end

  def test_header_bytes_not_header_size
    assert_derived [[:violation, :header_bytes_not_header_size, { i: :hdr_bytes, h: 28, n: 32 }]],
                   :hdr_bytes, ["header_bytes: 32", "header_bytes: 28"]
  end

  def test_total_unaligned
    assert_derived [[:violation, :total_unaligned, { i: :unaligned, t: 187, a: 4 }]], :unaligned,
                   ["total_bytes: 188", "total_bytes: 187"], ["offset: 176, bytes: 12", "offset: 176, bytes: 11"]
  end

  def test_too_many_sections
    assert_derived [[:violation, :section_count_mismatch, { i: :too_many, c: 33, n: 7 }],
                    [:violation, :too_many_sections, { i: :too_many, c: 33, m: 32 }]],
                   :too_many, ["section_count: 7", "section_count: 33"]
  end

  def test_count_mismatch
    assert_derived [[:violation, :section_count_mismatch, { i: :count_off, c: 6, n: 7 }]],
                   :count_off, ["section_count: 7", "section_count: 6"]
  end

  def test_misaligned
    assert_derived [[:violation, :misaligned_section, { i: :misaligned, x: 2, o: 142, a: 4 }]], :misaligned,
                   ["kind: 3, flags: 0, offset: 140, bytes: 4", "kind: 3, flags: 0, offset: 142, bytes: 2"]
  end

  # The offsets of records 0 and 1 swapped: 128 then 116.
  def test_not_ascending
    assert_derived [[:violation, :sections_not_ascending, { i: :not_ascending, x: 0, o1: 128, y: 1, o2: 116 }]],
                   :not_ascending,
                   ["index: 0, kind: 1, flags: 0, offset: 116", "index: 0, kind: 1, flags: 0, offset: 128"],
                   ["index: 1, kind: 2, flags: 0, offset: 128", "index: 1, kind: 2, flags: 0, offset: 116"]
  end

  # Section 1 is 116..132 and section 2 starts at 128.
  def test_overlap
    assert_derived [[:violation, :sections_overlap, { i: :overlap, x: 0, o1: 116, b1: 16, y: 1, o2: 128 }]],
                   :overlap, ["offset: 116, bytes: 10", "offset: 116, bytes: 16"]
  end

  def test_section_in_directory
    assert_derived [[:violation, :section_in_header_or_directory, { i: :in_directory, x: 0, o: 112, d: 116 }]],
                   :in_directory, ["kind: 1, flags: 0, offset: 116", "kind: 1, flags: 0, offset: 112"]
  end

  def test_section_in_header
    assert_derived [[:violation, :section_in_header_or_directory, { i: :in_header, x: 0, o: 16, d: 116 }]],
                   :in_header, ["kind: 1, flags: 0, offset: 116", "kind: 1, flags: 0, offset: 16"]
  end

  # Kind 1 twice, so kind 2 is missing.
  def test_duplicate_kind
    assert_derived [[:violation, :duplicate_kind, { i: :duplicate_kind, x: 0, k: 1, y: 1 }],
                    [:violation, :missing_required_kind, { i: :duplicate_kind, k: 2 }]],
                   :duplicate_kind, ["index: 1, kind: 2", "index: 1, kind: 1"]
  end

  def test_trailing_data
    assert_derived [[:violation, :trailing_data, { i: :trailing, t: 192, e: 188 }]],
                   :trailing, ["total_bytes: 188", "total_bytes: 192"]
  end

  def test_section_past_end
    assert_derived [[:violation, :section_past_end, { i: :past_end, t: 184, x: 6, o: 176, b: 12 }]],
                   :past_end, ["total_bytes: 188", "total_bytes: 184"]
  end

  def test_nonzero_flags
    assert_derived [[:violation, :nonzero_flags, { i: :flags, x: 1, f: 1 }]],
                   :flags, ["kind: 2, flags: 0", "kind: 2, flags: 1"]
  end

  def test_unknown_kind
    assert_derived [[:dangling, { image: :unknown_kind, index: 6, kind: 9, flags: 0, offset: 176, bytes: 12 }, :kind]],
                   :unknown_kind, ["index: 6, kind: 7", "index: 6, kind: 9"]
  end

  def test_directory_offset
    assert_equal [[:violation, :directory_not_after_header, { i: :dir_off, d: 40, n: 32 }]],
                 findings("directory_offset")
  end

  def test_record_index_gap
    assert_derived [[:violation, :record_index_gap, { i: :index_gap, x: 7, y: 6 }]],
                   :index_gap, ["index: 6, kind: 7", "index: 7, kind: 7"]
  end

  # ---- part 3: the code section and the function table ---------------------

  def test_function_word
    m = db.check!
    assert_equal [[:function, 4]], m.rows(:word).map { [_1.name, _1.bytes] }
    assert_equal [[:entry, 0, 24], [:last_slot, 24, 8]],
                 m.rows(:word_field, word: :function).sort_by(&:shift).map { [_1.name, _1.shift, _1.width] }
  end

  # The bounds are derived: 2^24 code units from the width of the entry, and
  # 65,536 functions from the size of a code unit (spec/isa/code_unit.dl).
  def test_bounds
    m = db.check!
    assert_equal({ alignment: 4, max_sections: 32, max_code_units: 16_777_216, max_functions: 65_536 },
                 m.rows(:constant).to_h { [_1.name, _1.value] })
  end

  def test_form_rules
    m = db.check!
    assert_equal [[1, :code_section_size, :section], [2, :function_table_size, :section],
                  [3, :functions_do_not_tile, :function]],
                 m.rows(:form_rule).sort_by(&:rank).map { [_1.rank, _1.name, _1.place] }
  end

  # Seeded faults of the function word: each patch breaks one constraint.
  def test_word_field_outside_word
    patch = ->(t) { t.sub("name: :last_slot, word: :function, shift: 24", "name: :last_slot, word: :function, shift: 25") }
    assert_findings [[:violation, :word_field_outside_word, { w: :function, f: :last_slot, s: 25, n: 8, b: 4 }]],
                    patch: patch
  end

  def test_word_fields_overlap
    patch = lambda { |t|
      t.sub("shift: 0, width: 24", "shift: 0, width: 25").sub("shift: 24, width: 8", "shift: 24, width: 7")
    }
    assert_findings [[:violation, :word_fields_overlap,
                      { w: :function, f: :entry, s1: 0, n1: 25, g: :last_slot, s2: 24, n2: 7 }]],
                    patch: patch
  end

  def test_word_bits_not_covered
    patch = ->(t) { t.sub("shift: 0, width: 24", "shift: 0, width: 23") }
    assert_findings [[:violation, :word_bits_not_covered, { w: :function, b: 4, t: 31 }]], patch: patch
  end

  # The cases of the form rules are images whose only nonempty sections are
  # the function table and then the code section, so that sections of any
  # size break no container rule. words are [entry, last slot] pairs; the
  # table holds them unless table_bytes says otherwise.
  def form_image(id, code_bytes:, words: [], table_bytes: 4 * words.size)
    code_at = DIR_END + align(table_bytes)
    records = (3..7).each_with_index.map do |kind, x|
      "  record(index: #{x}, kind: #{kind}, flags: 0, offset: #{DIR_END}, bytes: 0).\n"
    end
    rows = words.each_with_index.map do |(entry, last_slot), f|
      "  function_word(fn: #{f}, value: #{(last_slot << 24) | entry}).\n"
    end
    "image(id: :#{id}) {\n" \
      "  image_header(header_bytes: 32, total_bytes: #{code_at + align(code_bytes)}, directory_offset: 32, " \
      "section_count: 7).\n" \
      "#{records.join}" \
      "  record(index: 5, kind: 2, flags: 0, offset: #{DIR_END}, bytes: #{table_bytes}).\n" \
      "  record(index: 6, kind: 1, flags: 0, offset: #{code_at}, bytes: #{code_bytes}).\n" \
      "#{rows.join}}\n"
  end

  # The end of a directory of seven records: header, then 12 bytes a record.
  DIR_END = 32 + 7 * 12

  def align(bytes) = (bytes + 3) / 4 * 4

  def form_db(**image) = PROGRAM.database(text: form_image(:f, **image), name: "form")

  # [the first refusal: its rule, then its function if it names one;
  #  every rule the image breaks; every [rule, function] broken at a
  #  function]. check! asserts that the case has no finding.
  def form(**image) = verdict(form_db(**image).check!)

  def verdict(model)
    [model.rows(:first_refusal).map(&:rule) + model.rows(:first_refusal_function).map(&:fn),
     model.rows(:breach).map(&:rule).sort, model.rows(:breach_at).map { [_1.rule, _1.fn] }.sort]
  end

  def assert_well_formed(**image)
    m = form_db(**image).check!
    assert_equal [[], [], []], verdict(m)
    assert_equal [:f], m.rows(:well_formed).map(&:image)
  end

  # G3: "M1's single function is a table of one word with entry 0."
  def test_one_function
    assert_well_formed(code_bytes: 2, words: [[0, 0]])
    m = form_db(code_bytes: 2, words: [[0, 255]]).check!
    assert_equal [[:entry, 0], [:last_slot, 255]],
                 m.rows(:function_field, fn: 0).sort_by(&:field).map { [_1.field, _1.value] }
  end

  # An image with no function and no code is admitted; no process can be made from it.
  def test_no_function_no_code
    assert_well_formed(code_bytes: 0)
  end

  def test_entry_field_is_24_bits
    m = form_db(code_bytes: 2 * 0x1000000, words: [[0, 1], [0xFFFFFF, 2]]).check!
    assert_equal [[0, :entry, 0], [0, :last_slot, 1], [1, :entry, 0xFFFFFF], [1, :last_slot, 2]],
                 m.rows(:function_field).map { [_1.fn, _1.field, _1.value] }.sort_by(&:to_s)
    assert_equal [], m.rows(:breach).to_a
  end

  def test_code_section_odd
    assert_equal [[:code_section_size], [:code_section_size], []], form(code_bytes: 3, words: [[0, 0]])
  end

  # 2^24 units are admitted; one more is refused.
  def test_code_section_bound
    assert_well_formed(code_bytes: 2 * 0x1000000, words: [[0, 0]])
    assert_equal [[:code_section_size], [:code_section_size], []],
                 form(code_bytes: 2 * 0x1000000 + 2, words: [[0, 0]])
  end

  # G1 "What a refusal names": a function table of five bytes.
  def test_function_table_partial_word
    assert_equal [[:function_table_size], [:function_table_size], []],
                 form(code_bytes: 2, words: [[0, 0]], table_bytes: 5)
  end

  # 65,536 words are admitted, and one more is refused. The refused table
  # states no word: the rule judges its size before any word is read.
  def test_function_table_bound
    words = (0...65_536).map { [_1, 0] }
    assert_well_formed(code_bytes: 2 * 65_536, words: words)
    assert_equal [[:function_table_size], [:function_table_size], []],
                 form(code_bytes: 2 * 65_537, table_bytes: 4 * 65_537)
  end

  def test_first_entry_not_zero
    assert_equal [[:functions_do_not_tile, 0], [:functions_do_not_tile], [[:functions_do_not_tile, 0]]],
                 form(code_bytes: 4, words: [[1, 0]])
  end

  # G1: two equal entries name function 1.
  def test_equal_entries
    assert_equal [[:functions_do_not_tile, 1], [:functions_do_not_tile], [[:functions_do_not_tile, 1]]],
                 form(code_bytes: 4, words: [[0, 0], [0, 0]])
  end

  # G1: entries 0, 5 and 3 over four units name function 1, whose entry is
  # not below the count; function 2 is not above the one before it.
  def test_entries_tested_in_table_order
    assert_equal [[:functions_do_not_tile, 1], [:functions_do_not_tile],
                  [[:functions_do_not_tile, 1], [:functions_do_not_tile, 2]]],
                 form(code_bytes: 8, words: [[0, 0], [5, 0], [3, 0]])
  end

  # G1: one word over no code names function 0, which has no code unit.
  def test_function_over_no_code
    assert_equal [[:functions_do_not_tile, 0], [:functions_do_not_tile], [[:functions_do_not_tile, 0]]],
                 form(code_bytes: 0, words: [[0, 0]])
  end

  # Code and no function: the refusal names no function.
  def test_code_without_function
    assert_equal [[:functions_do_not_tile], [:functions_do_not_tile], []], form(code_bytes: 2)
  end

  # The rules are tried in rank order: each image breaks two of them.
  def test_order_of_form_rules
    assert_equal [[:code_section_size], %i[code_section_size function_table_size], []],
                 form(code_bytes: 3, words: [[0, 0]], table_bytes: 5)
    assert_equal [[:function_table_size], %i[function_table_size functions_do_not_tile],
                  [[:functions_do_not_tile, 0]]],
                 form(code_bytes: 2, words: [[1, 0]], table_bytes: 5)
  end

  # A case states the words of its table, so the tiling it is judged by is
  # the one its bytes hold.
  def test_function_word_outside_table
    assert_equal [[:violation, :function_word_outside_table, { i: :f, f: 1, b: 5, z: 4 }]],
                 form_db(code_bytes: 4, words: [[0, 0], [1, 0]], table_bytes: 5).check.findings.map { summary(_1) }
  end

  def test_function_words_not_stated
    assert_equal [[:violation, :function_words_not_stated, { i: :f, n: 2, c: 1 }]],
                 form_db(code_bytes: 4, words: [[0, 0]], table_bytes: 8).check.findings.map { summary(_1) }
  end
end
