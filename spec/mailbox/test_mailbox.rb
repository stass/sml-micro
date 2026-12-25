# frozen_string_literal: true

# The mailbox specification: the model has no findings on the exhaustive
# bounds and on every scenario, the scenarios deliver what the design says
# they deliver, and each variant yields exactly the violations named for it
# on the scenario paired with it.
#
#   ruby -I tools/strata/lib spec/mailbox/test_mailbox.rb

require "minitest/autorun"
require "strata"

class TestMailbox < Minitest::Test
  DIR = __dir__
  SPEC = File.join(DIR, "mailbox.dl")
  MONITOR = File.join(DIR, "monitor.dl")
  SCENARIOS = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }.sort - ["bounds"]
  VARIANTS = Dir[File.join(DIR, "variant_*.dl")].map { File.basename(_1, ".dl").delete_prefix("variant_").to_sym }.sort

  # Far below Strata's defaults (2,097,152 rows and 100,000,000 steps), so a
  # change that makes the state space blow up fails here and not after minutes.
  LIMITS = Strata::Limits.new(rows: 1_500_000, steps: 60_000_000)

  PROGRAMS = Hash.new do |programs, variant|
    files = [SPEC, MONITOR]
    files << File.join(DIR, "variant_#{variant}.dl") unless variant == :design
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

  START = "00-[]-00-0000-000000-00-0"
  MSTART = "010-00"

  # The size of the exhaustive exploration: the ring's and the monitor's.
  STATES = 5946
  STEPS = 48_022
  MSTATES = 34
  MSTEPS = 63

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

  # The same for the monitor: a move is a kind, or [:end, code] for an end.
  def mwalk(model, *moves)
    state = MSTART
    moves.map do |kind, code|
      steps = model.rows(:mstep, from: state, kind:)
      steps = steps.select { model.fetch(:mst, id: _1.to).x == code } if code
      assert_equal 1, steps.size, "#{kind} #{code} from #{state}"
      state = steps.first.to
      steps.first
    end
  end

  # What Reply.send with address q returns from a state, for each size:
  # the step kind, or :accepted.
  def replies(model, state, q)
    model.rows(:step, from: state).select { _1.addr == q && _1.kind.to_s.start_with?("reply_") }
         .to_h { [_1.size, _1.kind == :reply_ok ? :accepted : _1.kind] }
  end

  # What a send of a value with sound checks returns from a state, by sender
  # and size: the step kind of the decision for that state's receiver and
  # room.
  def sends(model, state, sender, check: nil)
    live = model.fetch(:receiver, e: model.fetch(:st, id: state).e).live
    fits = model.rows(:fits, id: state).to_h { [_1.z, _1.ok] }
    (1..3).to_h do |size|
      place = check || (size + 1)
      [size, model.fetch(:outcome, live:, sender:, size:, check: place, fits: fits.fetch(size, 0)).kind]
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

  # The numbers of the exploration, and evidence that the exploration is not
  # vacuous: every kind of step occurs and every bound is reached.
  def test_exploration_covers_the_bounds
    model = model()
    states = model.rows(:st)
    steps = model.rows(:step)

    assert_equal [STATES, STEPS, MSTATES, MSTEPS], [states.count, steps.count, model.rows(:mst).count, model.rows(:mstep).count]
    # A replier's fault is in the table of outcomes alone: it touches no state of the owner.
    assert_equal model.rows(:kind).map(&:name).sort - [:reply_fault], steps.map(&:kind).uniq.sort
    assert_equal model.rows(:m_kind).map(&:name).sort, model.rows(:mstep).map(&:kind).uniq.sort
    assert_equal model.fetch(:arrivals).n, states.map(&:n).max
    # Every arrival a firing of slot 1, merged up to the saturation.
    assert_equal model.fetch(:arrivals).n, model.rows(:owed).map(&:k).max
    assert_equal model.fetch(:saturation).n, steps.select { _1.kind == :receive }.map(&:count).max
    # The ring is exactly full: the message area and both markers.
    assert_equal 4, model.rows(:units).map { |u| u.u + model.rows(:rec, id: u.id).count { _1.kind == "M" } }.max
    # A dead marker is taken over at the head and behind a message, by a
    # firing and by a reply.
    reuses = steps.select { _1.kind == :fire_reuse }.map { model.fetch(:st, id: _1.from).ring }
    assert(reuses.any? { _1.start_with?("M") && _1.include?("P") })
    assert(reuses.any? { _1.start_with?("P") && _1.include?("M") })
    assert(steps.any? { _1.kind == :reply_ok && model.fetch(:st, id: _1.from).ring.include?("M2") })
    # A message is passed once by a takeover; the cleanup discards three.
    assert_equal 1, model.rows(:passes).map(&:k).max
    assert_equal 3, states.map(&:disc).max
    # A timeout closes a waiting target; the serial is exhausted and its slot
    # retired (the scenario kept_address shows a restarted incarnation
    # issuing the next serial).
    assert(steps.any? { _1.kind == :timeout && _1.src == 2 })
    assert(states.any? { _1.e == 2 && _1.ret == 1 })
  end

  # With a dead marker removed when it reaches the head, no arrival changes a
  # live head; the one arrival that changes what the head delivers is a firing
  # that takes over a dead marker at the head.
  def test_no_arrival_changes_a_live_head
    model = model()
    arrivals = model.rows(:step).select { %i[send_ok fire_append fire_reuse merge reply_ok].include?(_1.kind) }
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

  # Counts: one firing hands over 1 (missed 0), two hand over 2, three hand
  # over 3 (missed 2), four saturate at 3.
  def test_merged_firings_are_counted_and_saturate
    model = model("merged_counts")
    counts = (1..4).map do |firings|
      moves = [[:register, 1], [:fire_append, 1]] + [[:merge, 1]] * (firings - 1) + [[:reserve, 0], [:receive, 1]]
      walk(model, *moves).last.count
    end
    assert_equal [1, 2, 3, 3], counts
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

  # Two messages, each delivered once, in order.
  def test_messages_are_delivered_once_in_order
    taken = walk(model("messages_in_order"),
                 [:send_ok, 0], [:send_ok, 0], [:reserve, 0], [:receive, 0], [:reserve, 0], [:receive, 0])
    assert_equal [1, 2], taken.select { _1.kind == :receive }.map(&:stamp)
    assert(taken.last.to.include?("-[]-"))
  end

  # A marker in a ring with no message leaves the largest message room.
  def test_largest_message_fits_beside_a_marker
    model = model("largest_into_empty_area")
    assert(model.rows(:step, kind: :send_ok, size: 2).any? { model.fetch(:st, id: _1.from).ring == "M11" })
  end

  # The outcomes of a send, in their order, for a live receiver with an
  # empty and with a full message area, and for an absent one that left a
  # full ring behind. Every refusal is a step that changes nothing.
  def test_send_outcomes_come_in_one_order
    model = model("send_refusals")
    full = walk(model, [:send_ok, 0]).last.to
    ended = walk(model, [:send_ok, 0], [:detach, 0]).last.to
    cleaned = walk(model, [:send_ok, 0], [:detach, 0], [:cleanup, 0]).last.to
    assert_equal "P21", model.fetch(:st, id: ended).ring
    accepted = { 1 => :send_ok, 2 => :send_ok, 3 => :send_too_large }
    assert_equal accepted, sends(model, START, :inside)
    # Above the limit to a full ring is TooLarge; within it, Full.
    assert_equal({ 1 => :send_full, 2 => :send_full, 3 => :send_too_large }, sends(model, full, :inside))
    closed = { 1 => :send_closed, 2 => :send_closed, 3 => :send_closed }
    [ended, cleaned].each do |state|
      assert_equal [closed] * 3, %i[inside route_below route_above].map { sends(model, state, _1) }
      assert_equal closed, sends(model, state, :inside, check: 0)
    end
    refusals = model.rows(:step).select { model.fetch(:kind, name: _1.kind).refused == 1 && _1.kind.to_s.start_with?("send_") }
    assert_equal %i[send_closed send_fault send_full send_too_large], refusals.map(&:kind).uniq.sort
    assert(refusals.all? { _1.from == _1.to })
  end

  # A send on a route is held to the smaller of the two limits: the
  # sender's own below the receiver's, the receiver's below the sender's.
  def test_send_is_held_to_the_smaller_limit
    model = model("send_refusals")
    assert_equal({ 1 => :send_ok, 2 => :send_too_large, 3 => :send_too_large }, sends(model, START, :route_below))
    assert_equal({ 1 => :send_ok, 2 => :send_ok, 3 => :send_too_large }, sends(model, START, :route_above))
  end

  # The place of a fault: the step's descriptor (0) ahead of any size, a
  # failed check within the limit ahead of TooLarge, and one beyond the
  # limit never read.
  def test_send_faults_only_for_what_the_walk_reads
    model = model("send_refusals")
    assert_equal [:send_fault] * 3, sends(model, START, :inside, check: 0).values
    oversized = ->(sender) { (0..4).map { model.fetch(:outcome, live: 1, sender:, size: 3, check: _1, fits: 0).kind } }
    assert_equal %i[send_fault send_fault send_fault send_too_large send_too_large], oversized.(:inside)
    assert_equal %i[send_fault send_fault send_too_large send_too_large send_too_large], oversized.(:route_below)
  end

  # Every attempt has one outcome, whatever the sender, the value, its
  # checks, the receiver and the room, and pays for each unit that its walk
  # reached, and for its first step where it reached none.
  def test_every_send_is_decided_and_priced
    model = model("send_refusals")
    assert_equal model.rows(:offered).count, model.rows(:outcome).count
    assert_equal model.rows(:sender).count * (3 + 4 + 5) * 4, model.rows(:outcome).count
    # Those the sender and the receiver have, the smaller of the two.
    limits = { inside: 2, route_above: 2, route_below: 1 }
    wrong = model.rows(:charged).reject { _1.steps == (_1.live.zero? ? 1 : [1, [_1.size, limits.fetch(_1.sender), _1.check].min].max) }
    assert_equal model.rows(:offered).count, model.rows(:charged).count
    assert_equal [], wrong
  end

  # A monitor's firing takes over a canceled registration's marker ahead of
  # the reply its server sent before it ended. The client keeps its target
  # and receives with a deadline already due: the reply is delivered, and no
  # step reports a timeout while the reply is accepted.
  OVERTAKEN = [[:register, 1], [:fire_append, 1], [:cancel, 1], [:expect, 2], [:register, 1],
               [:reply_ok, 2], [:fire_reuse, 1], [:reserve, 0], [:receive, 1]].freeze

  def test_monitor_can_overtake_an_accepted_reply
    model = model("monitor_overtakes_reply")
    taken = walk(model, *OVERTAKEN, [:reserve_by, 0], [:receive, 2])
    assert_equal "M11M22", model.fetch(:st, id: taken[6].to).ring
    assert_equal [[1, 3, 1], [2, 2, 2]],
                 taken.select { _1.kind == :receive }.map { [_1.src, _1.stamp, _1.entry] }
    named = taken[9].to
    assert_empty model.rows(:step, from: named, kind: :timeout).to_a
    accepted = model.rows(:st).select { _1.v2 == 2 && _1.k2 == 1 }.map(&:id).to_set
    refute_empty accepted
    assert_empty model.rows(:step, kind: :timeout).select { accepted.include?(_1.from) }
    # With no reply accepted the same receive returns NONE and closes the
    # target.
    unanswered = walk(model, [:expect, 2], [:reserve_by, 0], [:timeout, 2])
    assert_equal 0, model.fetch(:st, id: unanswered.last.to).v2
    # Canceling the target at the monitor discards the accepted reply.
    canceled = walk(model, *OVERTAKEN, [:cancel, 2]).last
    assert_equal 1, canceled.count
  end

  # A reply is delivered once and releases its slot; a second reply, while
  # the first is pending and after its delivery, is refused with Closed.
  def test_reply_is_delivered_once
    model = model("reply_once")
    taken = walk(model, [:expect, 2], [:reply_ok, 2], [:reserve, 0], [:receive, 2])
    assert_equal [1, 1, 1], [taken.last.addr, taken.last.size, taken.last.count]
    assert_equal 0, model.fetch(:st, id: taken.last.to).v2
    closed = { 1 => :reply_closed, 2 => :reply_closed, 3 => :reply_too_large }
    assert_equal [closed, closed], [taken[1].to, taken.last.to].map { replies(model, _1, 1) }
  end

  # A full message area does not refuse a reply: it goes into the marker
  # space its target's slot holds.
  def test_reply_into_full_ring_succeeds
    taken = walk(model("reply_into_full_ring"), [:send_ok, 0], [:expect, 2], [:reply_ok, 2])
    assert_equal "P21M22", model("reply_into_full_ring").fetch(:st, id: taken.last.to).ring
  end

  # What decides a reply: a wrong descriptor (place 0) or a check that fails
  # within the limit of two units, then the size, then the target.
  def test_reply_outcomes
    table = model("reply_refusals").rows(:reply_outcome).to_h { [[_1.waits, _1.size, _1.check], _1.kind] }
    sizes = { 1 => 2, 2 => 3, 3 => 4 }
    expected = [0, 1].product(sizes.keys).flat_map do |waits, size|
      (0..sizes.fetch(size)).map do |check|
        kind = if check <= [size, 2].min then :reply_fault
               elsif size > 2 then :reply_too_large
               else waits == 1 ? :reply_ok : :reply_closed
               end
        [[waits, size, check], kind]
      end
    end
    assert_equal expected.to_h, table
  end

  # The refusals of Reply.send, in their order: TooLarge for an oversized
  # reply whatever the target's state, Closed for any other reply to a
  # target that is not waiting, each writing nothing.
  def test_reply_refusals_come_in_one_order
    model = model("reply_refusals")
    waiting = walk(model, [:expect, 2]).last.to
    assert_equal({ 1 => :accepted, 3 => :reply_too_large }, replies(model, waiting, 1))
    closed = { 1 => :reply_closed, 2 => :reply_closed, 3 => :reply_too_large }
    {
      canceled: [[:expect, 2], [:cancel, 2]],
      timed_out: [[:expect, 2], [:reserve_by, 0], [:timeout, 2]],
      answered: [[:expect, 2], [:reply_ok, 2]],
      delivered: [[:expect, 2], [:reply_ok, 2], [:reserve, 0], [:receive, 2]],
      owner_ended: [[:expect, 2], [:detach, 0]],
      restarted: [[:expect, 2], [:detach, 0], [:cleanup, 0], [:restart, 0]],
      later_target: [[:expect, 2], [:cancel, 2], [:expect, 2]],
      other_kind: [[:expect, 2], [:cancel, 2], [:register, 2]]
    }.each do |name, moves|
      state = walk(model, *moves).last.to
      assert_equal closed, replies(model, state, 1), name
    end
  end

  # A cancellation discards the first target's pending reply; a second
  # target in the same slot is answered while the first's marker waits
  # behind a message and the message area is full: the reply takes over the
  # marker, and the cleanup counts the pending reply once and a dead marker
  # or a waiting target not at all.
  def test_second_target_reuses_the_marker
    model = model("second_target")
    base = [[:register, 1], [:send_ok, 0], [:expect, 2], [:reply_ok, 2], [:send_ok, 0], [:fire_append, 1],
            [:cancel, 2], [:expect, 2]]
    opened = walk(model, *base).last.to
    answered = walk(model, *base, [:reply_ok, 2]).last.to
    assert_equal %w[P11M22P13M14 P11M22P13M14], [opened, answered].map { model.fetch(:st, id: _1).ring }
    taken = walk(model, *base, [:reply_ok, 2], [:reserve, 0], [:receive, 0], [:reserve, 0], [:receive, 2],
                 [:reserve, 0], [:receive, 0], [:reserve, 0], [:receive, 1])
    assert_equal [[0, 1], [2, 5], [0, 3], [1, 4]], taken.select { _1.kind == :receive }.map { [_1.src, _1.stamp] }
    discards = [base, base + [[:reply_ok, 2]]].map do |moves|
      model.fetch(:st, id: walk(model, *moves, [:detach, 0], [:cleanup, 0]).last.to).disc
    end
    assert_equal [3, 4], discards
  end

  # An address kept while the serial of two values is exhausted: the third
  # Reply.expect faults, the slot is retired and never restarts, and the
  # kept address is refused. An address kept across a restart is refused
  # when the next incarnation opens a target in the same registration slot.
  def test_kept_address_never_reaches_a_later_target
    model = model("kept_address")
    exhausted = walk(model, [:expect, 2], [:cancel, 2], [:expect, 2], [:cancel, 2], [:expect_quota, 2], [:cleanup, 0])
    assert_equal [1, 2], [model.fetch(:st, id: exhausted[4].to).ret, model.fetch(:st, id: exhausted.last.to).e]
    assert_empty model.rows(:step, from: exhausted.last.to, kind: :restart).to_a
    assert_equal :reply_closed, replies(model, exhausted.last.to, 1)[1]
    restarted = walk(model, [:expect, 2], [:detach, 0], [:cleanup, 0], [:restart, 0], [:expect, 2])
    assert_equal 2, restarted.last.addr
    assert_equal [:reply_closed, :accepted], [1, 2].map { replies(model, restarted.last.to, _1)[1] }
  end

  # A receive with a deadline naming the target either delivers the reply or
  # times out, closing the target, after which the reply is refused.
  def test_timeout_closes_its_target_in_the_same_step
    model = model("reply_or_timeout")
    timed_out = walk(model, [:expect, 2], [:reserve_by, 0], [:timeout, 2])
    assert_equal [1, 0], [timed_out.last.addr, model.fetch(:st, id: timed_out.last.to).v2]
    assert_equal :reply_closed, replies(model, timed_out.last.to, 1)[1]
    answered = walk(model, [:expect, 2], [:reserve_by, 0], [:reply_ok, 2], [:receive, 2])
    assert_equal [1, 1], [answered.last.addr, answered.last.size]
    assert_empty model.rows(:step, from: answered[2].to, kind: :timeout).to_a
  end

  # ---- Monitors ---------------------------------------------------------------

  # A monitor delivers how its incarnation ended: a return, a fault,
  # AlreadyEnded when made after the detachment (before or after the
  # cleanup, which then fires nothing more), and the end it fired with when
  # the watched slot restarted before the delivery.
  def test_monitor_delivers_the_end_kind
    model = model()
    ended = ->(*moves) { mwalk(model, *moves).last.ended }
    assert_equal 1, ended.([:monitor], [:end, 1], [:cleanup], [:receive])
    assert_equal 2, ended.([:monitor], [:end, 2], [:cleanup], [:receive])
    assert_equal 3, ended.([:end, 2], [:cleanup], [:monitor], [:receive])
    early = mwalk(model, [:end, 2], [:monitor], [:cleanup])
    assert_equal [2, 3], [model.fetch(:mst, id: early.last.to).m, model.fetch(:mst, id: early.last.to).d]
    assert_equal 3, ended.([:end, 2], [:monitor], [:cleanup], [:receive])
    assert_equal 1, ended.([:monitor], [:end, 1], [:cleanup], [:restart], [:receive])
  end

  # A monitor fires in the step that produces its firing: the registering
  # step for AlreadyEnded, the watched incarnation's cleanup for an end.
  def test_monitor_fires_only_at_registration_or_cleanup
    model = model()
    firings = model.rows(:mstep).select { model.fetch(:mst, id: _1.from).m != 2 && model.fetch(:mst, id: _1.to).m == 2 }
    assert_equal %i[cleanup monitor], firings.map(&:kind).uniq.sort
  end

  # ---- The variants: exact findings on their scenarios ---------------------

  # Each variant, the scenarios it is paired with, and its complete findings
  # there: a list, or [label, count] with a property every finding has.
  def expected_findings
    # A reply accepted by a target its address no longer names: a waiting
    # one (slot 2 registered, a reply target, its serial the address's) or a
    # pending one.
    waiting = ->(b) { b[:from].include?("-10001#{b[:addr]}-") }
    pending = ->(b) { b[:from].match?(/-2\d\d\d1#{b[:addr]}-/) }
    {
      room_from_head: { "a1_takeover_larger" => [[:room_short, { size: 2, room: 1 }]],
                        "wait_then_larger" => [[:room_short, { size: 2, room: 1 }]] },
      space_at_registration: { "a2_filled_before_register" => [[:ring_overflow, { ring: "P21P22M13", units: 4, markers: 1 }]] },
      marker_kept: { "stop_after_takeover" => [[:overtaken_twice, { waiting: 3, slot: 1 }]] },
      count_dropped: { "merged_counts" => [2, 3, 4].map { [:firing_miscounted, { slot: 1, owed: _1, count: 1 }] } },
      dead_marker_counted: { "end_discards" => [[0, 1], [0, 2], [1, 2], [1, 3], [2, 3]].map { |held, counted| [:discard_miscounted, { held:, counted: }] } },
      once_stays: { "once_twice" => [[:once_refired, { slot: 2, kind: :fire_append }]] },
      events_first: { "message_then_event" => [[:out_of_place, { taken: 2, waiting: 1 }]] },
      always_append: { "ring_exactly_full" => [[:ring_overflow, { ring: "M11P22M13M24", units: 2, markers: 3 }]],
                       "second_target" => [[:ring_overflow, { ring: "P11M22P13M14M25", units: 2, markers: 3 }]] },
      # The canceled registration's marker, the ring's first record.
      firing_moves_marker: { "monitor_overtakes_reply" => [:record_removed_by_arrival, 9, ->(b) { b[:entry] == 1 }] },
      # Full sweeps slot 2's dead marker from the head, in every owner state.
      full_sweeps: { "full_refused" => [:refusal_changed_state, 26, ->(b) { b[:from].start_with?("02-[M21P22]-") && b[:to] == b[:from].sub("[M21P22]", "[P22]") }] },
      # Every live state that holds a dead marker it can never remove.
      logical_skip: { "a4_dead_markers_ahead" => [:undrained, 306, ->(b) { b[:state].include?("M") }] },
      reply_merges: { "reply_once" => [:reply_not_waiting, 6, pending] },
      cancel_keeps_target: { "reply_refusals" => [:reply_not_waiting, 12, waiting] },
      # Slot 2 holds an event registration, which has no serial.
      any_kind_accepts: { "reply_refusals" => [:reply_not_waiting, 22, ->(b) { b[:from].include?("-102000-") }] },
      target_checked_first: { "reply_refusals" => [1, 2].map { [:reply_refused_wrongly, { kind: :reply_closed, addr: _1, size: 3 }] } },
      # A value above the limit is Full, to a live receiver without room.
      send_space_first: { "send_refusals" => [:send_decided_wrongly, 9, ->(b) { b[:kind] == :send_full && b[:live] == 1 }] },
      # An absent receiver's sender faults or gets TooLarge.
      send_size_first: { "send_refusals" => [:send_decided_wrongly, 31, ->(b) { b[:live].zero? }] },
      send_receiver_limit: {
        "send_refusals" => [[:send_fault, 2, 2], [:send_fault, 3, 2], [:send_full, 2, 3], [:send_ok, 2, 3]].map do |kind, size, check|
          [:send_decided_wrongly, { kind:, live: 1, sender: :route_below, size:, check: }]
        end
      },
      send_walks_whole: {
        "send_refusals" => [[:inside, 3, 3], [:route_above, 3, 3], [:route_below, 2, 2], [:route_below, 3, 2], [:route_below, 3, 3]].map do |sender, size, check|
          [:send_decided_wrongly, { kind: :send_fault, live: 1, sender:, size:, check: }]
        end
      },
      refusals_free: { "send_refusals" => model("send_refusals").rows(:outcome).reject { _1.kind == :send_ok }.map { [:send_unpriced, { y: _1.live, a: _1.sender, z: _1.size, c: _1.check, f: _1.fits, v: _1.kind }] } },
      reply_charged_to_area: { "reply_into_full_ring" => [1, 2].map { [:reply_refused_wrongly, { kind: :reply_full, addr: 1, size: _1 }] } },
      serial_wraps: { "kept_address" => [:reply_not_waiting, 16, waiting] },
      serial_per_incarnation: { "kept_address" => [:reply_not_waiting, 14, waiting] },
      exhaustion_not_retired: { "kept_address" => %w[20 21].map { [:retired_restarted, { from: "#{_1}-[]-00-0000-000000-20-0" }] } },
      timeout_two_steps: { "reply_or_timeout" => [:reply_not_waiting, 6, waiting] },
      fits_counts_markers: { "largest_into_empty_area" => [:empty_area_refuses, 39, ->(b) { b[:size] == 2 && b[:from].include?("[M1") }] },
      wrong_record_removed: { "messages_in_order" => [:message_unaccounted, 114, ->(b) { [[1, 1], [2, 0]].include?([b[:stamp], b[:copies]]) }] },
      kind_read_at_delivery: { "monitor_only" => [[1, 0], [1, 2], [2, 0], [2, 1]].map { |owed, ended| [:end_kind_wrong, { owed:, ended: }] } },
      cleanup_refires: { "monitor_only" => [[3, 1], [3, 2]].map { |owed, ended| [:end_kind_wrong, { owed:, ended: }] } },
      late_monitor_waits: { "monitor_only" => %w[020 121 122 211 212 221 222].map { [:monitor_never_fires, { state: "#{_1}-10" }] } }
    }
  end

  def test_each_variant_fires_its_constraint_alone_on_its_scenarios
    assert_equal VARIANTS, expected_findings.keys.sort
    expected_findings.each do |variant, scenarios|
      scenarios.each do |scenario, expected|
        found = violations(variant, scenario)
        if expected.first.is_a?(Symbol)
          label, count, property = expected
          assert_equal [label], found.map(&:first).uniq, "#{variant} #{scenario}"
          assert_equal count, found.size, "#{variant} #{scenario}"
          assert(found.all? { property.(_2) }, "#{variant} #{scenario}")
        else
          assert_equal expected.sort_by(&:to_s), found.sort_by(&:to_s), "#{variant} #{scenario}"
        end
      end
    end
  end

  # A constraint that has never fired proves nothing.
  def test_every_constraint_fires_on_some_variant
    labels = [SPEC, MONITOR].flat_map { File.read(_1).scan(/^forbid (\w+)/).flatten }.map(&:to_sym)
    assert_equal 19, labels.size
    fired = expected_findings.values.flat_map(&:values).flat_map { _1.first.is_a?(Symbol) ? [_1.first] : _1.map(&:first) }
    assert_equal labels.sort, fired.uniq.sort
  end
end

# The tables of a registration's time and tokens (timer.dl).
class TestTimer < Minitest::Test
  DIR = __dir__
  CASES = File.join(DIR, "timer_cases.dl")
  END_OF_TIME = 2**62 - 1

  def program(*variant) = Strata.program(files: [File.join(DIR, "timer.dl"), *variant])
  def model = @@model ||= program.database(files: [CASES]).check!
  def table(name, *key, value) = model.rows(name).to_h { |row| [row.to_h.values_at(*key), row.to_h.fetch(value)] }

  # A duration rounds up, reads any 64 bits unsigned and saturates; a period
  # differs from it only where it would be zero.
  def test_ticks
    ticks = table(:ticks, :us, :hz, :ticks)
    assert_equal({ [0, 1000] => 0, [1, 1000] => 1, [1500, 1000] => 2, [1_000_000, 1000] => 1000,
                   [1001, 32_768] => 33, [999_999, 32_768] => 32_768, [1, 10**9] => 1000,
                   [10**9, 10**9] => 10**12, [250_000, 10**6] => 250_000,
                   [4_611_686_018_427_388, 10**9] => END_OF_TIME,
                   [2**64 - 1, 1000] => 18_446_744_073_709_552, [2**64 - 1, 10**9] => END_OF_TIME }, ticks)
    assert_equal ticks.merge([0, 1000] => 1), table(:period, :us, :hz, :ticks)
    instants = table(:instant, :clock, :us, :hz, :at)
    assert_equal [0, 7, END_OF_TIME], [0, 7, END_OF_TIME].map { instants.fetch([_1, 0, 1000]) }
    assert_equal END_OF_TIME, instants.fetch([END_OF_TIME - 1, 1500, 1000])
    first = table(:first_due, :clock, :us, :hz, :at)
    assert_equal [8, 9, END_OF_TIME], [[7, 0], [7, 1500], [END_OF_TIME - 1, 0]].map { |clock, us| first.fetch([clock, us, 1000]) }
  end

  def test_late_timers
    late = model.rows(:late).to_h { [[_1.clock, _1.due, _1.period], [_1.count, _1.next]] }
    assert_equal [1, 6], late.fetch([3, 3, 3])
    assert_equal [3, 12], late.fetch([9, 3, 3])
    assert_equal [1000, 5_005_000], late.fetch([5_000_500, 5000, 5000])
    assert_equal [1, END_OF_TIME], late.fetch([END_OF_TIME - 1, END_OF_TIME - 2, 5])
    missed = table(:pending, :held, :more, :missed)
    assert_equal [0, 2, 2**31 - 1, 2**31 - 1], [[0, 1], [1, 2], [2**31, 1], [0, 5_000_000_001]].map { missed.fetch(_1) }
  end

  # Whatever stands in the ring is taken; an empty ring waits up to the tick
  # before the deadline, and never past the end of the engine's time.
  def test_receives
    does = table(:receive_by, :head, :clock, :deadline, :does)
    assert_equal %i[waits waits times_out times_out], [0, 4, 5, 6].map { does.fetch([0, _1, 5]) }
    assert_equal %i[takes], [0, 4, 5, 6].map { does.fetch([1, _1, 5]) }.uniq
    assert_equal :waits, does.fetch([0, 5, 2**64 - 1])
  end

  # Every slot has a token for each generation but zero, and no two share one.
  def test_tokens
    { 1 => 1, 3 => 4, 4 => 4, 65_535 => 65_536 }.each { |slots, stride| assert_equal stride, model.fetch(:stride, slots:).stride }
    [1, 3, 4].each do |slots|
      stride = model.fetch(:stride, slots:).stride
      issued = model.rows(:issued, slots:).map(&:token)
      assert_equal (stride...32).select { _1 % stride < slots }, issued.sort
    end
    following = table(:next_token, :slots, :bits, :token, :next)
    assert_equal [6, 10, 6], [2, 6, 2**32 - 2].map { following.fetch([3, 32, _1]) }
    assert_equal 1, following.fetch([1, 32, 2**32 - 1])
    assert_equal 2 * 65_536 - 2, following.fetch([65_535, 32, 65_534])
    assert_equal [3, 1], model.fetch(:word_reads, slots: 3, word: 7).then { [_1.slot, _1.generation] }
  end

  # Each variant's labels, and every constraint fired by one of them.
  def test_each_variant_fires_its_constraints_alone
    expected = {
      from_service: %i[due_off_phase firing_lost_or_doubled], one_firing: %i[due_not_later firing_lost_or_doubled],
      count_dropped: %i[firing_lost_or_doubled], rounds_down: %i[duration_early], rounds_twice: %i[duration_late],
      period_zero: %i[first_due_not_later period_of_no_tick], count_unbounded: %i[missed_past_int], deadline_first: %i[record_left_behind], tick_early: %i[timed_out_early],
      waits_at_deadline: %i[waits_at_deadline], generation_zero: %i[token_names_nothing],
      stride_of_slots: %i[token_of_other_slot]
    }
    variants = Dir[File.join(DIR, "timer_variant_*.dl")].to_h { [File.basename(_1, ".dl").delete_prefix("timer_variant_").to_sym, _1] }
    assert_equal expected.keys.sort, variants.keys.sort
    variants.each do |name, file|
      findings = program(file).database(files: [CASES]).check.findings
      assert_equal [Strata::Violation], findings.map(&:class).uniq, name
      assert_equal expected.fetch(name), findings.map(&:label).uniq.sort, name
    end
    labels = File.read(File.join(DIR, "timer.dl")).scan(/^forbid (\w+)/).flatten.map(&:to_sym)
    assert_equal labels.uniq.sort, expected.values.flatten.uniq.sort
  end
end

# Sends and a receive that take several steps (walk.dl).
class TestWalk < Minitest::Test
  DIR = __dir__

  def program(*variant) = Strata.program(files: [File.join(DIR, "walk.dl"), *variant])
  def model = @@model ||= program.database.check!

  # The state that the steps lead to from the start of an area and two values,
  # each step a sender's number or a kind of the process's; and the last's kind.
  def walk(start, *moves)
    moves.reduce(["#{start}-11-00-000", nil]) do |(state, _), move|
      key = move.is_a?(Integer) ? { by: move } : { by: 0, kind: move }
      model.fetch(:step, from: state, **key).then { [_1.to, _1.kind] }
    end
  end

  def test_exploration_covers_the_steps
    assert_equal model.rows(:kind).map(&:name).sort, model.rows(:step).map(&:kind).uniq.sort
    assert_equal 8, model.rows(:start).size
  end

  # The one that commits first is ahead, whichever began first, and the other
  # finds the ring as it is then.
  def test_two_senders
    assert_equal ["200-11-22-210", :sent], walk("200", 1, 2, 2, 1)
    assert_equal ["100-11-22-200", :full], walk("100", 1, 2, 2, 1)
    assert_equal ["100-11-22-100", :sent], walk("100", 2, 2, 1, :begin, :take, 1)
  end

  # An address answers Closed for good, a service reaches the incarnation that
  # is live at the commit; a bad value is not read for an absent process.
  def test_the_receiver_ends_during_a_walk
    assert_equal :closed, walk("210", 1, :end, 1).last
    assert_equal :closed, walk("210", 1, :end, :restart, 1).last
    assert_equal :fault, walk("210", 1, 1).last
    assert_equal ["200-12-02-200", :sent], walk("200", 2, :end, :restart, 2)
  end

  # Another sender commits behind the record that is being unpacked.
  def test_a_send_during_a_receive
    assert_equal ["200-11-22-121", :sent], walk("200", 1, 1, :begin, 2, 2)
    assert_equal ["200-11-22-200", :take], walk("200", 1, 1, :begin, 2, 2, :take)
  end

  def test_each_variant_fires_its_constraints_alone
    expected = {
      found_once: %i[absent_not_closed record_reached_another], room_reserved: %i[full_with_room],
      room_untested: %i[area_overflows],
      published_first: %i[area_overflows record_before_whole sent_not_in_ring], removed_first: %i[record_given_up]
    }
    variants = Dir[File.join(DIR, "walk_variant_*.dl")].to_h { [File.basename(_1, ".dl").delete_prefix("walk_variant_").to_sym, _1] }
    assert_equal expected.keys.sort, variants.keys.sort
    variants.each do |name, file|
      findings = program(file).database.check.findings
      assert_equal [Strata::Violation], findings.map(&:class).uniq, name
      assert_equal expected.fetch(name), findings.map(&:label).uniq.sort, name
    end
    labels = File.read(File.join(DIR, "walk.dl")).scan(/^forbid (\w+)/).flatten.map(&:to_sym)
    assert_equal labels.uniq.sort, expected.values.flatten.uniq.sort
  end
end

# The cleanup of an ended process in its steps (cleanup.dl).
class TestCleanup < Minitest::Test
  DIR = __dir__
  EXPECTED = {
    begins_early: %i[heap_survives message_reaches_the_next registration_survives],
    ending_takes_answers: %i[discard_miscounted reached_after_end],
    ending_takes_messages: %i[cleanup_stuck discard_miscounted message_reaches_the_next reached_after_end],
    generation_kept: %i[message_reaches_the_next],
    heap_kept: %i[heap_survives],
    target_stays: %i[registration_survives],
    timer_stays: %i[registration_survives],
    uncounted: %i[discard_miscounted],
    waits_for_the_timer: %i[cleanup_stuck],
  }.freeze

  def program(*variant) = Strata.program(files: [File.join(DIR, "cleanup.dl"), *variant])
  def model = @@model ||= program.database.check!

  # The state that steps of these kinds lead to from the start.
  def walk(*kinds)
    kinds.reduce("start") { |state, kind| model.fetch(:step, from: state, kind:).to }
  end

  def test_exploration_covers_the_steps
    assert_equal model.rows(:kind).map(&:name).sort, model.rows(:step).map(&:kind).uniq.sort
  end

  # Two messages, a firing and an answer are left behind: five units count four
  # things, whatever comes for the process in between, and the next one begins
  # with nothing and is told nothing by the first one's address.
  def test_what_is_left_is_cleared_and_counted
    left = %i[sent sent fired answered end]
    empty = walk(*left, :clear, :send_closed, :clear, :answer_closed, :clear, :clear, :clear)
    assert_equal "010-0000-000-44", empty
    assert_equal "120-0000-000-44", walk(*left, *[:clear] * 5, :begin, :send_closed, :answer_closed)
  end

  # A due time that comes during the cleanup fires nothing and is not counted.
  def test_a_timer_of_an_ended_process_is_taken_out
    assert_equal walk(:end, :clear, :clear), walk(:end, :clear, :taken_out, :clear)
  end

  def test_each_variant_fires_its_constraints_alone
    variants = Dir[File.join(DIR, "cleanup_variant_*.dl")].to_h { [File.basename(_1, ".dl").delete_prefix("cleanup_variant_").to_sym, _1] }
    assert_equal EXPECTED.keys, variants.keys.sort
    EXPECTED.each do |variant, labels|
      assert_equal labels, program(variants.fetch(variant)).database.check.findings.map(&:label).uniq.sort, variant
    end
    forbidden = File.read(File.join(DIR, "cleanup.dl")).scan(/^forbid (\w+)/).flatten.map(&:to_sym)
    assert_equal forbidden.uniq.sort, EXPECTED.values.flatten.uniq.sort
  end
end
