# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/image/test_image.rb
require "minitest/autorun"
require "strata"
require "digest"
require_relative "samples"
require_relative "../isa/samples"
require_relative "../../tools/gen/tables"

class TestImage < Minitest::Test
  DIR = __dir__
  RULES = ImageSamples::RULES
  CODE_UNIT = ImageSamples::CODE_UNIT
  PROGRAM = ImageSamples.program

  def case_file(name) = File.join(DIR, "cases", "#{name}.dl")

  # Cases state image, image_header, record and function_word, which image.dl
  # does not state, so they are loaded as facts sources.
  def db(*names, patch: nil)
    program = patch ? Strata.program(files: [CODE_UNIT, ImageSamples::OBJECT, ImageSamples::ENTRY], text: patch.call(File.read(RULES))) : PROGRAM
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

  # The relations that say what the bytes of an image's code mean: all that the
  # generated tables of the runtime and the compiler are made from, with the
  # tests that the branch rows make and the bounds of the object layout that
  # prices count words by. What a step does beyond them is not here: a change
  # of that alone raises the version by hand. Where an interpreter keeps a step
  # (in_loop) is no part of it: no image can tell.
  INSTRUCTION_TABLE = begin
    source = Gen::SOURCES.find { _1.spec == :isa }
    generated = source.enums.flat_map { |enum| [enum.relation, *enum.sets.map(&:relation), *enum.joins.map(&:relation)] } - [:in_loop]
    [source.constants, *generated, :branch_test, :bound].freeze
  end

  def row_text(relation, row) = "#{relation} #{row.to_h.map { |column, value| "#{column}=#{value}" }.join(" ")}\n"

  # The SHA-256 of those rows, with text read in place of isa.dl when given.
  # The rows of a relation are sorted, so the order of the facts does not count.
  def instruction_table_digest(text = File.read(IsaSamples::RULES))
    program = Strata.program(files: [IsaSamples::CODE_UNIT, IsaSamples::OBJECT], text:, name: "isa.dl")
    model = program.database.check!
    lines = INSTRUCTION_TABLE.flat_map { |relation| model.rows(relation).map { row_text(relation, _1) }.sort }
    Digest::SHA256.hexdigest(lines.join)
  end

  def test_minor_version_is_the_instruction_tables
    stated = db.check!.rows(:instruction_set).first
    digest = instruction_table_digest
    assert_equal digest, stated.table, <<~WHY
      The instruction table of spec/isa is not the one that minor version #{stated.minor} names, so an image
      built for the other table would be accepted. State the next version in spec/image/image.dl:
        instruction_set(minor: #{stated.minor + 1}, table: "#{digest}").
      and raise the version and the checksum of spec/bytes/empty_image.hex.
    WHY
  end

  # What a cost profile's number says of where polls and turns end. A trace
  # holds the number and no minor version, so a figure changed under the old
  # number would let a trace of the other figures be replayed. A price is
  # not checked here: a changed one takes the next number by hand.
  PROFILE_FIGURES = { 3 => { maxstep: 16, poll: 32, turn_size: 512 } }.freeze

  def test_cost_profile_names_the_figures_of_turns
    number = db.check!.rows(:constant, name: :cost_profile).first.value
    figures = IsaSamples.program.database.check!.rows(:constant).to_h { [_1.name, _1.value] }.slice(:maxstep, :poll, :turn_size)
    assert_equal PROFILE_FIGURES[number], figures, <<~WHY
      Cost profile #{number} names other figures than spec/isa states. State the next number in
      spec/image/image.dl and its figures here.
    WHY
  end

  # Each edit alone is another instruction table: a price, a role, a row more,
  # a constant that prices follow, the places of two fields exchanged, and
  # another test in a branch.
  def test_a_change_of_the_table_needs_a_version
    table = File.read(IsaSamples::RULES)
    nop = table[/^opcode\(number: 0x00,.*\n/]
    row = ->(mnemonic, from, to) { table.sub(/^(opcode\(number: 0x\h+, mnemonic: "#{mnemonic}",.*)#{from}/, "\\1#{to}") }
    edits = {
      price: row["ADDOI", "cost: 1", "cost: 2"], role: row["AND", "a: :update", "a: :read"],
      one_more: table.sub(nop) { nop + nop.sub("0x00", "0xBF").sub("NOP", "NOP2") },
      constant: table.sub("name: :creation_chunk, value: 12", "name: :creation_chunk, value: 11"),
      fields: table.sub(/^(window_field\(name: :width, +shift: )\d+/, "\\110").sub(/^(window_field\(name: :displacement, +shift: )\d+/, "\\10"),
      test: table.sub('branch_test(mnemonic: "JEQ",  jumps_if: :equals)', 'branch_test(mnemonic: "JEQ",  jumps_if: :below)')
    }
    of_the_tree = instruction_table_digest
    assert_equal [], edits.select { |_, text| instruction_table_digest(text) == of_the_tree }.keys
    assert_equal of_the_tree, instruction_table_digest("# A comment.\n#{table.sub(nop, "")}#{nop}")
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

  # Section 1 is 116..132 and section 2 starts at 128 (doc-reference-ok: image sections).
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
    assert_equal [[:function, 4]], m.rows(:word, name: :function).map { [_1.name, _1.bytes] }
    assert_equal [[:entry, 0, 24], [:last_slot, 24, 8]],
                 m.rows(:word_field, word: :function).sort_by(&:shift).map { [_1.name, _1.shift, _1.width] }
  end

  # The bounds are derived: 2^24 bytes of code from the width of a PC, and
  # 65,536 functions from the size of a trailing unit (spec/isa/code_unit.dl).
  def test_bounds
    m = db.check!
    assert_equal({ max_code_bytes: 16_777_216, max_functions: 65_536, max_frame_slots: 256 },
                 m.rows(:constant).to_h { [_1.name, _1.value] }
                  .slice(:max_code_bytes, :max_functions, :max_frame_slots))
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
    assert_findings [[:violation, :map_windows_not_frame, { w: 3, d: 32, m: 128 }],
                     [:violation, :word_fields_overlap,
                      { w: :function, f: :entry, s1: 0, n1: 25, g: :last_slot, s2: 24, n2: 7 }]],
                    patch: patch
  end

  def test_word_bits_not_covered
    patch = ->(t) { t.sub("shift: 24, width: 8", "shift: 24, width: 7") }
    assert_findings [[:violation, :map_windows_not_frame, { w: 3, d: 32, m: 128 }],
                     [:violation, :word_bits_not_covered, { w: :function, b: 4, t: 31 }]], patch: patch
  end

  # An entry of 23 bits cannot hold a PC of 24 bits: a function could begin
  # at a PC its word does not name.
  def test_entry_cannot_hold_pc
    patch = lambda { |t|
      t.sub("shift: 0, width: 24", "shift: 0, width: 23").sub("shift: 24, width: 8", "shift: 23, width: 9")
    }
    assert_findings [[:violation, :entry_cannot_hold_pc, { w: 23, n: 24 }],
                     [:violation, :map_windows_not_frame, { w: 3, d: 32, m: 512 }]], patch: patch
  end

  # A narrower last slot shrinks the largest frame, which the root-map
  # windows cover exactly, so the variants above of the last slot's width
  # break map_windows_not_frame too. Four windows cover 128 slots only.
  def test_map_windows_not_frame
    patch = lambda { |t|
      t.sub("name: :map_window, word: :root_map_key, shift: 0, width: 3",
            "name: :map_window, word: :root_map_key, shift: 0, width: 2")
       .sub("name: :map_pc, word: :root_map_key, shift: 3, width: 29",
            "name: :map_pc, word: :root_map_key, shift: 2, width: 30")
    }
    assert_findings [[:violation, :map_windows_not_frame, { w: 2, d: 32, m: 256 }]], patch: patch
  end

  # A key of three bytes leaves the PC 21 bits: a map at a PC of 24 bits
  # could not be found.
  def test_map_pc_cannot_hold_pc
    patch = lambda { |t|
      t.sub("word(name: :root_map_key, bytes: 4)", "word(name: :root_map_key, bytes: 3)")
       .sub("name: :map_pc, word: :root_map_key, shift: 3, width: 29",
            "name: :map_pc, word: :root_map_key, shift: 3, width: 21")
    }
    assert_findings [[:violation, :map_pc_cannot_hold_pc, { w: 21, n: 24 }]], patch: patch
  end

  # The images of the form rules are in samples.rb, by name.
  def form_db(**image) = ImageSamples.form_database(**image)
  def sample(name) = ImageSamples::FORMS.fetch(name)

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

  # The single function is a table of one word with entry 0.
  def test_one_function
    assert_well_formed(**sample(:one_function))
    m = form_db(**sample(:last_slot_255)).check!
    assert_equal [[:entry, 0], [:last_slot, 255]],
                 m.rows(:function_field, fn: 0).sort_by(&:field).map { [_1.field, _1.value] }
  end

  # An image with no function and no code is admitted; no process can be made from it.
  def test_no_function_no_code
    assert_well_formed(**sample(:no_function_no_code))
  end

  def test_entry_field_is_24_bits
    m = form_db(code_bytes: 0x1000000, words: [[0, 1], [0xFFFFFF, 2]]).check!
    assert_equal [[0, :entry, 0], [0, :last_slot, 1], [1, :entry, 0xFFFFFF], [1, :last_slot, 2]],
                 m.rows(:function_field).map { [_1.fn, _1.field, _1.value] }.sort_by(&:to_s)
    assert_equal [], m.rows(:breach).to_a
  end

  # 2^24 bytes are admitted; one more is refused.
  def test_code_section_bound
    assert_well_formed(code_bytes: 0x1000000, words: [[0, 0]])
    assert_equal [[:code_section_size], [:code_section_size], []],
                 form(code_bytes: 0x1000001, words: [[0, 0]])
  end

  # A function table of five bytes.
  def test_function_table_partial_word
    assert_equal [[:function_table_size], [:function_table_size], []],
                 form(**sample(:table_partial_word))
  end

  # 65,536 words are admitted, and one more is refused. The refused table
  # states no word: the rule judges its size before any word is read.
  def test_function_table_bound
    words = (0...65_536).map { [_1, 0] }
    assert_well_formed(code_bytes: 65_536, words: words)
    assert_equal [[:function_table_size], [:function_table_size], []],
                 form(code_bytes: 65_537, table_bytes: 4 * 65_537)
  end

  def test_first_entry_not_zero
    assert_equal [[:functions_do_not_tile, 0], [:functions_do_not_tile], [[:functions_do_not_tile, 0]]],
                 form(**sample(:first_entry_not_zero))
  end

  # Two equal entries name function 1.
  def test_equal_entries
    assert_equal [[:functions_do_not_tile, 1], [:functions_do_not_tile], [[:functions_do_not_tile, 1]]],
                 form(**sample(:equal_entries))
  end

  # Entries 0, 5 and 3 over four bytes name function 1, whose entry is
  # not below the count; function 2 is not above the one before it.
  def test_entries_tested_in_table_order
    assert_equal [[:functions_do_not_tile, 1], [:functions_do_not_tile],
                  [[:functions_do_not_tile, 1], [:functions_do_not_tile, 2]]],
                 form(**sample(:entries_in_table_order))
  end

  # One word over no code names function 0, which has no code.
  def test_function_over_no_code
    assert_equal [[:functions_do_not_tile, 0], [:functions_do_not_tile], [[:functions_do_not_tile, 0]]],
                 form(**sample(:function_over_no_code))
  end

  # Code and no function: the refusal names no function.
  def test_code_without_function
    assert_equal [[:functions_do_not_tile], [:functions_do_not_tile], []], form(**sample(:code_without_function))
  end

  # The rules are tried in rank order: each image breaks two of them.
  def test_order_of_form_rules
    assert_equal [[:code_section_size], %i[code_section_size function_table_size], []],
                 form(code_bytes: 0x1000001, words: [[0, 0]], table_bytes: 5)
    assert_equal [[:function_table_size], %i[function_table_size functions_do_not_tile],
                  [[:functions_do_not_tile, 0]]],
                 form(**sample(:partial_table_bad_entry))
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

  # ---- part 4: the shape section --------------------------------------------

  def shape_sample(name) = ImageSamples.shape_samples.fetch(name)

  # [the first shape refusal: its rule, then its shape if it names one;
  #  every shape rule the image breaks; every [rule, shape] broken at a shape].
  def shape_verdict(name)
    m = form_db(**shape_sample(name)).check!
    [m.rows(:first_shape_refusal).map(&:rule) + m.rows(:first_shape_refusal_shape).map(&:shape),
     m.rows(:shape_breach).map(&:rule).sort, m.rows(:shape_breach_at).map { [_1.rule, _1.shape] }.sort]
  end

  def assert_shapes_admitted(name)
    m = form_db(**shape_sample(name)).check!
    assert_equal [[], [], []], shape_verdict(name)
    assert_equal [:f], m.rows(:shapes_admitted).map(&:image)
  end

  def assert_refused_at(rule, shape, name)
    assert_equal [[rule, shape], [rule], [[rule, shape]]], shape_verdict(name)
  end

  def test_shape_rules
    assert_equal [[1, :shape_section_size, :section], [2, :shape_kind_unknown, :shape],
                  [3, :shape_width_unknown, :shape], [4, :shape_field_unused, :shape],
                  [5, :shape_too_large, :shape], [6, :shape_bitmap_outside, :shape],
                  [7, :closure_function_missing, :shape], [8, :vector_names_no_array, :shape]],
                 db.check!.rows(:shape_rule).sort_by(&:rank).map { [_1.rank, _1.name, _1.place] }
  end

  # object.dl's limits and the table's, in words, bytes and bits.
  def test_object_bounds
    assert_equal({ object_payload_words: 256, bitmap_words: 8, element_payload_words: 65_535,
                   element_payload_bytes: 262_136, element_payload_bits: 2_097_088,
                   max_count: 2_147_483_647, max_shapes: 32_768, builtin_shapes: 4,
                   max_table_shapes: 32_764, element_words: 12 },
                 db.check!.rows(:constant).to_h { [_1.name, _1.value] }
                   .slice(:object_payload_words, :bitmap_words, :element_payload_words,
                          :element_payload_bytes, :element_payload_bits, :max_count, :max_shapes,
                          :builtin_shapes, :max_table_shapes, :element_words))
  end

  def test_every_kind_admitted
    assert_shapes_admitted(:every_kind)
    m = form_db(**shape_sample(:every_kind)).check!
    assert_equal [[4, :constructor], [5, :cell], [6, :closure], [7, :array], [8, :array], [9, :array],
                  [10, :array], [11, :vector]],
                 m.rows(:shape_is).map { [_1.shape, _1.kind] }.sort
    assert_equal [[:bitmap_index, 0], [:link, 1], [:slots, 3], [:width, 0]],
                 m.rows(:shape_field, shape: 4).reject { _1.field == :kind }.map { [_1.field, _1.value] }.sort
  end

  # A section of no bytes and one of a head that counts no shape hold none.
  def test_no_shape
    assert_shapes_admitted(:no_shape)
    assert_equal [[], [], []], form(code_bytes: 2, words: [[0, 0]])
  end

  def test_shape_section_size
    %i[partial_head partial_word entries_past_end].each do |name|
      assert_equal [[:shape_section_size], [:shape_section_size], []], shape_verdict(name), name
    end
  end

  # One more shape than a header can name beside the built-in ones; the
  # entries are not read, so the case states none.
  def test_too_many_shapes
    m = form_db(code_bytes: 2, words: [[0, 0]], shapes: { count: 32_765, bytes: 4 + 8 * 32_765 }).check!
    assert_equal [[:shape_section_size], [:shape_section_size], []],
                 [m.rows(:first_shape_refusal).map(&:rule), m.rows(:shape_breach).map(&:rule),
                  m.rows(:shape_breach_at).to_a]
    full = Array.new(32_764) { ImageSamples.entry(:array) }
    m = form_db(code_bytes: 2, words: [[0, 0]], shapes: { entries: full }).check!
    assert_equal [:f], m.rows(:shapes_admitted).map(&:image)
  end

  def test_kind_and_width_unknown
    assert_refused_at(:shape_kind_unknown, 4, :kind_unknown)
    assert_refused_at(:shape_width_unknown, 4, :width_unknown)
  end

  def test_field_unused
    %i[width_on_constructor link_on_array slots_on_packed_array bitmap_without_slots].each do |name|
      assert_refused_at(:shape_field_unused, 4, name)
    end
  end

  # 256 payload words and an element run at the element bound are admitted;
  # one more word is refused.
  def test_limits
    assert_shapes_admitted(:constructor_at_limit)
    assert_shapes_admitted(:run_at_limit)
    assert_refused_at(:shape_too_large, 4, :constructor_too_large)
    assert_refused_at(:shape_too_large, 4, :run_too_large)
  end

  def test_bitmap_outside
    assert_refused_at(:shape_bitmap_outside, 4, :bitmap_outside)
    assert_refused_at(:shape_bitmap_outside, 4, :bitmap_index_outside)
  end

  def test_closure_function_missing
    assert_refused_at(:closure_function_missing, 4, :closure_function_missing)
  end

  # A vector names a mutable array shape of the table and nothing else.
  def test_vector_names_no_array
    assert_refused_at(:vector_names_no_array, 4, :vector_of_byte_string)
    assert_refused_at(:vector_names_no_array, 6, :vector_of_vector)
    assert_refused_at(:vector_names_no_array, 5, :vector_of_closure)
    assert_refused_at(:vector_names_no_array, 4, :vector_past_table)
  end

  # The rules are tried in rank order: shape 5's kind is reported before
  # shape 4's size.
  def test_order_of_shape_rules
    assert_equal [[:shape_kind_unknown, 5], %i[shape_bitmap_outside shape_kind_unknown shape_too_large],
                  [[:shape_bitmap_outside, 4], [:shape_kind_unknown, 5], [:shape_too_large, 4]]],
                 shape_verdict(:two_rules)
  end

  # A refusal of the form rules leaves no shape refusal to report.
  def test_shape_rules_after_form_rules
    m = form_db(code_bytes: 0x1000001, words: [[0, 0]], shapes: { entries: [ImageSamples.entry(5)] }).check!
    assert_equal [[:code_section_size], []],
                 [m.rows(:first_refusal).map(&:rule), m.rows(:first_shape_refusal).map(&:rule)]
  end

  def test_shape_case_rules
    image = ->(**s) { form_db(code_bytes: 2, words: [[0, 0]], shapes: s).check.findings.map { summary(_1) } }
    assert_equal [[:violation, :shape_entry_outside_table, { i: :f, x: 1, n: 1 }],
                  [:violation, :shape_entries_not_stated, { i: :f, n: 1, c: 2 }]],
                 image.call(count: 1, entries: [ImageSamples.entry(:array), ImageSamples.entry(:array)], bytes: 12)
    assert_equal [[:violation, :shape_entries_not_stated, { i: :f, n: 1, c: 0 }]],
                 image.call(count: 1, bytes: 12)
    assert_equal [[:violation, :shape_entry_without_count, { i: :f }]],
                 image.call(count: nil, entries: [ImageSamples.entry(:array)], bytes: 8)
    assert_equal [[:violation, :shape_count_without_head, { i: :f }]],
                 image.call(count: 0, bytes: 0)
  end

  # The constraints on object.dl's facts and the encoding of an entry, each
  # with the one edit that breaks it.
  def object_findings(object_edit: nil, image_edit: nil, image_edit2: nil)
    object = File.read(ImageSamples::OBJECT)
    object = object.sub(*object_edit) if object_edit
    image = File.read(RULES)
    image = image.sub(*image_edit) if image_edit
    image = image.sub(*image_edit2) if image_edit2
    Strata.program(files: [CODE_UNIT], text: "#{object}\n#{File.read(ImageSamples::ENTRY)}\n#{image}").database.check.findings.map { summary(_1) }
  end

  def test_object_constraints
    assert_equal [:header_not_one_word],
                 object_findings(object_edit: ["object_header_shape_bits, n: 15",
                                               "object_header_shape_bits, n: 14"]).map { _1[1] }
    assert_equal [:bitmap_limit_above_element_limit],
                 object_findings(object_edit: ["object_payload_words, n: 256", "object_payload_words, n: 70000"])
                   .map { _1[1] }
    assert_equal [:vector_not_frozen_array],
                 object_findings(object_edit: ["id: 4, described: :named_array, writable: 0",
                                               "id: 4, described: :named_array, writable: 1"]).map { _1[1] }
    assert_equal [:builtins_not_from_zero],
                 object_findings(object_edit: ["writer_record,   id: 3", "writer_record,   id: 4"]).map { _1[1] }
    assert_equal [:packed_widths_not_from_zero],
                 object_findings(object_edit: ["packed_width(bytes: 1). packed_width(bytes: 2).",
                                               "packed_width(bytes: 2)."]).map { _1[1] }
  end

  # Each sample narrows one field and widens its neighbor, so the word stays covered.
  def test_entry_constraints
    assert_equal %i[kind_field_too_narrow],
                 object_findings(image_edit: ["shift: 0, width: 3,\n", "shift: 0, width: 2,\n"],
                                 image_edit2: ["shift: 3, width: 2,\n", "shift: 2, width: 3,\n"]).map { _1[1] }
    assert_equal %i[link_cannot_hold_function link_cannot_hold_shape],
                 object_findings(image_edit: ["shift: 16, width: 16,\n", "shift: 18, width: 14,\n"],
                                 image_edit2: ["shift: 0, width: 16,\n", "shift: 0, width: 18,\n"])
                   .map { _1[1] }.sort
    assert_equal %i[slots_cannot_hold_run],
                 object_findings(image_edit: ["shift: 0, width: 16,\n", "shift: 0, width: 15,\n"],
                                 image_edit2: ["shift: 16, width: 16,\n", "shift: 15, width: 17,\n"]).map { _1[1] }
  end

  # ---- part 5: the constant section -----------------------------------------

  def constant_model(name) = form_db(**ImageSamples.constant_samples.fetch(name)).check!

  # [the first constant refusal: its rule, then its offset if it names one;
  #  every constant rule the image breaks; every [rule, offset] broken at a
  #  constant; admitted by admission; admitted by the verifier].
  def constant_verdict(name)
    m = constant_model(name)
    [m.rows(:first_constant_refusal).map(&:rule) + m.rows(:first_constant_refusal_at).map(&:offset),
     m.rows(:constant_breach).map(&:rule).sort, m.rows(:constant_breach_at).map { [_1.rule, _1.offset] }.sort,
     m.rows(:constants_admitted).any?, m.rows(:constants_verified).any?]
  end

  def assert_constants_admitted(name)
    assert_equal [[], [], [], true, true], constant_verdict(name), name
  end

  # Refused by admission, and so by the verifier, for one rule at one place.
  def assert_constant_refused(rule, offset, name)
    at = offset ? [[rule, offset]] : []
    assert_equal [[rule, offset].compact, [rule], at, false, false], constant_verdict(name), name
  end

  def test_constant_rules
    assert_equal [[1, :constant_section_size, :section, :admission],
                  [2, :constant_incomplete, :constant, :admission],
                  [3, :constant_shape_unknown, :constant, :admission],
                  [4, :constant_shape_mutable, :constant, :admission],
                  [5, :constant_count_out_of_range, :constant, :admission],
                  [6, :constant_size_mismatch, :constant, :admission],
                  [7, :constant_reference_not_start, :constant, :verifier]],
                 db.check!.rows(:constant_rule).sort_by(&:rank).map { [_1.rank, _1.name, _1.place, _1.checked_by] }
  end

  def test_constant_bounds
    assert_equal({ image_reference_bit: 31, max_constant_bytes: 2_147_483_644, count_word: 0 },
                 db.check!.rows(:constant).to_h { [_1.name, _1.value] }
                   .slice(:image_reference_bit, :max_constant_bytes, :count_word))
  end

  # The walk finds every constant, and the start map is its starts.
  def test_every_constant_admitted
    assert_constants_admitted(:every_constant)
    m = constant_model(:every_constant)
    assert_equal [0, 12, 28, 32, 44, 52, 68, 88, 96, 112], m.rows(:constant_start).map(&:offset).sort
    assert_equal [[32, 36], [44, 48], [68, 72], [68, 80]],
                 m.rows(:reference_word).map { [_1.holder, _1.offset] }.sort
  end

  # Several references may name one object, and nothing needs the objects to
  # form a tree.
  def test_shared_and_cyclic_constants
    assert_constants_admitted(:shared)
    assert_equal [0, 0, 0, 0], constant_model(:shared).rows(:reference_word).map { _1.value - ImageSamples.ref(0) }
    assert_constants_admitted(:cycle)
    assert_constants_admitted(:nulls)
    assert_constants_admitted(:no_constant)
  end

  # A constant's padding is not checked.
  def test_nonzero_padding_admitted
    assert_constants_admitted(:nonzero_padding)
  end

  def test_constant_section_size
    assert_constant_refused(:constant_section_size, nil, :partial_word)
    assert_constant_refused(:constant_section_size, nil, :past_bound)
  end

  # A section of max_constant_bytes is admitted beside the refusal of one
  # word more.
  def test_constant_section_at_bound
    m = form_db(**ImageSamples.constants_at_bound).check!
    assert_equal [[:f], 8192], [m.rows(:constants_verified).map(&:image), m.rows(:constant_start).count]
  end

  def test_constant_incomplete
    assert_constant_refused(:constant_incomplete, 0, :incomplete)
    assert_constant_refused(:constant_incomplete, 8, :incomplete_count_word)
  end

  def test_constant_shape_unknown
    assert_constant_refused(:constant_shape_unknown, 0, :shape_past_table)
    assert_constant_refused(:constant_shape_unknown, 0, :header_clear_bit_set)
  end

  def test_constant_shape_mutable
    %i[cell array loan_descriptor writer_record].each do |name|
      assert_constant_refused(:constant_shape_mutable, 0, name)
    end
  end

  # Structural words: a unit vector of count 2^31, the size of the admitted
  # one of count 2^31 - 1.
  def test_constant_count_out_of_range
    assert_constant_refused(:constant_count_out_of_range, 0, :count_past_int)
  end

  def test_constant_size_mismatch
    %i[record_size byte_string_size bit_string_size no_count_word part_of_element].each do |name|
      assert_constant_refused(:constant_size_mismatch, 0, name)
    end
  end

  # A verifier rule: admission admits the section, the verifier refuses it.
  def test_constant_reference_not_start
    { reference_inside: 12, reference_unaligned: 8, reference_to_process: 0, reference_past_section: 0,
      reference_in_element: 8 }.each do |name, offset|
        rule = :constant_reference_not_start
        assert_equal [[rule, offset], [rule], [[rule, offset]], true, false], constant_verdict(name), name
      end
  end

  # Rank order: the incomplete constant at 4 is reported before the unknown
  # shape at 0.
  def test_order_of_constant_rules
    assert_equal [[:constant_incomplete, 4], %i[constant_incomplete constant_shape_unknown],
                  [[:constant_incomplete, 4], [:constant_shape_unknown, 0]], false, false],
                 constant_verdict(:two_rules)
  end

  # Two phases: the admission rule at 12 is reported, though the verifier's
  # own rule breaks at 0.
  def test_verifier_rules_after_admission_rules
    assert_equal [[:constant_count_out_of_range, 12], %i[constant_count_out_of_range constant_reference_not_start],
                  [[:constant_count_out_of_range, 12], [:constant_reference_not_start, 0]], false, false],
                 constant_verdict(:verifier_and_admission)
  end

  # The phases, not the ranks, order the checkers: with the reference rule
  # ranked before the count rule, admission's refusal is still reported.
  def test_verifier_phase_independent_of_rank
    rules = File.read(RULES)
                .sub("rank: 5, place: :constant, checked_by: :admission", "rank: 7, place: :constant, checked_by: :admission")
                .sub("rank: 7, place: :constant, checked_by: :verifier", "rank: 5, place: :constant, checked_by: :verifier")
    m = Strata.program(files: [CODE_UNIT, ImageSamples::OBJECT, ImageSamples::ENTRY], text: rules)
              .database(text: ImageSamples.form_image(:f, **ImageSamples.constant_samples.fetch(:verifier_and_admission)),
                        name: "form").check!
    assert_equal [:constant_count_out_of_range], m.rows(:first_constant_refusal).map(&:rule)
  end

  # A refusal of the shape rules, a closure shape naming no function among
  # them, leaves no constant refusal to report.
  def test_constant_rules_after_shape_rules
    m = constant_model(:closure_function_missing)
    assert_equal [[:closure_function_missing], [], []],
                 [m.rows(:first_shape_refusal).map(&:rule), m.rows(:first_constant_refusal).map(&:rule),
                  m.rows(:constants_admitted).to_a]
  end

  def test_constant_case_rules
    image = ->(text) { PROGRAM.database(text:, name: "c").check.findings.map { summary(_1) } }
    sample = ImageSamples.form_image(:c, **ImageSamples.constant_samples.fetch(:shared))
    assert_equal [[:violation, :constant_word_outside_section, { i: :c, x: 14, b: 56, z: 4 }]],
                 image.call(sample.sub(/\}\n\z/, "  constant_word(index: 14, value: 1).\n}\n"))
    assert_equal [[:violation, :shape_bitmap_outside_section, { i: :c, x: 3, c: 3 }]],
                 image.call(sample.sub(/\}\n\z/, "  shape_bitmap(index: 3, value: 1).\n}\n"))
  end

  # ---- part 6: the root-map table --------------------------------------------

  def root_map_model(name) = form_db(**ImageSamples.root_map_samples.fetch(name)).check!

  # [the first root-map refusal: its rule, then its entry if it names one;
  #  every root-map rule the image breaks; admitted].
  def root_map_verdict(name)
    m = root_map_model(name)
    [m.rows(:first_root_map_refusal).map(&:rule) + m.rows(:first_root_map_refusal_at).map(&:index),
     m.rows(:root_map_breach).map(&:rule).sort, m.rows(:root_maps_admitted).any?]
  end

  def test_root_map_rules
    assert_equal [[1, :root_map_section_size, :section], [2, :map_keys_not_ascending, :map]],
                 db.check!.rows(:root_map_rule).sort_by(&:rank).map { [_1.rank, _1.name, _1.place] }
    assert_equal 8, db.check!.rows(:constant).to_h { [_1.name, _1.value] }.fetch(:root_map_entry_bytes)
  end

  # The first, second and last windows of a 256-slot frame, a PC no code holds and the
  # largest key are admitted; a reader finds each PC's slots in its entries.
  def test_root_maps_admitted
    assert_equal [[], [], true], root_map_verdict(:every_window)
    assert_equal [[0, 0], [0, 2], [0, 33], [0, 255], [2, 0], [1000, 31], [(1 << 29) - 1, 224]],
                 root_map_model(:every_window).rows(:root_map_slot).map { [_1.pc, _1.slot] }.sort
    assert_equal [[], [], true], root_map_verdict(:no_map)
  end

  def test_root_map_section_size
    assert_equal [[:root_map_section_size], [:root_map_section_size], false], root_map_verdict(:part_of_entry)
    assert_equal [[:root_map_section_size], [:root_map_section_size], false], root_map_verdict(:part_of_word)
  end

  # A PC and window named twice, keys out of order, and two entries of zero
  # words: each refused at the later entry, the least one reported.
  def test_map_keys_not_ascending
    { duplicate_key: 2, descending: 1, unstated_entries: 1 }.each do |name, index|
      assert_equal [[:map_keys_not_ascending, index], [:map_keys_not_ascending], false], root_map_verdict(name), name
    end
  end

  # The table is tried after the constants: a refused constant leaves no
  # root-map refusal to report, and a refused table no verifier rule of the
  # constants.
  def test_root_map_rules_after_constants
    m = root_map_model(:after_constant_refusal)
    assert_equal [[:constant_shape_unknown], [], []],
                 [m.rows(:first_constant_refusal).map(&:rule), m.rows(:first_root_map_refusal).map(&:rule),
                  m.rows(:root_maps_admitted).to_a]
    m = root_map_model(:before_constant_verifier_rule)
    assert_equal [[], [:map_keys_not_ascending], [:constant_reference_not_start]],
                 [m.rows(:first_constant_refusal).map(&:rule), m.rows(:first_root_map_refusal).map(&:rule),
                  m.rows(:constant_breach).map(&:rule)]
  end

  def test_root_map_case_rule
    sample = ImageSamples.form_image(:c, **ImageSamples.root_map_samples.fetch(:no_map))
    findings = PROGRAM.database(text: sample.sub(/\}\n\z/, "  root_map_entry(index: 0, key: 8, bits: 1).\n}\n"),
                                name: "c").check.findings.map { summary(_1) }
    assert_equal [[:violation, :root_map_entry_outside_section, { i: :c, x: 0, b: 0, e: 8 }]], findings
  end

  # ---- part 7: the catalog entry, the order of the rules, milliseconds -----

  def test_catalog_entry
    m = db.check!
    assert_equal %i[digest number policy range required], m.rows(:catalog_member).map(&:name).sort
    constants = m.rows(:constant).to_h { [_1.name, _1.value] }
    assert_equal [1, 65_535, 32], constants.values_at(:least_app_number, :max_app_number, :digest_bytes)
    assert_equal [["SHA-256 (FIPS 180-4)", 32]], m.rows(:digest).map { [_1.algorithm, _1.bytes] }
  end

  # Each entry's first refusal, the class its overlap names, and every rule
  # it breaks.
  def test_entry_rules
    assert_findings [], "entries"
    m = db("entries").check!
    assert_equal %i[at_top held], m.rows(:entry_accepted).map(&:entry).sort
    assert_equal [%i[adjacent_other digest_differs], %i[both range_overlaps_arena],
                  %i[inside_other range_overlaps_arena], %i[last_byte range_overlaps_arena],
                  %i[wraps range_wraps], %i[wraps_other range_wraps]],
                 m.rows(:first_entry_refusal).map { [_1.entry, _1.rule] }.sort
    assert_equal [%i[both tightly_coupled], %i[inside_other general], %i[last_byte tightly_coupled]],
                 m.rows(:first_entry_refusal_class).map { [_1.entry, _1.arena_class] }.sort
    assert_equal [%i[adjacent_other digest_differs], %i[both range_overlaps_arena],
                  %i[inside_other digest_differs], %i[inside_other range_overlaps_arena],
                  %i[last_byte range_overlaps_arena], %i[wraps range_wraps],
                  %i[wraps_other digest_differs], %i[wraps_other range_wraps]],
                 m.rows(:entry_breach).map { [_1.entry, _1.rule] }.sort
  end

  # The digest tried before the overlap would read a range an arena holds.
  def test_image_read_before_storage_decided
    entry = File.read(ImageSamples::ENTRY)
                .sub("rank: 2, place: :arena_class,   reads: 0", "rank: 3, place: :arena_class,   reads: 0")
                .sub("rank: 3, place: :catalog_entry, reads: 1", "rank: 2, place: :catalog_entry, reads: 1")
    program = Strata.program(files: [CODE_UNIT, ImageSamples::OBJECT], text: [entry, File.read(RULES)])
    assert_equal [[:violation, :image_read_before_storage_decided, { x: 2, y: 3 }]],
                 program.database.check.findings.map { summary(_1) }
  end

  def test_parts
    m = db.check!
    assert_equal [%i[container header], %i[stated_figures header], %i[code_form body], %i[shapes body],
                  %i[constants body], %i[schemas body], %i[functions body], %i[root_maps body],
                  %i[classes body], %i[derived_figures body]],
                 m.rows(:rule_part).sort_by(&:rank).map { [_1.name, _1.phase] }
  end

  # Every constraint of spec/codec on a table is a schema rule or one that the
  # layout keeps by itself, and no rule from end_action_differs on is another's.
  # An app-local image has no canonical form, so schema_wire_differs stands with
  # the form's own section.
  def test_schema_rules_are_the_codecs
    text = File.read(File.join(__dir__, "..", "codec", "codec.dl"))
    parts = text.split(/^# -{16,} (.*)$/).drop(1).each_slice(2).to_h
    tables = ["table rules", "slot rules", "null rules", "ownership rules", "figures"]
    stated = parts.fetch_values(*tables).join.scan(/^forbid (\w+)/).flatten.uniq.map(&:to_sym)
    m = db.check!
    rules = m.rows(:schema_rule).sort_by(&:rank).map(&:name)
    held = m.rows(:layout_holds).map(&:rule)
    assert_equal stated.sort, (rules.drop(rules.index(:end_action_differs)) + held).sort
  end

  # A header part after a body part.
  def test_phases_interleave
    patch = lambda { |t|
      t.sub("phase: :header, rank: 2)", "phase: :header, rank: 3)").sub("phase: :body,   rank: 3)", "phase: :body,   rank: 2)")
    }
    assert_findings [[:violation, :phases_interleave, { p: :header, r: 3, a: 1, q: :body, s: 2, b: 2 }]], patch: patch
  end

  # The quota rules on derived figures tried before the schemas derive them.
  def test_derived_figure_read_before_derived
    patch = lambda { |t|
      t.sub("phase: :body,   rank: 6)", "phase: :body,   rank: 11)")
       .sub("phase: :body,   rank: 10)", "phase: :body,   rank: 6)")
       .sub("phase: :body,   rank: 11)", "phase: :body,   rank: 10)")
    }
    assert_findings [[:violation, :derived_figure_read_before_derived,
                      { p: :derived_figures, r: 6, q: :schemas, s: 10 }]], patch: patch
  end

  # 42 bits of milliseconds stay below 2^62 ticks at 10^9 ticks a second; 43
  # do not.
  def test_ms_figure_reaches_tick_limit
    assert_equal [1_000_000], db.check!.rows(:ticks_per_ms).map(&:ticks)
    widen = ->(bits) { ->(t) { t.sub("name: :heartbeat_ms,      bits: 32", "name: :heartbeat_ms,      bits: #{bits}") } }
    assert_findings [], patch: widen.call(42)
    assert_findings [[:violation, :ms_figure_reaches_tick_limit, { w: 43, m: 1_000_000, t: 62 }]],
                    patch: widen.call(43)
  end

  def test_scope_duration_zero
    m = derived(:scopes, ["}", "  scope_duration(scope: 0, ms: 1).\n  scope_duration(scope: 1, ms: 0).\n}"])
    assert_equal [], m.check.findings
    assert_equal [%i[scopes scope_duration_zero]], m.check!.rows(:first_figure_refusal).map { [_1.image, _1.rule] }
    m = derived(:scopes, ["}", "  scope_duration(scope: 0, ms: 1).\n  scope_duration(scope: 1, ms: 4294967295).\n}"])
    assert_equal [[], []], [m.check.findings, m.check!.rows(:figure_breach).to_a]
  end

  # A header refusal stops the body: an image with a zero scope and a
  # first function that starts at byte 1 gets the figure's refusal alone.
  def test_header_refusal_stops_body
    m = derived(:both_phases, ["fn: 0, value: 0x02000000", "fn: 0, value: 0x02000001"],
                ["}", "  scope_duration(scope: 0, ms: 0).\n}"])
    assert_equal [[:scope_duration_zero], [], []],
                 [(r = m.check!).rows(:first_figure_refusal).map(&:rule), r.rows(:first_refusal).to_a,
                  r.rows(:well_formed).to_a]
    m = derived(:body_only, ["fn: 0, value: 0x02000000", "fn: 0, value: 0x02000001"])
    assert_equal [:functions_do_not_tile], m.check!.rows(:first_refusal).map(&:rule)
  end

  # ---- part 8: the quota section ----------------------------------------------

  CLASS_KIND = 6
  GOOD_CLASS = { entry: 0, stack_bytes: 64, heap_space_bytes: 4096, scratch_bytes: 0, start: 1, slots: 1, memory: 2, registrations: 0, mailbox: 0, mailbox_bytes: 0 }.freeze

  # cases/base.dl with a quota section of `bytes` that holds the message
  # limit and `classes`, `count` of them counted by the header.
  # `needs` lists the [kind, name] pairs of each class, by its index, and
  # `ends` the ends of the names where they are not where the names end.
  # `requests` are by the index of the need, each the bytes of its name with what
  # differs from a whole request without a value, `strings` being the lengths of
  # the values that are strings, by their places. `settings` lists the [kind, name]
  # pairs of the settings and `setting_count` the count that the section states of
  # them, null for an image without the feature. The table of kinds holds KINDS.
  KINDS = %w[0011223344556677 8899aabbccddeeff].freeze

  def class_text(classes, restarts = [], needs: {}, ends: {}, requests: {}, count: classes.size, restart_count: restarts.size,
                 bytes: nil, limit: 64, settings: [], setting_count: settings.empty? ? nil : settings.size)
    entries = needs.sort.flat_map(&:last) + settings
    name_ends = entries.each_index.map { |x| ends.fetch(x, entries[..x].sum { |_, name| name.bytesize }) }
    asked, requests_end = request_rows(entries.size, requests)
    bytes ||= 4 + (32 * classes.size) + (12 * restarts.size) + (16 * entries.size) + (name_ends.last || 0) + requests_end + (setting_count ? 4 : 0)
    rows = classes.each_with_index.map do |c, x|
      "class_entry(image: :classes, index: #{x}, #{c.map { |k, v| "#{k}: #{v}" }.join(", ")})."
    end
    rows += restarts.each_with_index.map do |r, x|
      "restart_entry(image: :classes, index: #{x}, #{r.map { |k, v| "#{k}: #{v}" }.join(", ")})."
    end
    rows += needs.map { |x, list| "class_needs(image: :classes, index: #{x}, needs: #{list.size})." }
    rows += entries.each_with_index.map do |(kind, name), x|
      "need_entry(image: :classes, index: #{x}, kind: #{kind.inspect}, name_end: #{name_ends[x]}, name: #{name.inspect})."
    end
    rows += asked
    rows << "setting_count(image: :classes, count: #{setting_count})." if setting_count
    rows += KINDS.map { "known_kind(identification: #{_1.inspect})." }
    <<~DL
      image(id: :classes) {
        image_header(header_bytes: 32, total_bytes: #{116 + (bytes + 3) / 4 * 4}, directory_offset: 32, section_count: 7).
        #{((1..7).to_a - [CLASS_KIND]).each_with_index.map { |k, x| "record(index: #{x}, kind: #{k}, flags: 0, offset: 116, bytes: 0)." }.join("\n  ")}
        record(index: 6, kind: #{CLASS_KIND}, flags: 0, offset: 116, bytes: #{bytes}).
      }
      class_count(image: :classes, count: #{count}).
      message_limit(image: :classes, bytes: #{limit}).
      restart_count(image: :classes, count: #{restart_count}).
      #{rows.join("\n")}
    DL
  end

  # The rows of the requests, and where the last of them ends.
  def request_rows(count, requests)
    at = 0
    rows = (0...count).flat_map do |x|
      name, stated = requests[x]
      next [] unless name

      row = { value_count: 0, end_policy: 1, name_bytes: name.bytesize }.merge(stated || {})
      strings = row.delete(:strings) || {}
      at = row.delete(:request_end) || (at + 4 + (8 * row[:value_count]) + name.bytesize + strings.values.sum)
      ["need_request(image: :classes, index: #{x}, request_end: #{at}, #{row.map { |k, v| "#{k}: #{v}" }.join(", ")}).",
       *strings.map { |k, b| "request_string(image: :classes, index: #{x}, value: #{k}, bytes: #{b})." },
       *name.bytes.each_with_index.map { |b, i| "request_name_byte(image: :classes, index: #{x}, at: #{i}, value: #{b})." }]
    end
    [rows, at]
  end

  # [the first refusal of the section: its rule, then the class, the restart
  #  or the need if it names one; every rule the table breaks; admitted].
  def class_verdict(...)
    m = PROGRAM.database(text: class_text(...), name: "classes").check!
    [m.rows(:first_quota_refusal).map(&:rule) + m.rows(:first_quota_refusal_at).map(&:index),
     m.rows(:quota_breach).map(&:rule).sort, m.rows(:classes_admitted).any?]
  end

  # A case that states an entry past the count, or leaves one out, is no case.
  def test_class_case_rules
    text = class_text([GOOD_CLASS])
    needy = class_text([GOOD_CLASS], needs: { 0 => [[KINDS[0], "x"]] }, bytes: 57, requests: { 0 => ["D7"] })
    { class_entry_outside_count: text.sub("index: 0, entry", "index: 1, entry"),
      class_entry_not_stated: text.sub(/^class_entry.*$/, ""),
      message_limit_not_stated: text.sub(/^message_limit.*$/, ""),
      restart_count_not_stated: text.sub(/^restart_count.*$/, ""),
      class_needs_outside_count: "#{text}class_needs(image: :classes, index: 1, needs: 0).\n",
      need_entry_outside_count: needy.sub("need_entry(image: :classes, index: 0", "need_entry(image: :classes, index: 1"),
      need_entry_not_stated: class_text([GOOD_CLASS], needs: { 0 => [[KINDS[0], "x"]] }, bytes: 52).sub(/^need_entry.*$/, ""),
      need_request_outside_count: "#{needy}need_request(image: :classes, index: 1, request_end: 6, value_count: 0, end_policy: 1, name_bytes: 0).",
      request_name_not_stated: needy.sub(/^request_name_byte.*$/, "") }.each do |rule, broken|
      assert_equal [rule], PROGRAM.database(text: broken, name: "c").check.findings.map { summary(_1)[1] }, rule
    end
  end

  # The descriptors of an image's endpoints: what a case states, and the
  # first refusal of it.
  def endpoint_refusal(count, *endpoints)
    facts = endpoints.map { |list, index, number| "  endpoint_descriptor(list: :#{list}, index: #{index}, number: #{number})." }
    stated = ["  descriptor_count(count: #{count}).", *facts, "}"].join("\n")
    derived(:endpoints, ["}", stated]).check!.rows(:first_endpoint_refusal).map { [_1.rule, _1.index] }
  end

  def test_endpoints_name_descriptors_of_their_image
    assert_equal [], endpoint_refusal(0)
    assert_equal [], endpoint_refusal(1, [:mailbox, 0, 0], [:route, 0, 0])
    assert_equal [], endpoint_refusal(65_536, [:mailbox, 0, 65_535], [:route, 65_535, 1])
    assert_equal [[:mailbox_descriptor_unknown, 1]], endpoint_refusal(2, [:mailbox, 0, 1], [:mailbox, 1, 2], [:mailbox, 2, 3])
    assert_equal [[:route_descriptor_unknown, 3]], endpoint_refusal(2, [:mailbox, 0, 1], [:route, 3, 2])
    assert_equal [[:mailbox_descriptor_unknown, 0]], endpoint_refusal(0, [:route, 0, 0], [:mailbox, 0, 0])
  end

  # Each image is held to its own count: a number that the image on the other
  # side of a route has is unknown here.
  def test_endpoints_of_two_images_are_apart
    names = [:near, :far]
    text = names.map { File.read(case_file("base")).gsub(":base", ":#{_1}") }
    text[0] = text[0].sub("}", "  descriptor_count(count: 1).\n  endpoint_descriptor(list: :route, index: 0, number: 1).\n}")
    text[1] = text[1].sub("}", "  descriptor_count(count: 2).\n  endpoint_descriptor(list: :mailbox, index: 0, number: 1).\n}")
    refusals = PROGRAM.database(text: text.join("\n"), name: "two images").check!.rows(:first_endpoint_refusal)
    assert_equal [[:near, :route_descriptor_unknown, 0]], refusals.map { [_1.image, _1.rule, _1.index] }
  end

  # A class with a mailbox of the descriptor numbered `number`, in `bytes`.
  def mailed(number, bytes, **others) = GOOD_CLASS.merge(mailbox: number + 1, mailbox_bytes: bytes, **others)

  # The first refusal of an image with descriptors whose figures `largest`
  # are these, under a message limit, by the rules on mailboxes.
  def mailbox_refusal(classes, largest, limit: 256)
    facts = largest.each_with_index.map { |n, d| "descriptor_largest(image: :classes, number: #{d}, bytes: #{n})." }
    text = [class_text(classes, limit:), "descriptor_count(image: :classes, count: #{largest.size}).", *facts].join("\n")
    PROGRAM.database(text:, name: "mailboxes").check!.rows(:first_endpoint_refusal).map { [_1.rule, _1.index] }
  end

  # A mailbox names a descriptor of its image and holds the largest record of
  # it, 12 bytes and the message padded to words. Refused: a number past the
  # descriptors, in an image of none too, and a ring a word short.
  # Seeded failure: a record without its padding admits a ring of 76 bytes for
  # a message of 65.
  def test_mailbox_holds_its_largest_record
    assert_equal [], mailbox_refusal([GOOD_CLASS, mailed(1, 80), mailed(0, 12)], [0, 65])
    assert_equal [[:record_exceeds_mailbox, 1]], mailbox_refusal([GOOD_CLASS, mailed(1, 76), mailed(0, 8)], [0, 65])
    assert_equal [[:mailbox_descriptor_unknown, 1]], mailbox_refusal([mailed(1, 4), mailed(2, 80)], [0, 65])
    assert_equal [[:mailbox_descriptor_unknown, 0]], mailbox_refusal([mailed(0, 80)], [])
  end

  # The largest message is the lesser of the descriptor's figure and the
  # message limit: under 64 bytes, a type of up to 508 needs a ring of 76.
  def test_mailbox_holds_no_more_than_the_message_limit
    assert_equal [], mailbox_refusal([mailed(0, 76)], [508], limit: 64)
    assert_equal [[:record_exceeds_mailbox, 0]], mailbox_refusal([mailed(0, 72)], [508], limit: 64)
    assert_equal [], mailbox_refusal([mailed(0, 76)], [64], limit: 65)
  end

  # Beside the largest record, a ring holds a marker of one word for each
  # registration slot of its class.
  # Seeded failure: a rule without the markers admits a ring of 80 bytes with
  # one slot, and one that counts a marker too few a ring of 84 with two.
  def test_mailbox_holds_the_markers_of_its_registrations
    assert_equal [], mailbox_refusal([mailed(1, 84, registrations: 1), mailed(1, 80 + (4 * 65_535), registrations: 65_535)], [0, 65])
    [[80, 1], [84, 2], [76 + (4 * 65_535), 65_535]].each do |bytes, registrations|
      assert_equal [[:record_exceeds_mailbox, 1]],
                   mailbox_refusal([mailed(1, 80), mailed(1, bytes, registrations:)], [0, 65]), [bytes, registrations]
    end
  end

  # A registration delivers into a mailbox, so a class without one has none.
  def test_registrations_need_a_mailbox
    assert_equal [[:class_registrations_without_mailbox, 1], [:class_registrations_without_mailbox], false],
                 class_verdict([GOOD_CLASS, GOOD_CLASS.merge(registrations: 1)])
  end

  # One word tells the registration slots of an app's processes apart, each
  # class numbering its own as widely as the widest does: 65,537 slots of a
  # process and 65,535 registrations pass, one slot more does not.
  def test_slot_identities_fit_a_word
    wide = mailed(0, 80, registrations: 65_535)
    many = GOOD_CLASS.merge(start: 0, slots: 65_535)
    refusal = lambda do |*classes|
      text = [class_text(classes), "descriptor_count(image: :classes, count: 1).", "descriptor_largest(image: :classes, number: 0, bytes: 0)."].join("\n")
      PROGRAM.database(text:, name: "identities").check!.rows(:first_quota_refusal).map(&:rule)
    end
    assert_equal [], refusal.call(many, many, many)
    assert_equal [], refusal.call(many, wide.merge(start: 0, slots: 2))
    assert_equal [], refusal.call(many, mailed(0, 131_088, registrations: 32_768, start: 0, slots: 2), many)
    assert_equal [:slot_identities_exceed_word], refusal.call(many, wide.merge(start: 0, slots: 3))
    assert_equal [:slot_identities_exceed_word], refusal.call(many, wide, many)
  end

  # A ring and its descriptor are stated together, the ring in whole words.
  def test_mailbox_is_whole
    { { mailbox_bytes: 80 } => :class_mailbox_incomplete, { mailbox: 1 } => :class_mailbox_incomplete,
      { mailbox: 1, mailbox_bytes: 78 } => :class_size_misaligned }.each do |fault, rule|
      assert_equal [[rule, 1], [rule], false], class_verdict([GOOD_CLASS, GOOD_CLASS.merge(fault)]), fault
    end
  end

  def test_mailbox_without_its_largest_message_is_no_case
    text = [class_text([mailed(0, 80)]), "descriptor_count(image: :classes, count: 1)."].join("\n")
    assert_equal [:mailbox_largest_not_stated], PROGRAM.database(text:, name: "largest").check.findings.map(&:label)
  end

  # Slots run through the started classes and then the spawned ones, each in the
  # table's order, and services through the classes of one started process.
  # Seeded failure: slots in the table's order alone put class 3 at 6.
  def test_numbers_of_slots_and_services
    classes = [{ start: 2, slots: 2 }, {}, { start: 0, slots: 3 }, {}, { start: 0, slots: 1 }].map { GOOD_CLASS.merge(_1) }
    m = PROGRAM.database(text: class_text(classes), name: "numbers").check!
    assert_equal [[0, 0], [1, 2], [2, 4], [3, 3], [4, 7]], m.rows(:class_first_slot).map { [_1.index, _1.slot] }.sort
    assert_equal [[1, 0], [3, 1]], m.rows(:class_service).map { [_1.index, _1.service] }.sort
    assert_equal 0, m.rows(:constant, name: :first_generation).first.value
  end

  def test_record_framing_and_markers_are_the_budgets
    budget = File.read(File.join(__dir__, "..", "budget", "budget.dl"))
    { message_framing: :record_framing_bytes, marker_bytes: :marker_bytes }.each do |theirs, ours|
      assert_equal budget[/:#{theirs}, value: (\d+)/, 1].to_i, db.check!.rows(:constant, name: ours).first.value, ours
    end
  end

  def test_endpoint_without_descriptor_count
    facts = "  endpoint_descriptor(list: :route, index: 0, number: 0)."
    assert_equal [[:violation, :endpoint_without_descriptor_count, { i: :endpoints }]],
                 derived_findings(:endpoints, ["}", "#{facts}\n}"])
  end

  def test_quota_rules
    assert_equal [[1, :quota_section_size, :section], [2, :message_limit_out_of_range, :section],
                  [3, :class_size_misaligned, :class], [4, :class_size_zero, :class],
                  [5, :class_slots_zero, :class], [6, :class_started_and_spawned, :class], [7, :class_memory_unknown, :class], [8, :class_mailbox_incomplete, :class],
                  [9, :class_registrations_without_mailbox, :class], [10, :slot_identities_exceed_word, :section],
                  [11, :restart_class_unknown, :restart], [12, :restart_classes_not_ascending, :restart],
                  [13, :restart_policy_unknown, :restart], [14, :restart_never, :restart],
                  [15, :spawned_class_restarts, :restart], [16, :restart_limit_out_of_range, :restart],
                  [17, :restart_window_zero, :restart], [18, :class_needs_too_many, :class],
                  [19, :class_needs_without_one_process, :class], [20, :settings_out_of_range, :section],
                  [21, :need_name_empty, :need], [22, :need_name_repeated, :need], [23, :request_size, :need],
                  [24, :request_name_length, :need], [25, :request_name_character, :need], [26, :need_kind_unknown, :need]],
                 db.check!.rows(:quota_rule).sort_by(&:rank).map { [_1.rank, _1.name, _1.place] }
  end

  def test_class_tables_admitted
    [[], [GOOD_CLASS], [GOOD_CLASS, GOOD_CLASS.merge(entry: 7, scratch_bytes: 4)],
     [GOOD_CLASS.merge(start: 65_535, slots: 65_535, memory: 1), GOOD_CLASS.merge(start: 0, slots: 3)]].each do |classes|
      assert_equal [[], [], true], class_verdict(classes)
    end
  end

  def test_quota_section_size
    [3, 12, 14, 16].each do |short|
      assert_equal [[:quota_section_size], [:quota_section_size], false],
                   class_verdict([GOOD_CLASS], needs: { 0 => [[KINDS[0], "led"]] }, bytes: 36 + short), short
    end
    [{ count: 0 }, { count: 2 }, { bytes: 24 }, { bytes: 27 }, { bytes: 32 }, { bytes: 4 }, { bytes: 0 },
     { restart_count: 1 }, { bytes: 48 }].each do |fault|
      assert_equal [[:quota_section_size], [:quota_section_size], false], class_verdict([GOOD_CLASS], **fault), fault
    end
  end

  # Each end of the range and what lies past it, in an app without a class
  # too; the limit is refused before a class is.
  def test_message_limit
    [1, 256].each { |limit| assert_equal [[], [], true], class_verdict([], limit:), limit }
    [0, 257, 65_535].each do |limit|
      assert_equal [[:message_limit_out_of_range], [:message_limit_out_of_range], false], class_verdict([], limit:), limit
      assert_equal [[:message_limit_out_of_range], %i[class_slots_zero message_limit_out_of_range], false],
                   class_verdict([GOOD_CLASS.merge(start: 0, slots: 0)], limit:), limit
    end
  end

  # The range is that of the manifest's key.
  def test_message_limit_is_the_manifests
    budget = File.read(File.join(__dir__, "..", "budget", "budget.dl"))
    range = budget[/^relation app\(.*?max_message_bytes: (\d+\.\.\d+)/m, 1]
    stated = db.check!.rows(:constant).to_h { [_1.name, _1.value] }
    assert_equal range, stated.values_at(:least_message_limit, :greatest_message_limit).join("..")
  end

  def test_restart_figures_are_the_manifests
    budget = File.read(File.join(__dir__, "..", "budget", "budget.dl"))
    stated = db.check!.rows(:constant).to_h { [_1.name, _1.value] }
    { restart_limit_least: :least_restart_limit, restart_limit_most: :greatest_restart_limit }.each do |theirs, ours|
      assert_equal budget[/:#{theirs}, value: (\d+)/, 1].to_i, stated.fetch(ours), ours
    end
    assert_equal 1, budget[/:restart_window_least_ms, value: (\d+)/, 1].to_i, "restart_window_zero refuses 0 alone"
    assert_equal budget.scan(/^(fault|exit)_policy\(id: :(\w+)\)/).sort,
                 %i[fault_policy exit_policy].flat_map { |kind|
                   db.check!.rows(kind).map { [kind.to_s.delete_suffix("_policy"), _1.name.to_s] }
                 }.sort
  end

  GOOD_RESTART = { class_index: 0, on_fault: 2, on_exit: 1, restart_limit: 1, restart_window_ms: 1 }.freeze

  def test_restarts_admitted
    classes = [GOOD_CLASS, GOOD_CLASS.merge(start: 0, slots: 2), GOOD_CLASS]
    [[GOOD_RESTART], [GOOD_RESTART.merge(on_fault: 1, on_exit: 2), GOOD_RESTART.merge(class_index: 2, on_fault: 3)],
     [GOOD_RESTART.merge(class_index: 2, on_exit: 2, restart_limit: 16, restart_window_ms: 4_294_967_295)]].each do |restarts|
      assert_equal [[], [], true], class_verdict(classes, restarts)
    end
  end

  # The needs of an image: one class and two, each a class that starts one
  # process, beside restarts, up to the most a class takes, with one name in
  # two classes and one kind for two needs.
  def test_needs_admitted
    pair = [[KINDS[0], "led"], [KINDS[1], "line"]]
    [{ 0 => pair }, { 0 => pair, 2 => [[KINDS[0], "led"]] },
     { 2 => Array.new(12) { [KINDS[0], "f#{_1}"] } }].each do |needs|
      classes = [GOOD_CLASS, GOOD_CLASS.merge(start: 0, slots: 2), GOOD_CLASS]
      assert_equal [[], [], true], class_verdict(classes, [GOOD_RESTART], needs:)
    end
    m = PROGRAM.database(text: class_text([GOOD_CLASS, GOOD_CLASS], needs: { 0 => pair, 1 => pair }), name: "n").check!
    assert_equal [[0, 0, 0], [1, 0, 1], [2, 1, 0], [3, 1, 1]], m.rows(:need_of).map { [_1.need, _1.class_index, _1.word] }.sort
    assert_equal [[0, 2], [1, 2]], m.rows(:class_device_words).map { [_1.index, _1.words] }.sort
  end

  # Each rule on needs, broken alone by the second class or its second need.
  def test_need_rules
    led, line = [KINDS[0], "led"], [KINDS[1], "line"]
    two = GOOD_CLASS.merge(start: 2, slots: 2)
    spawned = GOOD_CLASS.merge(start: 0)
    [[GOOD_CLASS, Array.new(13) { [KINDS[0], "f#{_1}"] }, {}, :class_needs_too_many, 1],
     [two, [led], {}, :class_needs_without_one_process, 1], [spawned, [led], {}, :class_needs_without_one_process, 1],
     [GOOD_CLASS, [led, line], { 2 => 6 }, :need_name_empty, 2], [GOOD_CLASS, [led, line], { 2 => 5 }, :need_name_empty, 1],
     [GOOD_CLASS, [led, line, [KINDS[0], "pin"]], { 1 => 255 }, :need_name_empty, 1],
     [GOOD_CLASS, [led, line, led], {}, :need_name_repeated, 3],
     [GOOD_CLASS, [led, ["ffffffffffffffff", "line"]], {}, :need_kind_unknown, 2]].each do |c, list, ends, rule, at|
      assert_equal [[rule, at], [rule], false], class_verdict([GOOD_CLASS, c], needs: { 0 => [led], 1 => list }, ends:), rule
    end
    assert_equal [[:need_name_empty, 0], [:need_name_empty], false],
                 class_verdict([GOOD_CLASS], needs: { 0 => [[KINDS[0], ""]] })
  end

  # A request beside a need without one, of each length a name may have, with
  # values and with an end policy that no kind has: the image holds numbers.
  def test_requests_admitted
    needs = { 0 => [[KINDS[0], "led"], [KINDS[1], "line"], [KINDS[0], "fan"]] }
    [{ 0 => ["D7"] }, { 1 => ["I2C0", { value_count: 2 }], 2 => ["!"] }, { 2 => ["~" * 31, { end_policy: 0 }] },
     { 0 => ["D7", { value_count: 256 }], 1 => ["D7"], 2 => ["D7"] }].each do |requests|
      assert_equal [[], [], true], class_verdict([GOOD_CLASS], [GOOD_RESTART], needs:, requests:), requests
    end
  end

  # Each rule on a request, broken alone by the second need's between two that
  # are whole. Seeded failure: a longest name of 32 bytes admits the third.
  def test_request_rules
    needs = { 0 => [[KINDS[0], "led"], [KINDS[1], "line"], [KINDS[0], "fan"]] }
    [["", {}, :request_name_length], ["D" * 32, {}, :request_name_length], ["D 7", {}, :request_name_character],
     ["D\x1f", {}, :request_name_character], ["D\x7f", {}, :request_name_character], ["D\xc3", {}, :request_name_character],
     ["D7", { request_end: 11 }, :request_size], ["D7", { request_end: 13 }, :request_size],
     ["D7", { request_end: 5 }, :request_size]].each do |name, stated, rule|
      requests = { 0 => ["D6"], 1 => [name, stated], 2 => ["D8"] }
      # The first need's request ends at 6, and the case's ends state where the
      # third's would, so the second's size alone is wrong.
      assert_equal [[rule, 1], [rule], false], class_verdict([GOOD_CLASS], needs:, requests:), [name, stated]
    end
    past = { 0 => ["D6"], 1 => ["D7", { request_end: 40 }], 2 => ["D8", { request_end: 18 }] }
    assert_equal [[:request_size, 1], [:request_size], false], class_verdict([GOOD_CLASS], needs:, requests: past)
  end

  # Values that are strings of bytes: beside a number, of no byte, of the
  # greatest length, and two in one request.
  def test_strings_admitted
    needs = { 0 => [[KINDS[0], "led"], [KINDS[1], "line"]] }
    [{ 1 => 3 }, { 0 => 0 }, { 2 => 255 }, { 0 => 16, 2 => 20 }].each do |strings|
      requests = { 0 => ["D7", { value_count: 3, strings: }], 1 => ["I2C0"] }
      assert_equal [[], [], true], class_verdict([GOOD_CLASS], needs:, requests:), strings
    end
  end

  # A string that runs past its request into the next one, one that runs past
  # them all, and one that leaves a byte of its request unread.
  # Seeded failure: a size without the strings refuses each of the admitted.
  def test_string_past_its_request
    needs = { 0 => [[KINDS[0], "led"], [KINDS[1], "line"], [KINDS[0], "fan"]] }
    # Header, value and name take 14 bytes: with 3 of the string the request ends at 23.
    [4, 4_294_967_295, 2].each do |bytes|
      requests = { 0 => ["D6"], 1 => ["D7", { value_count: 1, strings: { 0 => bytes }, request_end: 23 }], 2 => ["D8"] }
      assert_equal [[:request_size, 1], [:request_size], false], class_verdict([GOOD_CLASS], needs:, requests:), bytes
    end
  end

  # Settings: behind the needs of the classes or alone, with a name that a field
  # has too, a request, and as many as an app may have. No class has a word of one.
  def test_settings_admitted
    led, name = [KINDS[0], "led"], [KINDS[1], "name"]
    [[{ 0 => [led] }, [name]], [{ 0 => [led] }, [led]], [{}, [name, led]],
     [{}, Array.new(12) { [KINDS[0], "s#{_1}"] }]].each do |needs, settings|
      assert_equal [[], [], true], class_verdict([GOOD_CLASS], needs:, settings:), settings
    end
    assert_equal [[], [], true], class_verdict([], settings: [name])
    text = class_text([GOOD_CLASS, GOOD_CLASS], needs: { 0 => [led], 1 => [led] }, settings: [led, name],
                                                requests: { 3 => ["RADIO", { value_count: 1, strings: { 0 => 5 } }] })
    m = PROGRAM.database(text:, name: "settings").check!
    assert_equal [2, 3], m.rows(:setting).map(&:need).sort
    assert_equal [0, 1], m.rows(:need_of).map(&:need).sort
    assert_equal [[0, 1], [1, 1]], m.rows(:class_device_words).map { [_1.index, _1.words] }.sort
  end

  # Each rule on settings, broken alone.
  # Seeded failure: a name compared with the needs of the classes refuses the
  # setting with a field's name among the admitted.
  def test_setting_rules
    led, name = [KINDS[0], "led"], [KINDS[1], "name"]
    needs = { 0 => [led] }
    assert_equal [[:settings_out_of_range], [:settings_out_of_range], false], class_verdict([GOOD_CLASS], needs:, setting_count: 0)
    many = Array.new(13) { [KINDS[0], "s#{_1}"] }
    assert_equal [[:settings_out_of_range], [:settings_out_of_range], false], class_verdict([GOOD_CLASS], needs:, settings: many)
    assert_equal [[:need_name_repeated, 3], [:need_name_repeated], false],
                 class_verdict([GOOD_CLASS], needs:, settings: [name, led, name])
    whole = 4 + 32 + 4 + (2 * 16) + 7
    [whole - 4, whole - 1, whole + 1].each do |bytes|
      assert_equal [[:quota_section_size], [:quota_section_size], false],
                   class_verdict([GOOD_CLASS], needs:, settings: [name], bytes:), bytes
    end
  end

  # Each rule on a restart, broken alone by the second of two, after a
  # restart of class 1.
  # Seeded failure: a range that ends one past the greatest limit admits 17.
  def test_restart_rules
    classes = [GOOD_CLASS, GOOD_CLASS, GOOD_CLASS, GOOD_CLASS.merge(start: 0)]
    { { class_index: 4 } => :restart_class_unknown, { class_index: 1 } => :restart_classes_not_ascending,
      { class_index: 0 } => :restart_classes_not_ascending, { on_fault: 0 } => :restart_policy_unknown,
      { on_fault: 4 } => :restart_policy_unknown, { on_exit: 0 } => :restart_policy_unknown,
      { on_exit: 3 } => :restart_policy_unknown, { on_fault: 1 } => :restart_never,
      { class_index: 3 } => :spawned_class_restarts, { restart_limit: 0 } => :restart_limit_out_of_range,
      { restart_limit: 17 } => :restart_limit_out_of_range,
      { restart_window_ms: 0 } => :restart_window_zero }.each do |fault, rule|
      restarts = [GOOD_RESTART.merge(class_index: 1), GOOD_RESTART.merge(class_index: 2).merge(fault)]
      assert_equal [[rule, 1], [rule], false], class_verdict(classes, restarts), fault
    end
  end

  # Each size in turn, in the second of two classes.
  def test_class_sizes
    %i[stack_bytes heap_space_bytes scratch_bytes].each do |size|
      assert_equal [[:class_size_misaligned, 1], [:class_size_misaligned], false],
                   class_verdict([GOOD_CLASS, GOOD_CLASS.merge(size => 6)]), size
    end
    %i[stack_bytes heap_space_bytes].each do |size|
      assert_equal [[:class_size_zero, 1], [:class_size_zero], false],
                   class_verdict([GOOD_CLASS, GOOD_CLASS.merge(size => 0)]), size
    end
  end

  # The figures of the processes, each in the second of two classes.
  def test_class_processes
    { { start: 0, slots: 0 } => :class_slots_zero, { slots: 2 } => :class_started_and_spawned,
      { start: 2 } => :class_started_and_spawned, { memory: 0 } => :class_memory_unknown,
      { memory: 3 } => :class_memory_unknown }.each do |fault, rule|
      assert_equal [[rule, 1], [rule], false],
                   class_verdict([GOOD_CLASS, GOOD_CLASS.merge(fault)]), fault
    end
  end

  # The rule of lower rank comes first, at whichever class breaks it.
  def test_class_rule_order
    assert_equal [[:class_size_misaligned, 1], %i[class_size_misaligned class_size_zero], false],
                 class_verdict([GOOD_CLASS.merge(stack_bytes: 0), GOOD_CLASS.merge(heap_space_bytes: 2)])
  end

  # The field that names a place in a table holds every one: spec/codec bounds
  # the entries and alternatives of a table, and an entry is at most its two
  # words and the layout of the widest datatype, an alternative its word, its
  # object's and its end mark.
  def test_names_hold_every_place_of_a_table
    codec = Strata.program(files: [File.join(__dir__, "..", "codec", "codec.dl")]).database(text: [], name: []).check!
    bound = codec.rows(:bound).to_h { [_1.id, _1.n] }
    width = PROGRAM.database(text: [], name: []).rows(:word_field).find { _1.name == :names }.width
    widest = [2 + (bound.fetch(:table_slots) / 32), 3].max
    assert_operator bound.fetch(:table_nodes) * widest, :<, 1 << width
  end

  # A table's leaves are spec/codec's: all but unit, which has no entry, and
  # the vector, which is a kind of word. A leaf that only one file has would
  # be one that no table states or that no reader knows.
  def test_table_leaves_are_the_codecs
    codec = Strata.program(files: [File.join(__dir__, "..", "codec", "codec.dl")]).database(text: [], name: []).check!
    names = PROGRAM.database(text: [], name: []).rows(:table_leaf).map(&:name)
    assert_equal (codec.rows(:leaf).map(&:id) - %i[unit vector]).sort, names.sort
  end
end
