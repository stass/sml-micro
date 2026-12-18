# frozen_string_literal: true

# Tests of spec/codec, the message codec's wire table, canonical form and
# descriptor representation rules (design section 12).
#
#   ruby -I tools/strata/lib spec/codec/test_codec.rb
#
# Every case asserts its complete list of findings. A forbidden sample is an
# accepted case with one edit, refused by exactly the rule it breaks.

require "minitest/autorun"
require "strata"

class TestCodec < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "codec.dl")
  PROGRAM = Strata.program(files: [RULES])

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    alternative_slots_differ: %i[e c], alternative_unwritten: %i[e c], table_too_wide: [], slot_kind_differs: %i[e c k], shape_differs: %i[e c],
    end_action_differs: %i[r], figure_differs: %i[d], too_many_slots: %i[d],
    slot_out_of_frame: %i[i], table_malformed: [], form_malformed: %i[x],
    form_too_large: %i[f], destination_bound_differs: [], reply_send_exceeds_call: []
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
      [:bytes, 4, "rss"], [:f32, 4, "s"], [:i16, 2, "s"], [:i32, 4, "s"], [:i64, 8, "ss"], [:i8, 1, "s"],
      [:pid, 8, "ss"], [:real, 8, "ss"], [:reply_to, 12, "sss"], [:service, 4, "s"], [:u16, 2, "s"],
      [:u32, 4, "s"], [:u64, 8, "ss"], [:u8, 1, "s"], [:unit, 0, ""], [:vector, 4, "r"]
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

  # Tag widths, from forms of datatypes of 2, 256, 257 and 4,000 constructors.
  def datatype_form(id, ctors)
    lines = ["form(id: :#{id}, version: 1, name: \"t.#{id}\", root: :#{id})."]
    lines << "node(id: :#{id}, kind: :datatype, name: \"t.#{id}\")."
    ctors.times do |c|
      lines << "node(id: :#{id}_#{c}, kind: :constructor, name: \"C#{c}\")."
      lines << "child(parent: :#{id}, ord: #{c}, node: :#{id}_#{c}, label: \"\")."
    end
    lines.join("\n")
  end

  def test_tag_widths
    text = { d2: 2, d256: 256, d257: 257, d4000: 4000 }.map { datatype_form(_1, _2) }.join("\n")
    assert_equal [[:d2, 1], [:d256, 1], [:d257, 2], [:d4000, 2]], rows(database(text: text), :tag)
  end

  # ------------------------------------------------------------ canonical form

  def test_forms
    db = database("forms")
    assert_findings [], db
    assert_equal [
      %i[address_in_element address_on_route], %i[float_against_int forms_differ],
      %i[real_against_u64 forms_differ], %i[same_reply binds], %i[vector_against_bytes forms_differ]
    ], rows(db, :binding)
  end

  # A tuple of n u8 components: n + 1 nodes.
  def wide_form(n)
    lines = ["form(id: :wide, version: 1, name: \"t.wide\", root: :w).", "node(id: :w, kind: :tuple, name: \"\")."]
    n.times do |k|
      lines << "node(id: :w#{k}, kind: :leaf, name: \"u8\")."
      lines << "child(parent: :w, ord: #{k}, node: :w#{k}, label: \"\")."
    end
    lines.join("\n")
  end

  # Records nested to n levels, the innermost holding a u8.
  def deep_form(n)
    lines = ["form(id: :deep, version: 1, name: \"t.deep\", root: :r1)."]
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

  def test_form_malformed
    one = "form(id: :one, version: 1, name: \"t\", root: :t).\nnode(id: :t, kind: :tuple, name: \"\").\n" \
          "node(id: :t0, kind: :leaf, name: \"u8\").\nchild(parent: :t, ord: 0, node: :t0, label: \"\")."
    assert_findings [%i[form_malformed t]], database(text: one)
    assert_findings [%i[form_malformed tu]], derived("forms", ['name: "u32"', 'name: "u24"'])
    # A vector written as a leaf, which would make a u8 vector and a u16
    # vector one form.
    assert_findings [%i[form_malformed ra_vec]],
                    derived("forms", ['node(id: :ra_vec, kind: :vector, name: "")', 'node(id: :ra_vec, kind: :leaf, name: "vector")'],
                            ['child(parent: :ra_vec, ord: 0, node: :ra_u16, label: "").', ""],
                            ['node(id: :ra_u16, kind: :leaf, name: "u16").', ""])
    # Two fields of one record with one label.
    assert_findings [%i[form_malformed fo]], derived("forms", ['label: "to")', 'label: "n")'])
    # A constructor outside a datatype.
    assert_findings [%i[form_malformed fo_n]],
                    derived("forms", ['node(id: :fo_n, kind: :leaf, name: "u8")', 'node(id: :fo_n, kind: :constructor, name: "N")'])
  end

  # ------------------------------------------------------------ descriptors: H1

  def test_nested
    db = database("nested")
    assert_findings [], db
    assert_equal [
      [:b_u16, :p, 2], [:b_u8, :p, 1], [:i_u8, :p, 2], [:inner, :p, 1], [:j_u8a, :p, 2],
      [:j_u8b, :p, 3], [:msg, :nested, 0], [:outer, :p, 0], [:p_u8, :p, 4]
    ], rows(db, :destination)
  end

  def test_h1_forbidden
    assert_findings [%i[end_action_differs a]],
                    derived("nested", ["end_mark(run: :a, leaves: :inline)", "end_mark(run: :a, leaves: :object)"])
    assert_findings [%i[end_action_differs p]],
                    derived("nested", ["end_mark(run: :p, leaves: :object)", "end_mark(run: :p, leaves: :inline)"])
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
                            ['datatype_entry(entry: :state, repr: :scalar, ctors: 2, layout: "s")',
                             'datatype_entry(entry: :state, repr: :flat, ctors: 2, layout: "")'],
                            ["descriptor(id: :mode, root: :mode_root, slots: 2)",
                             "descriptor(id: :mode, root: :mode_root, slots: 1)"])
  end

  def test_c1_nullary_short
    assert_findings [[:alternative_slots_differ, :mode_field, 0]],
                    derived("mode", ["alternative(entry: :mode_field, ctor: 0, unused: 3)",
                                     "alternative(entry: :mode_field, ctor: 0, unused: 2)"])
  end

  def test_c1_broken
    assert_findings [[:alternative_slots_differ, :mode_field, 0], [:alternative_unwritten, :mode_field, 0]],
                    database("mode", program: broken("broken_c1.dl"))
  end

  def test_slot_kind_differs
    assert_findings [[:slot_kind_differs, :option_field, 1, 1]],
                    derived("mode", ["entry(id: :some_vector, run: :some_run, ord: 0, type: :vector)",
                                     "entry(id: :some_vector, run: :some_run, ord: 0, type: :u32)"])
  end

  def test_shape_differs
    assert_findings [[:shape_differs, :m, 0]],
                    derived("mode", ['shape(id: :m_shape, payload: "sssssr")', 'shape(id: :m_shape, payload: "ssssss")'])
  end

  def test_figure_differs
    assert_findings [%i[figure_differs mode]],
                    derived("mode", ["descriptor(id: :mode, root: :mode_root, slots: 2)",
                                     "descriptor(id: :mode, root: :mode_root, slots: 3)"])
  end

  def test_table_malformed
    assert_findings [[:table_malformed]], derived("nested", ["end_mark(run: :i, leaves: :inline).", ""])
    assert_findings [[:table_malformed]],
                    derived("nested", ["alternative(entry: :inner, ctor: 1, unused: 0).", ""])
    assert_findings [[:table_malformed]],
                    derived("nested", ["entry(id: :p_u8, run: :p, ord: 1, type: :u8)",
                                       "entry(id: :p_u8, run: :p, ord: 1, type: :u24)"])
  end

  # A boxed one-constructor entry whose run is its own descriptor's root:
  # a walk that opens objects forever and reads no byte. The root run then
  # has two owners, which `owner`'s key refuses as well, and the runs left
  # unreached give their alternatives no action.
  def test_root_run_as_alternative
    assert_findings [[:table_malformed], [:duplicate, :owner, { run: :nested_root }],
                     [:alternative_unwritten, :inner, 0], [:alternative_unwritten, :inner, 1],
                     [:alternative_unwritten, :outer, 0], [:alternative_unwritten, :outer, 1]],
                    derived("nested", ["run_of(entry: :msg, ctor: 0, run: :p)", "run_of(entry: :msg, ctor: 0, run: :nested_root)"],
                            ["end_mark(run: :p, leaves: :object)", "end_mark(run: :nested_root, leaves: :object)"],
                            ["box(entry: :msg, ctor: 0, shape: :p_shape)", "box(entry: :msg, ctor: 0, shape: :root_shape)"],
                            added: 'shape(id: :root_shape, payload: "r").')
  end

  # Every alternative has exactly one action: a nullary constructor of a
  # nullable entry marked as a singleton has none.
  def test_alternative_unwritten
    assert_findings [[:alternative_unwritten, :option_field, 0], [:table_malformed]],
                    derived("mode", added: "singleton(entry: :option_field, ctor: 0).")
  end

  def test_zero_constructors
    assert_findings [[:table_malformed]],
                    derived("mode", ["datatype_entry(entry: :state, repr: :scalar, ctors: 2", "datatype_entry(entry: :state, repr: :scalar, ctors: 0"],
                            ["alternative(entry: :state, ctor: 0, unused: 0).\nalternative(entry: :state, ctor: 1, unused: 0).", ""])
  end

  # A layout longer than the table bound, whose positions past it no check
  # would read. Idle, whose unused slots exceed the bound, has no action.
  def test_table_too_wide
    wide = "ssss#{'n' * 126}"
    assert_findings [[:table_too_wide], [:alternative_unwritten, :mode_field, 0]],
                    derived("mode", ['layout: "ssss"', "layout: \"#{wide}\""],
                            ["alternative(entry: :mode_field, ctor: 0, unused: 3)", "alternative(entry: :mode_field, ctor: 0, unused: 129)"],
                            ["alternative(entry: :mode_field, ctor: 1, unused: 0)", "alternative(entry: :mode_field, ctor: 1, unused: 126)"],
                            ['payload: "sssssr"', "payload: \"ssss#{'r' * 126}sr\""])
  end

  # ------------------------------------------------------------ slots and destinations

  def test_nine_slots
    db = database("nine")
    assert_findings [], db
    assert_equal [[:nine, :receive, 12], [:nine, :receive_by, 13], [:nine, :receive_in, 12]], rows(db, :span)
  end

  def test_ten_slots
    assert_findings [%i[too_many_slots nine]],
                    derived("nine", ["slots: 9)", "slots: 10)"],
                            ["entry(id: :f8, run: :nine_root, ord: 8, type: :u32).",
                             "entry(id: :f8, run: :nine_root, ord: 8, type: :u32).\n" \
                             "entry(id: :f9, run: :nine_root, ord: 9, type: :u32)."])
  end

  def test_receive
    assert_findings [%i[slot_out_of_frame nine_by_244], %i[slot_out_of_frame none_by_255],
                     %i[slot_out_of_frame one_last]], database("nine", "receive")
  end

  # The written-down bounds are checked against what they derive from.
  def test_bounds
    assert_findings [[:destination_bound_differs]],
                    database(program: patched("receive_destination_slots, n: 13)", "receive_destination_slots, n: 12)"))
    assert_findings [[:destination_bound_differs], [:reply_send_exceeds_call]],
                    database(program: patched("sendable_slots, n: 9)", "sendable_slots, n: 10)"))
  end
end
