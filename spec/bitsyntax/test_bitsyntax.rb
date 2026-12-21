# frozen_string_literal: true

# Tests of spec/bitsyntax, the rules of bit syntax and its vectors.
#
#   ruby -I tools/strata/lib spec/bitsyntax/test_bitsyntax.rb
#
# Every case asserts its complete list of findings. A vector case is
# faithful when it has none; a forbidden sample is a case with one edit,
# refused by the rule it breaks.

require "minitest/autorun"
require "strata"

class TestBitsyntax < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "bitsyntax.dl")
  PROGRAM = Strata.program(files: [RULES])
  TELEMETRY = File.join(DIR, "..", "bytes", "telemetry.txt")

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    pair_unjudged: %i[f k t], pair_judged_twice: %i[f k t], segment_incomplete: %i[l j], node_undefined: %i[l n],
    width_out_of_range: %i[l j], little_endian_width: %i[l j], unsized_not_last: %i[l j], segment_refused: %i[l j r],
    literal_out_of_field: %i[l j], bytes_field_over_bits_subject: %i[l], binder_repeated: %i[l x],
    pin_names_own_binder: %i[l j], pin_not_in_scope: %i[l j], pin_type_differs: %i[l j],
    binder_shadows_integer_variable: %i[l j], binder_reuses_other_integer_type: %i[l j],
    size_forward_reference: %i[l j x], size_names_enclosing_variable: %i[l j x], size_names_non_integer: %i[l j x],
    term_type_differs: %i[l j], max_not_constant: %i[l j], size_literal_out_of_int: %i[l n],
    static_size_invalid: %i[l j], static_misaligned: %i[l j],
    static_end_beyond_int: %i[l j], static_not_whole: %i[l], owner_not_hex: %i[v], view_outside_owner: %i[v],
    input_not_bytes: %i[x], input_of_builder: %i[l], parse_differs: %i[x], binding_differs: %i[x],
    build_of_pattern: %i[l], build_differs: %i[c], action_unknown: %i[o], writer_differs: %i[w],
    reassembly_differs: %i[r], clause_redundant: %i[m b], match_not_exhaustive: %i[m]
  }.freeze

  # A case's text, with ZEROSn standing for n zero bytes.
  def case_text(name)
    File.read(File.join(DIR, "cases", "#{name}.dl")).gsub(/ZEROS(\d+)/) { (["00"] * Integer(Regexp.last_match(1))).join(" ") }
  end

  def summary(finding)
    return [:duplicate, finding.relation, finding.key] if finding.is_a?(Strata::Duplicate)
    return finding.inspect unless finding.is_a?(Strata::Violation)

    [finding.label, *KEYS.fetch(finding.label).map { finding.bindings[_1] }]
  end

  def findings(database) = database.check.findings.map { summary(_1) }.uniq.sort_by(&:to_s)

  def assert_findings(expected, database) = assert_equal(expected.sort_by(&:to_s), findings(database))

  def database(name, program: PROGRAM, text: "") = program.database(text: case_text(name) + text, name: name)

  # The text of a case with each [from, to] edit applied once.
  def derived(name, *edits, text: "")
    source = case_text(name)
    edits.each do |from, to|
      raise "no #{from.inspect} in #{name}.dl" unless source.include?(from)

      source = source.sub(from, to)
    end
    PROGRAM.database(text: source + text, name: "#{name}+edit")
  end

  def patched(from, to)
    rules = File.read(RULES)
    raise "no #{from.inspect} in bitsyntax.dl" unless rules.include?(from)

    Strata.program(text: rules.sub(from, to))
  end

  # ---- vectors: each faithful case has no finding ---------------------------

  %w[competition prefix views builds writers].each do |name|
    define_method(:"test_#{name}_faithful") { assert_findings [], database(name) }
  end

  # The frames of the byte fixture, parsed under the telemetry layout.
  def telemetry_facts
    File.readlines(TELEMETRY).grep(/\Aframe /).each_with_index.map do |line, i|
      bytes, result = line.delete_prefix("frame ").split("=").map(&:strip)
      id = ":tel#{i}"
      words = result.split
      facts = ["input(id: #{id}, layout: :tel, type: :bytes, view: #{id}).",
               "view(id: #{id}, owner: \"#{bytes}\", at: 0, bits: #{8 * bytes.split.size})."]
      facts << expectation(id, words)
      facts.join("\n")
    end.join("\n")
  end

  def expectation(id, words)
    case words.first
    when "need" then "expect_parse(input: #{id}, outcome: :need, n: #{words[1]}, reason: :none)."
    when "bad" then "expect_parse(input: #{id}, outcome: :bad, n: #{words[2]}, reason: :#{words[1]})."
    else
      fields = words.drop(2).each_slice(2).to_h
      done = ["expect_parse(input: #{id}, outcome: :done, n: #{words[1]}, reason: :none)."]
      { "flags" => :flags, "length" => :n, "temperature" => :t }.each do |key, name|
        done << "expect_value(input: #{id}, name: :#{name}, value: #{fields[key]})." if fields.key?(key)
      end
      done << "expect_view(input: #{id}, name: :body, at: #{fields["body_at"]}, bits: #{8 * Integer(fields["length"])})." if fields.key?("body_at")
      done.join(" ")
    end
  end

  def test_telemetry_fixture
    assert_findings [], database("telemetry", text: "\n#{telemetry_facts}\n")
  end

  # ---- refusals: each refused layout breaks one rule ------------------------

  def test_refused
    assert_findings [
      [:static_misaligned, :mis1, 2], [:static_misaligned, :mis2, 3],
      [:static_size_invalid, :above_max, 0], [:static_size_invalid, :negative, 0],
      [:static_end_beyond_int, :far, 0], [:static_not_whole, :not_whole],
      [:literal_out_of_field, :wide_literal, 0], [:literal_out_of_field, :big_literal, 0],
      [:bytes_field_over_bits_subject, :over_bits],
      [:segment_refused, :pad_named, 0, :pad_takes_skip], [:segment_refused, :skip_built, 0, :skip_in_builder],
      [:segment_refused, :pin_built, 0, :pin_in_builder], [:segment_refused, :pin_bytes, 0, :pin_on_bytes_field],
      [:segment_refused, :pin_pad, 0, :pin_on_pad], [:segment_refused, :string_term, 0, :byte_string_literal],
      [:segment_refused, :expr_term, 0, :expression_in_pattern],
      [:segment_refused, :literal_bytes, 0, :literal_on_bytes_field],
      [:unsized_not_last, :unsized_first, 0], [:width_out_of_range, :too_wide, 0], [:little_endian_width, :le12, 0],
      [:size_forward_reference, :forward, 0, :n], [:size_names_enclosing_variable, :enclosing, 0, :len],
      [:size_names_non_integer, :non_integer, 1, :d], [:binder_repeated, :repeated, :a],
      [:pin_names_own_binder, :pin_own, 1], [:pin_not_in_scope, :pin_unbound, 0], [:pin_type_differs, :pin_wide, 0],
      [:binder_shadows_integer_variable, :same_type, 0], [:binder_reuses_other_integer_type, :other_type, 0],
      [:term_type_differs, :term_type, 0], [:binder_shadows_integer_variable, :int_binder, 0],
      [:segment_refused, :word_signed, 0, :word_literal_on_signed_field],
      [:segment_refused, :real_term, 0, :real_literal_term], [:segment_refused, :char_term, 0, :char_literal_term],
      [:literal_out_of_field, :word_wide, 0], [:size_literal_out_of_int, :lit_static, :a],
      [:size_literal_out_of_int, :lit_static, :b], [:size_literal_out_of_int, :lit_dynamic, :b], [:max_not_constant, :max_binder, 2],
      [:max_not_constant, :max_variable, 0],
      [:size_literal_out_of_int, :max_wide, :mx], [:max_not_constant, :max_expr, 0]
    ], database("refused")
  end

  # The match check's verdicts on the matches of forms.dl.
  MATCHES = [
    [:clause_redundant, :loop_any, 2], [:clause_redundant, :repeat, 1], [:clause_redundant, :heads_swapped, 1],
    [:clause_redundant, :unreached, 0], [:match_not_exhaustive, :arith], [:match_not_exhaustive, :bits_loop],
    [:match_not_exhaustive, :counted_loop], [:clause_redundant, :nibble_gap, 1], [:match_not_exhaustive, :nibble_gap],
    [:match_not_exhaustive, :counted_sizes], [:match_not_exhaustive, :pinned_loop]
  ].freeze

  # The accepted forms compile; the matches give the match check's verdicts.
  def test_forms_and_matches
    assert_findings MATCHES, database("forms")
  end

  # ---- each vector constraint fires on a wrong expectation ------------------

  def test_vector_constraints_bite
    assert_findings [[:parse_differs, :r_02f3]],
                    derived("competition", ["expect_parse(input: :r_02f3, outcome: :bad, n: 12", "expect_parse(input: :r_02f3, outcome: :bad, n: 8"])
    assert_findings [[:binding_differs, :t_full]],
                    derived("competition", ["expect_value(input: :t_full, name: :x, value: 4660)", "expect_value(input: :t_full, name: :x, value: 13330)"])
    assert_findings [[:build_differs, :xy13a]], derived("builds", ['owner: "80 05"', 'owner: "80 06"'])
    assert_findings [[:build_differs, :fd1]], derived("builds", ["expect_fault(build: :fd1, fault: :overflow)", "expect_fault(build: :fd1, fault: :bounds)"])
    assert_findings [[:writer_differs, :nest1]],
                    derived("writers", ["expect_action(writer: :nest1, ord: 1, outcome: :full)", "expect_action(writer: :nest1, ord: 1, outcome: :ok)"])
    assert_findings [[:writer_differs, :open0]],
                    derived("writers", ["expect_block(writer: :open0, block: :discarded, count: 0)", "expect_block(writer: :open0, block: :sealed, count: 4)"])
    assert_findings [[:reassembly_differs, :tel8]], derived("writers", ["expect_wait(reassembly: :tel8, wait: 0)", "expect_wait(reassembly: :tel8, wait: 1)"])
  end

  # The facts that state a case are checked for their shape.
  def test_shape_constraints_bite
    extra = <<~DL
      seg(layout: :s, ord: 4, kind: :uint, term: :name).
      seg_size(layout: :s, ord: 5, node: :zz). seg(layout: :s, ord: 5, kind: :bits, term: :skip).
      view(id: :odd, owner: "ABC", at: 0, bits: 4). view(id: :long, owner: "AB", at: 4, bits: 8).
      input(id: :half, layout: :s, type: :bytes, view: :long). expect_parse(input: :half, outcome: :need, n: 0, reason: :none).
      builder(id: :bx, dest: :bytes_in). input(id: :bin, layout: :bx, type: :bits, view: :odd).
      expect_parse(input: :bin, outcome: :done, n: 0, reason: :none). build(id: :bpat, layout: :s).
      expect_fault(build: :bpat, fault: :bounds). action(writer: :w16, ord: 1, op: :reset, n: 0).
    DL
    found = findings(PROGRAM.database(text: case_text("competition") + case_text("writers") + extra, name: "shape"))
    %i[segment_incomplete node_undefined owner_not_hex view_outside_owner input_not_bytes input_of_builder
       build_of_pattern action_unknown].each { |label| assert(found.any? { _1[0] == label }, label.to_s) }
  end

  # Every pair of form, format and term has exactly one verdict.
  def test_pair_table_complete
    assert_findings [[:pair_unjudged, :pattern, :pad, :pin]],
                    patched("refusal(form: :pattern, kind: :pad, term: :pin, diagnostic: :pin_on_pad).\n", "")
                      .database(text: "", name: "pairs")
    assert_findings [[:pair_judged_twice, :builder, :pad, :skip], [:pair_unjudged, :builder, :pad, :name]],
                    patched("refusal(form: :builder, kind: :pad, term: :name, diagnostic: :pad_takes_skip).",
                            "refusal(form: :builder, kind: :pad, term: :skip, diagnostic: :pad_takes_skip).").database(text: "", name: "pairs")
  end

  # ---- seeded faults: rules that read the design wrongly fail the vectors ---

  # The due field taken from the first name a size reads, not the last.
  def test_seed_due_first_name
    seed = patched("d = max(b) { reads(", "d = min(b) { reads(")
    found = findings(database("prefix", program: seed))
    assert_includes found, [:parse_differs, :oa_0101]
  end

  # mod truncated toward zero instead of floored: -7 mod 2 gives -1.
  def test_seed_mod_truncated
    seed = patched("exact(context: c, node: n, value: x mod y + y) if", "exact(context: c, node: n, value: x mod y) if")
    assert_includes findings(database("prefix", program: seed)), [:parse_differs, :nm_neg]
  end

  # The match check reading every dynamic check as passing: a clause after a
  # clause with dynamic checks is then redundant.
  def test_seed_dynamic_read_as_passing
    seed = patched("  free_test(layout: x, text: t), not free_test(layout: y, text: t).",
                   "  free_test(layout: x, text: t), not free_test(layout: y, text: t), t = \"static\".")
    assert_findings MATCHES + [[:clause_redundant, :impossible, 1], [:clause_redundant, :arith, 1], [:clause_redundant, :tags, 1],
                               [:clause_redundant, :counted_rest, 1], [:clause_redundant, :counted_sizes, 1]],
                    database("forms", program: seed)
  end

  # The lengths of a bits subject read as whole bytes: the loop with a bits
  # remainder is accepted, and a subject of three bits selects no clause.
  def test_seed_bits_read_as_bytes
    seed = patched("unit_of(match: m, bits: u) if match(id: m, type: t), subject_type(id: t, unit: u).",
                   "unit_of(match: m, bits: u) if match(id: m), byte_bits(n: u).")
    assert_findings MATCHES - [[:match_not_exhaustive, :bits_loop]] + [[:clause_redundant, :filled, 1]],
                    database("forms", program: seed)
  end

  # A clause with a free test let to cover the lengths it admits: the loop
  # over a counted field is accepted, and the subject 05 AA selects no
  # clause.
  def test_seed_free_test_covers
    seed = patched("blocked(match: m, earlier: a, at: n) if match_end(match: m, at: n), clause(match: m, ord: a, layout: x), free_test(layout: x).\n", "")
    assert_findings MATCHES - [[:match_not_exhaustive, :counted_loop], [:match_not_exhaustive, :arith],
                               [:match_not_exhaustive, :counted_sizes], [:match_not_exhaustive, :pinned_loop]],
                    database("forms", program: seed)
  end
end
