# frozen_string_literal: true

# Tests of spec/codec, the message codec's wire table, canonical form and
# descriptor representation rules.
#
#   ruby -I tools/strata/lib spec/codec/test_codec.rb
#
# Every case asserts its complete list of findings. A forbidden sample is an
# accepted case with a few edits, refused by the rule it breaks; where the
# edit also leaves an alternative with no action or two, or a table that
# its form does not describe (schema_wire_differs), that is listed.

require "minitest/autorun"
require "strata"

class TestCodec < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "codec.dl")
  PROGRAM = Strata.program(files: [RULES])

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    form_too_large: %i[f], children_count_differs: %i[x], child_gap: %i[p], leaf_type_unknown: %i[x],
    vector_as_leaf: %i[x], constructor_misplaced: %i[x], name_differs: %i[x], label_differs: %i[p],
    labels_unordered: %i[p],
    entry_type_unknown: %i[e], datatype_entry_differs: %i[e], run_unreached: %i[r], entry_gap: %i[r],
    datatype_without_constructor: %i[e], entry_reads_nothing: %i[e], alternative_out_of_range: %i[e c],
    alternative_missing: %i[e], table_too_large: %i[d], constructor_unknown: %i[e c], end_mark_differs: %i[r], root_run_reused: %i[r], empty_run: %i[r],
    table_too_wide: [], table_too_deep: %i[r], vector_element_differs: %i[e], element_holds_object: %i[x], vector_shape_differs: %i[e],
    alternative_slots_differ: %i[e c], alternative_unwritten: %i[e c], slot_kind_differs: %i[e c k],
    shape_differs: %i[e c],
    null_constructor_differs: %i[e c], singleton_differs: %i[e c], nullable_ctors_differ: %i[e],
    nullable_payload_nullable: %i[e c], schema_wire_differs: %i[d],
    end_action_differs: %i[r], figure_differs: %i[d], too_many_slots: %i[d],
    too_many_objects: %i[d], too_many_words: %i[d], no_value_within_limit: %i[d], reply_target_differs: %i[t],
    sample_differs: %i[s], text_differs: %i[s a], sample_outside_figures: %i[s],
    destination_bound_differs: [], reply_send_exceeds_call: [], slot_out_of_frame: %i[i]
  }.freeze

  def case_text(name) = File.read(File.join(DIR, "cases", "#{name}.dl"))

  def summary(finding)
    return [:duplicate, finding.relation, finding.key] if finding.is_a?(Strata::Duplicate)
    return finding.inspect unless finding.is_a?(Strata::Violation)

    [finding.label, *KEYS.fetch(finding.label).map { finding.bindings[_1] }]
  end

  def findings(database) = database.check.findings.map { summary(_1) }.uniq.sort_by(&:to_s)

  def assert_findings(expected, database)
    assert_equal expected.sort_by(&:to_s), findings(database)
  end

  def database(*names, program: PROGRAM, text: "")
    program.database(text: names.map { case_text(_1) }.join("\n") + text, name: names.join("+"))
  end

  # The text of a case with each [from, to] edit applied once; an edit that
  # finds nothing fails.
  def derived(name, *edits, extra: [], added: "")
    text = case_text(name)
    edits.each do |from, to|
      raise "no #{from.inspect} in #{name}.dl" unless text.include?(from)

      text = text.sub(from, to)
    end
    PROGRAM.database(text: ([text, added] + extra.map { case_text(_1) }).join("\n"), name: "#{name}+edit")
  end

  def broken(file) = Strata.program(files: [RULES, File.join(DIR, file)])

  def patched(from, to)
    text = File.read(RULES)
    raise "no #{from.inspect} in codec.dl" unless text.include?(from)

    Strata.program(text: text.sub(from, to))
  end

  def rows(database, relation) = database.check!.rows(relation).map { _1.to_h.values }.sort_by(&:to_s)

  # ------------------------------------------------------------ wire table

  def test_wire_table
    assert_equal [
      [:bytes, 4, "rss", :sign], [:char, 1, "s", :zero], [:f32, 4, "s", :pattern], [:i16, 2, "s", :sign], [:i32, 4, "s", :sign], [:i64, 8, "ss", :sign], [:i8, 1, "s", :sign],
      [:pid, 8, "ss", :zero], [:real, 8, "ss", :pattern], [:reply_to, 12, "sss", :zero], [:service, 4, "s", :zero], [:string, 4, "rss", :sign], [:u16, 2, "s", :zero],
      [:u32, 4, "s", :zero], [:u64, 8, "ss", :zero], [:u8, 1, "s", :zero], [:unit, 0, "", :zero], [:vector, 4, "r", :sign]
    ].sort_by(&:to_s), rows(database, :leaf)
  end

  # A float is its bit pattern: a decode never extends or canonicalizes it,
  # so a NaN's payload and a zero's sign survive; integers extend by sign or
  # by zero.
  def test_extension
    extensions = rows(database, :number).to_h { [_1[0], _1[2]] }
    assert_equal({ f32: :pattern, real: :pattern }, extensions.select { _2 == :pattern })
    assert_equal %i[i16 i32 i64 i8], extensions.select { _2 == :sign }.keys.sort
  end

  # Tag widths at their edges, from forms of datatypes of 1, 2, 256 and 257
  # constructors.
  def datatype_form(id, ctors)
    lines = ["form(id: :#{id}, version: 1, root: :#{id})."]
    lines << "node(id: :#{id}, kind: :datatype, name: \"t.#{id}\")."
    ctors.times do |c|
      lines << "node(id: :#{id}_#{c}, kind: :constructor, name: \"C#{c}\")."
      lines << "child(parent: :#{id}, ord: #{c}, node: :#{id}_#{c}, label: \"\")."
    end
    lines.join("\n")
  end

  def test_tag_widths
    text = { d1: 1, d2: 2, d256: 256, d257: 257 }.map { datatype_form(_1, _2) }.join("\n")
    assert_equal [[:d1, 0], [:d2, 1], [:d256, 1], [:d257, 2]], rows(database(text: text), :tag)
  end

  # ------------------------------------------------------------ canonical form

  def test_forms
    db = database("forms")
    assert_findings [], db
    assert_equal [
      %i[address_in_element address_on_route], %i[float_against_int forms_differ],
      %i[numbers_differ forms_differ], %i[real_against_u64 forms_differ], %i[same_numbered binds],
      %i[same_reply binds], %i[vector_against_bytes forms_differ]
    ], rows(db, :binding)
  end

  # A tuple of n u8 components: n + 1 nodes.
  def wide_form(n)
    lines = ["form(id: :wide, version: 1, root: :w).", "node(id: :w, kind: :tuple, name: \"\")."]
    n.times do |k|
      lines << "node(id: :w#{k}, kind: :leaf, name: \"u8\")."
      lines << "child(parent: :w, ord: #{k}, node: :w#{k}, label: \"\")."
    end
    lines.join("\n")
  end

  # Records nested to n levels, the innermost holding a u8.
  def deep_form(n)
    lines = ["form(id: :deep, version: 1, root: :r1)."]
    (1...n).each do |k|
      lines << "node(id: :r#{k}, kind: :record, name: \"\")."
      lines << "child(parent: :r#{k}, ord: 0, node: :r#{k + 1}, label: \"a\")."
    end
    lines << "node(id: :r#{n}, kind: :leaf, name: \"u8\")."
    lines.join("\n")
  end

  def test_form_bounds
    assert_findings [], database(text: wide_form(4095))
    assert_findings [%i[form_too_large wide]], database(text: wide_form(4096))
    assert_findings [], database(text: deep_form(32))
    assert_findings [%i[form_too_large deep]], database(text: deep_form(33))
  end

  def test_children_count_differs
    one = "form(id: :one, version: 1, root: :t).\nnode(id: :t, kind: :tuple, name: \"\").\n" \
          "node(id: :t0, kind: :leaf, name: \"u8\").\nchild(parent: :t, ord: 0, node: :t0, label: \"\")."
    assert_findings [%i[children_count_differs t]], database(text: one)
    # A vector with two elements.
    assert_findings [%i[children_count_differs fo_vec]],
                    derived("forms", added: "node(id: :fo_to2, kind: :leaf, name: \"u8\").\n" \
                                            "child(parent: :fo_vec, ord: 1, node: :fo_to2, label: \"\").")
  end

  def test_child_gap
    assert_findings [%i[child_gap fo]], derived("forms", ["child(parent: :fo, ord: 1,", "child(parent: :fo, ord: 2,"])
  end

  # The comparison of two forms pairs children by position, so an element or
  # a payload before the first would be compared with nothing, and a route of
  # another type would bind. A numeric label is refused there as its field is.
  def test_position_before_the_first
    ["child(parent: :ra_vec, ord: 0, node: :ra_u16", "child(parent: :rc_data, ord: 0, node: :rc_bytes",
     "number_label(parent: :na, ord: 0"].each do |row|
      findings = derived("forms", [row, row.sub("ord: 0", "ord: -1")]).check.findings.map(&:to_s)
      assert_equal 1, findings.length, row
      assert_match(/ord: -1.*ord does not fit its type\z/, findings.first)
    end
  end

  def test_leaf_type_unknown
    assert_findings [%i[leaf_type_unknown tu]], derived("forms", ['name: "u32"', 'name: "u24"'])
    assert_findings [%i[leaf_type_unknown tu]], derived("forms", ['name: "u32"', 'name: "u 32"'])
    # A value of bits, which no message holds.
    assert_findings [%i[leaf_type_unknown tu]], derived("forms", ['name: "u32"', 'name: "bits"'])
  end

  # A vector written as a leaf, which would make a u8 vector and a u16
  # vector one form.
  def test_vector_as_leaf
    assert_findings [%i[vector_as_leaf ra_vec]],
                    derived("forms", ['node(id: :ra_vec, kind: :vector, name: "")', 'node(id: :ra_vec, kind: :leaf, name: "vector")'],
                            ['child(parent: :ra_vec, ord: 0, node: :ra_u16, label: "").', ""],
                            ['node(id: :ra_u16, kind: :leaf, name: "u16").', ""])
  end

  def test_constructor_misplaced
    # A constructor in a record.
    assert_findings [%i[constructor_misplaced fo_n]],
                    derived("forms", ['node(id: :fo_n, kind: :leaf, name: "u8")', 'node(id: :fo_n, kind: :constructor, name: "N")'])
    # A datatype holding a leaf.
    assert_findings [%i[constructor_misplaced ra_missing]],
                    derived("forms", ['node(id: :ra_missing, kind: :constructor, name: "Missing")',
                                      'node(id: :ra_missing, kind: :leaf, name: "u8")'])
  end

  def test_name_differs
    assert_findings [%i[name_differs fo]], derived("forms", ['node(id: :fo, kind: :record, name: "")', 'node(id: :fo, kind: :record, name: "r")'])
    assert_findings [%i[name_differs ra_missing]], derived("forms", ['name: "Missing")', 'name: "")'])
  end

  def test_label_differs
    assert_findings [%i[label_differs fo]], derived("forms", ['label: "n")', 'label: "")'])
    assert_findings [%i[label_differs ra_vec]], derived("forms", ['child(parent: :ra_vec, ord: 0, node: :ra_u16, label: "")',
                                                                  'child(parent: :ra_vec, ord: 0, node: :ra_u16, label: "x")'])
    # A field with a name and a number.
    assert_findings [%i[label_differs na]], derived("forms", ['node: :na_2, label: "")', 'node: :na_2, label: "two")'])
    # A numeric label on a vector's element, and on no field of a record.
    assert_findings [%i[label_differs ra_vec]], derived("forms", added: "number_label(parent: :ra_vec, ord: 0, value: 1).")
    assert_findings [%i[label_differs na]], derived("forms", added: "number_label(parent: :na, ord: 3, value: 12).")
  end

  # Fields out of label order, and two fields of one label. Numeric labels
  # sort by value, so `forms`'s {2, 10, id} is in order and {10, 2, id} is
  # not, where the byte order of the labels would judge both the other way;
  # a name sorts after every number.
  def test_labels_unordered
    assert_findings [%i[labels_unordered fo]], derived("forms", ['label: "n")', 'label: "zz")'])
    assert_findings [%i[labels_unordered fo]], derived("forms", ['label: "to")', 'label: "n")'])
    assert_findings [%i[labels_unordered na]],
                    derived("forms", ['number_label(parent: :na, ord: 0, value: 2)', 'number_label(parent: :na, ord: 0, value: 10)'],
                            ['number_label(parent: :na, ord: 1, value: 10)', 'number_label(parent: :na, ord: 1, value: 2)'])
    assert_findings [%i[labels_unordered na]],
                    derived("forms", ['number_label(parent: :na, ord: 1, value: 10)', 'number_label(parent: :na, ord: 1, value: 2)'])
    # {2, id, 10}: a name before a number.
    assert_findings [%i[labels_unordered na]],
                    derived("forms", ['node: :na_10, label: "")', 'node: :na_10, label: "id")'],
                            ['node: :na_id, label: "id")', 'node: :na_id, label: "")'],
                            ['number_label(parent: :na, ord: 1, value: 10)', 'number_label(parent: :na, ord: 2, value: 10)'])
  end

  # ------------------------------------------------------------ descriptors: ownership

  def test_nested
    db = database("nested")
    assert_findings [], db
    assert_equal [
      [:b_u16, :p, 2], [:b_u8, :p, 1], [:i_u8, :p, 2], [:inner, :p, 1], [:j_u8a, :p, 2],
      [:j_u8b, :p, 3], [:msg, :nested_root, 0], [:outer, :p, 0], [:p_u8, :p, 4]
    ], rows(db, :destination)
  end

  # A box holding a flat alternative, another box and a trailing scalar:
  # every constructor of inner and q writes its whole layout, so the u8 is
  # P's word 4 under each of the four choices, and Q1's run is written into
  # Q1's own object.
  def test_boxes
    db = database("boxes")
    assert_findings [], db
    assert_equal [[:inner, 0, "ssz"], [:inner, 1, "sss"], [:msg, 0, "r"], [:q, 0, "n"], [:q, 1, "r"]], rows(db, :writes)
    assert_equal [
      [:i_u8, :p, 1], [:inner, :p, 0], [:j_u8a, :p, 1], [:j_u8b, :p, 2], [:msg, :boxes_root, 0], [:p_u8, :p, 4],
      [:q, :p, 3], [:q1_u16, :q1, 0], [:q1_u32a, :q1, 1], [:q1_u32b, :q1, 2], [:q1_u32c, :q1, 3]
    ], rows(db, :destination)
  end

  def test_h1_forbidden
    assert_findings [%i[end_action_differs a]],
                    derived("nested", ["end_mark(run: :a, leaves: :inline)", "end_mark(run: :a, leaves: :object)"])
    assert_findings [%i[end_action_differs p]],
                    derived("nested", ["end_mark(run: :p, leaves: :object)", "end_mark(run: :p, leaves: :inline)"])
    # The end of the inner box that stays in it.
    assert_findings [%i[end_action_differs q1]],
                    derived("boxes", ["end_mark(run: :q1, leaves: :object)", "end_mark(run: :q1, leaves: :inline)"])
  end

  def test_h1_broken
    assert_findings [%i[end_action_differs a], %i[end_action_differs b], %i[end_action_differs i],
                     %i[end_action_differs j]], database("nested", program: broken("broken_h1.dl"))
  end

  # ------------------------------------------------------------ descriptors: C1

  def test_mode
    db = database("mode")
    assert_findings [], db
    writes = rows(db, :writes).select { _1[0] == :mode_field }
    assert_equal [[:mode_field, 0, "szzz"], [:mode_field, 1, "ssss"]], writes
  end

  # Round 3's counterexample: a flat datatype of two nullary constructors
  # that claims no slot, in a descriptor whose figure agrees with the claim.
  def test_c1_zero_width
    assert_findings [[:alternative_slots_differ, :state, 0], [:alternative_slots_differ, :state, 1]],
                    derived("mode",
                            ['datatype_entry(entry: :state, repr: :flat, ctors: 2, layout: "s")',
                             'datatype_entry(entry: :state, repr: :flat, ctors: 2, layout: "")'],
                            ["descriptor(id: :mode, app: :mode_app, root: :mode_root, slots: 2)",
                             "descriptor(id: :mode, app: :mode_app, root: :mode_root, slots: 1)"])
  end

  def test_c1_nullary_short
    assert_findings [[:alternative_slots_differ, :mode_field, 0]],
                    derived("mode", ["alternative(entry: :mode_field, ctor: 0, unused: 3)",
                                     "alternative(entry: :mode_field, ctor: 0, unused: 2)"])
  end

  def test_c1_broken
    nullary = [[:mode_field, 0], *%i[state state_field].product([0, 1])]
    assert_findings nullary.flat_map { [[:alternative_slots_differ, *_1], [:alternative_unwritten, *_1]] },
                    database("mode", program: broken("broken_c1.dl"))
  end

  # A nullary constructor of a nullable entry that is not its null
  # alternative has no action.
  def test_alternative_unwritten
    assert_findings [[:alternative_unwritten, :option_field, 0]],
                    derived("mode", ["null_alternative(entry: :option_field, ctor: 0).", ""])
  end

  def test_slot_kind_differs
    assert_findings [[:slot_kind_differs, :option_field, 1, 1], %i[figure_differs mode]],
                    derived("mode", ["entry(id: :some_vector, run: :some_run, ord: 0, type: :vector)",
                                     "entry(id: :some_vector, run: :some_run, ord: 0, type: :u32)"],
                            [%q(node(id: :f_vec, kind: :vector, name: "")), %q(node(id: :f_vec, kind: :leaf, name: "u32"))],
                            ["child(parent: :f_vec, ord: 0, node: :f_vec_u32, label: \"\").", ""],
                            [%q(node(id: :f_vec_u32, kind: :leaf, name: "u32").), ""],
                            ["element_run(entry: :some_vector, run: :some_elem).\nend_mark(run: :some_elem, leaves: :element).\nentry(id: :some_elem_u32, run: :some_elem, ord: 0, type: :u32).\n", ""],
                            ["vector_shape(entry: :some_vector, shape: :some_vector_shape).\narray_shape(id: :some_vector_shape, kind: :vector, width: 0, kinds: \"s\").\n", ""])
  end

  def test_shape_differs
    assert_findings [[:shape_differs, :m, 0]],
                    derived("mode", ['payload: "sssssr"', 'payload: "ssssss"'])
  end

  def test_figure_differs
    assert_findings [%i[figure_differs mode]],
                    derived("mode", ["descriptor(id: :mode, app: :mode_app, root: :mode_root, slots: 2)",
                                     "descriptor(id: :mode, app: :mode_app, root: :mode_root, slots: 3)"])
  end

  # A layout longer than the table bound, whose positions past it no check
  # would read. Idle, whose unused slots exceed the bound, has no action.
  def test_table_too_wide
    wide = "ssss#{'n' * 126}"
    assert_findings [[:table_too_wide], [:alternative_unwritten, :mode_field, 0], %i[figure_differs mode], %i[too_many_words mode]],
                    derived("mode", ['layout: "ssss"', "layout: \"#{wide}\""],
                            ["alternative(entry: :mode_field, ctor: 0, unused: 3)", "alternative(entry: :mode_field, ctor: 0, unused: 129)"],
                            ["alternative(entry: :mode_field, ctor: 1, unused: 0)", "alternative(entry: :mode_field, ctor: 1, unused: 126)"],
                            ['payload: "sssssr"', "payload: \"ssss#{'r' * 126}sr\""])
  end

  # ------------------------------------------------------------ descriptors: table structure

  def test_entry_type_unknown
    assert_findings [%i[figure_differs nested], %i[entry_type_unknown p_u8], %i[schema_wire_differs nested]],
                    derived("nested", ["entry(id: :p_u8, run: :p, ord: 1, type: :u8)", "entry(id: :p_u8, run: :p, ord: 1, type: :u24)"])
  end

  # An entry of bits, which no message holds.
  def test_entry_of_bits
    assert_findings [%i[entry_type_unknown note_string], %i[figure_differs note]],
                    derived("texts", ["entry(id: :note_string, run: :note_root, ord: 0, type: :string)",
                                      "entry(id: :note_string, run: :note_root, ord: 0, type: :bits)"])
  end

  def test_datatype_entry_differs
    assert_findings [%i[figure_differs nested], %i[datatype_entry_differs p_u8], %i[schema_wire_differs nested]],
                    derived("nested", ["entry(id: :p_u8, run: :p, ord: 1, type: :u8)", "entry(id: :p_u8, run: :p, ord: 1, type: :datatype)"])
    assert_findings [%i[datatype_entry_differs p_u8]],
                    derived("nested", added: 'datatype_entry(entry: :p_u8, repr: :flat, ctors: 2, layout: "s").' \
                                             "\nalternative(entry: :p_u8, ctor: 0, unused: 0).\nalternative(entry: :p_u8, ctor: 1, unused: 0).")
  end

  def test_run_unreached
    assert_findings [%i[run_unreached nowhere]], derived("nested", added: "entry(id: :stray, run: :nowhere, ord: 0, type: :u8).")
  end

  def test_entry_gap
    assert_findings [%i[figure_differs nested], %i[entry_gap p], %i[schema_wire_differs nested]], derived("nested", ["entry(id: :p_u8, run: :p, ord: 1,", "entry(id: :p_u8, run: :p, ord: 2,"])
  end

  def test_datatype_without_constructor
    assert_findings [%i[figure_differs mode], %i[datatype_without_constructor state], %i[schema_wire_differs mode]],
                    derived("mode", ["datatype_entry(entry: :state, repr: :flat, ctors: 2", "datatype_entry(entry: :state, repr: :flat, ctors: 0"],
                            ["alternative(entry: :state, ctor: 0, unused: 0).\nalternative(entry: :state, ctor: 1, unused: 0).", ""])
  end

  # A flat datatype of one constructor, which has no tag on the wire.
  def test_entry_reads_nothing_flat
    assert_findings [%i[entry_reads_nothing state], %i[figure_differs mode], %i[schema_wire_differs mode]],
                    derived("mode", ["datatype_entry(entry: :state, repr: :flat, ctors: 2", "datatype_entry(entry: :state, repr: :flat, ctors: 1"],
                            ["alternative(entry: :state, ctor: 1, unused: 0).", ""])
  end

  def test_alternative_out_of_range
    assert_findings [[:alternative_out_of_range, :state, 2], %i[schema_wire_differs mode]],
                    derived("mode", ["alternative(entry: :state, ctor: 1,", "alternative(entry: :state, ctor: 2,"])
    assert_findings [[:alternative_out_of_range, :state, -1], %i[schema_wire_differs mode]],
                    derived("mode", ["alternative(entry: :state, ctor: 1,", "alternative(entry: :state, ctor: -1,"])
  end

  def test_alternative_missing
    assert_findings [%i[alternative_missing state], %i[schema_wire_differs mode]], derived("mode", ["alternative(entry: :state, ctor: 1, unused: 0).", ""])
  end

  def test_constructor_unknown
    assert_findings [[:constructor_unknown, :lex, 5]], derived("nulls", added: singleton(:lex, 5))
  end

  def test_end_mark_differs
    assert_findings [%i[end_mark_differs i]], derived("nested", ["end_mark(run: :i, leaves: :inline).", ""])
    assert_findings [%i[end_mark_differs nested_root]], derived("nested", added: "end_mark(run: :nested_root, leaves: :object).")
  end

  # A boxed one-constructor entry whose run is its own descriptor's root:
  # a walk that opens objects forever and reads no byte. P's run and the
  # runs below it are left unreached, so their alternatives have no action.
  def test_root_run_reused
    assert_findings [%i[figure_differs nested], %i[root_run_reused nested_root], %i[run_unreached p], %i[run_unreached a], %i[run_unreached b],
                     %i[run_unreached i], %i[run_unreached j], [:alternative_unwritten, :inner, 0],
                     [:alternative_unwritten, :inner, 1], [:alternative_unwritten, :outer, 0],
                     [:alternative_unwritten, :outer, 1], %i[schema_wire_differs nested]],
                    derived("nested", ["run_of(entry: :msg, ctor: 0, run: :p)", "run_of(entry: :msg, ctor: 0, run: :nested_root)"],
                            ["end_mark(run: :p, leaves: :object)", "end_mark(run: :nested_root, leaves: :object)"],
                            ["box(entry: :msg, ctor: 0, shape: :p_shape)", "box(entry: :msg, ctor: 0, shape: :root_shape)"],
                            added: 'shape(id: :root_shape, kind: :constructor, tag: 0, payload: "r").')
  end

  # ------------------------------------------------------------ descriptors: null and singleton alternatives

  # reply's null is constructor 1; lexeme's Eof is null and only Comma has a
  # singleton; packet option is flat, a tag and a nullable reference.
  def test_nulls
    db = database("nulls")
    assert_findings [], db
    assert_equal [
      [:lex, 0, "n"], [:lex, 1, "r"], [:lex, 2, "r"], [:opt, 0, "sz"], [:opt, 1, "sn"],
      [:packet, 0, "n"], [:packet, 1, "r"], [:reply, 0, "r"], [:reply, 1, "n"]
    ], rows(db, :writes)
    assert_equal [[:lex, 0], [:packet, 0], [:reply, 1]], rows(db, :null_ctor)
  end

  # Constructor 0 named as reply's null: Data then has two actions and
  # Missing none.
  def test_null_not_first_nullary
    assert_findings [[:null_constructor_differs, :reply, 0], [:alternative_unwritten, :reply, 0],
                     [:alternative_unwritten, :reply, 1]],
                    derived("nulls", ["null_alternative(entry: :reply, ctor: 1)", "null_alternative(entry: :reply, ctor: 0)"])
  end

  # Comma named both null and a singleton, Eof neither.
  def test_null_and_singleton
    assert_findings [[:null_constructor_differs, :lex, 1], [:alternative_unwritten, :lex, 0],
                     [:alternative_unwritten, :lex, 1]],
                    derived("nulls", ["null_alternative(entry: :lex, ctor: 0)", "null_alternative(entry: :lex, ctor: 1)"])
  end

  # A null alternative in a flat entry, which no reference represents.
  def test_null_in_flat
    assert_findings [[:null_constructor_differs, :opt, 0]], derived("nulls", added: "null_alternative(entry: :opt, ctor: 0).")
  end

  def singleton(entry, ctor)
    "singleton(entry: :#{entry}, ctor: #{ctor}, object: :added).\nimage_object(id: :added, shape: :added_shape).\n" \
      "shape(id: :added_shape, kind: :constructor, tag: #{ctor}, payload: \"\")."
  end

  def test_singleton_differs
    # Eof, the null constructor, given a singleton as well.
    assert_findings [[:singleton_differs, :lex, 0], [:alternative_unwritten, :lex, 0]],
                    derived("nulls", added: singleton(:lex, 0))
    # A singleton in a nullable entry.
    assert_findings [[:singleton_differs, :option_field, 0]], derived("mode", added: singleton(:option_field, 0))
    # A singleton for a constructor with a payload, whose action is the
    # reference the box's own action writes.
    assert_findings [[:singleton_differs, :lex, 2]], derived("nulls", added: singleton(:lex, 2))
    # Comma's object of the shape of Word: of another constructor, and with a
    # payload; then of Comma's own number and with a payload.
    assert_findings [[:singleton_differs, :lex, 1]],
                    derived("nulls", ["image_object(id: :comma, shape: :comma_shape)", "image_object(id: :comma, shape: :word_shape)"])
    assert_findings [[:singleton_differs, :lex, 1]],
                    derived("nulls", ['shape(id: :comma_shape, kind: :constructor, tag: 1, payload: "")', 'shape(id: :comma_shape, kind: :constructor, tag: 1, payload: "s")'])
  end

  # reply described with two payload constructors: both decode to one
  # reference.
  def test_nullable_ctors_differ
    assert_findings [%i[nullable_ctors_differ reply], %i[figure_differs reply]],
                    derived("nulls", ["alternative(entry: :reply, ctor: 1, unused: 0).\nnull_alternative(entry: :reply, ctor: 1).",
                                      "alternative(entry: :reply, ctor: 1, unused: 0).\nrun_of(entry: :reply, ctor: 1, run: :more).\n" \
                                      "end_mark(run: :more, leaves: :inline).\nentry(id: :more_vector, run: :more, ord: 0, type: :vector).\n" \
                                      "element_run(entry: :more_vector, run: :more_elem).\nend_mark(run: :more_elem, leaves: :element).\n" \
                                      "entry(id: :more_elem_u32, run: :more_elem, ord: 0, type: :u32).\n" \
                                      "vector_shape(entry: :more_vector, shape: :data_vector_shape)."],
                            added: "node(id: :rp_more_vec, kind: :vector, name: \"\").\nnode(id: :rp_more_u32, kind: :leaf, name: \"u32\").\n" \
                                   "child(parent: :rp_missing, ord: 0, node: :rp_more_vec, label: \"\").\n" \
                                   "child(parent: :rp_more_vec, ord: 0, node: :rp_more_u32, label: \"\").")
  end

  # packet option described as a nullable reference to packet, whose own
  # null is Empty: NONE and SOME Empty would decode alike.
  def test_nullable_payload_nullable
    assert_findings [[:nullable_payload_nullable, :opt, 1], *%i[lexes_nulls lexes_comma lexes_objects].map { [:sample_outside_figures, _1] }],
                    derived("nulls", ['datatype_entry(entry: :opt, repr: :flat, ctors: 2, layout: "sn")',
                                      'datatype_entry(entry: :opt, repr: :nullable, ctors: 2, layout: "n")'],
                            ["alternative(entry: :opt, ctor: 0, unused: 1).",
                             "alternative(entry: :opt, ctor: 0, unused: 0).\nnull_alternative(entry: :opt, ctor: 0)."],
                            ["descriptor(id: :lexes, app: :nulls_app, root: :lexes_root, slots: 3)", "descriptor(id: :lexes, app: :nulls_app, root: :lexes_root, slots: 2)"])
  end

  def test_nullable_payload_broken
    assert_findings [[:nullable_payload_nullable, :reply, 0], [:alternative_unwritten, :reply, 0]],
                    database("nulls", program: broken("broken_null.dl"))
  end

  # ------------------------------------------------------------ descriptors: agreement with the form

  # datatype w = W of v, datatype v = V of u8: a chain of one-constructor
  # wrappers around a u8 is the u8's entry alone.
  WRAPPERS = <<~DL
    app(id: :w_app, limit: 64).
    descriptor(id: :w, app: :w_app, root: :w_root, slots: 1).
    figures(descriptor: :w, objects: 0, words: 0, smallest: 1, largest: 1).
    entry(id: :w_u8, run: :w_root, ord: 0, type: :u8).
    describes(descriptor: :w, form: :w_form).
    form(id: :w_form, version: 1, root: :w).
    node(id: :w, kind: :datatype, name: "t.w").
    node(id: :w_w, kind: :constructor, name: "W").
    node(id: :v, kind: :datatype, name: "t.v").
    node(id: :v_v, kind: :constructor, name: "V").
    node(id: :v_u8, kind: :leaf, name: "u8").
    child(parent: :w, ord: 0, node: :w_w, label: "").
    child(parent: :w_w, ord: 0, node: :v, label: "").
    child(parent: :v, ord: 0, node: :v_v, label: "").
    child(parent: :v_v, ord: 0, node: :v_u8, label: "").
  DL

  def test_schema_wrappers
    assert_findings [], database(text: WRAPPERS)
    assert_findings [%i[schema_wire_differs w], %i[figure_differs w]], database(text: WRAPPERS.sub("type: :u8)", "type: :u16)"))
  end

  # A descriptor with no canonical form, as that of a type which crosses no
  # route.
  def test_no_form
    assert_findings [], derived("nested", ["describes(descriptor: :nested, form: :nested_form).", ""])
  end

  # int and {a : int}: one table, so one descriptor, and two forms.
  ONE_TABLE = <<~DL
    app(id: :int_app, limit: 64).
    descriptor(id: :int, app: :int_app, root: :int_root, slots: 1).
    figures(descriptor: :int, objects: 0, words: 0, smallest: 4, largest: 4).
    entry(id: :int_i32, run: :int_root, ord: 0, type: :i32).
    describes(descriptor: :int, form: :int_form).
    form(id: :int_form, version: 1, root: :in).
    node(id: :in, kind: :leaf, name: "i32").
    describes(descriptor: :int, form: :field_form).
    form(id: :field_form, version: 1, root: :ia).
    node(id: :ia, kind: :record, name: "").
    node(id: :ia_a, kind: :leaf, name: "i32").
    child(parent: :ia, ord: 0, node: :ia_a, label: "a").
  DL

  def test_one_table_two_forms
    assert_findings [], database(text: ONE_TABLE)
    # The second of the forms is held to the table too.
    assert_findings [%i[schema_wire_differs int]],
                    database(text: ONE_TABLE.sub('node(id: :ia_a, kind: :leaf, name: "i32")', 'node(id: :ia_a, kind: :leaf, name: "u32")'))
  end

  # A second descriptor of a table that has one. A string's table and a
  # byte string's are two, and so are those of two shapes.
  def test_table_numbered_twice
    second = "descriptor(id: :again, app: :int_app, root: :again_root, slots: 1).\n" \
             "figures(descriptor: :again, objects: 0, words: 0, smallest: 4, largest: 4).\n" \
             "entry(id: :again_i32, run: :again_root, ord: 0, type: :i32)."
    assert_findings [[:duplicate, :table_text, { app: :int_app, text: "i32;" }]], database(text: ONE_TABLE + second)
    assert_findings [], database("vectors", "texts")
    assert_equal [[:texts_app, :label, "flat snss[|0(string;)|3];"], [:texts_app, :note, "string;"]], rows(database("texts"), :table_text)
    assert_equal [:twice_app, :node, "boxed r[|0 box near_shape(u32;u32;u32;u32;)|0 box far_shape(bytes;u32;)];"],
                 rows(database("twice"), :table_text).first
  end

  # A form of a string over an entry of bytes, and of bytes over an entry of
  # a string: one wire form, but only the string's text is checked.
  def test_schema_text_differs
    assert_findings [%i[schema_wire_differs label]],
                    derived("texts", ["entry(id: :label_string, run: :label_named, ord: 0, type: :string)",
                                      "entry(id: :label_string, run: :label_named, ord: 0, type: :bytes)"])
    assert_findings [%i[schema_wire_differs label]],
                    derived("texts", ['node(id: :lb_string, kind: :leaf, name: "string")', 'node(id: :lb_string, kind: :leaf, name: "bytes")'])
  end

  # A u32 where the form sends a u16, inside the inner box.
  def test_schema_leaf_differs
    assert_findings [%i[schema_wire_differs boxes], %i[figure_differs boxes]],
                    derived("boxes", ["entry(id: :q1_u16, run: :q1, ord: 0, type: :u16)", "entry(id: :q1_u16, run: :q1, ord: 0, type: :u32)"])
  end

  # A form of four lexeme constructors against a table of three.
  def test_schema_ctors_differ
    assert_findings [%i[schema_wire_differs lexes]],
                    derived("nulls", added: "node(id: :lx_colon, kind: :constructor, name: \"Colon\").\n" \
                                            "child(parent: :lx_lex, ord: 3, node: :lx_colon, label: \"\").")
  end

  # Missing given a payload in the form while its alternative has no run.
  def test_schema_payload_differs
    assert_findings [%i[schema_wire_differs reply]],
                    derived("nulls", added: "node(id: :rp_m_u32, kind: :leaf, name: \"u32\").\n" \
                                            "child(parent: :rp_missing, ord: 0, node: :rp_m_u32, label: \"\").")
  end

  # A unit vector: the element of a u16 vector left without its entry, and
  # the vector's object with a count word alone.
  def test_empty_element_run
    assert_findings [%i[empty_run shorts_element], %i[figure_differs shorts]],
                    derived("vectors", ["entry(id: :shorts_u16, run: :shorts_element, ord: 0, type: :u16).\n", ""],
                            ['array_shape(id: :shorts_shape, kind: :vector, width: 2, kinds: "")',
                             'array_shape(id: :shorts_shape, kind: :vector, width: 0, kinds: "")'],
                            ['node(id: :sh_u16, kind: :leaf, name: "u16")', 'node(id: :sh_u16, kind: :leaf, name: "unit")'])
  end

  # datatype reply = Data of unit | Missing, all nullary in its
  # representation: Data given an empty run, which a nullable entry would
  # decode as the zero word, null, like Missing.
  def test_empty_run
    assert_findings [%i[empty_run data], %i[figure_differs reply]],
                    derived("nulls", ["entry(id: :data_vector, run: :data, ord: 0, type: :vector).\n" \
                                      "element_run(entry: :data_vector, run: :data_elem).\nend_mark(run: :data_elem, leaves: :element).\n" \
                                      "entry(id: :data_elem_u32, run: :data_elem, ord: 0, type: :u32).", ""],
                            ["alternative(entry: :reply, ctor: 0, unused: 0)", "alternative(entry: :reply, ctor: 0, unused: 1)"],
                            ['node(id: :rp_vec, kind: :vector, name: "")', 'node(id: :rp_vec, kind: :leaf, name: "unit")'],
                            ['child(parent: :rp_vec, ord: 0, node: :rp_u32, label: "").', ""],
                            ['node(id: :rp_u32, kind: :leaf, name: "u32").', ""],
                            ["vector_shape(entry: :data_vector, shape: :data_vector_shape).\narray_shape(id: :data_vector_shape, kind: :vector, width: 0, kinds: \"s\").\n", ""])
  end

  # A constructor whose box names the shape of another, of the same payload.
  def test_shape_of_another_constructor
    assert_findings [[:shape_differs, :packet, 1]],
                    derived("nulls", ["box(entry: :packet, ctor: 1, shape: :pair_shape)", "box(entry: :packet, ctor: 1, shape: :word_shape)"])
  end

  # A box or a singleton under a shape of another kind whose tag and payload
  # are the constructor's: the closure of function 1, and a cell. A vector
  # under the array's shape, which a program may store into.
  def test_shape_of_another_kind
    %w[closure cell].each do |kind|
      assert_findings [[:shape_differs, :packet, 1]],
                      derived("nulls", ["shape(id: :pair_shape, kind: :constructor", "shape(id: :pair_shape, kind: :#{kind}"])
      assert_findings [[:singleton_differs, :lex, 1]],
                      derived("nulls", ["shape(id: :comma_shape, kind: :constructor", "shape(id: :comma_shape, kind: :#{kind}"])
    end
    assert_findings [%i[vector_shape_differs opts_vector]],
                    derived("vectors", ["array_shape(id: :opts_shape, kind: :vector", "array_shape(id: :opts_shape, kind: :array"])
    assert_findings [%i[vector_shape_differs shorts_vector]],
                    derived("vectors", ["array_shape(id: :shorts_shape, kind: :vector", "array_shape(id: :shorts_shape, kind: :array"])
  end

  # A boxed datatype in two fields of a message, and in a second message
  # type: each use boxes under the datatype's two shapes.
  def test_twice
    db = database("twice")
    assert_findings [], db
    assert_equal [[:from, 0, :near_shape], [:from, 1, :far_shape], [:node, 0, :near_shape], [:node, 1, :far_shape],
                  [:to, 0, :near_shape], [:to, 1, :far_shape]], rows(db, :box)
    assert_findings [[:shape_differs, :to, 1]],
                    derived("twice", ["box(entry: :to, ctor: 1, shape: :far_shape)", "box(entry: :to, ctor: 1, shape: :near_shape)"])
  end

  # One shape for one use refuses both message types: the two fields share
  # the shapes, and so does the second type.
  def test_twice_one_use_a_shape
    one_use = patched("relation box(entry: datatype_entry, ctor: integer, shape: shape) lone per (entry, ctor).",
                      "relation box(entry: datatype_entry, ctor: integer, shape: shape) lone per (entry, ctor), lone per shape.")
    assert_findings [[:duplicate, :box, { shape: :near_shape }], [:duplicate, :box, { shape: :far_shape }]],
                    database("twice", program: one_use)
  end

  # ------------------------------------------------------------ slots and destinations

  def test_nine_slots
    db = database("nine")
    assert_findings [], db
    assert_equal [[:nine, :receive, 12], [:nine, :receive_by, 13], [:nine, :receive_in, 12]], rows(db, :span)
  end

  def test_ten_slots
    assert_findings [%i[too_many_slots nine], %i[figure_differs nine]],
                    derived("nine", ["slots: 9)", "slots: 10)"],
                            ["entry(id: :f8, run: :nine_root, ord: 8, type: :u32).",
                             "entry(id: :f8, run: :nine_root, ord: 8, type: :u32).\n" \
                             "entry(id: :f9, run: :nine_root, ord: 9, type: :u32)."],
                            added: "node(id: :g9, kind: :leaf, name: \"u32\").\nchild(parent: :g, ord: 9, node: :g9, label: \"j\").")
  end

  def test_receive
    assert_findings [%i[slot_out_of_frame nine_by_244], %i[slot_out_of_frame none_by_255],
                     %i[slot_out_of_frame one_last]], database("nine", "receive")
  end

  # A receive at a negative slot, whose span would end inside the frame.
  def test_receive_negative_slot
    assert_findings [%i[slot_out_of_frame nine_by_244], %i[slot_out_of_frame none_by_255],
                     %i[slot_out_of_frame one_at_252], %i[slot_out_of_frame one_last]],
                    derived("receive", ["descriptor: :one, at: 252,", "descriptor: :one, at: -1,"], extra: ["nine"])
  end

  # The written-down bounds are checked against what they derive from.
  def test_bounds
    assert_findings [[:destination_bound_differs]],
                    database(program: patched("receive_destination_slots, n: 13)", "receive_destination_slots, n: 12)"))
    assert_findings [[:destination_bound_differs], [:reply_send_exceeds_call]],
                    database(program: patched("sendable_slots, n: 9)", "sendable_slots, n: 10)"))
  end

  # ------------------------------------------------------------ figures

  def test_vectors
    assert_findings [], database("vectors")
  end

  # A recorded figure the table does not give.
  def test_figure_recorded_differs
    assert_findings [%i[figure_differs opts]], derived("vectors", ["words: 127,", "words: 126,"])
  end

  # The figures of a bytes message under a limit of 4, each right under it,
  # in an app whose limit is 64: a record of 60 bytes would decode to more.
  def test_figures_of_another_limit
    assert_findings [%i[figure_differs blob]],
                    derived("vectors", ["figures(descriptor: :blob, objects: 1, words: 18", "figures(descriptor: :blob, objects: 1, words: 3"])
    assert_findings [%i[sample_outside_figures blob_abc]],
                    derived("vectors", ["descriptor(id: :blob, app: :vectors_app", "descriptor(id: :blob, app: :small_app"],
                            ["figures(descriptor: :blob, objects: 1, words: 18", "figures(descriptor: :blob, objects: 1, words: 3"],
                            added: "app(id: :small_app, limit: 4).")
  end

  # Two counted parts of one value: the words come from one, the bytes from
  # the other, and the smallest encoding from another constructor.
  def test_mixed
    assert_findings [], database("mixed")
    assert_findings [%i[no_value_within_limit mixed]],
                    derived("mixed", ["limit: 24", "limit: 7"], ["objects: 3, words: 39,", "objects: 3, words: 9,"])
  end

  # A wrapped u8 keeps its slot in a vector: the shape says so, and packing
  # it by its run would describe another object.
  def test_wraps
    assert_findings [], database("wraps")
    assert_findings [%i[figure_differs wraps]],
                    derived("wraps", ['width: 0, kinds: "s"', 'width: 1, kinds: ""'])
  end

  # 64 u8 option elements, a byte each on the wire, are 128 words and the
  # header one more: refused under a limit of 68, admitted under 67.
  def test_too_many_words
    assert_findings [%i[too_many_words opts]],
                    derived("vectors", ["limit: 67", "limit: 68"], ["objects: 1, words: 127,", "objects: 1, words: 129,"])
  end

  # n boxed datatypes, each but the innermost holding a u8 and the next:
  #   datatype c1 = C1 of u8, datatype ck = Ck of u8 * c(k-1)
  def box_chain(n)
    lines = ["app(id: :chain_app, limit: 64).", "descriptor(id: :chain, app: :chain_app, root: :chain_root, slots: 1).",
             "figures(descriptor: :chain, objects: #{n}, words: #{3 * n - 1}, smallest: #{n}, largest: #{n}).",
             "describes(descriptor: :chain, form: :chain_form).",
             "form(id: :chain_form, version: 1, root: :n#{n})."]
    run = :chain_root
    n.downto(1) do |k|
      payload = k == 1 ? "s" : "sr"
      lines << "entry(id: :b#{k}, run: :#{run}, ord: #{k == n ? 0 : 1}, type: :datatype)."
      lines << "datatype_entry(entry: :b#{k}, repr: :boxed, ctors: 1, layout: \"r\")."
      lines << "alternative(entry: :b#{k}, ctor: 0, unused: 0)."
      lines << "run_of(entry: :b#{k}, ctor: 0, run: :c#{k})."
      lines << "end_mark(run: :c#{k}, leaves: :object)."
      lines << "box(entry: :b#{k}, ctor: 0, shape: :s#{k})."
      lines << "shape(id: :s#{k}, kind: :constructor, tag: 0, payload: \"#{payload}\")."
      lines << "entry(id: :u#{k}, run: :c#{k}, ord: 0, type: :u8)."
      lines << "node(id: :n#{k}, kind: :datatype, name: \"t.c#{k}\")."
      lines << "node(id: :k#{k}, kind: :constructor, name: \"C#{k}\")."
      lines << "child(parent: :n#{k}, ord: 0, node: :k#{k}, label: \"\")."
      lines << "node(id: :v#{k}, kind: :leaf, name: \"u8\")."
      if k == 1
        lines << "child(parent: :k1, ord: 0, node: :v1, label: \"\")."
      else
        lines << "node(id: :t#{k}, kind: :tuple, name: \"\")."
        lines << "child(parent: :k#{k}, ord: 0, node: :t#{k}, label: \"\")."
        lines << "child(parent: :t#{k}, ord: 0, node: :v#{k}, label: \"\")."
        lines << "child(parent: :t#{k}, ord: 1, node: :n#{k - 1}, label: \"\")."
      end
      run = "c#{k}"
    end
    lines.join("\n")
  end

  def test_too_many_objects
    assert_findings [], database(text: box_chain(8))
    assert_findings [%i[too_many_objects chain]], database(text: box_chain(9))
  end

  # A box whose run holds options of options to n levels of runs, the root's
  # the first and the box's the second. The last run holds an entry of type
  # `last` with the slots `ends`.
  def option_chain(n, last: :u8, ends: "s", figures: "words: #{n}, smallest: 1, largest: #{n - 1}")
    deepest = n - 2
    lines = ["app(id: :deep_app, limit: 64).", "descriptor(id: :deep, app: :deep_app, root: :deep_root, slots: 1).",
             "figures(descriptor: :deep, objects: 1, #{figures}).",
             "entry(id: :box, run: :deep_root, ord: 0, type: :datatype).",
             'datatype_entry(entry: :box, repr: :boxed, ctors: 1, layout: "r").',
             "alternative(entry: :box, ctor: 0, unused: 0).", "run_of(entry: :box, ctor: 0, run: :o0).",
             "end_mark(run: :o0, leaves: :object).", "box(entry: :box, ctor: 0, shape: :deep_shape).",
             "shape(id: :deep_shape, kind: :constructor, tag: 0, payload: \"#{'s' * deepest}#{ends}\")."]
    deepest.times do |k|
      layout = "#{'s' * (deepest - k)}#{ends.tr('r', 'n')}"
      lines << "entry(id: :e#{k}, run: :o#{k}, ord: 0, type: :datatype)."
      lines << "datatype_entry(entry: :e#{k}, repr: :flat, ctors: 2, layout: \"#{layout}\")."
      lines << "alternative(entry: :e#{k}, ctor: 0, unused: #{layout.size - 1})."
      lines << "alternative(entry: :e#{k}, ctor: 1, unused: 0)."
      lines << "run_of(entry: :e#{k}, ctor: 1, run: :o#{k + 1})."
      lines << "end_mark(run: :o#{k + 1}, leaves: :inline)."
    end
    lines << "entry(id: :last, run: :o#{deepest}, ord: 0, type: :#{last})."
    lines.join("\n")
  end

  # A table without a form, whose runs its own bound of levels holds.
  def test_table_too_deep
    assert_findings [], database(text: option_chain(32))
    assert_findings [%i[table_too_deep o31]], database(text: option_chain(33))
  end

  # 32 nested options in a box, ending in a byte string that only the last
  # run holds. The choices of the runs before it give one object, 36 words
  # and 32 bytes, where the value of every SOME has two, 38 and 36: a ring
  # and a receive's room of those figures would be too small.
  def test_run_without_figures
    text = option_chain(34, last: :bytes, ends: "rss", figures: "words: 36, smallest: 1, largest: 32")
    assert_findings [%i[table_too_deep o31], %i[figure_differs deep]], database(text: text)
    unbounded = patched("forbid table_too_deep if tree_run(run: r), depth(run: r, n: k), bound(id: :table_levels, n: b), k >= b.\n", "")
    assert_findings [%i[figure_differs deep]], database(text: text, program: unbounded)
  end

  # An enumeration of n constructors, a table without a form: n nodes and
  # its entry's.
  def enumeration(n)
    ["app(id: :many_app, limit: 64).", "descriptor(id: :many, app: :many_app, root: :many_root, slots: 1).",
     "figures(descriptor: :many, objects: 0, words: 0, smallest: 2, largest: 2).",
     "entry(id: :many, run: :many_root, ord: 0, type: :datatype).",
     "datatype_entry(entry: :many, repr: :flat, ctors: #{n}, layout: \"s\").",
     *(0...n).map { "alternative(entry: :many, ctor: #{_1}, unused: 0)." }].join("\n")
  end

  def test_table_too_large
    assert_findings [], database(text: enumeration(4095))
    assert_findings [%i[table_too_large many]], database(text: enumeration(4096))
  end

  # 64 constructors, each with an enumeration of 64: no entry is large, and
  # the table is 65 entries and 65 times 64 alternatives.
  def test_table_too_large_in_sum
    lines = ["app(id: :many_app, limit: 64).", "descriptor(id: :many, app: :many_app, root: :many_root, slots: 2).",
             "figures(descriptor: :many, objects: 0, words: 0, smallest: 2, largest: 2).",
             "entry(id: :many, run: :many_root, ord: 0, type: :datatype).",
             'datatype_entry(entry: :many, repr: :flat, ctors: 64, layout: "ss").']
    64.times do |c|
      lines << "alternative(entry: :many, ctor: #{c}, unused: 0).\nrun_of(entry: :many, ctor: #{c}, run: :m#{c})."
      lines << "end_mark(run: :m#{c}, leaves: :inline).\nentry(id: :n#{c}, run: :m#{c}, ord: 0, type: :datatype)."
      lines << "datatype_entry(entry: :n#{c}, repr: :flat, ctors: 64, layout: \"s\")."
      64.times { lines << "alternative(entry: :n#{c}, ctor: #{_1}, unused: 0)." }
    end
    assert_findings [%i[table_too_large many]], database(text: lines.join("\n"))
  end

  # A byte string's smallest encoding, its four-byte count, above a limit of
  # three: nothing can be sent, and the samples lie past the limit.
  def test_no_value_within_limit
    assert_findings [%i[no_value_within_limit blob], %i[sample_outside_figures blob_abc],
                     %i[sample_outside_figures blob_empty]],
                    derived("vectors", ["descriptor(id: :blob, app: :vectors_app", "descriptor(id: :blob, app: :small_app"],
                            ["figures(descriptor: :blob, objects: 1, words: 18", "figures(descriptor: :blob, objects: 1, words: 3"],
                            added: "app(id: :small_app, limit: 3).")
  end

  # ------------------------------------------------------------ entry grammar and vectors

  # An entry of unit, which reads no byte: the form has no node for it.
  def test_entry_reads_nothing_unit
    assert_findings [%i[entry_reads_nothing pair_unit], %i[schema_wire_differs pair]],
                    derived("vectors", ["entry(id: :pair_i16, run: :pair_root, ord: 1, type: :i16).",
                                        "entry(id: :pair_i16, run: :pair_root, ord: 1, type: :i16).\n" \
                                        "entry(id: :pair_unit, run: :pair_root, ord: 2, type: :unit)."])
  end

  # datatype z = Z, described as a boxed entry whose one constructor is
  # null: an entry that reads no byte and opens no object, so a tuple of
  # ten would visit ten entries for a record of no bytes.
  ZS = <<~DL
    app(id: :zs_app, limit: 64).
    descriptor(id: :zs, app: :zs_app, root: :zs_root, slots: 1).
    figures(descriptor: :zs, objects: 0, words: 0, smallest: 0, largest: 0).
    entry(id: :z, run: :zs_root, ord: 0, type: :datatype).
    datatype_entry(entry: :z, repr: :boxed, ctors: 1, layout: "n").
    alternative(entry: :z, ctor: 0, unused: 0).
    null_alternative(entry: :z, ctor: 0).
    describes(descriptor: :zs, form: :zs_form).
    form(id: :zs_form, version: 1, root: :zn).
    node(id: :zn, kind: :datatype, name: "t.z").
    node(id: :zc, kind: :constructor, name: "Z").
    child(parent: :zn, ord: 0, node: :zc, label: "").
  DL

  def test_entry_reads_nothing_singleton
    assert_findings [%i[entry_reads_nothing z]], database(text: ZS)
  end

  # A vector entry without its element run: the u16 is reached by nothing.
  def test_vector_element_differs
    assert_findings [%i[end_mark_differs shorts_element], %i[run_unreached shorts_element],
                     %i[vector_shape_differs shorts_vector],
                     %i[schema_wire_differs shorts], %i[vector_element_differs shorts_vector]],
                    derived("vectors", ["element_run(entry: :shorts_vector, run: :shorts_element).\n", ""])
  end

  # A vector of byte strings or of texts: an object for every element.
  def test_element_holds_object
    %w[bytes string].each do |type|
      assert_findings [%i[element_holds_object shorts_element], %i[schema_wire_differs shorts],
                       %i[vector_shape_differs shorts_vector]],
                      derived("vectors", ["entry(id: :shorts_u16, run: :shorts_element, ord: 0, type: :u16)",
                                          "entry(id: :shorts_u16, run: :shorts_element, ord: 0, type: :#{type})"])
    end
  end

  # A u32 vector against a u16 vector: the element is compared.
  def test_schema_element_differs
    assert_findings [%i[schema_wire_differs shorts], %i[vector_shape_differs shorts_vector]],
                    derived("vectors", ["entry(id: :shorts_u16, run: :shorts_element, ord: 0, type: :u16)",
                                        "entry(id: :shorts_u16, run: :shorts_element, ord: 0, type: :u32)"])
  end

# A u16 vector created under a shape of reference words, or of another
# width; a vector naming no shape. Under a shape of slots it is another
# object, whose figures the recorded ones are not.
def test_vector_shape_differs
  assert_findings [%i[figure_differs shorts]],
                  derived("vectors", ['array_shape(id: :shorts_shape, kind: :vector, width: 2, kinds: "")', 'array_shape(id: :shorts_shape, kind: :vector, width: 0, kinds: "s")'])
  assert_findings [%i[figure_differs shorts], %i[vector_shape_differs shorts_vector]],
                  derived("vectors", ['array_shape(id: :shorts_shape, kind: :vector, width: 2, kinds: "")', 'array_shape(id: :shorts_shape, kind: :vector, width: 0, kinds: "r")'])
  assert_findings [%i[vector_shape_differs opts_vector]],
                  derived("vectors", ['array_shape(id: :opts_shape, kind: :vector, width: 0, kinds: "ss")', 'array_shape(id: :opts_shape, kind: :vector, width: 0, kinds: "sr")'])
  assert_findings [%i[vector_shape_differs shorts_vector]],
                  derived("vectors", ['array_shape(id: :shorts_shape, kind: :vector, width: 2, kinds: "")', 'array_shape(id: :shorts_shape, kind: :vector, width: 1, kinds: "")'])
  assert_findings [%i[vector_shape_differs opts_vector]],
                  derived("vectors", ["vector_shape(entry: :opts_vector, shape: :opts_shape).\n", ""])
end

  # ------------------------------------------------------------ reply addresses

  def test_reply_word
    assert_equal [[:back_target, 42]], rows(database("vectors"), :reply_word)
    assert_findings [%i[reply_target_differs back_target]],
                    derived("vectors", ["registration: 2, registrations: 8", "registration: 8, registrations: 8"])
    assert_findings [%i[reply_target_differs back_target]],
                    derived("vectors", ["slot: 5, registration: 2", "slot: #{1 << 29}, registration: 0"])
  end

  # ------------------------------------------------------------ conformance samples

  def test_sample_differs
    assert_findings [%i[sample_differs pick_c]],
                    derived("vectors", ['decoded(sample: :pick_c, slots: "00000002 00000000 00000000").', ""])
    assert_findings [%i[sample_differs pick_tag]],
                    derived("vectors", ['wire: "03", outcome: :tag_out_of_range', 'wire: "030", outcome: :tag_out_of_range'])
  end

  def test_sample_outside_figures
    assert_findings [%i[sample_outside_figures pair_value]],
                    derived("vectors", ['slots: "00000005 fffffffe"', 'slots: "00000005 fffffffe 00000000"'])
  end

  # Every sample decoded by a decoder of the test's own, which reads the
  # table and knows the wire widths, and its walk's visits against the
  # stated figures per byte and per object.
  def test_samples_decode
    cases = %w[vectors nested nulls wraps twice texts]
    assert_equal 45, cases.sum { |name| decode_samples(database(name).check!) }
  end

  # The bytes of a decoded view, read by byte operations: its slots are the
  # byte string's reference, a bit offset and a length in bits, and a byte
  # string's object is its count and its bytes, four a word.
  def view_bytes(slots, objects)
    reference, offset, length = slots.split
    count, *words = objects.fetch(reference.delete_prefix("@").to_i(10)).split.map { _1.to_i(16) }
    bytes = words.pack("V*").bytes.first(count)
    assert_equal [0, 0], [offset.to_i(16) % 8, length.to_i(16) % 8]
    bytes[offset.to_i(16) / 8, length.to_i(16) / 8]
  end

  def test_view_read_by_bytes
    views = database("vectors", "texts").check!
    objects = views.rows(:decoded_object).group_by(&:sample).transform_values { |r| r.sort_by(&:ord).map(&:words) }
    read = views.rows(:sample).select { %i[blob note].include?(_1.descriptor) && _1.outcome == :decodes }.map do |s|
      slots = views.rows(:decoded).find { _1.sample == s.id }.slots
      assert_equal [s.wire].pack("H*").bytes.drop(4), view_bytes(slots, objects.fetch(s.id)), s.id
    end
    assert_equal 17, read.size
  end

  # ------------------------------------------------------------ texts

  # A send refuses each sample whose text is not UTF-8, by Ruby's own
  # judgment of the bytes, and a decode takes them all.
  def test_texts
    db = database("texts").check!
    sizing = db.rows(:sizing).to_h { [_1.sample, _1.outcome] }
    texts = db.rows(:text).group_by(&:sample)
    db.rows(:sample).select { _1.outcome == :decodes }.each do |s|
      record = [s.wire].pack("H*")
      valid = texts.fetch(s.id, []).all? { record[_1.at, _1.bytes].force_encoding("UTF-8").valid_encoding? }
      assert_equal valid ? :sized : :text_not_utf8, sizing.fetch(s.id), s.id
    end
    verdicts = db.rows(:text).map(&:verdict).tally
    assert_equal({ utf8: 6, no_lead: 2, cut: 3, overlong: 3, not_a_character: 3 }, verdicts)
  end

  def test_text_differs
    [%w[note_one cut], %w[note_cut utf8], %w[note_above overlong]].each do |sample, verdict|
      text = case_text("texts")[/^text\(sample: :#{sample}, .*$/]
      assert_findings [[:text_differs, sample.to_sym, 4]],
                      derived("texts", [text, text.sub(/verdict: :\w+/, "verdict: :#{verdict}")])
    end
    # A text that ends past its record.
    assert_findings [[:text_differs, :note_one, 4]], derived("texts", ["at: 4, bytes: 2, verdict: :utf8", "at: 4, bytes: 3, verdict: :utf8"])
  end

  # The bytes at which the rule for a lead, a continuation or a code point
  # changes, in every pair, followed by up to two continuation bytes.
  BOUNDARY = [0x7f, 0x80, 0x8f, 0x90, 0x9f, 0xa0, 0xbf, 0xc0, 0xc1, 0xc2, 0xdf, 0xe0, 0xec, 0xed, 0xee,
              0xef, 0xf0, 0xf3, 0xf4, 0xf5, 0xf8, 0xff].freeze

  def test_text_boundaries
    texts = BOUNDARY.product(BOUNDARY, [[], [0x80], [0xbf, 0xbf]]).map { |a, b, rest| [a, b, *rest].pack("C*") }
    offsets = texts.each_with_object([0]) { |t, all| all << all.last + t.size }
    stated = texts.zip(offsets).map { |t, at| "text(sample: :all, at: #{at}, bytes: #{t.size}, verdict: :utf8)." }
    record = "sample(id: :all, descriptor: :note, wire: \"#{texts.join.unpack1('H*')}\", outcome: :length_past_record)."
    db = database("texts", text: "\n#{record}\n#{stated.join("\n")}")
    wrong = findings(db).map { |label, sample, offset| [label, sample] == %i[text_differs all] ? offset : flunk(label.to_s) }
    refused = texts.zip(offsets).filter_map { |t, at| at unless t.force_encoding("UTF-8").valid_encoding? }
    assert_equal refused.sort, wrong.sort
  end

  def decode_samples(db)
    samples = db.rows(:sample).map(&:to_h)
    expected = db.rows(:decoded).to_h { [_1.sample, _1.slots] }
    objects = db.rows(:decoded_object).group_by(&:sample).transform_values { |r| r.sort_by(&:ord).map(&:words) }
    texts = db.rows(:text).group_by(&:sample)
    bounds = db.rows(:bound).to_h { [_1.id, _1.n] }
    samples.each do |s|
      decoder = Decoder.new(db, s[:wire])
      outcome = decoder.decode(db.rows(:descriptor).find { _1.id == s[:descriptor] }.root)
      assert_equal s[:outcome], outcome, s[:id]
      next unless outcome == :decodes

      assert_equal expected.fetch(s[:id]), decoder.slots.join(" "), s[:id]
      assert_equal objects.fetch(s[:id], []), decoder.objects.map { _1.join(" ") }, s[:id]
      assert_equal texts.fetch(s[:id], []).map { [_1.at, _1.bytes] }.sort, decoder.texts, s[:id]
      limit = bounds[:visits_per_byte] * s[:wire].size / 2 + bounds[:visits_per_object] * decoder.objects.size
      assert_operator decoder.visits, :<=, limit, s[:id]
    end
    samples.size
  end

  # A decoder written from the wire table's words, not from the spec's
  # derivations: little-endian fields, sign or zero extension to 32-bit
  # words, a tag of one byte up to 256 constructors, an i32 count.
  class Decoder
    WIDTHS = {
      u8: [[1, false]], i8: [[1, true]], char: [[1, false]], u16: [[2, false]], i16: [[2, true]], u32: [[4, false]], i32: [[4, true]],
      u64: [[8, false]], i64: [[8, false]], f32: [[4, false]], real: [[8, false]],
      pid: [[4, false], [4, false]], service: [[4, false]], reply_to: [[4, false], [8, false]]
    }.freeze

    attr_reader :slots, :objects, :visits, :texts

    def initialize(db, wire)
      @bytes = [wire].pack("H*").bytes
      @at = 0
      @entries = db.rows(:entry).group_by(&:run).transform_values { |r| r.sort_by(&:ord) }
      @datatypes = db.rows(:datatype_entry).to_h { [_1.entry, _1] }
      @unused = db.rows(:alternative).to_h { [[_1.entry, _1.ctor], _1.unused] }
      @runs = db.rows(:run_of).to_h { [[_1.entry, _1.ctor], _1.run] }
      @nulls = db.rows(:null_alternative).to_h { [_1.entry, _1.ctor] }
      @singletons = db.rows(:singleton).map { [_1.entry, _1.ctor] }
      @elements = db.rows(:element_run).to_h { [_1.entry, _1.run] }
      widths = db.rows(:array_shape).to_h { [_1.id, _1.width] }
      @packed = db.rows(:vector_shape).to_h { [_1.entry, widths.fetch(_1.shape)] }
      @objects = []
      @texts = []
      @visits = 0
    end

    def decode(root)
      @slots = []
      catch(:refused) do
        run(root, @slots)
        @at == @bytes.size ? :decodes : :bytes_left_over
      end
    end

    private

    def take(n)
      throw :refused, :length_past_record if @at + n > @bytes.size

      @bytes[@at, n].tap { @at += n }
    end

    def number(n, signed)
      v = take(n).each_with_index.sum { |b, i| b << (8 * i) }
      v -= 1 << (8 * n) if signed && v >= 1 << (8 * n - 1)
      v
    end

    def words(v, n) = Array.new([(n + 3) / 4, 1].max) { |i| format("%08x", (v >> (32 * i)) & 0xffffffff) }

    def ref(k) = format("@%07d", k)

    def run(name, out)
      (@entries[name] || []).each { entry(_1, out) }
    end

    def count
      n = number(4, true)
      throw :refused, :count_negative if n.negative?
      n
    end

    def open
      @objects << (words = [])
      [@objects.size - 1, words]
    end

    def entry(e, out)
      @visits += 1
      case e.type
      when :datatype then datatype(e.id, out)
      when :bytes, :string
        n = count
        @texts << [@at, n] if e.type == :string
        data = take(n)
        k, obj = open
        obj << format("%08x", n)
        data.each_slice(4) { |w| obj << format("%08x", w.each_with_index.sum { |b, i| b << (8 * i) }) }
        out.push(ref(k), "00000000", format("%08x", 8 * n))
      when :vector then vector(e.id, out)
      else WIDTHS.fetch(e.type).each { |n, signed| out.concat(words(number(n, signed), n)) }
      end
    end

    def vector(id, out)
      n = count
      element = @elements.fetch(id)
      inner = @entries[element] || []
      k, obj = open
      out << ref(k)
      width = @packed.fetch(id)
      if width.positive?
        obj << format("%08x", n)
        @visits += n
        take(n * width).each_slice(4) { |w| obj << format("%08x", w.each_with_index.sum { |b, i| b << (8 * i) }) }
      elsif inner.empty?
        obj << format("%08x", n)
      else
        n.times do
          run(element, obj)
          @visits += 1
        end
      end
    end

    def datatype(id, out)
      d = @datatypes.fetch(id)
      tag = d.ctors == 1 ? 0 : number(d.ctors <= 256 ? 1 : 2, false)
      throw :refused, :tag_out_of_range if tag >= d.ctors
      body = @runs[[id, tag]]
      case d.repr
      when :flat
        out << format("%08x", tag)
        alternative(body, out)
      when :nullable
        @nulls[id] == tag ? out << "00000000" : alternative(body, out)
      when :boxed
        if @nulls[id] == tag then out << "00000000"
        elsif @singletons.include?([id, tag]) then out << format("^%07d", tag)
        else
          k, obj = open
          out << ref(k)
          alternative(body, obj)
        end
      end
      @unused.fetch([id, tag]).times { out << "00000000" }
    end

    def alternative(body, out)
      return unless body

      run(body, out)
      @visits += 1
    end
  end
end
