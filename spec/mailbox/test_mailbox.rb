# frozen_string_literal: true

# The mailbox specification: the model has no findings on the exhaustive
# bounds and on every scenario, and each variant yields exactly the
# violations named for it.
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
  LIMITS = Strata::Limits.new(rows: 250_000, steps: 2_500_000)

  PROGRAMS = Hash.new do |programs, variant|
    files = variant == :design ? [SPEC] : [SPEC, File.join(DIR, "variant_#{variant}.dl")]
    programs[variant] = Strata.program(files: files)
  end

  # The database of a program (:design, or a variant's name) on the bounds,
  # with a scenario's script if one is named, and with more facts if given.
  # A database keeps its check, so the exhaustive check of the design runs
  # once for all the tests that read it.
  DATABASES = Hash.new do |databases, (variant, scenario, text)|
    cases = ["bounds", *scenario].map { File.join(DIR, "cases", "#{_1}.dl") }
    databases[[variant, scenario, text]] = PROGRAMS[variant].database(files: cases, text:)
  end

  def database(variant, scenario = nil, text: []) = DATABASES[[variant, scenario, text]]

  # The complete list of findings, each a violation, as [label, bindings].
  def violations(variant, scenario = nil)
    database(variant, scenario).check(limits: LIMITS).findings.map do |finding|
      assert_kind_of Strata::Violation, finding, finding.to_s
      [finding.label, finding.bindings]
    end
  end

  def model(scenario = nil, text: []) = database(:design, scenario, text:).check!(limits: LIMITS)

  # The bounds start the counter at 6 of 8. A scenario is small, so it can
  # start at every value of the counter and meet the wrap at every point.
  OTHER_STARTS = [1, 2, 3, 4, 5, 7, 8].map { "counter_start(n: #{_1})." }.freeze

  # ---- The design ----------------------------------------------------------

  def test_design_has_no_findings_on_the_exhaustive_bounds
    assert_equal [], database(:design).check(limits: LIMITS).findings.map(&:to_s)
  end

  def test_design_has_no_findings_on_any_scenario_from_any_start
    refute_empty SCENARIOS
    SCENARIOS.each do |scenario|
      database = database(:design, scenario, text: OTHER_STARTS)
      assert_equal [], database.check(limits: LIMITS).findings.map(&:to_s), scenario
    end
  end

  # The numbers the README quotes, and evidence that the exploration is not
  # vacuous: every kind of step occurs and every bound is reached.
  def test_exploration_covers_the_bounds
    model = model()
    states = model.rows(:st)

    assert_equal 2611, states.count
    assert_equal 20, states.count { _1.e == 1 }
    assert_equal 12_928, model.rows(:step).count
    assert_equal model.rows(:kind).map(&:name), model.rows(:step).map(&:kind).uniq.sort

    arrivals = model.fetch(:arrivals).n
    saturation = model.fetch(:saturation).n
    modulus = model.fetch(:modulus).n
    room = model.fetch(:room).n
    assert_equal arrivals, states.map(&:n).max
    assert_equal saturation, states.map(&:c1).max
    assert_equal saturation, states.map(&:c2).max
    # More firings merged than the count can hold.
    assert_equal arrivals, model.rows(:owed).map(&:k).max
    # The bounds on waiting and on draining are reached, so they are tight.
    assert_equal room - 1, model.rows(:waits).map(&:k).max
    assert_equal room, model.rows(:drains).map(&:k).max
    # The end discards a full ring and two pending registrations.
    assert_equal room, states.map(&:disc).max
    # Both registrations are released or cancelled in some live state.
    assert(states.any? { _1.e.zero? && _1.x1 == 1 && _1.x2 == 1 })
    # origin and missed take every value.
    assert_equal [0, 1, 2], states.map(&:lo).uniq.sort
    assert_equal saturation - 1, states.map(&:lm).max

    # The serial comparison is used across the wrap and at its limit: some
    # state holds a later item with a lower number than an earlier one, and
    # the widest span of numbers in a state is capacity + registrations,
    # which is half the modulus.
    pairs = model.rows(:numbered).group_by(&:id).values.flat_map do |items|
      items.combination(2).map do |earlier, later|
        [(later.seq - earlier.seq - 1) % modulus + 2, later.seq < earlier.seq]
      end
    end
    assert_equal room, pairs.map(&:first).max
    assert_equal modulus, 2 * room
    assert(pairs.any? { |span, wrapped| wrapped && span == room })
  end

  # ---- Ring plus pending bits cannot give arrival order ----------------------

  ORDERS = {
    "order_axyb" => %i[ring r1 r2 ring],
    "order_xaby" => %i[r1 ring ring r2],
    "order_aybx" => %i[ring r2 ring r1],
    "order_abxy" => %i[ring ring r1 r2]
  }.freeze

  # The state a scenario's arrivals lead to when nothing is received.
  def after_arrivals(model, state)
    loop do
      arrival = model.rows(:step, from: state).select { %i[send_ok fire merge].include?(_1.kind) }
      return state if arrival.empty?

      assert_equal 1, arrival.size
      state = arrival.first.to
    end
  end

  # The sources and stamps that repeated receive delivers from a state.
  def deliveries(model, state)
    taken = []
    while (step = model.find(:step, from: state, kind: :receive))
      taken << [step.src, step.stamp]
      state = step.to
    end
    taken
  end

  # Four arrival orders leave the same ring length and the same pending bits,
  # and the design delivers each in its own order, wherever the counter
  # stood at the start. A receive that sees only the ring and the bits sees
  # one state, so it can be right for one of them.
  def test_four_arrival_orders_look_alike_without_sequence_numbers
    views = ORDERS.flat_map do |scenario, expected|
      model = model(scenario, text: OTHER_STARTS)
      starts = model.rows(:start)
      assert_equal (1..model.fetch(:modulus).n).to_a, starts.map(&:seq)

      starts.map do |start|
        state = after_arrivals(model, start.id)
        row = model.fetch(:st, id: state)

        assert_equal expected.zip([1, 2, 3, 4]), deliveries(model, state), "#{scenario} from #{start.seq}"
        [row.hs.positive?, row.ts.positive?, row.c1.positive?, row.c2.positive?]
      end
    end

    assert_equal [[true, true, true, true]], views.uniq
    assert_equal ORDERS.size, ORDERS.values.uniq.size
  end

  # ---- The variants: exact findings on scenarios ---------------------------

  def overtaken(*pairs) = pairs.map { |delivered, waiting| [:arrival_order, { delivered:, waiting: }] }
  def spans(*triples) = triples.map { |earlier, later, span| [:span_exceeded, { earlier:, later:, span: }] }
  def starved(stamp, *passes) = passes.map { |passed| [:starved, { stamp:, passed:, bound: 4 }] }
  def oldest(kind, *pairs) = pairs.map { |was, now| [:oldest_changed, { kind:, was:, now: }] }

  # A step that should change nothing and does, from each of the four states
  # that differ in which registrations the process has cancelled: a
  # cancellation is never scripted, so every scenario has all four.
  def changed(kind, from, to)
    ["0000-0000", "0000-1000", "1000-0000", "1000-1000"].map do |registrations|
      [:no_effect_changed_state, { from: from.sub("*", registrations), kind:, to: to.sub("*", registrations) }]
    end
  end

  # Each delivery out of turn is also a change of the oldest item by a step
  # that is not the owner's: the send or the firing that put the wrong item
  # in front.
  def test_pending_bits_break_arrival_order
    assert_equal overtaken([4, 2], [4, 3]) + oldest(:send_ok, [2, 4], [3, 4]),
                 violations(:pending_bits, "order_axyb")
    assert_equal overtaken([2, 1], [3, 1]) + oldest(:send_ok, [1, 2], [1, 3]),
                 violations(:pending_bits, "order_xaby")
    assert_equal overtaken([3, 2], [4, 2]) + oldest(:fire, [2, 4]) + oldest(:send_ok, [2, 3]),
                 violations(:pending_bits, "order_aybx")
    # Draining the ring first is right for the one order that has the
    # messages first.
    assert_equal [], violations(:pending_bits, "order_abxy")
    assert_equal [], violations(:pending_bits, "stop_overtaken")
  end

  # The other half of "neither can starve the other": with the ring drained
  # first, a pending event (stamp 1) waits behind every message of a steady
  # stream: 5 of them, against a bound of fewer than 4. The numbers of the
  # messages move on from the event's own, past the span that capacity plus
  # registrations allows.
  def test_pending_bits_starve_an_event
    expected = overtaken([2, 1], [3, 1], [4, 1], [5, 1], [6, 1]) +
               spans([1, 5, 5], [1, 6, 6]) +
               starved(1, 4, 5) +
               oldest(:send_ok, [1, 2], [1, 3], [1, 4], [1, 5], [1, 6])
    assert_equal expected, violations(:pending_bits, "event_overtaken")
  end

  def test_events_first_break_arrival_order
    assert_equal overtaken([2, 1], [3, 1]) + oldest(:fire, [1, 2], [1, 3]),
                 violations(:events_first, "order_axyb")
    assert_equal overtaken([4, 2], [4, 3]) + oldest(:fire, [2, 4], [3, 4]),
                 violations(:events_first, "order_xaby")
    assert_equal overtaken([2, 1], [4, 1], [4, 2], [4, 3]) + oldest(:fire, [1, 2], [1, 4], [2, 4], [3, 4]),
                 violations(:events_first, "order_aybx")
    assert_equal overtaken([3, 1], [3, 2], [4, 1], [4, 2]) + oldest(:fire, [1, 3], [1, 4], [2, 3], [2, 4]),
                 violations(:events_first, "order_abxy")
    assert_equal [], violations(:events_first, "event_overtaken")
  end

  # The Stop message (stamp 1) is passed by every firing of r1 that the
  # script holds: by 5 of them, against a bound of fewer than 4. The last
  # firing spans 6 numbers with it when each firing was delivered before
  # the next, and 5 when two of them merged.
  def test_events_first_starve_a_stop_message
    expected = overtaken([2, 1], [3, 1], [4, 1], [5, 1], [6, 1]) +
               spans([1, 5, 5], [1, 6, 5], [1, 6, 6]) +
               starved(1, 4, 5) +
               oldest(:fire, [1, 2], [1, 3], [1, 4], [1, 5], [1, 6])
    assert_equal expected, violations(:events_first, "stop_overtaken")
  end

  # r1 fires, its delivery samples count 1, r1 fires again, the delivery
  # clears the count: one firing is owed and the registration is idle.
  def test_count_lost_loses_a_firing
    assert_equal [[:firing_miscounted, { reg: :r1, owed: 1, count: 0 }]], violations(:count_lost, "refire")
  end

  # The counter starts at 6 of 8. A and X take 7 and 8; Y, B and C take 1, 2
  # and 3. Compared as plain integers, Y (stamp 3) passes A and X, and B and
  # C (stamps 4 and 5) pass X, which waits through four deliveries.
  def test_seq_wraps_breaks_order_at_the_wrap
    expected = overtaken([3, 1], [3, 2], [4, 2], [5, 2]) +
               starved(2, 4) +
               oldest(:fire, [1, 3], [2, 3]) + oldest(:send_ok, [2, 4], [2, 5])
    assert_equal expected, violations(:seq_wraps, "four_waiting")
  end

  # The third send finds the ring [A B] full, returns Full and leaves [B C]:
  # the oldest item changed under the receiver, the step changed the state,
  # A (stamp 1) is in the ring 0 times, C (stamp 3) entered the ring without
  # a successful send, and from then on the count at the end is one short of
  # the messages sent and not delivered.
  def test_full_overwrites_loses_a_message
    expected = oldest(:send_full, [1, 2]) +
               changed(:send_full, "028-1728-*-00-0", "031-2831-*-00-0") + [
                 [:send_not_once, { stamp: 1, sent: 1, copies: 0 }],
                 [:send_not_once, { stamp: 3, sent: 0, copies: 1 }],
                 [:discard_miscounted, { held: 1, counted: 0 }],
                 [:discard_miscounted, { held: 2, counted: 1 }],
                 [:discard_miscounted, { held: 3, counted: 2 }]
               ]
    assert_equal expected, violations(:full_overwrites, "three_sends")
  end

  # A message and then a firing of r1. Ending with either or both waiting
  # counts nothing, and the pending r1 stays behind.
  def test_end_forgets_leaves_an_event_and_counts_nothing
    expected = [
      [:discard_miscounted, { held: 1, counted: 0 }],
      [:discard_miscounted, { held: 2, counted: 0 }],
      [:waiting_after_end, { src: :r1, stamp: 2 }]
    ]
    assert_equal expected, violations(:end_forgets, "end_pending")
  end

  # The same scenario. The message is counted and the pending r1 is not:
  # the count is one short when both wait, and when r1 waits alone.
  def test_end_uncounted_drops_a_pending_registration
    expected = [
      [:discard_miscounted, { held: 1, counted: 0 }],
      [:discard_miscounted, { held: 2, counted: 1 }]
    ]
    assert_equal expected, violations(:end_uncounted, "end_pending")
  end

  # The monitor fires, its message is delivered, and it fires again: the
  # second firing is taken in and delivered as a second message.
  def test_oneshot_refires_delivers_a_second_message
    expected = [
      [:closed_registration_active, { reg: :r2, by: :delivery, kind: :fire }],
      [:closed_registration_active, { reg: :r2, by: :delivery, kind: :receive }]
    ]
    assert_equal expected, violations(:oneshot_refires, "monitor_twice")
  end

  # r1 fires and is cancelled. Its count stays at 1 with no firing owed, the
  # end counts it as a discarded item, and a receive delivers it, after
  # which one firing more than was taken in has been handed over.
  def test_cancel_keeps_delivers_a_cancelled_firing
    expected = [
      [:firing_miscounted, { reg: :r1, owed: -1, count: 0 }],
      [:firing_miscounted, { reg: :r1, owed: 0, count: 1 }],
      [:closed_registration_active, { reg: :r1, by: :cancel, kind: :receive }],
      [:discard_miscounted, { held: 0, counted: 1 }]
    ]
    assert_equal expected, violations(:cancel_keeps, "fire_once")
  end

  # r1 fires and is received: origin is r1 and missed is 0. A receiveBy then
  # times out and origin reads as a peer.
  def test_timeout_clears_forgets_the_origin
    expected = [[:origin_or_missed_wrong, { origin: 0, missed: 0, last: :r1, last_missed: 0 }]] +
               changed(:timeout, "017-0000-*-10-0", "017-0000-*-00-0")
    assert_equal expected, violations(:timeout_clears, "fire_once")
  end

  # A message (stamp 1, number 7) that the process does not receive, while
  # it cancels and registers r1 again after each firing. The fourth firing
  # (stamp 5) takes number 3, half the modulus from 7: neither is the lower
  # and receive has nothing to take. The fifth (stamp 6) takes number 4,
  # which compares as earlier than 7, and is delivered ahead of the message.
  def test_reregister_outruns_the_counter
    undrained = %w[
      053-1700-0135-0000-00-0 053-1700-0135-1000-00-0
      063-1700-0136-0000-00-0 063-1700-0136-1000-00-0
      063-1700-0235-0000-00-0 063-1700-0235-1000-00-0
    ].map { [:undrained, { state: _1 }] }
    expected = overtaken([6, 1]) + spans([1, 5, 5], [1, 6, 5], [1, 6, 6]) + undrained + oldest(:fire, [1, 6])
    assert_equal expected, violations(:reregister, "stop_overtaken")
  end

  # ---- The variants: which constraints fire on the exhaustive bounds ---------

  FIRES = {
    pending_bits: %i[arrival_order oldest_changed span_exceeded starved],
    events_first: %i[arrival_order oldest_changed span_exceeded starved],
    count_lost: %i[firing_miscounted],
    seq_wraps: %i[arrival_order oldest_changed span_exceeded starved],
    full_overwrites: %i[discard_miscounted no_effect_changed_state oldest_changed send_not_once span_exceeded
                        undrained],
    end_forgets: %i[discard_miscounted waiting_after_end],
    end_uncounted: %i[discard_miscounted],
    oneshot_refires: %i[closed_registration_active],
    cancel_keeps: %i[closed_registration_active discard_miscounted firing_miscounted],
    timeout_clears: %i[no_effect_changed_state origin_or_missed_wrong],
    reregister: %i[span_exceeded undrained]
  }.freeze

  def test_each_variant_fires_its_constraints_and_no_other
    assert_equal VARIANTS, FIRES.keys.sort
    FIRES.each do |variant, labels|
      assert_equal labels, violations(variant).map(&:first).uniq.sort, variant
    end
  end

  # spec/README.md: "A constraint that has never fired proves nothing."
  def test_every_constraint_fires_on_some_variant
    labels = File.read(SPEC).scan(/^forbid (\w+)/).flatten.map(&:to_sym)

    assert_equal 12, labels.size
    assert_equal labels.sort, FIRES.values.flatten.uniq.sort
  end
end
