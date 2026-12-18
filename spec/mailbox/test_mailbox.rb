# frozen_string_literal: true

# The mailbox specification: the model has no findings on the exhaustive
# bounds and on every scenario, the scenarios deliver what the design says
# they deliver, and each variant yields exactly the violations named for it.
#
#   ruby -I tools/strata/lib spec/mailbox/test_mailbox.rb

require "minitest/autorun"
require "strata"

class TestMailbox < Minitest::Test
  DIR = __dir__
  SPEC = File.join(DIR, "mailbox.dl")
  SCENARIOS = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }.sort - ["bounds"]
  VARIANTS = Dir[File.join(DIR, "variant_*.dl")].map { File.basename(_1, ".dl").delete_prefix("variant_").to_sym }.sort

  # Far below Strata's defaults (2,097,152 rows and 100,000,000 steps), so a
  # change that makes the state space blow up fails here and not after minutes.
  LIMITS = Strata::Limits.new(rows: 1_500_000, steps: 60_000_000)

  PROGRAMS = Hash.new do |programs, variant|
    files = variant == :design ? [SPEC] : [SPEC, File.join(DIR, "variant_#{variant}.dl")]
    programs[variant] = Strata.program(files: files)
  end

  # The database of a program (:design, or a variant's name) on the bounds,
  # with a scenario's script if one is named. A database keeps its check, so
  # the exhaustive check of the design runs once for all the tests that read
  # it.
  DATABASES = Hash.new do |databases, (variant, scenario)|
    cases = ["bounds", *scenario].map { File.join(DIR, "cases", "#{_1}.dl") }
    databases[[variant, scenario]] = PROGRAMS[variant].database(files: cases)
  end

  def database(variant, scenario = nil) = DATABASES[[variant, scenario]]

  # The complete list of findings, each a violation, as [label, bindings].
  def violations(variant, scenario = nil)
    database(variant, scenario).check(limits: LIMITS).findings.map do |finding|
      assert_kind_of Strata::Violation, finding, finding.to_s
      [finding.label, finding.bindings]
    end
  end

  def model(scenario = nil) = database(:design, scenario).check!(limits: LIMITS)

  START = "00-[]-0-0000-0000-0"

  # The size of the exhaustive exploration, which the README quotes.
  STATES = 5859
  STEPS = 26_431

  # Follows one step of each given kind (with its source slot, 0 for none)
  # from the initial state, asserting that exactly one such step leaves each
  # state, and returns the steps taken.
  def walk(model, *moves)
    state = START
    moves.map do |kind, src|
      steps = model.rows(:step, from: state).select { _1.kind == kind && _1.src == src }
      assert_equal 1, steps.size, "#{kind} #{src} from #{state}"
      state = steps.first.to
      steps.first
    end
  end

  # ---- The design ----------------------------------------------------------

  def test_design_has_no_findings_on_the_exhaustive_bounds
    assert_equal [], database(:design).check(limits: LIMITS).findings.map(&:to_s)
  end

  def test_design_has_no_findings_on_any_scenario
    refute_empty SCENARIOS
    SCENARIOS.each do |scenario|
      assert_equal [], database(:design, scenario).check(limits: LIMITS).findings.map(&:to_s), scenario
    end
  end

  # The numbers the README quotes, and evidence that the exploration is not
  # vacuous: every kind of step occurs and every bound is reached.
  def test_exploration_covers_the_bounds
    model = model()
    states = model.rows(:st)
    steps = model.rows(:step)

    assert_equal STATES, states.count
    assert_equal STEPS, steps.count
    assert_equal model.rows(:kind).map(&:name).sort, steps.map(&:kind).uniq.sort
    assert_equal model.fetch(:arrivals).n, states.map(&:n).max
    # Every arrival a firing of slot 1: more than the count holds.
    assert_equal model.fetch(:arrivals).n, model.rows(:owed).map(&:k).max
    assert_equal model.fetch(:saturation).n, steps.select { _1.kind == :receive }.map(&:count).max
    # The ring is exactly full: the message area and both markers.
    assert_equal 4, model.rows(:units).map { |u| u.u + model.rows(:rec, id: u.id).count { _1.kind == "M" } }.max
    # A dead marker is taken over at the head and behind a message.
    reuses = steps.select { _1.kind == :fire_reuse }.map { model.fetch(:st, id: _1.from).ring }
    assert(reuses.any? { _1.start_with?("M") && _1.include?("P") })
    assert(reuses.any? { _1.start_with?("P") && _1.include?("M") })
    # A message is passed once by a takeover, and the cleanup discards a
    # full message area and both pending slots.
    assert_equal 1, model.rows(:passes).map(&:k).max
    assert_equal 4, states.map(&:disc).max
  end

  # With a dead marker removed when it reaches the head, no arrival changes a
  # live head; the one arrival that changes what the head delivers is a firing
  # that takes over a dead marker at the head.
  def test_no_arrival_changes_a_live_head
    model = model()
    arrivals = model.rows(:step).select { %i[send_ok fire_append fire_reuse merge].include?(_1.kind) }
    live_head = model.rows(:live, pos: 1).map(&:id).to_set
    changed = arrivals.select do |step|
      model.fetch(:st, id: step.from).ring[0, 3] != model.fetch(:st, id: step.to).ring[0, 3]
    end
    assert(changed.all? { _1.from.include?("-[]-") }, "only an empty ring's head changes")
    assert(arrivals.select { live_head.include?(_1.from) }.none? { changed.include?(_1) })
    revived = arrivals.select { _1.kind == :fire_reuse && !live_head.include?(_1.from) && live_head.include?(_1.to) }
    assert(revived.any? { model.fetch(:st, id: _1.from).ring.start_with?("M") })
  end

  # ---- The scenarios: what the design delivers -------------------------------

  # A1: the dead marker of slot 2 at the head is taken over by slot 2's new
  # registration, whose two-unit message is delivered ahead of the small
  # message within the room reserved for the largest message.
  def test_a1_takeover_is_delivered_at_the_marker_place_within_the_room
    taken = walk(model("a1_takeover_larger"),
                 [:register, 2], [:fire_append, 2], [:send_ok, 0], [:cancel, 2], [:register, 2],
                 [:reserve, 0], [:fire_reuse, 2], [:receive, 2], [:reserve, 0], [:receive, 0])
    assert_equal [[2, 3, 1, 2, 2], [0, 2, 2, 1, 2]],
                 taken.select { _1.kind == :receive }.map { [_1.src, _1.stamp, _1.entry, _1.size, _1.room] }
  end

  # A2: a large message fills the area before any registration; the second
  # is refused until the first is received, and slot 1's marker fits beside
  # the message that waits when it fires.
  def test_a2_marker_fits_after_peers_filled_the_area
    model = model("a2_filled_before_register")
    assert_equal 2, model.rows(:units).map(&:u).max
    assert(model.rows(:step, kind: :send_full).any? { _1.from.start_with?("01-[P21]") })
    fired = model.rows(:step, kind: :fire_append, src: 1).map { model.fetch(:st, id: _1.to).ring }
    assert_includes fired, "P22M13"
  end

  # A4: two dead markers ahead of one message: two removals, each its own
  # step, then the delivery.
  def test_a4_dead_markers_are_removed_one_step_each
    taken = walk(model("a4_dead_markers_ahead"),
                 [:register, 1], [:register, 2], [:fire_append, 1], [:fire_append, 2], [:send_ok, 0],
                 [:cancel, 1], [:cancel, 2], [:reserve, 0], [:drop_dead, 0], [:drop_dead, 0], [:receive, 0])
    assert_equal [0, 3], [taken.last.src, taken.last.stamp]
    assert(taken.last.to.include?("-[]-"))
  end

  # The marker-reuse exception: Stop (3) is passed once by each slot's
  # takeover (4 and 5), and the next firing of slot 1 (6) waits behind it.
  def test_stop_is_passed_at_most_once_per_slot
    taken = walk(model("stop_after_takeover"),
                 [:register, 1], [:register, 2], [:fire_append, 1], [:fire_append, 2], [:send_ok, 0],
                 [:cancel, 1], [:cancel, 2], [:register, 1], [:register, 2],
                 [:fire_reuse, 1], [:fire_reuse, 2],
                 [:reserve, 0], [:receive, 1], [:fire_append, 1], [:reserve, 0], [:receive, 2],
                 [:reserve, 0], [:receive, 0], [:reserve, 0], [:receive, 1])
    assert_equal [[1, 4], [2, 5], [0, 3], [1, 6]],
                 taken.select { _1.kind == :receive }.map { [_1.src, _1.stamp] }
  end

  # Counts: one firing hands over 1 (missed 0), two hand over 2, three
  # saturate at 2.
  def test_merged_firings_are_counted_and_saturate
    model = model("merged_counts")
    counts = (1..3).map do |firings|
      moves = [[:register, 1], [:fire_append, 1]] + [[:merge, 1]] * (firings - 1) + [[:reserve, 0], [:receive, 1]]
      walk(model, *moves).last.count
    end
    assert_equal [1, 2, 2], counts
  end

  # The cleanup counts the message and each pending slot once, a dead marker
  # not at all: 3 with both slots pending, 2 when slot 2 was canceled.
  def test_cleanup_counts_messages_and_pending_slots
    model = model("end_discards")
    base = [[:register, 1], [:register, 2], [:send_ok, 0], [:fire_append, 1], [:fire_append, 2]]
    pending = walk(model, *base, [:detach, 0], [:cleanup, 0]).last
    canceled = walk(model, *base, [:cancel, 2], [:detach, 0], [:cleanup, 0]).last
    assert_equal [3, 2], [pending, canceled].map { model.fetch(:st, id: _1.to).disc }
  end

  # The message arrived first and is delivered first.
  def test_message_then_event_in_arrival_order
    taken = walk(model("message_then_event"),
                 [:register, 1], [:send_ok, 0], [:fire_append, 1], [:reserve, 0], [:receive, 0],
                 [:reserve, 0], [:receive, 1])
    assert_equal [[0, 1], [1, 2]], taken.select { _1.kind == :receive }.map { [_1.src, _1.stamp] }
  end

  # ---- The variants: exact findings ----------------------------------------

  FIRES = {
    always_append: :ring_overflow,
    count_dropped: :firing_miscounted,
    dead_marker_counted: :discard_miscounted,
    events_first: :out_of_place,
    full_sweeps: :refusal_changed_state,
    logical_skip: :undrained,
    marker_kept: :overtaken_twice,
    once_stays: :once_refired,
    room_from_head: :room_short,
    space_at_registration: :ring_overflow
  }.freeze

  def test_each_variant_fires_its_constraint_and_no_other
    assert_equal VARIANTS, FIRES.keys.sort
    FIRES.each do |variant, label|
      assert_equal [label], violations(variant).map(&:first).uniq, variant
    end
  end

  # The scenario each variant is paired with in the README, with its complete
  # findings.
  def test_each_variant_fails_its_scenario
    assert_equal [[:room_short, { size: 2, room: 1 }]], violations(:room_from_head, "a1_takeover_larger")
    assert_equal [[:room_short, { size: 2, room: 1 }]], violations(:room_from_head, "wait_then_larger")
    assert_equal [[:ring_overflow, { ring: "P21P22M13", units: 4, markers: 1 }]],
                 violations(:space_at_registration, "a2_filled_before_register")
    assert_equal [[:overtaken_twice, { waiting: 3, slot: 1 }]], violations(:marker_kept, "stop_after_takeover")
    assert_equal [[:firing_miscounted, { slot: 1, owed: 2, count: 1 }], [:firing_miscounted, { slot: 1, owed: 3, count: 1 }]],
                 violations(:count_dropped, "merged_counts")
    assert_equal [[0, 1], [0, 2], [1, 2], [1, 3], [2, 3]].map { |held, counted| [:discard_miscounted, { held:, counted: }] },
                 violations(:dead_marker_counted, "end_discards")
    assert_equal [[:once_refired, { slot: 2, kind: :fire_append }]], violations(:once_stays, "once_twice")
    assert_equal [[:out_of_place, { taken: 2, waiting: 1 }]], violations(:events_first, "message_then_event")
    assert_equal [[:ring_overflow, { ring: "M11P22M13M24", units: 2, markers: 3 }]],
                 violations(:always_append, "ring_exactly_full")

    # Full sweeps slot 2's dead marker from the head: once for each
    # reservation and registration state the process may be in.
    swept = %w[0 2].product(%w[0000 1010], %w[0000 1020]).map do |rsv, r1, r2|
      [:refusal_changed_state, { kind: :send_full, from: "02-[M21P22]-#{rsv}-#{r1}-#{r2}-0", to: "02-[P22]-#{rsv}-#{r1}-#{r2}-0" }]
    end
    assert_equal swept.sort_by(&:to_s), violations(:full_sweeps, "full_refused").sort_by(&:to_s)

    # Every live state that holds a dead marker it can never remove: 96 of
    # them, each with a marker in its ring.
    undrained = violations(:logical_skip, "a4_dead_markers_ahead")
    assert_equal 96, undrained.size
    assert(undrained.all? { |label, b| label == :undrained && b[:state].include?("M") })
  end

  # spec/README.md: "A constraint that has never fired proves nothing."
  def test_every_constraint_fires_on_some_variant
    labels = File.read(SPEC).scan(/^forbid (\w+)/).flatten.map(&:to_sym)
    assert_equal 9, labels.size
    assert_equal labels.sort, FIRES.values.uniq.sort
  end
end
