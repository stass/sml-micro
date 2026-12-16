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

  # The reachable states of every case, the decisions of rule 2 it takes and
  # the statuses its apps reach. The counts are exact: a change of the rules
  # that changes them is meant to be noticed.
  CASES = {
    "explore_basic" => { states: 4397, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "explore_mirror" => { states: 11_163, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "explore_both" => { states: 21_685, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "explore_share" => { states: 3481, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "explore_caps" => { states: 11_322, acts: %i[dispatch retire sleep], statuses: %i[in out ret slp] },
    "explore_caps_both" => { states: 8420, acts: %i[dispatch retire sleep], statuses: %i[in out ret slp] },
    "explore_procs" => { states: 19_387, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "explore_procs_cap" => { states: 16_492, acts: %i[dispatch retire sleep], statuses: %i[in out ret slp] },
    "share_128_256" => { states: 795, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "share_two_procs" => { states: 795, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "share_collect" => { states: 705, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "share_collect_fragment" => { states: 1301, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "explore_cut" => { states: 9797, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "cutoff_78" => { states: 1486, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "cutoff_88" => { states: 336, acts: %i[dispatch retire], statuses: %i[in out ret] },
    "period_144" => { states: 1559, acts: %i[dispatch retire sleep], statuses: %i[in out ret slp] },
    "review_cap17" => { states: 93, acts: %i[dispatch retire sleep], statuses: %i[in out ret slp] },
    "cap_sweep" => { states: 113, acts: %i[dispatch sleep], statuses: %i[in out slp] }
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

  # The model of a case under sched.dl, after asserting that the check finds
  # nothing at all.
  def model(name)
    self.class.models[name] ||= begin
      db = database(program, name)
      assert_equal [], db.check(limits: LIMITS).findings.map(&:to_s), name
      db.check!(limits: LIMITS)
    end
  end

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
    assert_equal 11, files.size
    files.each { assert_respond_to self, :"test_#{_1}" }
  end

  # Every case: no finding, the stated number of reachable states, and the
  # decisions and statuses it is meant to reach.
  CASES.each do |name, want|
    define_method(:"test_case_#{name}") do
      m = model(name)
      assert_equal want[:states], m.rows(:reach).count, "#{name}: reachable states"
      assert_equal want[:acts], m.rows(:verdict).map(&:act).uniq.sort, "#{name}: decisions"
      assert_equal want[:statuses], m.rows(:book).map(&:st).uniq.sort, "#{name}: statuses"
    end
  end

  CUT = %w[explore_basic explore_mirror explore_both explore_caps explore_caps_both
           explore_procs explore_procs_cap].freeze

  # The explorations with host cutoffs do save and resume turns, with every
  # credit from 1 up. The credit of a resumed turn never depends on the
  # grant, and run_turn is given the smaller of the credit and the grant.
  def test_cutoffs_are_explored
    CUT.each do |name|
      rows = model(name).rows(:resume_credit).to_a
      assert_operator rows.map(&:saved).min, :<=, 8, name
      assert_operator rows.map(&:saved).max, :>=, 16, name
      assert_equal [8, 16, 512], rows.map(&:grant).uniq.sort, name
      assert(rows.all? { _1.credit == _1.saved && _1.given == [_1.saved, _1.grant].min }, name)
    end
  end

  # Section 11: "A saved turn can be resumed with less credit than its next
  # step needs, and then it simply ends". Every exploration with cutoffs
  # reaches such a resumption; the credit is always below MAXSTEP and below
  # the cost.
  def test_idle_resume_is_reached
    CUT.each do |name|
      rows = model(name).rows(:idle_resume).to_a
      refute_empty rows, name
      assert(rows.all? { _1.credit < 16 && _1.credit < _1.cost }, name)
    end
    rows = model("explore_basic").rows(:idle_resume, app: :a).map { [_1.credit, _1.cost] }
    assert_includes rows, [4, 6]
    assert_equal (1..15).to_a, rows.map(&:first).uniq.sort
  end

  # The explorations of processes reach every set of ready processes, and
  # turns in which a remainder of every size passes to the next process.
  def test_process_sets_are_explored
    assert_equal [[:a, 0], [:a, 1], [:a, 2], [:a, 3], [:b, 0], [:b, 1]],
                 model("explore_procs").rows(:book).map { [_1.app, _1.ready] }.uniq.sort
    assert_equal [[:a, 0], [:a, 1], [:a, 2], [:a, 3], [:b, 0]],
                 model("explore_procs_cap").rows(:book).map { [_1.app, _1.ready] }.uniq.sort
    passed = model("explore_procs").rows(:reach, ph: :run, me: :a, ran: 1, pr: 0).map(&:cr).uniq.sort
    assert_equal (0..26).step(2).to_a, passed
    # A cutoff after the remainder has passed: the next process is resumed
    # with less than any of its steps costs, without having run in the turn.
    resumed = model("explore_procs").rows(:reach, ph: :run, me: :a, ran: 2, pr: 0).map(&:cr).uniq.sort
    assert_equal [2, 4], resumed.first(2)
  end

  # Section 11: weights 1 and 2 spend 128 and 256 per round on unit-cost
  # steps, whether the first app has one process or two.
  def test_share_example
    %w[share_128_256 share_two_procs].each do |name|
      assert_equal [[:a, 128, 0], [:b, 256, 0]],
                   model(name).rows(:round_end).map { [_1.app, _1.spent, _1.carry] }, name
    end
  end

  # Section 11: 90 units of collection leave 166 for the code; with steps of
  # other costs the figures hold to within 15 units.
  def test_collection_example
    m = model("share_collect")
    assert_equal [[:b, 166]], m.rows(:round_code).map { [_1.app, _1.fuel] }
    m = model("share_collect_fragment")
    assert_equal [[:a, 128], [:b, 250], [:b, 266]], m.rows(:round_end).map { [_1.app, _1.spent] }.uniq
    assert_equal [[:b, 160], [:b, 176]], m.rows(:round_code).map { [_1.app, _1.fuel] }
  end

  # The round count of the exploration stays within a fragment of Q x w.
  def test_share_exploration
    rounds = model("explore_share").rows(:round_end).to_a
    assert_equal [20, 44], rounds.select { _1.app == :a }.map(&:spent).minmax
    assert_equal [56, 72], rounds.select { _1.app == :b }.map(&:spent).minmax
  end

  # Section 11: a 128-unit turn interrupted after 50 units resumes with at
  # most 78, even if the host offers 512; of a smaller grant run_turn is
  # given the grant. Wherever the host cuts, the rounds are the same.
  def test_cutoff_example
    m = model("cutoff_78")
    rows = m.rows(:resume_credit, saved: 78).map { [_1.grant, _1.credit, _1.given] }
    assert_equal [[8, 78, 8], [16, 78, 16], [512, 78, 78]], rows
    assert_equal [78], m.rows(:reach, ph: :host).map(&:cr).uniq
    db = database(program, "cutoff_78")
    anywhere = db.without(db.fetch(:cut_at)).check!(limits: LIMITS)
    assert_empty (3..123).step(5).to_a - anywhere.rows(:reach, ph: :host).map(&:cr)
    uncut = db.without(db.fetch(:allow), db.fetch(:cut_at), *db.rows(:expect_resume)).check!(limits: LIMITS)
    rounds = uncut.rows(:round_end).map { [_1.spent, _1.carry] }
    assert_equal [250, 265, 270], rounds.map(&:first).uniq
    assert_equal rounds, m.rows(:round_end).map { [_1.spent, _1.carry] }
    assert_equal rounds, anywhere.rows(:round_end).map { [_1.spent, _1.carry] }
    assert_equal [1486, 974, 5812], [m, uncut, anywhere].map { _1.rows(:reach).count }
  end

  # Cut-invariance, the worked example: a 128-unit turn cut after 88 units
  # and resumed with 40 spends 128, as the uncut turn does.
  def test_cut_invariance_example
    m = model("cutoff_88")
    assert_equal [40], m.rows(:reach, ph: :host).map(&:cr).uniq.reject(&:zero?)
    assert_equal [[:a, 128, 0]], m.rows(:round_end).map { [_1.app, _1.spent, _1.carry] }
    # The resumed turn is out of step with its uncut twin all the way.
    cut = m.rows(:reach, ph: :run, ran: 1).select { _1.lf != _1.lu }
    assert_equal [8, 39], cut.map(&:cr).minmax
  end

  # Cut-invariance, the exploration: every credit of the turn is saved, and
  # resumed turns run through every pair of quantum positions that differ.
  def test_cut_invariance_exploration
    m = model("explore_cut")
    saved = m.rows(:reach, ph: :host).map(&:cr).uniq.sort
    assert_equal (1..24).to_a, saved.first(24)
    assert_equal 59, saved.last
    pairs = m.rows(:reach, ph: :run, ran: 1).map { [_1.lf, _1.lu] }.uniq
    assert_equal 28, pairs.count { _1 != _2 }
  end

  # Saved turns do cross period boundaries, with credits on both sides of
  # MAXSTEP, and go on to spend in the new period on the account of the old
  # one; every allowance up to the cap is reached.
  def test_period_crossings_are_explored
    m = model("explore_caps_both")
    assert_equal [8, 16, 24], m.rows(:crossing).map(&:credit).uniq.sort
    assert_equal [0, 8, 16, 24], m.rows(:reach, old: 1).map(&:ex).uniq.sort
    m = model("explore_caps")
    assert_equal (1..16).to_a, m.rows(:crossing).map(&:credit).uniq.sort
    assert_equal [0, 5, 10, 15, 16], m.rows(:reach, old: 1).map(&:ex).uniq.sort
    assert_equal [0, 1, 2, 3, 4, 5, 6, 11, 16, 21], m.rows(:book, app: :a).map(&:al).uniq.sort
  end

  # Section 11: "the accounting does not depend on where the host cut". The
  # worked example: a turn cut with 18 left and resumed after a period
  # boundary leaves the decisions of rule 2 what they are without cutoffs.
  # After the first turn the app is offered 128 and then 16, and sleeps.
  def test_period_accounting_example
    decisions = ->(m) { m.rows(:verdict, app: :a).map { [_1.d, _1.al, _1.act, _1.offer] }.sort }
    m = model("period_144")
    assert_equal [18], m.rows(:crossing).map(&:credit)
    db = database(program, "period_144")
    uncut = db.without(db.fetch(:allow, event: :cutoff), db.fetch(:cut_at)).check!(limits: LIMITS)
    assert_empty uncut.rows(:crossing).to_a
    assert_equal decisions.(uncut), decisions.(m)
    assert_includes decisions.(m), [128, 144, :dispatch, 128]
    assert_includes decisions.(m), [128, 16, :dispatch, 16]
    assert_includes decisions.(m), [112, 0, :sleep, 0]
    assert_equal [1559, 1317], [m, uncut].map { _1.rows(:reach).count }
  end

  # The case of the review under the current rules: the offer of 1 is not
  # dispatched; the app sleeps.
  def test_review_case
    acts = model("review_cap17").rows(:verdict, app: :a, d: 112, al: 1).map { [_1.act, _1.offer] }
    assert_equal [[:sleep, 1]], acts
  end

  # Section 11: "explores this rule over all small caps and remainders". For
  # every cap from MAXSTEP to MAXSTEP + 16 the current rules have no finding,
  # every remaining allowance from 0 to 15 is reached with a deficit of at
  # least MAXSTEP and the app is put to sleep; the previous rule 2 stalls.
  def test_cap_sweep_and_variant_no_maxstep_rule_on_it
    db, old = [program, variant("variant_no_maxstep_rule")].map do |rules|
      base = database(rules, "cap_sweep")
      base.without(base.fetch(:cap, app: :a))
    end
    maxstep = db.fetch(:maxstep).fuel
    states = 0
    (maxstep..maxstep + 16).each do |cap|
      fact = "cap(app: :a, fuel: #{cap})."
      now = db.with(text: fact)
      assert_equal [], now.check(limits: LIMITS).findings.map(&:to_s), "cap #{cap}"
      m = now.check!(limits: LIMITS)
      states += m.rows(:reach).count
      short = m.rows(:verdict, app: :a).select { _1.al < maxstep }
      assert_equal (0...maxstep).to_a, short.map(&:al).uniq.sort, "cap #{cap}: remainders"
      assert_equal [:sleep], short.map(&:act).uniq, "cap #{cap}"
      assert_operator short.map(&:d).min, :>=, maxstep, "cap #{cap}"
      assert_equal %i[dispatch_below_maxstep no_progress stall_cycle], labels(old.with(text: fact)), "cap #{cap}"
    end
    assert_equal 2329, states
  end

  # The previous rule 2 on the case of the review: the app with allowance 1
  # and deficit 112 is dispatched with 1 unit, runs nothing and is the head
  # of the ring again.
  def test_variant_no_maxstep_rule
    db = database(variant("variant_no_maxstep_rule"), "review_cap17")
    assert_equal %i[dispatch_below_maxstep no_progress stall_cycle verdict_not_expected verdict_not_reached],
                 labels(db)
    stalls = violations(db, :stall_cycle)
    assert(stalls.any? { _1 in { me: :a, dx: 112, ax: 1, o: 1, c: 16 } }, stalls.first.inspect)
    assert_equal [{ me: :a, cr: 1, m: 16 }], violations(db, :dispatch_below_maxstep)
    assert_equal [{ a: :a, d: 112, al: 1, act: :sleep, other: :dispatch }], violations(db, :verdict_not_expected)
  end

  def test_variant_retire_on_cap
    db = database(variant("variant_retire_on_cap"), "review_cap17")
    assert_equal %i[carry_over_limit retired_with_a_step_left verdict_not_expected verdict_not_reached],
                 labels(db)
    assert_includes violations(db, :carry_over_limit), { a: :a, d: 112, k: 15 }
  end

  def test_variant_offer_ignores_deficit
    db = database(variant("variant_offer_ignores_deficit"), "explore_share")
    assert_equal %i[negative_deficit round_overspend round_overspend share_above share_below
                    share_disproportion share_disproportion], labels(db)
  end

  def test_variant_unweighted
    db = database(variant("variant_unweighted"), "share_128_256")
    assert_equal %i[round_not_expected round_not_reached share_below share_disproportion
                    share_disproportion], labels(db)
    assert_equal [{ a: :b, s: 128, g: 256, k: 15 }], violations(db, :share_below)
    assert_equal [{ a: :b, s: 256, c: 0 }], violations(db, :round_not_reached)
  end

  def test_variant_deduct_offer
    db = database(variant("variant_deduct_offer"), "explore_basic")
    assert_equal %i[round_conservation round_conservation], labels(db)
    db = database(variant("variant_deduct_offer"), "review_cap17")
    assert_equal %i[period_conservation round_conservation verdict_not_reached], labels(db)
  end

  # Under a cap the new turn is not lent from the allowance: a turn that
  # crossed a boundary spends Q and more in the new period (explore_caps_both
  # with app :b alone).
  def test_variant_resume_new_turn
    db = database(variant("variant_resume_new_turn"), "cutoff_78")
    assert_equal %i[cut_invariance_less resume_depends_on_grant resume_exceeds_saved resume_not_expected
                    resume_not_reached], labels(db)
    assert_includes violations(db, :resume_exceeds_saved), { s: 78, c: 128 }
    db = database(variant("variant_resume_new_turn"), "explore_caps_both")
    db = db.replace(db.fetch(:app, id: :a), db.fetch(:app, id: :a).with(procs: 0))
    assert_equal %i[cut_invariance_less period_conservation period_conservation period_overdispatch
                    period_overdispatch period_overspend resume_depends_on_grant resume_exceeds_saved],
                 labels(db)
    assert_includes violations(db, :period_overspend), { ph: :run, me: :b, ex: 64, q: 32 }
  end

  # The earlier rule on the worked example: the 18 units of the saved turn
  # are charged to the new period, and the app is next offered 126, not 128.
  def test_variant_period_charge
    db = database(variant("variant_period_charge"), "period_144")
    assert_equal %i[period_conservation period_conservation period_cut_invariance], labels(db)
    assert_includes violations(db, :period_cut_invariance), { ph: :host, me: :a, ax: 126, c: 144 }
  end

  # Open finding 1: the unspent part of a turn of an earlier period goes to
  # the new allowance.
  def test_variant_period_return
    db = database(variant("variant_period_return"), "explore_caps_both")
    assert_equal %i[allowance_over_cap period_conservation period_conservation period_cut_invariance
                    period_overdispatch period_overdispatch], labels(db)
    assert_includes violations(db, :allowance_over_cap), { a: :a, al: 32, c: 24 }
  end

  # The previous turn loop on the worked example: cut after 88, the turn
  # stops at 8 of credit, where its uncut twin has 8 left in its quantum and
  # runs on. The round spends 120 and carries 8.
  def test_variant_old_loop
    db = database(variant("variant_old_loop"), "cutoff_88")
    assert_equal %i[cut_invariance_less round_not_expected turn_ends_early], labels(db)
    assert_equal [{ me: :a, ux: 120, cr: 8, lf: 0, lu: 8, c: 1 }], violations(db, :cut_invariance_less)
    assert_includes violations(db, :round_not_expected), { a: :a, s: 120, c: 8 }
  end

  # The previous turn loop where the host cuts anywhere: a cut turn can also
  # spend more than the uncut one.
  def test_variant_old_loop_spends_more
    db = database(variant("variant_old_loop"), "cutoff_78")
    db = db.without(db.fetch(:cut_at))
    assert_equal %i[cut_invariance_less cut_invariance_more turn_ends_early], labels(db)
    assert_includes violations(db, :cut_invariance_more), { me: :a, ux: 120, cr: 8, lf: 8, lu: 2, c: 5 }
  end

  def test_variant_no_poll
    db = database(variant("variant_no_poll"), "cutoff_88")
    assert_equal %i[poll_distance], labels(db)
    assert_includes violations(db, :poll_distance), { me: :a, lf: 127, p: 32 }
  end

  def test_variant_rotate_always
    db = database(variant("variant_rotate_always"), "explore_procs_cap")
    assert_equal %i[process_passed_over], labels(db)
  end

  # The configuration constraints fire on configurations the design excludes.
  def test_configuration_is_checked
    db = database(program, "review_cap17")
    cap = db.fetch(:cap, app: :a)
    assert_includes labels(db.replace(cap, cap.with(fuel: 15))), :config_cap_below_maxstep
    assert_includes labels(db.with(text: "step_cost(app: :a, fuel: 17).")), :config_step_cost
    assert_includes labels(db.with(text: "step_cost(app: :a, fuel: 0).")), :config_step_cost
    carry = db.fetch(:carry_max)
    assert_includes labels(db.replace(carry, carry.with(fuel: 16))), :config_carry
    third = db.with(text: "app(id: :c, weight: 1, procs: 0).")
    assert_includes third.check(limits: LIMITS).findings.grep(Strata::Violation).map(&:label), :config_not_two_apps
  end

  # The names of phases, statuses, decisions and events are closed domains: a
  # case that misspells one has a finding, and a rule that does is not built.
  def test_names_are_checked
    db = database(program, "review_cap17")
    findings = db.with(text: "allow(event: :cutof).").check(limits: LIMITS).findings
    assert_equal [[Strata::Dangling, %i[event], :event]], findings.map { [_1.class, _1.columns, _1.target] }
    typo = "forbid sleeper if book(app: a, st: :sleep)."
    error = assert_raises(Strata::ProgramError) { Strata.program(text: [File.read(SPEC), typo]) }
    assert_match(/:sleep.*status/, error.message)
  end
end
