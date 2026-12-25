# frozen_string_literal: true

# The lifecycle specification: the design has no findings on the exhaustive
# exploration and on every scenario, each scenario ends where the design
# says, and each variant yields exactly the violation named for it, on the
# exploration and on every scenario that catches it.
#
#   ruby -I tools/strata/lib spec/lifecycle/test_lifecycle.rb

require "minitest/autorun"
require "strata"
require_relative "test_restarts"

class TestLifecycle < Minitest::Test
  DIR = __dir__
  SPEC = File.join(DIR, "lifecycle.dl")
  SCENARIOS = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }.sort - ["base"]
  VARIANTS = Dir[File.join(DIR, "variant_*.dl")].map { File.basename(_1, ".dl").delete_prefix("variant_").to_sym }.sort

  # Far above what the exploration needs and far below Strata's defaults, so
  # a change that makes the state space blow up fails here and not after
  # minutes.
  LIMITS = Strata::Limits.new(rows: 500_000, steps: 10_000_000)

  PROGRAMS = Hash.new do |programs, variant|
    files = variant == :design ? [SPEC] : [SPEC, File.join(DIR, "variant_#{variant}.dl")]
    programs[variant] = Strata.program(files: files)
  end

  # The database of a program (:design, or a variant's name) on the base
  # configuration, with a scenario's script if one is named. A database keeps
  # its check, so each runs once for all the tests that read it.
  DATABASES = Hash.new do |databases, (variant, scenario)|
    cases = ["base", *scenario].map { File.join(DIR, "cases", "#{_1}.dl") }
    databases[[variant, scenario]] = PROGRAMS[variant].database(files: cases)
  end

  def findings(variant, scenario = nil) = DATABASES[[variant, scenario]].check(limits: LIMITS).findings

  # The constraints that fire, each once however many violations it has.
  def labels(variant, scenario = nil)
    findings(variant, scenario).map do |finding|
      assert_kind_of Strata::Violation, finding, finding.to_s
      finding.label
    end.uniq.sort
  end

  def model(scenario = nil) = DATABASES[[:design, scenario]].check!(limits: LIMITS)

  # The state a scenario ends in: the last step of its script that the
  # design takes.
  def last(scenario) = model(scenario).rows(:st).max_by(&:n)

  # Where each scenario ends under the design: the steps of its script taken
  # and the app's state then. Where the script is longer, its next step is
  # one the design refuses.
  ENDS = {
    "backoff_sibling" => [10, :stopped],
    "generation_exhausted" => [8, :stopped],
    "pending_restart_canceled" => [9, :running],
    "reach_ended" => [2, :running],
    "reach_halted" => [2, :restarting],
    "restart_loop" => [14, :stopped],
    "retired_before_decision" => [8, :stopped],
    "retired_during_halt" => [7, :stopped],
    "retired_spawned_slot" => [11, :running],
    "sibling_expiry" => [9, :running],
    "spawned_cleanup_pending" => [8, :restarting],
    "spawned_sibling" => [10, :running],
    "stop_after_start" => [7, :stopped],
    "stop_before_start" => [1, :stopped],
    "stop_during_cleanup" => [8, :stopped],
    "stop_during_traversal" => [8, :stopped],
    "stop_during_wait" => [8, :stopped],
    "stopped_sibling" => [9, :running],
  }.freeze

  # Each variant: the one constraint it breaks, and the scenarios that catch
  # it besides the exploration.
  CAUGHT = {
    app_restart_charged_to_all: [:charged_for_sibling, %w[backoff_sibling stopped_sibling]],
    app_restart_uncharged: [:halts_over_allowance, []],
    cleanup_keeps_registrations: [:registration_outlives_cleanup, %w[stopped_sibling]],
    cleanup_only_running: [:halted_cleanup_withheld, %w[stop_after_start]],
    halted_cleanup_waits: [:lifecycle_restart_liveness, %w[pending_restart_canceled]],
    halted_expiry_decides: [:halted_end_decides, %w[sibling_expiry]],
    quiet_from_traversal: [:cleanup_after_settled, %w[stop_after_start]],
    reach_halted_app: [:reached_after_end, %w[reach_halted]],
    reach_ended_slot: [:reached_after_end, %w[reach_ended]],
    restart_at_last_generation: [:last_generation_runs, %w[generation_exhausted]],
    restart_skips_retired: [:restart_waits_on_retired, %w[retired_before_decision retired_during_halt]],
    retired_not_empty: [:lifecycle_restart_liveness, %w[retired_spawned_slot]],
    retirement_forgotten: [:retired_slot_used, %w[retired_before_decision retired_during_halt]],
    run_again_from_slots: [:finished_app_runs, %w[stopped_sibling]],
    run_again_while_running: [:host_waits_forever, []],
    start_ignores_stop: [:stopped_app_starts, %w[stop_before_start]],
    start_slot_by_slot: [:ready_lost, %w[stop_after_start]],
    start_when_started_prepared: [:start_before_empty, %w[spawned_cleanup_pending]],
    stop_ends_traversal: [:traversal_incomplete, %w[stop_during_traversal]],
    stop_keeps_restart: [:stopped_app_starts, %w[stop_during_cleanup stop_during_traversal stop_during_wait]],
    stop_restarts_traversal: [:slot_visited_twice, %w[stop_during_traversal]],
    stopped_cannot_run_again: [:cleanup_after_settled, %w[stop_after_start]],
    wait_spent_in_cleanup: [:lifecycle_restart_liveness, %w[spawned_cleanup_pending]],
    wake_while_halted: [:halted_slot_made_live, []],
  }.freeze

  # ---- The design ----------------------------------------------------------

  def test_design_has_no_findings_on_the_exploration
    assert_equal [], findings(:design).map(&:to_s)
  end

  def test_design_has_no_findings_on_any_scenario
    refute_empty SCENARIOS
    SCENARIOS.each { assert_equal [], findings(:design, _1).map(&:to_s), _1 }
  end

  def test_each_scenario_ends_where_the_design_says
    assert_equal SCENARIOS, ENDS.keys.sort
    ENDS.each do |scenario, (steps, app)|
      state = last(scenario)
      assert_equal [steps, app], [state.n, state.app], scenario
    end
  end

  # The numbers of the exploration, and evidence that the exploration is not
  # vacuous: every kind of step occurs and every state of the app and of a
  # slot is reached, each halt bound included.
  def test_exploration_covers_the_bounds
    model = model()
    assert_equal 4542, model.rows(:st).count
    assert_equal 12076, model.rows(:step).count
    assert_equal model.rows(:kind).map(&:name).sort, model.rows(:step).map(&:kind).uniq.sort
    assert_equal model.rows(:app_state).map(&:name).sort, model.rows(:st).map(&:app).uniq.sort
    assert_equal model.rows(:slot_state).map(&:name).sort, model.rows(:view).map(&:k).uniq.sort
    # Two halts at most: s1's one app restart, then its escalation or a host
    # stop. The bound of 3 is the allowance of 2 plus a host stop, which a
    # stop of an app waiting to restart does not add to.
    assert_equal 2, model.rows(:st).map(&:hn).max
    assert(model.rows(:st).any? { _1.app == :restarting && _1.hs.zero? && _1.k2 == :backoff })
    # Every nearness of the generation, the last value reached by a halt.
    assert_equal model.rows(:generation).map(&:g).sort, model.rows(:st).map(&:ag).uniq.sort
  end

  def test_an_app_restart_is_charged_to_the_slot_that_asked_for_it
    state = last("stopped_sibling")
    assert_equal [1, 0, :live], [state.h1, state.h2, state.k2]
    state = last("backoff_sibling")
    assert_equal [1, 1, :ending], [state.h1, state.h2, state.k2]
    state = last("sibling_expiry")
    assert_equal [1, 0], [state.h1, state.h2]
  end

  def test_a_halt_cancels_a_pending_process_restart_which_stays_charged
    state = last("pending_restart_canceled")
    assert_equal [1, 1, :live], [state.h1, state.h2, state.k2]
  end

  def test_a_retired_spawned_slot_stays_retired_across_an_app_restart
    state = last("retired_spawned_slot")
    assert_equal [0, :retired], [state.lost, state.k3]
  end

  def test_a_traversal_visits_each_slot_once_across_a_host_stop
    state = last("stop_during_traversal")
    assert_equal [4, 1, 1, 1], [state.cur, state.v1, state.v2, state.v3]
  end

  def test_a_retirement_is_recorded_on_the_app
    %w[retired_before_decision retired_during_halt].each do |scenario|
      state = last(scenario)
      assert_equal [1, :retired], [state.lost, state.k2], scenario
    end
  end

  # The state a scenario reaches after its step n, and the two facts the
  # health report derives from it: whether the app can run again and whether
  # it is quiet.
  def at(scenario, n) = model(scenario).rows(:st).find { _1.n == n }

  def health(scenario, n)
    id = at(scenario, n).id
    %i[can_run_again quiet].map { |fact| model(scenario).rows(fact).any? { _1.id == id } }
  end

  def test_an_app_waiting_for_its_restart_can_run_again_until_a_stop
    state = at("stop_during_wait", 7)
    assert_equal [:restarting, :empty, :empty, :empty], [state.app, state.k1, state.k2, state.k3]
    assert_equal [true, true], health("stop_during_wait", 7)
    assert_equal [false, true], health("stop_during_wait", 8)
  end

  def test_a_stopped_app_is_quiet_once_its_cleanups_are_done
    expected = [[true, true], [true, false], [false, false], [false, false], [false, false], [false, true]]
    assert_equal expected, (2..7).map { health("stop_after_start", _1) }
  end

  def test_a_stop_before_the_start_leaves_the_app_out_of_it
    state = last("stop_before_start")
    assert_equal [:stopped, 0, 0], [state.app, state.cur, state.hn]
    assert_equal [false, true], health("stop_before_start", 1)
  end

  def test_a_halt_at_the_last_generation_is_an_escalation
    state = last("generation_exhausted")
    assert_equal [:stopped, 2, 0], [state.app, state.ag, state.h1]
  end

  # ---- The variants --------------------------------------------------------

  def test_every_constraint_has_a_variant
    constraints = File.read(SPEC).scan(/^forbid (\w+)/).flatten.map(&:to_sym).uniq.sort
    assert_equal constraints, CAUGHT.values.map(&:first).uniq.sort
    assert_equal VARIANTS, CAUGHT.keys.sort
  end

  def test_each_variant_breaks_exactly_its_constraint
    CAUGHT.each do |variant, (label, scenarios)|
      assert_equal [label], labels(variant), variant
      scenarios.each { assert_equal [label], labels(variant, _1), "#{variant} on #{_1}" }
    end
  end
end
