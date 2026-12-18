# frozen_string_literal: true

# The locality specification against its case matrix.
#
#   ruby -I tools/strata/lib spec/locality/test_locality.rb
#
# Every case asserts the complete list of findings, so an unexpected finding
# fails the test. The expectations are written by hand from design section 5
# and the README of this directory, never from the engine's output.

require "minitest/autorun"
require "strata"

class TestLocality < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "locality.dl")
  PROGRAM = Strata.program(files: [RULES])

  # A violation is written [label, bindings]; any other finding by kind.
  def self.v(label, **bindings) = [label, bindings]

  # Case name => the complete findings, in any order. accept_ and reject_
  # are source cases; broken_ are sets of facts no source program prints.
  FINDINGS = {
    # --- accepted ---------------------------------------------------------
    "accept_summarize" => [],
    "accept_region_points_at_heap" => [],
    "accept_inner_points_at_outer" => [],
    "accept_first_returns_outer" => [],
    "accept_send_local" => [],
    "accept_region_closure_to_local_param" => [],
    "accept_alloc_in_region_param" => [],
    "accept_identity_at_plain_type" => [],
    "accept_fn_identity_at_plain_type" => [],
    "accept_region_closure_returns_heap_capture" => [],
    "accept_direct_call_of_region_closure_over_heap_value" => [],
    "accept_heap_closure_returns_param_capture" => [],
    "accept_heap_closure_updates_captured_ref" => [],
    "accept_mutual_recursion" => [],
    "accept_call_after_block" => [],
    "accept_region_closure_over_recursive_function" => [],

    # --- rejected: the matrix programs of README.md --------------------------
    # `tmp` is `Bytes.copyIn (r, input)` with `input` marked `local`: by rule
    # 8 it borrows from the region and from the view, so each sink reports
    # both strict origins (D5: "a diagnostic may name both").
    "reject_heap_object_holds_region_value" => [
      v(:local_in_heap_object, w: :boxed, p: :tmp, o: :r),
      v(:local_in_heap_object, w: :boxed, p: :tmp, o: :input)
    ],
    "reject_heap_ref_holds_region_value" => [
      v(:local_in_mutable_field, t: :cell, v: :tmp, o: :r),
      v(:local_in_mutable_field, t: :cell, v: :tmp, o: :input)
    ],
    "reject_heap_closure_captures_region_value" => [
      v(:heap_closure_captures_local, c: :k, v: :tmp, o: :r),
      v(:heap_closure_captures_local, c: :k, v: :tmp, o: :input)
    ],
    "reject_region_value_to_abstract_function" => [
      v(:local_argument_retained, c: :c_add, i: 1, a: :tmp, o: :r),
      v(:local_argument_retained, c: :c_add, i: 1, a: :tmp, o: :input)
    ],
    "reject_region_value_to_inferred_retainer" => [
      v(:local_argument_retained, c: :c_relay, i: 2, a: :tmp, o: :r),
      v(:local_argument_retained, c: :c_relay, i: 2, a: :tmp, o: :input)
    ],
    "reject_region_value_through_function_value" => [
      v(:local_argument_retained, c: :c_k, i: 1, a: :tmp, o: :r),
      v(:local_argument_retained, c: :c_k, i: 1, a: :tmp, o: :input)
    ],
    "reject_block_returns_own_slice" => [
      v(:block_result_borrows_block, b: :r, v: :piece)
    ],
    "reject_r1_closure_returns_capture" => [
      v(:block_result_borrows_block, b: :r, v: :chosen)
    ],
    "reject_r3_loan_callback_returns_slice" => [
      v(:fn_use_result_borrows, g: :cb, t: :frame_cb, j: 1)
    ],
    # An element write is the native `Array.update`, whose element parameter
    # is unmarked: rule 6 for an array is a retaining parameter (README A2).
    "reject_local_stored_in_array" => [
      v(:local_argument_retained, c: :c_put_scratch, i: 3, a: :tmp, o: :r),
      v(:local_argument_retained, c: :c_put_scratch, i: 3, a: :tmp, o: :input),
      v(:local_argument_retained, c: :c_put_table, i: 3, a: :tmp, o: :r),
      v(:local_argument_retained, c: :c_put_table, i: 3, a: :tmp, o: :input)
    ],

    # --- rejected: the other rules --------------------------------------------
    "reject_r1_higher_order" => [
      v(:block_result_borrows_block, b: :r, v: :chosen)
    ],
    "reject_alloc_in_outer_region" => [
      v(:region_not_innermost, s: :a, f: :f, r: :outer)
    ],
    "reject_call_passes_outer_region" => [
      v(:region_not_innermost, s: :c_mk, f: :f, r: :frp)
    ],
    "reject_local_param_stored" => [
      v(:local_in_mutable_field, t: :last, v: :x, o: :x)
    ],
    "reject_fn_use_retains_local_param" => [
      v(:fn_use_retains_local_param, g: :stash_code, t: :stash_t, i: 2)
    ],
    "reject_fn_use_result_borrows" => [
      v(:fn_use_result_borrows, g: :same_code, t: :view_to_bytes, j: 1)
    ],
    "reject_region_closure_result_at_plain_type" => [
      v(:fn_use_result_borrows, g: :get_code, t: :unit_to_bytes, j: 1)
    ],
    "reject_region_closure_over_param_at_plain_type" => [
      v(:fn_use_result_borrows, g: :get_code, t: :unit_to_bytes, j: 1)
    ],
    # `input` is unmarked, so `tmp` is local by `r` alone.
    "reject_region_closure_over_recursive_function_escapes" => [
      v(:block_result_borrows_block, b: :r, v: :got)
    ],
    "reject_local_to_param_stored_in_region_array" => [
      v(:local_argument_retained, c: :c_put, i: 2, a: :tmp, o: :inner)
    ],
    "reject_inner_object_leaves_both_blocks" => [
      v(:block_result_borrows_block, b: :inner, v: :b),
      v(:block_result_borrows_block, b: :outer, v: :x)
    ],
    "reject_region_closure_stores_capture" => [
      v(:closure_retains_local_capture, c: :put, v: :tmp, g: :put_code, o: :r),
      v(:closure_retains_local_capture, c: :put, v: :tmp, g: :put_code, o: :input)
    ],
    # The ref the process owns is parameter 1, so `tmp` is argument 2.
    "reject_mutual_recursion_escape" => [
      v(:local_argument_retained, c: :c_use, i: 2, a: :tmp, o: :r),
      v(:local_argument_retained, c: :c_use, i: 2, a: :tmp, o: :outer),
      v(:block_result_borrows_block, b: :r, v: :got)
    ],
    "reject_tail_call_in_region" => [
      v(:region_never_left, c: :c_again, f: :pump, b: :r, g: :again)
    ],
    "reject_tail_call_in_nested_region" => [
      v(:region_never_left, c: :c_drain, f: :drain, b: :inner, g: :drain)
    ],

    # --- broken: no source program prints these --------------------------------
    "broken_return_of_block_value" => [
      v(:operand_outside_its_block, v: :tmp, p: :f, b: :r)
    ],
    "broken_inner_value_in_outer_result" => [
      v(:operand_outside_its_block, v: :a, p: :outer, b: :inner)
    ]
  }.freeze

  def self.database(name)
    PROGRAM.database(files: [File.join(DIR, "cases", "#{name}.dl")])
  end

  def self.summary(finding)
    case finding
    when Strata::Violation then [finding.label, finding.bindings]
    when Strata::Duplicate then [:duplicate, finding.relation, finding.key]
    when Strata::Dangling then [:dangling, finding.row.to_h, finding.columns, finding.target]
    else [finding.class.name, finding.to_s]
    end
  end

  def assert_findings(expected, report, name)
    actual = report.findings.map { self.class.summary(_1) }
    assert_equal expected.sort_by(&:inspect), actual.sort_by(&:inspect), name
    # A schema finding skips the rules that read the bad relation (Strata);
    # every other set of facts is checked whole.
    schema = expected.any? { %i[dangling duplicate].include?(_1.first) }
    assert_empty report.skipped, "#{name}: nothing may be skipped" unless schema
  end

  FINDINGS.each do |name, expected|
    define_method("test_#{name}") do
      assert_findings(expected, self.class.database(name).check, name)
    end
  end

  # --- integrity cases ---------------------------------------------------------
  #
  # Each is a source case, one edit to its facts, and the complete findings.
  # The edit is a block from the base's database to the edited one.

  INTEGRITY = {}

  def self.integrity(name, base, expected, &edit)
    INTEGRITY[name] = expected
    define_method("test_integrity_#{name}") do
      db = self.class.database(base)
      assert_findings(expected, edit.call(db).check, name)
    end
  end

  integrity("call_arg_removed", "accept_first_returns_outer", [v(:call_args, c: :c_first, i: 2)]) do |db|
    db.without(db.fetch(:call_arg, call: :c_first, index: 2))
  end

  integrity("direct_removed", "accept_first_returns_outer", [v(:call_target, c: :c_first)]) do |db|
    db.without(db.fetch(:direct, call: :c_first))
  end

  # The block result given its `out` as its inner value as well.
  integrity("block_result_of_itself", "accept_first_returns_outer", [v(:value_defined_by_itself, v: :res)]) do |db|
    old = db.fetch(:block_result, block: :r)
    db.replace(old, old.with(value: :res))
  end

  # The first argument of the call of `first` changed to its own result.
  integrity("argument_is_own_result", "accept_first_returns_outer", [v(:value_defined_by_itself, v: :picked)]) do |db|
    old = db.fetch(:call_arg, call: :c_first, index: 1)
    db.replace(old, old.with(value: :picked))
  end

  integrity("result_also_allocated", "accept_first_returns_outer",
            [v(:value_defined_twice, v: :picked, k: :call_result, l: :heap_alloc)]) do |db|
    db.with(text: "heap_alloc(value: :picked).")
  end

  # The parameter `f` of `apply` given a function type with an unmarked
  # result. The escape of the base is no longer derived.
  integrity("parameter_of_another_function_type", "reject_r1_higher_order",
            [v(:function_type_differs, a: :choose, b: :f, t: :choose_t),
             v(:function_type_differs, a: :choose, b: :f, t: :plain_t)]) do |db|
    db.without(db.fetch(:function, value: :f)).with(text: <<~FACTS)
      fntype(id: :plain_t) {
        type_param(index: 1, mark: :local).
        type_result(index: 1, mark: :plain).
      }
      function(value: :f, type: :plain_t).
    FACTS
  end

  # The three properties of a scoped callback type, each broken on the loan
  # callback of R3. The code of `fn frame => ...` keeps the marks it was
  # built with, so where its type changes positions_differ says so too.
  integrity("scoped_parameter_unmarked", "reject_r3_loan_callback_returns_slice",
            [v(:scoped_parameter_not_local, t: :frame_cb, i: 1),
             v(:positions_differ, g: :cb, t: :frame_cb, i: 1, m: :local, n: :plain)]) do |db|
    old = db.fetch(:type_param, type: :frame_cb, index: 1)
    db.replace(old, old.with(mark: :plain))
  end

  # With a marked result the callback fits its type; only the interface is
  # wrong.
  integrity("scoped_result_marked", "reject_r3_loan_callback_returns_slice",
            [v(:scoped_result_local, t: :frame_cb, i: 1)]) do |db|
    old = db.fetch(:type_result, type: :frame_cb, index: 1)
    db.replace(old, old.with(mark: :local))
  end

  integrity("scoped_takes_region", "reject_r3_loan_callback_returns_slice",
            [v(:scoped_takes_region, t: :frame_cb),
             v(:positions_differ, g: :cb, t: :frame_cb),
             v(:fn_use_result_borrows, g: :cb, t: :frame_cb, j: 1)]) do |db|
    db.with(text: "type_region(type: :frame_cb).")
  end

  # The call of the closure in R1 without its environment: the result no
  # longer borrows from what the closure captured, so the escape is lost.
  integrity("call_env_removed", "reject_r1_closure_returns_capture",
            [v(:call_env_operand, c: :c_choose, g: :choose_code)]) do |db|
    db.without(db.fetch(:call_env, call: :c_choose))
  end

  # The environment of the call names the byte string the closure captures,
  # which is no closure of the code. The escape stays: the byte string
  # stands for itself.
  integrity("call_env_not_a_closure", "reject_r1_closure_returns_capture",
            [v(:call_env_operand, c: :c_choose, v: :younger, g: :choose_code),
             v(:block_result_borrows_block, b: :r, v: :chosen)]) do |db|
    old = db.fetch(:call_env, call: :c_choose)
    db.replace(old, old.with(value: :younger))
  end

  integrity("capture_removed", "reject_r1_closure_returns_capture",
            [v(:captures, k: :choose, g: :choose_code, i: 1)]) do |db|
    db.without(db.fetch(:capture, closure: :choose, index: 1))
  end

  # Without its allocation the closure has no definition; a closure that is
  # no region allocation is a heap closure for the rules, and it captures a
  # local value.
  integrity("closure_allocation_removed", "reject_r1_closure_returns_capture",
            [v(:value_undefined, v: :choose),
             v(:heap_closure_captures_local, c: :choose, v: :younger, o: :r),
             v(:heap_closure_captures_local, c: :choose, v: :younger, o: :outer)]) do |db|
    db.without(db.fetch(:region_alloc, value: :choose))
  end

  # The placed closure over `skip` made to capture itself, the form that
  # lifting leaves no program (D5 rule 2). The slot now holds a function
  # value where the code reads a byte string, and the escape stays: `w`
  # belongs to `r`.
  integrity("closure_captures_itself", "reject_region_closure_over_recursive_function_escapes",
            [v(:value_defined_by_itself, v: :w),
             v(:function_type_differs, a: :w, b: :tmp_e, t: :w_t),
             v(:block_result_borrows_block, b: :r, v: :got)]) do |db|
    old = db.fetch(:capture, closure: :w, index: 1)
    db.replace(old, old.with(value: :w))
  end

  integrity("blocks_in_a_cycle", "reject_alloc_in_outer_region",
            [v(:region_not_innermost, s: :a, f: :f, r: :outer),
             v(:blocks_nest_in_a_cycle, b: :inner),
             v(:blocks_nest_in_a_cycle, b: :outer)]) do |db|
    db.with(text: "within(site: :outer, block: :inner).")
  end

  integrity("call_region_removed", "accept_alloc_in_region_param", [v(:call_region_operand, c: :c_mk)]) do |db|
    db.without(db.fetch(:call_region, call: :c_mk))
  end

  integrity("inner_call_region_removed", "accept_alloc_in_region_param", [v(:call_region_operand, c: :c_new)]) do |db|
    db.without(db.fetch(:call_region, call: :c_new))
  end

  integrity("result_moved", "accept_first_returns_outer", [v(:call_results, c: :c_first, j: 2)]) do |db|
    old = db.fetch(:call_result, call: :c_first)
    db.replace(old, old.with(index: 2))
  end

  # accept_first_returns_outer with one more function `other`, whose rows
  # name a value, a block and a region of `pick`.
  integrity("argument_of_another_function", "accept_first_returns_outer",
            [v(:operand_of_another_function, f: :other, x: :outer, g: :pick)]) do |db|
    db.with(text: <<~FACTS)
      fn(id: :other) {
        value(id: :o1) { param(index: 1, mark: :plain). }
        call(id: :c_o) {
          direct(callee: :first).
          call_arg(index: 1, value: :o1).
          call_arg(index: 2, value: :outer).
        }
      }
    FACTS
  end

  integrity("block_of_another_function", "accept_first_returns_outer",
            [v(:operand_of_another_function, f: :other, x: :r, g: :pick)]) do |db|
    db.with(text: "fn(id: :other) { block(id: :ob) { within(block: :r). } }")
  end

  integrity("region_of_another_function", "accept_first_returns_outer",
            [v(:operand_of_another_function, f: :other, x: :r, g: :pick),
             v(:region_not_innermost, s: :o2, f: :other, r: :r)]) do |db|
    db.with(text: "fn(id: :other) { value(id: :o2) { region_alloc(region: :r). } }")
  end

  # A parameter and a result are values of their own function (the parent
  # clauses of `param` and `return`).
  integrity("parameter_and_result_of_another_function", "accept_first_returns_outer",
            [[:dangling, { fn: :other, index: 1, value: :tmp, mark: :plain }, %i[value fn], :value],
             [:dangling, { fn: :other, index: 1, value: :outer }, %i[value fn], :value]]) do |db|
    db.with(text: <<~FACTS)
      fn(id: :other) {
        param(index: 1, value: :tmp, mark: :plain).
        return(index: 1, value: :outer).
      }
    FACTS
  end

  # D5: integrity is not agreement with the source. Each edit gives the
  # facts of another program, which the rules judge on their own terms and
  # no integrity constraint refuses.
  INTEGRITY_LABELS = %i[
    value_undefined value_defined_twice value_defined_by_itself operand_of_another_function
    blocks_nest_in_a_cycle operand_outside_its_block call_target call_args call_env_operand
    call_region_operand call_results captures positions_differ function_type_differs
    scoped_parameter_not_local scoped_result_local scoped_takes_region dangling duplicate
  ].freeze

  def test_edits_the_contract_cannot_see
    edits = {
      "one branch of a join" => ["reject_r1_higher_order", ->(db) { db.without(db.fetch(:flow, from: :younger_e)) }],
      "one store" => ["reject_heap_ref_holds_region_value", ->(db) { db.without(db.fetch(:store, id: :s_set)) }],
      "the one part" => ["reject_heap_object_holds_region_value", ->(db) { db.without(db.fetch(:part, whole: :boxed)) }],
      "the scoped row" => ["reject_r3_loan_callback_returns_slice", ->(db) { db.without(db.fetch(:scoped, type: :frame_cb)) }],
      "an operand of the same block" => ["accept_first_returns_outer", lambda { |db|
        old = db.fetch(:call_arg, call: :c_first, index: 1)
        db.replace(old, old.with(value: :tmp))
      }]
    }
    edits.each do |what, (base, edit)|
      labels = edit.call(self.class.database(base)).check.findings.map { self.class.summary(_1).first }
      assert_empty labels & INTEGRITY_LABELS, what
    end
  end

  def test_integrity_labels_are_the_constraints_of_the_integrity_section
    section = File.read(RULES)[/^# Integrity of the facts\..*?^# D5 "Placing an allocation"/m]
    labels = section.scan(/^forbid ([a-z_]+)/).flatten.map(&:to_sym).uniq
    assert_equal labels.sort, (INTEGRITY_LABELS - %i[dangling duplicate]).sort
  end

  # --- what the accepted cases derive ----------------------------------------

  def model(name) = self.class.database(name).check!

  # The sorted values of one column of the rows that match `where`.
  def column(model, relation, column, **where)
    model.rows(relation, **where).map(&column).sort
  end

  def test_borrow_set_of_first_is_its_first_parameter
    m = model("accept_first_returns_outer")
    assert_equal [[1, 1]], m.rows(:borrows, fn: :first).map { [_1.result, _1.index] }
    assert_empty column(m, :retains, :index, fn: :first)
    # A marked native result borrows from every marked argument and the
    # region (rule 8): the copy has two origins.
    assert_equal %i[outer r], column(m, :provenance, :origin, value: :tmp)
    assert_equal [:outer], column(m, :provenance, :origin, value: :picked)
    assert_equal [:outer], column(m, :provenance, :origin, value: :res)
    assert_equal [1], column(m, :borrows, :index, fn: :pick)
  end

  def test_summarize_does_not_retain_its_input
    m = model("accept_summarize")
    assert_equal [:r], column(m, :provenance, :origin, value: :tmp)
    assert_empty column(m, :retains, :index, fn: :summarize)
    assert_empty column(m, :borrows, :index, fn: :summarize)
    assert_equal [:r], column(m, :innermost, :region, site: :c_new)
  end

  def test_region_object_borrows_nothing_from_a_heap_part
    m = model("accept_region_points_at_heap")
    assert_equal [:r], column(m, :provenance, :origin, value: :p)
    assert_empty column(m, :provenance, :origin, value: :h)
  end

  def test_inner_object_borrows_from_both_regions
    m = model("accept_inner_points_at_outer")
    assert_equal %i[inner input outer], column(m, :provenance, :origin, value: :b)
    assert_equal %i[input outer], column(m, :provenance, :origin, value: :a)
  end

  def test_region_closure_belongs_to_its_region
    m = model("accept_region_closure_to_local_param")
    assert_equal %i[input r], column(m, :provenance, :origin, value: :add)
    assert_equal [:add_code], column(m, :provenance, :origin, value: :buf_e)
    assert_empty m.rows(:retains_env).to_a
    assert_empty m.rows(:borrows_env).to_a
  end

  def test_result_of_allocating_function_borrows_the_region_passed
    m = model("accept_alloc_in_region_param")
    assert_equal [:mk], m.rows(:borrows_region).map(&:fn)
    assert_equal [:rp], column(m, :innermost, :region, site: :c_new)
    assert_equal [:r], column(m, :provenance, :origin, value: :a)
  end

  def test_identity_borrows_its_parameter
    m = model("accept_identity_at_plain_type")
    assert_equal [1], column(m, :borrows, :index, fn: :ident)
    assert_empty m.rows(:local_borrow).to_a
  end

  def test_fn_identity_result_is_global_through_the_type
    m = model("accept_fn_identity_at_plain_type")
    assert_equal [1], column(m, :borrows, :index, fn: :id_code)
    assert_empty m.rows(:local_borrow).to_a
    assert_empty column(m, :provenance, :origin, value: :applied)
    assert_empty column(m, :provenance, :origin, value: :same)
    assert_equal [2], column(m, :retains, :index, fn: :through)
    assert_equal [2], column(m, :retains, :index, fn: :keep)
  end

  def test_region_closure_over_heap_value_holds_no_local_value
    m = model("accept_region_closure_returns_heap_capture")
    assert_equal [:get_code], m.rows(:borrows_env).map(&:fn)
    assert_empty m.rows(:local_borrow).to_a
    assert_equal [:r], column(m, :provenance, :origin, value: :get)
    assert_empty m.rows(:retains_env).to_a
  end

  def test_direct_call_borrows_what_the_closure_captured
    m = model("accept_direct_call_of_region_closure_over_heap_value")
    assert_equal [:r], column(m, :provenance, :origin, value: :get)
    assert_equal [:get_code], m.rows(:borrows_env).map(&:fn)
    assert_empty column(m, :provenance, :origin, value: :got)
    assert_empty column(m, :borrows, :index, fn: :f)
  end

  def test_heap_closure_over_a_parameter_retains_it
    m = model("accept_heap_closure_returns_param_capture")
    assert_equal [1], column(m, :retains, :index, fn: :const)
    assert_empty m.rows(:local_borrow).to_a
    assert_empty column(m, :provenance, :origin, value: :k)
  end

  def test_heap_closure_retains_its_environment
    m = model("accept_heap_closure_updates_captured_ref")
    assert_equal [:set_code], m.rows(:retains_env).map(&:fn)
    assert_equal [1, 2], column(m, :retains, :index, fn: :remember)
    assert_empty column(m, :provenance, :origin, value: :k)
    assert_empty column(m, :borrows, :index, fn: :remember)
  end

  def test_summaries_of_a_recursive_pair_are_a_fixpoint
    m = model("accept_mutual_recursion")
    %i[ping pong].each do |f|
      assert_equal [1], column(m, :retains, :index, fn: f), "retains of #{f}"
      assert_equal [2], column(m, :borrows, :index, fn: f), "borrows of #{f}"
    end
    assert_equal [1], column(m, :retains, :index, fn: :use)
    assert_equal [2], column(m, :borrows, :index, fn: :use)
    assert_equal [:outer], column(m, :provenance, :origin, value: :got)
  end

  # The lifted `loop` retains `banner`, which it stores; the placed closure
  # hands both captures on, so its code retains its environment and `f`
  # retains both parameters it captured. No capture of itself makes `go`
  # local.
  def test_region_closure_over_lifted_function_retains_its_captures
    m = model("accept_region_closure_over_recursive_function")
    assert_equal [3], column(m, :retains, :index, fn: :loop)
    assert_equal [:go_code], m.rows(:retains_env).map(&:fn)
    assert_equal [1, 2], column(m, :retains, :index, fn: :f)
    assert_equal %i[banner cell r], column(m, :provenance, :origin, value: :go)
  end

  # --- the matrix itself -----------------------------------------------------

  def test_every_case_file_has_an_expectation
    files = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }.sort
    assert_equal files, FINDINGS.keys.sort
  end

  # A constraint that has never fired proves nothing.
  def test_every_constraint_fires_in_some_case
    labels = File.read(RULES).scan(/^forbid ([a-z0-9_]+)/).flatten.map(&:to_sym).uniq
    fired = (FINDINGS.values + INTEGRITY.values).flatten(1).map(&:first).uniq
    assert_empty labels - fired
  end

  def test_sources_are_ascii
    Dir[File.join(DIR, "**", "*")].select { File.file?(_1) }.each do |path|
      assert File.binread(path).ascii_only?, "#{path} is not ASCII"
    end
  end
end
