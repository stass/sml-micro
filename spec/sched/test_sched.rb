# frozen_string_literal: true

# Tests of spec/sched: every case of cases/ is checked against sched.dl with
# its complete list of findings, and every broken variant against the case
# that shows its constraints firing.
#
#   ruby -I tools/strata/lib spec/sched/test_sched.rb

require "minitest/autorun"
require "strata"

class TestSched < Minitest::Test
  DIR = __dir__
  SPEC = File.join(DIR, "sched.dl")
  LIMITS = Strata::Limits.new(rows: 100_000, steps: 20_000_000)
  SINGLE = "stepping(mode: :single)."

  # The reachable states of every case and the standings its apps' books
  # reach. The counts are exact: a change of the rules that changes them is
  # meant to be noticed.
  CASES = {
    "explore_basic" => { states: 8_194, standings: %i[eligible retired] },
    "explore_mirror" => { states: 19_934, standings: %i[eligible retired] },
    "explore_both" => { states: 25_868, standings: %i[eligible retired] },
    "explore_share" => { states: 2_653, standings: %i[eligible retired] },
    "explore_caps" => { states: 10_876, standings: %i[asleep eligible retired] },
    "explore_caps_both" => { states: 9_149, standings: %i[asleep eligible retired] },
    "explore_procs" => { states: 25_482, standings: %i[eligible retired waiting] },
    "explore_procs_cap" => { states: 37_066, standings: %i[asleep eligible retired waiting] },
    "explore_cut" => { states: 12_520, standings: %i[eligible retired waiting] },
    "share_128_256" => { states: 789, standings: %i[eligible retired] },
    "share_two_procs" => { states: 789, standings: %i[eligible retired] },
    "share_collect" => { states: 699, standings: %i[eligible retired] },
    "share_collect_fragment" => { states: 1_277, standings: %i[eligible retired] },
    "collect_phase_price" => { states: 609, standings: %i[eligible retired] },
    "cutoff_78" => { states: 1_462, standings: %i[eligible retired waiting] },
    "cutoff_88" => { states: 333, standings: %i[eligible retired waiting] },
    "period_144" => { states: 1_531, standings: %i[asleep eligible retired waiting] },
    "review_cap17" => { states: 89, standings: %i[asleep eligible retired waiting] },
    "books_in_flight" => { states: 5_654, standings: %i[asleep eligible retired waiting] },
    "period_overshoot_q" => { states: 59, standings: %i[asleep eligible retired waiting] },
    "remainder_two_procs" => { states: 6_431, standings: %i[asleep eligible retired waiting] },
    "remainder_three_procs" => { states: 20_314, standings: %i[asleep eligible retired waiting] },
    "yield_112" => { states: 79, standings: %i[eligible retired waiting] },
    "cap_sweep" => { states: 125, standings: %i[asleep eligible retired waiting] },
    "uncapped_two_apps" => { states: 6_703, standings: %i[eligible retired waiting] },
    "uncapped_remainder" => { states: 9_185, standings: %i[eligible retired waiting] },
    "halt_20_slots" => { states: 2, standings: %i[waiting] }
  }.freeze

  @programs = {}
  @models = {}

  class << self
    attr_reader :programs, :models
  end

  def program = self.class.programs[:spec] ||= Strata.program(files: [SPEC])

  # A broken variant: sched.dl with the section the variant names cut out and
  # the variant's rules in its place.
  def variant(name)
    self.class.programs[name] ||= begin
      spec = File.read(SPEC)
      rules = File.read(File.join(DIR, "#{name}.dl"))
      section = rules[/^# @replaces (\w+)$/, 1] or flunk("#{name}.dl names no section")
      cut = spec.sub(/^# @section #{section}\n.*?^# @end #{section}\n/m, "")
      refute_equal spec, cut, "sched.dl has no section #{section}"
      Strata.program(text: [cut, rules])
    end
  end

  def database(program, name) = program.database(files: [File.join(DIR, "cases", "#{name}.dl")])

  # The model of a database, after asserting that the check finds nothing at
  # all.
  def checked(db, name)
    assert_equal [], db.check(limits: LIMITS).findings.map(&:to_s), name
    db.check!(limits: LIMITS)
  end

  def model(name) = self.class.models[name] ||= checked(database(program, name), name)

  # The labels of the violations a database has, one for every constraint
  # that fires: a label two constraints share is listed twice when both fire.
  # Any other kind of finding fails the test.
  def labels(db)
    findings = db.check(limits: LIMITS).findings
    assert(findings.all?(Strata::Violation), findings.reject { _1.is_a?(Strata::Violation) }.first.to_s)
    findings.map { [_1.label, _1.location] }.uniq.map(&:first).sort
  end

  def violations(db, label) = db.check(limits: LIMITS).findings.select { _1.label == label }.map(&:bindings)

  def test_every_case_file_is_listed
    files = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }.sort
    assert_equal CASES.keys.sort, files
  end

  def test_every_variant_file_is_tested
    files = Dir[File.join(DIR, "variant_*.dl")].map { File.basename(_1, ".dl") }
    assert_equal 23, files.size
    files.each { assert_respond_to self, :"test_#{_1}" }
  end

  # Every case: no finding, the stated number of reachable states, and the
  # standings its apps' books reach.
  CASES.each do |name, want|
    define_method(:"test_case_#{name}") do
      m = model(name)
      assert_equal want[:states], m.rows(:reach).count, "#{name}: reachable states"
      assert_equal want[:standings], m.rows(:verdict).map(&:st).uniq.sort, "#{name}: standings"
    end
  end

  CUT = %w[explore_basic explore_mirror explore_both explore_caps explore_caps_both
           explore_procs explore_procs_cap].freeze

  # The explorations with host cutoffs do save and resume turns, with every
  # credit from 1 up. The credit of a resumed turn never depends on the
  # grant.
  def test_cutoffs_are_explored
    CUT.each do |name|
      rows = model(name).rows(:resume_credit).to_a
      assert_operator rows.map(&:saved).min, :<=, 8, name
      assert_operator rows.map(&:saved).max, :>=, 16, name
      assert_equal [8, 16, 512], rows.map(&:grant).uniq.sort, name
      assert(rows.all? { _1.credit == _1.saved }, name)
    end
  end

  # A saved turn holds a unit that fits its credit, and "a cost holds for the
  # state it was asked in", so a resumed turn runs a unit. Only a host call
  # that changes the pending unit (:kill) can make the next run end the turn
  # without one; the explorations that allow it reach that.
  def test_idle_resume_only_after_a_host_call
    (CUT - %w[explore_procs explore_procs_cap]).each do |name|
      assert_empty model(name).rows(:idle_resume).to_a, name
    end
    %w[explore_procs explore_procs_cap].each do |name|
      rows = model(name).rows(:idle_resume).to_a
      refute_empty rows, name
      assert(rows.all? { _1.credit < 16 && _1.credit < _1.cost }, name)
    end
  end

  # The explorations of processes reach every set of ready processes, and
  # turns in which a remainder passes to the next process.
  def test_process_sets_are_explored
    ready = ->(m) { m.rows(:verdict).map { [_1.app, _1.ready] }.uniq.sort }
    assert_equal [[:a, 0], [:a, 1], [:a, 2], [:a, 3], [:b, 0], [:b, 1]], ready.(model("explore_procs"))
    assert_equal [[:a, 0], [:a, 1], [:a, 2], [:a, 3], [:b, 0]], ready.(model("explore_procs_cap"))
    # A remainder passed: the worker of the turn is not the process that ran
    # its last unit.
    passed = model("explore_procs").rows(:reach, ph: :run, me: :a, ran: 1).select { _1.px != _1.lx }
    assert_equal [*(0..22).step(2), 26], passed.map(&:cr).uniq.sort
  end

  # Weights 1 and 2 spend 128 and 256 per round on unit-cost steps, whether
  # the first app has one process or two.
  def test_share_example
    %w[share_128_256 share_two_procs].each do |name|
      assert_equal [[:a, 128, 0], [:b, 256, 0]],
                   model(name).rows(:round_end).map { [_1.app, _1.spent, _1.carry] }.uniq.sort, name
    end
  end

  # 90 units of collection leave 166 for the code; with steps of other costs
  # the figures hold to within a fragment.
  def test_collection_example
    m = model("share_collect")
    assert_equal [[:b, 166]], m.rows(:round_code).map { [_1.app, _1.fuel] }
    m = model("share_collect_fragment")
    assert_equal [[:a, 128], [:b, 250], [:b, 266]], m.rows(:round_end).map { [_1.app, _1.spent] }.uniq.sort
    assert_equal [[:b, 160], [:b, 176]], m.rows(:round_code).map { [_1.app, _1.fuel] }.uniq.sort
    m = model("collect_phase_price")
    assert_equal [[:b, 160]], m.rows(:round_code).map { [_1.app, _1.fuel] }
  end

  # The price of the next step comes from its phase: `collecting` stands for
  # the steps of every phase at one cost, which holds while every phase's
  # price fits MAXSTEP. Each price has a case that collects at it and checks
  # clean.
  def test_collector_step_prices_have_cases
    prices = model("collect_phase_price").rows(:collector_step).to_h { [_1.phase, _1.fuel] }
    assert_equal({ mark: 16, compute: 16, update: 16, slide: 16 }, prices)
    costs = CASES.keys.flat_map { |name| model(name).rows(:collecting).map(&:cost) }
    prices.each_value { assert_includes costs, _1 }
  end

  # The round count of the exploration stays within a fragment of Q x w.
  def test_share_exploration
    rounds = model("explore_share").rows(:round_end).to_a
    assert_equal [20, 44], rounds.select { _1.app == :a }.map(&:spent).minmax
    assert_equal [56, 72], rounds.select { _1.app == :b }.map(&:spent).minmax
  end

  # A 128-unit turn interrupted after 50 units resumes with 78, whatever the
  # host offers. Wherever the host cuts, the rounds are the same.
  def test_cutoff_example
    m = model("cutoff_78")
    rows = m.rows(:resume_credit, saved: 78).map { [_1.grant, _1.credit] }
    assert_equal [[8, 78], [16, 78], [512, 78]], rows
    assert_equal [78], m.rows(:reach, ph: :host).map(&:cr).uniq
    db = database(program, "cutoff_78")
    anywhere = checked(db.without(db.fetch(:cut_at)), "anywhere")
    assert_empty (8..128).step(5).to_a - anywhere.rows(:reach, ph: :host).map(&:cr)
    uncut = checked(db.without(db.fetch(:allow), db.fetch(:cut_at), *db.rows(:expect_resume)), "uncut")
    rounds = uncut.rows(:round_end).map { [_1.spent, _1.carry] }.uniq.sort
    assert_equal [250, 265, 270], rounds.map(&:first).uniq
    assert_equal rounds, m.rows(:round_end).map { [_1.spent, _1.carry] }.uniq.sort
    assert_equal rounds, anywhere.rows(:round_end).map { [_1.spent, _1.carry] }.uniq.sort
    assert_equal [1462, 950, 5843], [m, uncut, anywhere].map { _1.rows(:reach).count }
  end

  # Cut-invariance, the worked example: a 128-unit turn cut after 88 units
  # and resumed with 40 spends 128, as the uncut turn does.
  def test_cut_invariance_example
    m = model("cutoff_88")
    assert_equal [40], m.rows(:reach, ph: :host).map(&:cr).uniq.reject(&:zero?)
    assert_equal [[:a, 128, 0]], m.rows(:round_end).map { [_1.app, _1.spent, _1.carry] }.uniq
    # The resumed turn is out of step with its uncut twin all the way.
    cut = m.rows(:reach, ph: :run, ran: 1).select { _1.lf != _1.lu }
    assert_equal [8, 39], cut.map(&:cr).minmax
  end

  # Cut-invariance, the exploration: every credit of the turn is saved, and
  # resumed turns run through every pair of window positions that differ.
  def test_cut_invariance_exploration
    m = model("explore_cut")
    saved = m.rows(:reach, ph: :host).map(&:cr).uniq.reject(&:zero?).sort
    assert_equal [[5, 6, 7], 64], [saved.first(3), saved.last]
    pairs = m.rows(:reach, ph: :run, ran: 1).map { [_1.lf, _1.lu] }.uniq
    assert_equal 28, pairs.count { _1 != _2 }
  end

  # Every quantum is the cost of the pending unit, and the turns commit the
  # units of the ordinary mode. Under the twin, which runs in the ordinary
  # mode, the cut-invariance constraints find nothing, and the worked example
  # spends what it spends uncut.
  def test_single_step_mode
    m = checked(database(program, "explore_cut").with(text: SINGLE), "explore_cut single")
    assert_equal [0], m.rows(:reach, ph: :run).map(&:lf).uniq
    refute_empty m.rows(:reach, ph: :run).select { _1.lu != 0 }
    assert_equal 10_174, m.rows(:reach).count
    m = checked(database(program, "cutoff_88").with(text: SINGLE), "cutoff_88 single")
    assert_equal [[:a, 128, 0]], m.rows(:round_end).map { [_1.app, _1.spent, _1.carry] }.uniq
  end

  # Saved turns do cross period boundaries, with credits on both sides of
  # MAXSTEP, and go on to spend in the new period on the account of the old
  # one; every allowance up to the cap is reached.
  def test_period_crossings_are_explored
    m = model("explore_caps_both")
    assert_equal [8, 16, 24, 32], m.rows(:crossing).map(&:credit).uniq.sort
    assert_equal [0, 8, 16, 24, 32], m.rows(:reach, old: 1).map(&:ex).uniq.sort
    m = model("explore_caps")
    assert_equal (5..21).to_a, m.rows(:crossing).map(&:credit).uniq.sort
    assert_equal [0, 5, 10, 15, 16, 20, 21], m.rows(:reach, old: 1).map(&:ex).uniq.sort
    assert_equal [0, 1, 2, 3, 4, 5, 6, 11, 16, 21], m.rows(:book, app: :a).map(&:al).uniq.sort
  end

  # The accounting does not depend on where the host cut. The worked example:
  # a turn cut with 18 left and resumed after a period boundary leaves the
  # books what they are without cutoffs.
  def test_period_accounting_example
    books = ->(m) { m.rows(:verdict, app: :a).map { [_1.d, _1.al, _1.st, _1.offer] }.uniq.sort }
    m = model("period_144")
    assert_equal [18], m.rows(:crossing).map(&:credit).uniq
    db = database(program, "period_144")
    uncut = checked(db.without(db.fetch(:allow, event: :cutoff), db.fetch(:cut_at)), "uncut")
    assert_empty uncut.rows(:crossing).to_a
    assert_equal books.(uncut), books.(m)
    assert_includes books.(m), [128, 144, :eligible, 128]
    assert_includes books.(m), [128, 16, :eligible, 16]
    assert_includes books.(m), [0, 0, :asleep, 0]
    assert_equal [1531, 1289], [m, uncut].map { _1.rows(:reach).count }
  end

  # A cap of 17 and steps of 16: the offer of 1 is never dispatched. The
  # books of the app when it holds no turn: settled after the observation
  # that follows the first turn, it gives up 112 and sleeps, or, if that
  # observation finds the next period, keeps them.
  def test_review_case
    m = model("review_cap17")
    idle = m.rows(:idle_books, app: :a).map { [_1.d, _1.al] }.uniq
    assert_includes idle, [0, 1]
    assert_includes idle, [112, 17]
    refute_includes idle, [112, 1]
    assert_empty m.rows(:reach, ph: :run, ran: 0).select { _1.cr < 16 }
  end

  # The owner of a turn in flight holds a deficit of 111 beside an
  # allowance of 0, which is no verdict. A boundary while the turn is saved
  # makes it end in the new period, and the app keeps its deficit.
  def test_books_in_flight
    m = model("books_in_flight")
    assert_includes m.rows(:reach, ph: :host).map { [_1.dx, _1.ax, _1.cr] }, [111, 0, 15]
    ended = m.rows(:reach, ph: :end, me: :a, old: 1, dx: 111).map(&:cr).uniq.sort
    refute_empty ended
    kept = m.rows(:verdict, app: :a, al: 17, st: :eligible).map(&:d)
    assert_empty ended.map { 111 + _1 } - kept
  end

  # A boundary that falls after a turn is dispatched and before its first unit
  # leaves the whole turn, Q, to be spent in the new period.
  def test_period_overshoot_of_exactly_q
    m = model("period_overshoot_q")
    assert_equal 128, m.rows(:reach).map(&:ex).max
    assert_equal [128], m.rows(:crossing).map(&:credit).uniq
  end

  # A turn that yields after one step of 16 ends with 112, which returns.
  def test_yield_example
    m = model("yield_112")
    assert_includes m.rows(:turn_end, app: :a).map(&:credit), 112
    assert_equal [[:a, 128, 0]], m.rows(:round_end).map { [_1.app, _1.spent, _1.carry] }.uniq
  end

  # A process behind a remainder: after process 0's step of 16 waits with 1 left
  # and process 1's step of 2 does not fit, the cursor stays at process 1, so
  # process 1 is dispatched next, also once process 0 is ready again.
  def test_remainder_example
    m = model("remainder_two_procs")
    ended = m.rows(:reach, ph: :end, me: :a, cr: 1).map { [_1.lx, _1.kx, _1.px] }.uniq.sort
    assert_includes ended, [0, 1, 1]
    assert_includes m.rows(:reach, ph: :pick, me: :a).map { [_1.mx, _1.kx] }, [3, 1]
  end

  # The three-worker case: A (slot 0) waits after its step of 16 with 1 left
  # and B (slot 1) not ready; the remainder goes to C (slot 2), whose step of
  # 2 does not fit, and the turn ends with the cursor at B and only C ready.
  # Once B is ready again, the app's next turn goes to B, ahead of C.
  def test_remainder_three_procs_example
    m = model("remainder_three_procs")
    assert_includes m.rows(:reach, ph: :end, me: :a, cr: 1, lx: 0, kx: 1, px: 2).map(&:mx), 4
    # A's step was the app's last unit (ghost l), so the cursor is wherever
    # the rules left it; the dispatch must still go to B.
    dispatched = m.rows(:reach, ph: :run, me: :a, ran: 0, lx: 0, mx: 6).map(&:px).uniq
    assert_equal [1], dispatched
  end

  # An app of 20 slots halts in tranches of 8, 8 and 4 slots, 23 fuel in all.
  # A case that leaves out a tranche it reaches, or expects one it does not,
  # has exactly that finding.
  def test_halt_example
    m = model("halt_20_slots")
    tranches = m.rows(:halt_tranche, slots: 20).to_a
    assert_equal [[1, 8, 9], [2, 8, 9], [3, 4, 5]], tranches.map { [_1.index, _1.visits, _1.fuel] }.sort
    assert_equal 23, tranches.sum(&:fuel)
    db = database(program, "halt_20_slots")
    assert_equal %i[halt_tranche_not_expected],
                 labels(db.without(db.fetch(:expect_halt_tranche, index: 3)))
    assert_equal %i[halt_tranche_not_reached],
                 labels(db.with(text: "expect_halt_tranche(slots: 20, index: 4, visits: 0, fuel: 1)."))
  end

  # For every cap from MAXSTEP to MAXSTEP + 16 the rules
  # have no finding, every remaining allowance from 0 to 15 is reached and
  # the app sleeps with no deficit; an earlier rule 1 dispatches the offer
  # below MAXSTEP and runs nothing.
  def test_cap_sweep_and_variant_no_maxstep_rule_on_it
    db, old = [program, variant("variant_no_maxstep_rule")].map do |rules|
      base = database(rules, "cap_sweep")
      base.without(base.fetch(:cap, app: :a))
    end
    maxstep = db.fetch(:maxstep).fuel
    states = 0
    (maxstep..maxstep + 16).each do |cap|
      fact = "cap(app: :a, fuel: #{cap})."
      m = checked(db.with(text: fact), "cap #{cap}")
      states += m.rows(:reach).count
      short = m.rows(:verdict, app: :a).select { _1.al < maxstep && _1.ready != 0 }
      assert_equal (0...maxstep).to_a, short.map(&:al).uniq.sort, "cap #{cap}: remainders"
      assert_equal [:asleep], short.map(&:st).uniq, "cap #{cap}"
      asleep = m.rows(:idle_books, app: :a).select { _1.al < maxstep && _1.ready != 0 }
      assert_equal [0], asleep.map(&:d).uniq, "cap #{cap}: settled"
      assert_equal %i[dispatch_below_maxstep no_progress], labels(old.with(text: fact)), "cap #{cap}"
    end
    assert_equal 3077, states
  end

  # An earlier rule 1 on the case of the review: the app with allowance 1
  # and deficit 112 is dispatched with 1 unit and runs nothing.
  def test_variant_no_maxstep_rule
    db = database(variant("variant_no_maxstep_rule"), "review_cap17")
    assert_equal %i[dispatch_below_maxstep no_progress verdict_not_expected verdict_not_reached], labels(db)
    assert_includes violations(db, :dispatch_below_maxstep), { me: :a, cr: 1, m: 16 }
  end

  def test_variant_offer_ignores_deficit
    db = database(variant("variant_offer_ignores_deficit"), "explore_share")
    assert_equal %i[negative_deficit], labels(db)
  end

  def test_variant_offer_ignores_cap
    db = database(variant("variant_offer_ignores_cap"), "review_cap17")
    assert_equal %i[negative_allowance verdict_not_reached], labels(db)
  end

  def test_variant_unweighted
    db = database(variant("variant_unweighted"), "share_128_256")
    assert_equal %i[round_not_expected round_not_reached share_below share_disproportion
                    share_disproportion], labels(db)
    assert_equal [{ a: :b, s: 128, g: 256, k: 15 }], violations(db, :share_below)
  end

  def test_variant_deduct_offer
    db = database(variant("variant_deduct_offer"), "explore_basic")
    assert_equal %i[round_conservation round_conservation], labels(db)
    db = database(variant("variant_deduct_offer"), "review_cap17")
    assert_equal %i[period_conservation round_conservation round_conservation verdict_not_reached], labels(db)
  end

  # Under a cap the new turn is not lent from the allowance: a turn that
  # crossed a boundary spends more than Q in the new period
  # (explore_caps_both with app :b alone).
  def test_variant_resume_new_turn
    db = database(variant("variant_resume_new_turn"), "cutoff_78")
    assert_equal %i[cut_invariance_less resume_depends_on_grant resume_exceeds_saved resume_not_expected
                    resume_not_reached], labels(db)
    assert_includes violations(db, :resume_exceeds_saved), { s: 78, c: 128 }
    db = database(variant("variant_resume_new_turn"), "explore_caps_both")
    db = db.replace(db.fetch(:app, id: :a), db.fetch(:app, id: :a).with(procs: 0))
    assert_equal %i[cut_invariance_less period_conservation period_conservation period_overspend
                    resume_depends_on_grant resume_exceeds_saved],
                 labels(db)
    assert(violations(db, :period_overspend).all? { _1[:ex] > 32 })
  end

  # The earlier rule on the worked example: the 18 units of the saved turn
  # are charged to the new period, and the app is next offered 126, not 128.
  def test_variant_period_charge
    db = database(variant("variant_period_charge"), "period_144")
    assert_equal %i[period_conservation period_conservation period_cut_invariance], labels(db)
    assert_includes violations(db, :period_cut_invariance), { ph: :host, me: :a, ax: 126, c: 144 }
  end

  # The unspent part of a turn of an earlier period goes to the new
  # allowance.
  def test_variant_period_return
    db = database(variant("variant_period_return"), "explore_caps_both")
    assert_equal %i[allowance_over_cap period_conservation period_conservation], labels(db)
  end

  # An earlier turn loop on the worked example: cut after 88, the turn
  # stops at 8 of credit, where its uncut twin has 8 left in its quantum and
  # runs on. The round spends 120 and carries 8.
  def test_variant_old_loop
    db = database(variant("variant_old_loop"), "cutoff_88")
    assert_equal %i[cut_invariance_less round_not_expected turn_ends_early], labels(db)
    assert_includes violations(db, :round_not_expected), { a: :a, s: 120, c: 8 }
  end

  # The earlier turn loop where the host cuts anywhere: a cut turn can also
  # spend more than the uncut one.
  def test_variant_old_loop_spends_more
    db = database(variant("variant_old_loop"), "cutoff_78")
    db = db.without(db.fetch(:cut_at))
    assert_equal %i[cut_invariance_less cut_invariance_more turn_ends_early], labels(db)
  end

  def test_variant_window_unpolled
    db = database(variant("variant_window_unpolled"), "cutoff_88")
    assert_equal %i[unpolled_window], labels(db)
  end

  def test_variant_wide_window
    db = database(variant("variant_wide_window"), "cutoff_88")
    assert_equal %i[poll_distance], labels(db)
    assert_includes violations(db, :poll_distance), { me: :a, lf: 127, p: 32 }
  end

  def test_variant_overdraw
    db = database(variant("variant_overdraw"), "review_cap17")
    assert_equal %i[negative_allowance negative_credit verdict_not_reached], labels(db)
    assert_includes violations(db, :negative_credit), { ph: :end, me: :a, cr: -15 }
  end

  def test_variant_yield_keeps_credit
    db = database(variant("variant_yield_keeps_credit"), "yield_112")
    assert_equal %i[round_conservation round_conservation round_not_expected share_below], labels(db)
  end

  def test_variant_cursor_at_turn_end
    db = database(variant("variant_cursor_at_turn_end"), "remainder_two_procs")
    assert_equal %i[cursor_past_last cursor_past_last], labels(db)
  end

  # Reserving a place for the worker chosen after a remainder is the same
  # rotation with two processes and fires only with three.
  def test_variant_first_in_line
    assert_equal [], labels(database(variant("variant_first_in_line"), "remainder_two_procs"))
    db = database(variant("variant_first_in_line"), "remainder_three_procs")
    assert_equal %i[cursor_past_last cursor_past_last], labels(db)
  end

  def test_variant_collector_step_over_maxstep
    db = database(variant("variant_collector_step_over_maxstep"), "review_cap17")
    assert_equal %i[config_collector_step], labels(db)
  end

  def test_variant_timer_tranche_over_maxstep
    db = database(variant("variant_timer_tranche_over_maxstep"), "review_cap17")
    assert_equal %i[config_timer_tranche], labels(db)
  end

  def test_variant_cleanup_step_over_maxstep
    db = database(variant("variant_cleanup_step_over_maxstep"), "review_cap17")
    assert_equal %i[config_cleanup_step], labels(db)
  end

  def test_variant_reset_tranche_over_maxstep
    db = database(variant("variant_reset_tranche_over_maxstep"), "review_cap17")
    assert_equal %i[config_reset_tranche], labels(db)
  end

  def test_variant_halt_batch_over_maxstep
    db = database(variant("variant_halt_batch_over_maxstep"), "review_cap17")
    assert_equal %i[config_halt_tranche], labels(db)
  end

  def test_variant_waiting_keeps_deficit
    db = database(variant("variant_waiting_keeps_deficit"), "explore_procs")
    assert_equal %i[unsettled_books], labels(db)
    assert(violations(db, :unsettled_books).all? { _1[:ready].zero? })
  end

  def test_variant_verdict_at_cursor
    db = database(variant("variant_verdict_at_cursor"), "review_cap17")
    assert_equal %i[unsettled_books], labels(db)
    assert_includes violations(db, :unsettled_books), { a: :a, d: 112, al: 1, ready: 1 }
  end

  def test_variant_kill_unready
    db = database(variant("variant_kill_unready"), "explore_procs")
    assert_equal %i[running_process_not_ready saved_process_not_ready], labels(db)
  end

  # The configuration constraints fire on configurations the design excludes.
  def test_configuration_is_checked
    db = database(program, "review_cap17")
    # With no process nothing runs, so a configuration that would explore
    # without end is still checked.
    db = db.replace(db.fetch(:app, id: :a), db.fetch(:app, id: :a).with(procs: 0))
    cap = db.fetch(:cap, app: :a)
    assert_includes labels(db.replace(cap, cap.with(fuel: 15))), :config_cap_below_maxstep
    assert_includes labels(db.with(text: "step_cost(app: :a, fuel: 17).")), :config_step_cost
    assert_includes labels(db.with(text: "step_cost(app: :a, fuel: 0).")), :config_step_cost
    quantum = db.fetch(:quantum)
    assert_includes labels(db.replace(quantum, quantum.with(fuel: 15))), :config_quantum
    poll = db.fetch(:poll)
    assert_includes labels(db.replace(poll, poll.with(fuel: 15))), :config_poll
    assert_includes labels(db.with(text: "cut_at(credit: 0).")), :config_cut_at
    assert_includes labels(db.with(text: "halting(slots: 0).")), :config_halting
    collect = "observe(what: :rounds). collecting(app: :b, fuel: 8, cost: %d)."
    assert_includes labels(db.with(text: format(collect, 17))), :config_collect_cost
    assert_includes labels(db.with(text: format(collect, 0))), :config_collect_cost
    assert_includes labels(db.with(text: "collecting(app: :b, fuel: 8, cost: 2).")), :config_collecting_unobserved
    third = db.with(text: "app(id: :c, weight: 1, procs: 0).")
    assert_includes third.check(limits: LIMITS).findings.grep(Strata::Violation).map(&:label), :config_not_two_apps
  end

  # The names of phases, standings, events and modes are closed domains: a
  # case that misspells one has a finding, and a rule that does is not built.
  def test_names_are_checked
    db = database(program, "review_cap17")
    findings = db.with(text: "allow(event: :cutof).").check(limits: LIMITS).findings
    assert_equal [[Strata::Dangling, %i[event], :event]], findings.map { [_1.class, _1.columns, _1.target] }
    typo = "forbid sleeper if verdict(app: a, st: :sleep)."
    error = assert_raises(Strata::ProgramError) { Strata.program(text: [File.read(SPEC), typo]) }
    assert_match(/:sleep.*standing/, error.message)
  end
end
