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

  # Case name => the complete findings, in any order.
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

    # --- rejected: the matrix programs of README.md ----------------------------
    "reject_heap_object_holds_region_value" => [
      v(:local_in_heap_object, w: :boxed, p: :tmp, o: :r)
    ],
    "reject_heap_ref_holds_region_value" => [
      v(:local_in_mutable_field, t: :cell, v: :tmp, o: :r)
    ],
    "reject_heap_closure_captures_region_value" => [
      v(:heap_closure_captures_local, c: :k, v: :tmp, o: :r)
    ],
    "reject_region_value_to_abstract_function" => [
      v(:local_argument_retained, c: :c_add, i: 1, a: :tmp, o: :r)
    ],
    "reject_region_value_to_inferred_retainer" => [
      v(:local_argument_retained, c: :c_relay, i: 1, a: :tmp, o: :r)
    ],
    "reject_region_value_through_function_value" => [
      v(:local_argument_retained, c: :c_k, i: 1, a: :tmp, o: :r)
    ],
    "reject_block_returns_own_slice" => [
      v(:block_result_borrows_block, b: :r, v: :piece)
    ],
    "reject_r1_closure_returns_capture" => [
      v(:block_result_borrows_block, b: :r, v: :chosen)
    ],
    "reject_r2_closure_captures_region_name" => [
      v(:closure_captures_region, c: :mk, r: :outer)
    ],
    "reject_r3_loan_callback_returns_slice" => [
      v(:loan_result_not_global, g: :cb, t: :frame_cb)
    ],
    "reject_local_stored_in_array" => [
      v(:local_in_mutable_field, t: :scratch, v: :tmp, o: :r),
      v(:local_in_mutable_field, t: :table, v: :tmp, o: :r)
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
      v(:fn_use_retains_local_param, g: :stash, t: :view_to_unit, i: 1)
    ],
    "reject_fn_use_result_borrows" => [
      v(:fn_use_result_borrows, g: :same, t: :view_to_bytes)
    ],
    "reject_region_closure_result_at_plain_type" => [
      v(:fn_use_result_borrows, g: :get_code, t: :unit_to_bytes)
    ],
    "reject_region_closure_over_param_at_plain_type" => [
      v(:fn_use_result_borrows, g: :get_code, t: :unit_to_bytes)
    ],
    "reject_recursive_region_closure_returns_itself" => [
      v(:block_result_borrows_block, b: :r, v: :got)
    ],
    "reject_recursive_region_closure_retains_env" => [
      v(:closure_retains_local_capture, c: :loop, v: :loop, g: :loop_code, o: :r)
    ],
    "reject_local_to_param_stored_in_region_array" => [
      v(:local_argument_retained, c: :c_put, i: 2, a: :tmp, o: :inner)
    ],
    "reject_inner_object_leaves_both_blocks" => [
      v(:block_result_borrows_block, b: :inner, v: :b),
      v(:block_result_borrows_block, b: :outer, v: :x)
    ],
    "reject_region_closure_stores_capture" => [
      v(:closure_retains_local_capture, c: :put, v: :tmp, g: :put_code, o: :r)
    ],
    "reject_mutual_recursion_escape" => [
      v(:local_argument_retained, c: :c_use, i: 1, a: :tmp, o: :r),
      v(:block_result_borrows_block, b: :r, v: :got)
    ],
    "reject_tail_call_in_region" => [
      v(:region_never_left, c: :c_again, f: :pump, b: :r, g: :again)
    ],
    "reject_tail_call_in_nested_region" => [
      v(:region_never_left, c: :c_drain, f: :drain, b: :inner, g: :drain)
    ],
    "reject_two_region_parameters" => [
      [:duplicate, :region_param, { fn: :f }]
    ],
    "reject_loan_view_not_local" => [
      v(:loan_view_not_local, t: :frame_cb, i: 1)
    ],
    "reject_guard_return_of_block_value" => [
      v(:result_borrows_block, f: :f, v: :tmp, o: :r)
    ],
    "reject_guard_inner_value_in_outer_result" => [
      v(:block_result_borrows_nested_block, b: :outer, v: :a, o: :inner)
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

  FINDINGS.each do |name, expected|
    define_method("test_#{name}") do
      report = self.class.database(name).check
      actual = report.findings.map { self.class.summary(_1) }
      assert_equal expected.sort_by(&:inspect), actual.sort_by(&:inspect), name
      assert_empty report.skipped, "#{name}: nothing may be skipped" unless name == "reject_two_region_parameters"
    end
  end

  # --- what the accepted cases derive ----------------------------------------

  def model(name) = self.class.database(name).check!

  # The sorted values of one column of the rows that match `where`.
  def column(model, relation, column, **where)
    model.rows(relation, **where).map(&column).sort
  end

  def test_summarize_does_not_retain_its_input
    m = model("accept_summarize")
    assert_equal [:r], column(m, :provenance, :origin, value: :tmp)
    assert_empty column(m, :retains, :index, fn: :summarize)
    assert_empty column(m, :borrows, :index, fn: :summarize)
    assert_equal [:r], column(m, :innermost, :region, site: :tmp)
  end

  def test_region_object_borrows_nothing_from_a_heap_part
    m = model("accept_region_points_at_heap")
    assert_equal [:r], column(m, :provenance, :origin, value: :p)
    assert_empty column(m, :provenance, :origin, value: :h)
  end

  def test_inner_object_borrows_from_both_regions
    m = model("accept_inner_points_at_outer")
    assert_equal %i[inner outer], column(m, :provenance, :origin, value: :b)
    assert_equal [:outer], column(m, :provenance, :origin, value: :a)
  end

  def test_borrow_set_of_first_is_its_first_parameter
    m = model("accept_first_returns_outer")
    assert_equal [1], column(m, :borrows, :index, fn: :first)
    assert_empty column(m, :retains, :index, fn: :first)
    assert_equal %i[r], column(m, :provenance, :origin, value: :tmp)
    assert_equal [:outer], column(m, :provenance, :origin, value: :picked)
    assert_equal [:outer], column(m, :provenance, :origin, value: :res)
    assert_equal [1], column(m, :borrows, :index, fn: :pick)
  end

  def test_region_closure_belongs_to_its_region
    m = model("accept_region_closure_to_local_param")
    assert_equal [:r], column(m, :provenance, :origin, value: :add)
    assert_equal [:add_code], column(m, :provenance, :origin, value: :buf_e)
    assert_equal [2], column(m, :retains, :index, fn: :apply)
    assert_empty m.rows(:retains_env).to_a
    assert_empty m.rows(:borrows_env).to_a
  end

  def test_result_of_allocating_function_borrows_the_region_passed
    m = model("accept_alloc_in_region_param")
    assert_equal [:mk], m.rows(:borrows_region).map(&:fn)
    assert_equal [:rp], column(m, :innermost, :region, site: :arr)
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

  # --- the schema ------------------------------------------------------------

  # A parameter and a result are values of their own function (the parent
  # clauses of `param` and `return`). The broken program is accept_summarize
  # with one more function, which names two values of `summarize`.
  def test_a_parameter_and_a_result_of_another_function_dangle
    broken = self.class.database("accept_summarize").with(text: <<~FACTS, name: "other")
      fn(id: :other) {
        param(index: 1, value: :tmp, mark: :plain).
        return(value: :input).
      }
    FACTS
    expected = [
      [:dangling, { fn: :other, index: 1, value: :tmp, mark: :plain }, %i[value fn], :value],
      [:dangling, { fn: :other, value: :input }, %i[value fn], :value]
    ]
    assert_equal expected, broken.check.findings.map { self.class.summary(_1) }
  end

  # --- the matrix itself -----------------------------------------------------

  def test_every_case_file_has_an_expectation
    files = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }.sort
    assert_equal files, FINDINGS.keys.sort
  end

  # A constraint that has never fired proves nothing.
  def test_every_constraint_fires_in_some_case
    labels = File.read(RULES).scan(/^forbid ([a-z0-9_]+)/).flatten.map(&:to_sym)
    fired = FINDINGS.values.flatten(1).map(&:first).uniq
    assert_empty labels - fired
    assert_equal 15, labels.size
  end

  def test_sources_are_ascii
    Dir[File.join(DIR, "**", "*")].select { File.file?(_1) }.each do |path|
      assert File.binread(path).ascii_only?, "#{path} is not ASCII"
    end
  end
end
