# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/image/test_image.rb
require "minitest/autorun"
require "strata"

class TestImage < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "image.dl")

  def case_file(name) = File.join(DIR, "cases", "#{name}.dl")

  # Cases state image, image_header and record, which image.dl does not state,
  # so they are loaded as facts sources.
  def db(*names, patch: nil)
    program = patch ? Strata.program(text: patch.call(File.read(RULES))) : Strata.program(files: [RULES])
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
    Strata.program(files: [RULES]).database(text: text, name: "base+#{id}")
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

  def test_valid_image
    assert_equal [], findings("valid")
    m = db("valid").check!
    assert_equal [[:valid, 224]], m.rows(:expected_total).map { [_1.image, _1.bytes] }
    assert_equal 128, m.fetch(:dir_end, image: :valid).offset
  end

  # Kinds 1 to 7 present, all empty: the image is the header and the directory.
  def test_valid_empty_image
    assert_equal [], findings("valid_empty")
    m = db("valid_empty").check!
    assert_equal [[:empty, 116]], m.rows(:expected_total).map { [_1.image, _1.bytes] }
  end

  # The records list the kinds in any order.
  def test_valid_kinds_in_any_order
    assert_equal [], findings("valid_shuffled")
    m = db("valid_shuffled").check!
    assert_equal [5, 3, 7, 1, 2, 6, 4], m.rows(:record).sort_by(&:index).map(&:kind)
    assert_equal [[:shuffled, 188]], m.rows(:expected_total).map { [_1.image, _1.bytes] }
  end

  def test_base_image
    assert_equal [], derived_findings(:base)
    assert_equal [[:base, 188]], derived(:base).check!.rows(:expected_total).map { [_1.image, _1.bytes] }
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
    assert_derived [[:violation, :misaligned_section, { i: :misaligned, x: 1, o: 130, a: 4 }]], :misaligned,
                   ["kind: 2, flags: 0, offset: 128, bytes: 12", "kind: 2, flags: 0, offset: 130, bytes: 8"]
  end

  # Records 0 and 1 swapped: 128 then 116.
  def test_not_ascending
    assert_derived [[:violation, :sections_not_ascending, { i: :not_ascending, x: 0, o1: 128, y: 1, o2: 116 }]],
                   :not_ascending,
                   ["index: 0, kind: 1, flags: 0, offset: 116, bytes: 10", "index: 0, kind: 1, flags: 0, offset: 128, bytes: 12"],
                   ["index: 1, kind: 2, flags: 0, offset: 128, bytes: 12", "index: 1, kind: 2, flags: 0, offset: 116, bytes: 10"]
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
end
