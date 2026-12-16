# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/ownership/test_ownership.rb
# Set OWNERSHIP_DEEP=1 to also explore cases/full.dl and cases/deep.dl.
# Set OWNERSHIP_STATS=1 to print the row and step counts that README.md quotes.

require "minitest/autorun"
require "strata"

class TestOwnership < Minitest::Test
  DIR = __dir__

  # Reachable states of each faithful case. README.md quotes these numbers.
  STATES = {
    "small.dl" => 2_718,
    "quota.dl" => 336,
    "loans.dl" => 3_008,
    "pair.dl" => 40_257,
    "full.dl" => 111_618,
    "deep.dl" => 192_231
  }.freeze

  PROGRAMS = Hash.new do |cache, variants|
    files = ["ownership.dl", *variants].map { File.join(DIR, _1) }
    cache[variants] = Strata.program(files: files)
  end

  DATABASES = Hash.new do |cache, (name, variants)|
    cache[[name, variants]] = PROGRAMS[variants].database(files: [File.join(DIR, "cases", name)])
  end

  def report(name, *variants) = DATABASES[[name, variants]].check
  def model(name) = DATABASES[[name, []]].check!

  # -- the faithful model: the complete list of findings is empty ------------

  def assert_clean(name)
    report = report(name)
    assert_equal [], report.findings.first(5).map(&:to_s)
    states = model(name).rows(:reach).count
    if ENV["OWNERSHIP_STATS"]
      puts format("%-9s states %d, derived rows %d, steps %d",
                  name, states, report.stats.rows, report.stats.steps)
    end
    assert_equal STATES.fetch(name), states
  end

  def test_small_has_no_findings = assert_clean("small.dl")
  def test_quota_has_no_findings = assert_clean("quota.dl")
  def test_loans_has_no_findings = assert_clean("loans.dl")
  def test_pair_has_no_findings = assert_clean("pair.dl")

  def test_full_has_no_findings
    skip "set OWNERSHIP_DEEP=1 to run" unless ENV["OWNERSHIP_DEEP"]
    assert_clean("full.dl")
  end

  def test_deep_has_no_findings
    skip "set OWNERSHIP_DEEP=1 to run" unless ENV["OWNERSHIP_DEEP"]
    assert_clean("deep.dl")
  end

  # A case that admission would refuse, or whose request generations cannot
  # skip, is reported before anything is explored.
  def test_bounds_are_checked
    bounds = <<~DL
      request_slot(id: 0). request_slot(id: 1). buffer(id: 0). buffer(id: 1).
      transfer_records(n: 1). proc_gen_max(n: 0). req_gen_modulus(n: 1).
      loan_quota(n: 0). block_quota(n: 2). rx_queue_depth(n: 1).
    DL
    findings = PROGRAMS[[]].database(text: bounds).check.findings
    assert_equal %i[blocks_not_covered generations_too_few records_not_covered],
                 findings.map(&:label).sort
  end

  # The state names and the design rules are closed domains (Strata R62): a
  # rule, a constraint or a variant that misspells one is refused when the
  # program is built, instead of matching nothing.
  def test_misspelt_names_are_refused
    { "reach(p: :alive)" => "pstate", "rval(st: :sumbitted_in)" => "rstate",
      "xval(st: :abandonned)" => "xstate", "bown(o: :devise)" => "bstate",
      "faithful(rule: :mach)" => "design_rule" }.each do |atom, domain|
      error = assert_raises(Strata::ProgramError) do
        Strata.program(files: [File.join(DIR, "ownership.dl")], text: "forbid misspelt if #{atom}.")
      end
      assert_match(/not a known value of domain #{domain},/, error.message)
    end
  end

  # -- the exploration is not vacuous ---------------------------------------

  def states(name, query, variable)
    model(name).query(query).map { _1.public_send(variable) }.uniq.sort
  end

  def reached?(name, query) = !model(name).query(query).to_a.empty?

  def test_every_component_state_is_reached
    assert_equal %i[dead exhausted live], states("loans.dl", "reach(p: s)", :s)
    assert_equal %i[cancelled completed free observed reserved submitted_in submitted_out timed_out],
                 states("loans.dl", "reach(r0:), rval(id: r0, st: s)", :s)
    assert_equal [0, 1, 2, 3], states("loans.dl", "reach(r0:), rval(id: r0, g: s)", :s)
    assert_equal %i[abandoned active done free late reserved],
                 states("loans.dl", "reach(x0:, x1:), xsel(x0:, x1:, xa:), xval(id: xa, st: s)", :s)
    assert_equal %i[borrowed device free held lent owned queued ready],
                 states("loans.dl", "reach(bf:), bown(bf:, b: 0, o: s)", :s)
    assert_equal [-1, 0, 1], states("loans.dl", "reach(lb: s)", :s)
  end

  # The ABA setup: the request in slot 0 is submitted while a transfer record
  # holds a completion for an earlier submission from the same slot.
  def test_aba_setup_is_reached
    assert reached?("small.dl", <<~DL)
      reach(p: :live, r0:, x0:, x1:), rval(id: r0, st:), submitted(st:),
      xsel(x0:, x1:, xa:), xval(id: xa, st: :late, rs: 0)
    DL
  end

  # The wrap with a skip: slot 0 is about to be released at the last
  # generation, and an abandoned transfer of the slot still names generation
  # 0. The release has to go to generation 1.
  def test_wrap_that_must_skip_is_reached
    assert reached?("small.dl", <<~DL)
      reach(p: :live, r0:, x0:, x1:), rval(id: r0, st: :observed, g: 2),
      xsel(x0:, x1:, xa:), xval(id: xa, st: :abandoned, rs: 0, rg: 0)
    DL
    assert reached?("small.dl", <<~DL)
      reach(r0:, x0:, x1:), rval(id: r0, st: :free, g: 1),
      xsel(x0:, x1:, xa:), xval(id: xa, st: :abandoned, rs: 0, rg: 0)
    DL
  end

  # A slot that a process held when it ended keeps counting: a restarted
  # process finds the request table of its app, not a new one.
  def test_request_generation_survives_a_restart
    assert_equal [0, 1, 2],
                 states("small.dl", "reach(p: :live, pg: 1, r0:), rval(id: r0, st: :free, g: s)", :s)
  end

  # Two transfers are abandoned by one process end.
  def test_one_end_abandons_two_transfers
    assert reached?("pair.dl", <<~DL)
      reach(p: :live, x0:, x1:), xval(id: x0, st: :active), xval(id: x1, st: :active)
    DL
  end

  # Checked in Ruby over every state of pair.dl and loans.dl:
  # - A request that is reserved or submitted has exactly one transfer record
  #   that still belongs to it, with the request's identity, and no record
  #   belongs to a request that does not wait.
  # - The block of a completed input request is `ready` in the pool's record,
  #   and no other block is.
  # - No request waits for a transfer unless the process is live.
  # - What admission promises: an app with quota left finds a free block,
  #   whatever is abandoned, and with a free request slot and no transfer
  #   abandoned a submission also finds a free record. The quota is counted
  #   here as the design states it, apart from the model's own relations.
  def test_structure_of_every_state
    %w[pair.dl loans.dl].each { assert_structure(model(_1)) }
  end

  WAITING = %i[reserved submitted_in submitted_out].freeze

  def assert_structure(m)
    rval = m.rows(:rval).to_h { [_1.id, _1] }
    xval = m.rows(:xval).to_h { [_1.id, _1] }
    bval = m.rows(:bval).to_h { [_1.id, [_1.b0, _1.b1]] }
    quota = m.rows(:block_quota).first.n
    m.rows(:reach).each do |s|
      records = [xval.fetch(s.x0), xval.fetch(s.x1)]
      requests = [rval.fetch(s.r0), rval.fetch(s.r1)]
      blocks = bval.fetch(s.bf)
      show = -> { s.to_h.inspect }
      requests.each_with_index do |request, slot|
        mine = records.select { _1.rs == slot && %i[reserved active done].include?(_1.st) }
        assert_equal WAITING.include?(request.st) ? 1 : 0, mine.size, show
        mine.each do |x|
          assert_equal [s.pg, request.g], [x.pg, x.rg], show
          assert_equal request.st == :reserved, x.st == :reserved, show
        end
        assert_equal :ready, blocks[request.rb], show if request.rb >= 0
      end
      assert_equal blocks.count(:ready), requests.count { _1.rb >= 0 }, show
      assert(requests.none? { WAITING.include?(_1.st) }, show) unless s.p == :live

      held = blocks.count { %i[held ready borrowed owned].include?(_1) } +
             records.count { %i[active done abandoned late].include?(_1.st) }
      assert_operator held, :<=, quota, show
      next unless held < quota

      assert_includes blocks, :free, show
      next unless s.p == :live && requests.any? { _1.st == :free }
      next if records.any? { %i[abandoned late].include?(_1.st) }

      assert(records.any? { _1.st == :free }, show)
    end
  end

  # -- reachable states behind README.md -------------------------------------

  # A submission returns Busy: the process is live with its request slot
  # free, and both transfer records are abandoned. The two abandoned
  # transfers also take up the block quota of two.
  def test_submission_can_be_busy
    assert reached?("small.dl", <<~DL)
      reach(p: :live, r0:, x0:, x1:), rval(id: r0, st: :free),
      xval(id: x0, st: :abandoned), xval(id: x1, st: :abandoned)
    DL
  end

  # The block of an abandoned transfer counts against the quota (13 "Requests
  # and transfers": "through the abandoned state if the request goes away").
  # With a quota of one: submit with block 0, time out while the transfer
  # stays active, observe and release the slot. The request slot, a transfer
  # record and block 1 are then all free, and the next submission is refused
  # for the quota alone: in no state are two transfer records in use or two
  # blocks out of the pool.
  def test_abandoned_transfer_fills_the_quota
    assert reached?("quota.dl", <<~DL)
      reach(p: :live, pg: 0, r0: "free g1", x0: "abandoned p0 s0 g0 b0", x1: "free", bf: "device,free")
    DL
    refute_second_block("quota.dl")
  end

  # The same after the interrupt has come and before the engine has processed
  # it (`late`), and when the request went away because its process ended:
  # the restarted process, generation 1, finds the quota still taken.
  def test_the_charge_outlives_the_request_and_the_process
    assert reached?("quota.dl", <<~DL)
      reach(p: :live, pg: 0, r0: "free g1", x0: "free", x1: "late p0 s0 g0 b0", bf: "device,free")
    DL
    assert reached?("quota.dl", <<~DL)
      reach(p: :live, pg: 1, r0: "free g1", x0: "abandoned p0 s0 g0 b0", x1: "free", bf: "device,free")
    DL
    refute_second_block("quota.dl")
  end

  def refute_second_block(name)
    refute reached?(name, <<~DL)
      reach(x0:, x1:), xval(id: x0, st: s0), in_use(st: s0), xval(id: x1, st: s1), in_use(st: s1)
    DL
    refute reached?(name, <<~DL)
      reach(bf:), bval(id: bf, b0: o0, b1: o1), o0 != :free, o1 != :free
    DL
  end

  # The quota is reached, and a completed input block is part of it.
  def test_completed_input_block_fills_the_quota
    assert reached?("small.dl", <<~DL)
      reach(p: :live, r0:, bf:), rval(id: r0, st: :completed, rb: 0),
      ledger(bf:, n: q), block_quota(n: q)
    DL
  end

  # -- broken variants: each named constraint fires -------------------------

  def violations(variant, name = "small.dl")
    findings = report(name, variant).findings
    assert(findings.all? { _1.is_a?(Strata::Violation) }, findings.first(3).map(&:to_s).inspect)
    findings
  end

  def labels(findings) = findings.map(&:label).uniq.sort

  # A violation with this label whose bindings include the given ones.
  def assert_witness(findings, label, bindings)
    assert(findings.any? { _1.label == label && _1.bindings.slice(*bindings.keys) == bindings },
           "no #{label} violation with #{bindings.inspect}")
  end

  def requests_in(findings, label)
    findings.select { _1.label == label }.map { _1.bindings.fetch(:r) }.uniq.sort
  end

  def test_variant_drop_late
    found = violations("variant_drop_late.dl")
    assert_equal %i[leak_at_quiescence not_one_owner], labels(found)
    # The process is gone, both records are free, and block 0 was never returned.
    assert_witness found, :leak_at_quiescence,
                   { x0: "free", x1: "free", bf: "device,free", b: 0, o: :device }
  end

  def test_variant_release_on_timeout
    found = violations("variant_release_on_timeout.dl")
    assert_equal %i[not_one_owner use_after_release], labels(found)
    # Block 0 is free while the abandoned transfer may still write it.
    assert_witness found, :use_after_release,
                   { x0: "abandoned p0 s0 g0 b0", bf: "free,free", lb: -1, st: :abandoned, b: 0, o: :free }
    # Block 0 has been handed to a second transfer.
    assert_witness found, :not_one_owner,
                   { p: :live, x0: "abandoned p0 s0 g0 b0", x1: "active p0 s0 g1 b0",
                     bf: "device,free", lb: -1, b: 0, rec0: 1, rec1: 1 }
  end

  def test_variant_slot_identity
    found = violations("variant_slot_identity.dl")
    assert_equal %i[misdelivery], labels(found)
    assert_equal ["misdelivered g0", "misdelivered g1", "misdelivered g2"],
                 requests_in(found, :misdelivery)
  end

  def test_variant_resume_after_expiry
    found = violations("variant_resume_after_expiry.dl")
    assert_equal %i[not_one_owner use_after_release], labels(found)
    # The process still views block 0 through its loan and the pool has it
    # free. These are all the bindings: no transfer record takes part.
    assert_includes found.select { _1.label == :use_after_release }.map(&:bindings),
                    { x0: "free", x1: "free", bf: "free,free", lb: 0, o: :free }
  end

  def test_variant_publish_twice
    found = violations("variant_publish_twice.dl")
    assert_equal %i[double_delivery], labels(found)
    assert_equal ["double g0", "double g1", "double g2"], requests_in(found, :double_delivery)
  end

  def test_variant_gen_wrap
    found = violations("variant_gen_wrap.dl")
    assert_equal %i[identity_not_unique misdelivery], labels(found)
    # Slot 0 has gone round: its new request has generation 0, and the
    # abandoned transfer of its first request still names generation 0.
    assert_witness found, :identity_not_unique,
                   { pg: 0, r0: "submitted_in g0", xa: "abandoned p0 s0 g0 b0", i: 0, g: 0 }
    assert_equal ["misdelivered g0", "misdelivered g1", "misdelivered g2"],
                 requests_in(found, :misdelivery)
  end

  def test_variant_quarantine_pool
    found = violations("variant_quarantine_pool.dl")
    assert_equal %i[capacity_not_reserved], labels(found)
    # One transfer is already abandoned and the process has another active.
    assert_witness found, :capacity_not_reserved,
                   { x0: "abandoned p0 s0 g0 b0", x1: "active p0 s0 g1 b1", a: 1, b: 1, c: 1 }
  end

  def test_variant_ready_uncharged
    found = violations("variant_ready_uncharged.dl", "quota.dl")
    assert_equal %i[over_quota], labels(found)
    # Block 0 is a completed input block that the process has not observed,
    # and it has taken block 1 as an owned block.
    assert_witness found, :over_quota, { x0: "free", x1: "free", bf: "ready,owned", n: 2, q: 1 }
  end

  # The behaviour before the second review: an abandoned transfer is not
  # charged.
  def test_variant_abandoned_uncharged
    found = violations("variant_abandoned_uncharged.dl", "quota.dl")
    assert_equal %i[over_quota], labels(found)
    # The transfer of the first request is abandoned with block 0, the slot
    # was released, and a second request has been submitted with block 1.
    assert_witness found, :over_quota,
                   { x0: "abandoned p0 s0 g0 b0", x1: "active p0 s0 g1 b1", bf: "device,device", n: 2, q: 1 }
  end
end
