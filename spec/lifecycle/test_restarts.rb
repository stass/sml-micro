# frozen_string_literal: true

# The restarts of a slot in time: the design has no findings, the runs that a
# reader would try end as the design says, and each variant yields exactly the
# violations named for it.
#
#   ruby -I tools/strata/lib spec/lifecycle/test_restarts.rb

require "minitest/autorun"
require "strata"

class TestRestarts < Minitest::Test
  SPEC = File.join(__dir__, "restarts.dl")
  VARIANTS = Dir[File.join(__dir__, "restarts_variant_*.dl")].to_h do
    [File.basename(_1, ".dl").delete_prefix("restarts_variant_").to_sym, _1]
  end
  LIMITS = Strata::Limits.new(rows: 500_000, steps: 10_000_000)

  BREAKS = {
    halt_leaves_entry: %i[entry_without_wait],
    halt_passes_waiting: %i[waits_in_a_halted_app],
    history_cleared: %i[allowance_passed wait_does_not_grow],
    history_for_ever: %i[stopped_within_allowance],
    served_early: %i[begins_early],
    stack_kept: %i[used_stack],
    unarmed: %i[waits_for_ever],
    wait_constant: %i[wait_does_not_grow],
    wall_clock: %i[allowance_passed wait_does_not_grow],
  }.freeze

  def self.database(*files) = Strata.program(files: [SPEC, *files]).database(files: [])
  DESIGN = database

  def self.model = @model ||= DESIGN.check!(limits: LIMITS)

  # The state that the kinds of step lead to from the first.
  def walk(*kinds)
    steps = (@@steps ||= self.class.model.rows(:next).group_by(&:from))
    kinds.inject(steps.fetch("").first) do |at, kind|
      steps.fetch(id(at)).find { _1.kind == kind } or flunk "no #{kind} from #{id(at)}"
    end
  end

  def id(row)
    "#{row.k} #{row.p} " + %i[n a i j w d z e y u v x].map { row.public_send(_1) }.join
  end

  # A process that runs, faults at once and is cleaned up.
  FAULTS = %i[first fault cleanup].freeze

  def test_the_design_has_no_findings
    assert_equal [], DESIGN.check(limits: LIMITS).findings.map(&:to_s)
  end

  def test_a_process_that_faults_at_once_is_restarted_its_limit_of_times
    first = walk(*FAULTS)
    assert_equal [:waiting, 1], [first.k, first.d]
    second = walk(*FAULTS, :tick, :begin, :clear, *FAULTS)
    assert_equal [:waiting, 3], [second.k, second.d]
    last = walk(*FAULTS, :tick, :begin, :clear, *FAULTS, :tick, :tick, :begin, :clear, *FAULTS)
    assert_equal %i[empty stopped], [last.k, last.p]
  end

  def test_a_restart_that_has_left_the_window_counts_no_more
    lives = [:first, :tick, :tick, :tick, :fault, :cleanup]
    state = walk(*FAULTS, :tick, :begin, :clear, *lives)
    assert_equal [:waiting, state.n + 1], [state.k, state.d]
  end

  def test_a_halt_cancels_the_wait_and_keeps_its_charge
    canceled = walk(*FAULTS, :halt)
    assert_equal [:empty, 9, 0], [canceled.k, canceled.d, canceled.i]
    again = walk(*FAULTS, :halt, :start, :clear, *FAULTS)
    assert_equal [:waiting, 2], [again.k, again.d]
  end

  def test_each_variant_breaks_what_is_named_for_it
    assert_equal BREAKS.keys, VARIANTS.keys.sort
    BREAKS.each do |variant, labels|
      found = self.class.database(VARIANTS.fetch(variant)).check(limits: LIMITS).findings
      assert_equal labels, found.map { _1.respond_to?(:label) ? _1.label : _1.to_s }.uniq.sort, variant
    end
  end

  def test_every_constraint_has_a_variant
    assert_equal File.read(SPEC).scan(/^forbid (\w+)/).flatten.map(&:to_sym).uniq.sort, BREAKS.values.flatten.uniq.sort
  end
end
