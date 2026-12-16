# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/isa/test_isa.rb
require "minitest/autorun"
require "strata"

class TestIsa < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "isa.dl")
  PROGRAM = Strata.program(files: [RULES])

  # A case is a facts file. The table cases add rows to `opcode`; the program
  # cases (golden, alu, wide_ok, jump_forward_after_jmp) are valid programs.
  def db(*names, rules: PROGRAM) = rules.database(files: names.map { File.join(DIR, "cases", "#{_1}.dl") })

  # A rejected program is a valid case with one edit, so the finding belongs
  # to that edit alone: a unit given another value, units cut from the end,
  # a unit added, or the program's role changed.
  def reunit(database, prog, pc, value)
    old = database.fetch(:unit, prog: prog, pc: pc)
    database.replace(old, old.with(value: value))
  end

  def cut(database, prog, *pcs) = database.without(*pcs.map { database.fetch(:unit, prog: prog, pc: _1) })

  def rerole(database, prog, role)
    old = database.fetch(:program, id: prog)
    database.replace(old, old.with(role: role))
  end

  # isa.dl with pieces of its own text changed. A rules source's rows cannot
  # be removed by an edit (Strata R57), so a broken table or rule is a patch.
  def patched(changes)
    text = changes.reduce(File.read(RULES)) do |t, (old, new)|
      raise ArgumentError, "isa.dl has no #{old.inspect}" unless t.include?(old)

      t.sub(old) { new }
    end
    Strata.program(text: text, name: "isa.dl (patched)")
  end

  def summary(finding)
    case finding
    when Strata::Violation then [:violation, finding.label, finding.bindings]
    when Strata::Duplicate then [:duplicate, finding.relation, finding.key]
    when Strata::Missing then [:missing, finding.relation, finding.key]
    when Strata::Misfit then [:misfit, finding.row.to_h, finding.column]
    when Strata::Dangling then [:dangling, finding.row.to_h, *finding.columns]
    else finding
    end
  end

  def findings(database) = database.check.findings.map { summary(_1) }

  def model(*names) = db(*names).check!

  # ---- the table itself -------------------------------------------------

  def test_table_alone_is_clean
    assert_equal [], findings(db)
  end

  def test_table_shape
    m = model
    assert_equal 16, m.rows(:opcode).count
    assert_equal (0..15).to_a, m.rows(:opcode).map(&:number).sort
    assert_equal({ maxstep: 16, poll: 32, turn_size: 128 },
                 m.rows(:constant).to_h { [_1.name, _1.value] }.slice(:maxstep, :poll, :turn_size))
    assert_equal ["HALT"], m.rows(:opcode, test_only: 1).map(&:mnemonic)
    assert_equal [], m.rows(:opcode, collection_point: 1).to_a
    assert_equal [0x09, 0x0A, 0x0B], m.rows(:opcode).select { _1.cost == 2 }.map(&:number).sort
    assert_equal 8, m.rows(:family).count
    assert_equal (0..15).to_a, m.rows(:family_of, family: :bringup).map(&:number).sort
  end

  def test_forms
    m = model
    assert_equal({ none: 1, ab: 1, a: 1, ak: 2, as: 2, s: 2, k: 2, abk: 2 },
                 m.rows(:form).to_h { [_1.name, _1.units] })
    assert_equal :s, m.fetch(:form, name: :as).trailing
  end

  # A rule or constraint that names a mnemonic, form, trailing kind, flow,
  # role or family the table does not state is refused when the program is
  # built (closed domains, Strata R62).
  def test_misspelt_names_do_not_build
    { 'mnemonic: "LI", a: a, imm: imm)' => 'mnemonic: "LII", a: a, imm: imm)',
      "sem(mnemonic: m, flow: :jump)" => "sem(mnemonic: m, flow: :jmp)",
      "units: n, trailing: :none)." => "units: n, trailing: :nil).",
      "program(id: p, role: :app)" => "program(id: p, role: :application)",
      "family: :poll_profile)" => "family: :poll)" }.each do |old, new|
      assert_raises(Strata::ProgramError, new) { patched(old => new) }
    end
  end

  # A `sem` row for a mnemonic the table lacks is a reference to no opcode.
  def test_semantics_of_an_unknown_mnemonic
    rules = patched('sem(mnemonic: "NOP",  flow' => 'sem(mnemonic: "NOPE", flow')
    assert_equal [[:dangling, { mnemonic: "NOPE", flow: :seq, writes: 0 }, :mnemonic]], findings(db(rules: rules))
  end

  def test_duplicate_opcode_number
    assert_equal [[:duplicate, :opcode, { number: 3 }]], findings(db("dup_opcode"))
  end

  def test_cost_17
    assert_equal [[:violation, :cost_above_maxstep, { n: 16, c: 17, m: 16 }]], findings(db("cost_17"))
  end

  def test_cost_0
    assert_equal [[:violation, :cost_below_one, { n: 17, c: 0 }]], findings(db("cost_0"))
  end

  def test_opcode_outside_ranges
    assert_equal [[:violation, :opcode_outside_ranges, { n: 0x80 }]], findings(db("opcode_out_of_range"))
  end

  def test_wide_prefix_is_not_an_opcode
    assert_equal [[:violation, :opcode_outside_ranges, { n: 0xFF }],
                  [:violation, :wide_prefix_is_opcode, { n: 0xFF }]].sort_by(&:to_s),
                 findings(db("opcode_wide")).sort_by(&:to_s)
  end

  def test_halt_must_be_test_only
    rules = patched('mnemonic: "HALT",  form: :a,    cost: 1, collection_point: 0, test_only: 1' =>
                    'mnemonic: "HALT",  form: :a,    cost: 1, collection_point: 0, test_only: 0')
    assert_equal [[:violation, :halt_not_test_only, { n: 7 }]], findings(db(rules: rules))
  end

  def test_families_overlap
    rules = patched("lo: 0x20, hi: 0x2F" => "lo: 0x1F, hi: 0x2F")
    assert_equal [[:violation, :families_overlap,
                   { a: :arithmetic, l1: 0x10, h1: 0x1F, b: :calls, l2: 0x1F, h2: 0x2F }]],
                 findings(db(rules: rules))
  end

  def test_poll_and_turn_constants
    rules = patched("constant(name: :poll, value: 32)" => "constant(name: :poll, value: 15)",
                    "constant(name: :turn_size, value: 128)" => "constant(name: :turn_size, value: 8)")
    assert_equal [[:violation, :poll_below_maxstep, { p: 15, m: 16 }],
                  [:violation, :turn_below_maxstep, { t: 8, m: 16 }]],
                 findings(db(rules: rules))
  end

  # One label, two constraints: a form without a trailing unit has one unit,
  # a form with one has two.
  def test_form_units_mismatch
    rules = patched('form(name: :none, syntax: "",      units: 1' => 'form(name: :none, syntax: "",      units: 2')
    assert_equal [[:violation, :form_units_mismatch, { f: :none, u: 2, t: :none }]], findings(db(rules: rules))
    rules = patched('form(name: :k,    syntax: "k",     units: 2' => 'form(name: :k,    syntax: "k",     units: 1')
    assert_equal [[:violation, :form_units_mismatch, { f: :k, u: 1, t: :k }]], findings(db(rules: rules))
  end

  def test_test_only_outside_70_7f
    assert_equal [[:violation, :test_only_outside_70_7f, { n: 0x10, m: "X10" }]],
                 findings(db("test_only_misplaced"))
  end

  # ---- structural negatives on programs ---------------------------------

  # JNZ at 8 ends at 10; delta -5 lands on 5, inside LI r2,1.
  def test_branch_into_two_unit_instruction
    assert_equal [[:violation, :branch_target_not_start, { p: :golden, pc: 8, t: 5 }]],
                 findings(reunit(db("golden"), :golden, 9, 0xFFFB))
  end

  # JNZ at 8 ends at 10; delta +1 gives 11, just past the last instruction
  # (HALT at 10), which is not a branch target.
  def test_branch_just_past_last_instruction
    assert_equal [[:violation, :branch_target_not_start, { p: :golden, pc: 8, t: 11 }]],
                 findings(reunit(db("golden"), :golden, 9, 0x0001))
  end

  # 0x10 is in the arithmetic family range but not defined (in place of NOP).
  def test_undefined_opcode
    assert_equal [[:violation, :undefined_opcode, { p: :alu, pc: 11, u: 0x1000, op: 0x10 }]],
                 findings(reunit(db("alu"), :alu, 11, 0x1000))
  end

  # Second review F01: starts are one sequential pass, not cut at terminators.
  def test_forward_jump_after_jmp_accepted
    assert_equal [], findings(db("jump_forward_after_jmp"))
  end

  # An unreachable HALT after a JMP is still decoded, so in an installed app
  # it is reported as test-only.
  def test_unreachable_halt_after_jmp_decoded
    app = rerole(db("jump_forward_after_jmp"), :jmps, :app)
    assert_equal [], findings(app)
    assert_equal [[:violation, :test_only_in_app, { p: :jmps, pc: 4, op: 7, m: "HALT" }]],
                 findings(app.with(text: "unit(prog: :jmps, pc: 4, value: 0x0700).  # HALT r0"))
  end

  def test_halt_in_app
    assert_equal [[:violation, :test_only_in_app, { p: :golden, pc: 10, op: 7, m: "HALT" }]],
                 findings(rerole(db("golden"), :golden, :app))
  end

  # A role other than :test or :app names no row of `role`.
  def test_role_unknown
    assert_equal [[:dangling, { id: :golden, role: :lab }, :role]], findings(rerole(db("golden"), :golden, :lab))
  end

  # NOP uses neither nibble: B = 1, then A = 1.
  def test_reserved_nibble
    assert_equal [[:violation, :reserved_b_nonzero, { p: :alu, pc: 11, op: 0, b: 1, f: :none }]],
                 findings(reunit(db("alu"), :alu, 11, 0x0001))
  end

  def test_reserved_a_nibble
    assert_equal [[:violation, :reserved_a_nonzero, { p: :alu, pc: 11, op: 0, a: 1, f: :none }]],
                 findings(reunit(db("alu"), :alu, 11, 0x0010))
  end

  # Without its HALT the golden program falls through after JNZ.
  def test_runs_off_end
    assert_equal [[:violation, :runs_off_end, { p: :golden, pc: 8, op: 5, n: 2, len: 10 }]],
                 findings(cut(db("golden"), :golden, 10))
  end

  # JNZ needs a second unit and the code ends first.
  def test_truncated
    assert_equal [[:violation, :truncated_instruction, { p: :golden, at: 8, t: :s, q: 9 }],
                  [:violation, :runs_off_end, { p: :golden, pc: 8, op: 5, n: 2, len: 9 }]].sort_by(&:to_s),
                 findings(cut(db("golden"), :golden, 9, 10)).sort_by(&:to_s)
  end

  # Units numbered 0..10 and 12, with no unit 11.
  def test_unit_gap
    assert_equal [[:violation, :unit_gap, { p: :golden, pc: 12, q: 11 }]],
                 findings(db("golden").with(text: "unit(prog: :golden, pc: 12, value: 0x0000)."))
  end

  # SHR r0,32 in place of SHR r0,1.
  def test_shr_amount_below_32
    assert_equal [[:violation, :shift_amount_not_below_32, { p: :alu, pc: 9, k: 32 }]],
                 findings(reunit(db("alu"), :alu, 10, 0x0020))
  end

  # ---- design 0.4: the WIDE prefix ---------------------------------------

  def test_wide_prefix_accepted
    assert_equal [], findings(db("wide_ok"))
    m = model("wide_ok")
    assert_equal [0, 2, 4, 5, 7], m.rows(:start, prog: :wide).map(&:pc).sort
    assert_equal [[5, 3, 0x13, 0x24, 2]],
                 m.rows(:instr, prog: :wide, op: 3).map { [_1.pc, _1.op, _1.a, _1.b, _1.units] }
    assert_equal [[2, 5]], m.rows(:branch, prog: :wide).map { [_1.pc, _1.target] }
  end

  # JNZ at 2 ends at 4; delta +2 lands on 6, between the prefix at 5 and its
  # instruction.
  def test_branch_between_prefix_and_instruction
    assert_equal [[:violation, :branch_between_prefix_and_instruction, { p: :wide, pc: 2, t: 6 }]],
                 findings(reunit(db("wide_ok"), :wide, 3, 0x0002))
  end

  # A second prefix in place of the prefixed ADD.
  def test_double_prefix
    assert_equal [[:violation, :double_prefix, { p: :wide, pc: 5, q: 6, u: 0xFF34 }]],
                 findings(reunit(db("wide_ok"), :wide, 6, 0xFF34))
  end

  # A prefix whose nibbles are both zero changes nothing.
  def test_redundant_prefix
    assert_equal [[:violation, :redundant_prefix, { p: :wide, pc: 5 }]],
                 findings(reunit(db("wide_ok"), :wide, 5, 0xFF00))
  end

  # The code ends at the prefix.
  def test_prefix_without_instruction
    assert_equal [[:violation, :prefix_without_instruction, { p: :wide, pc: 5, q: 6 }]],
                 findings(cut(db("wide_ok"), :wide, 6, 7))
  end

  # ---- executable semantics ----------------------------------------------

  def test_alu_semantics
    assert_equal [], findings(db("alu"))
    m = model("alu")
    state = ->(spent) { (0..2).map { |i| m.fetch(:mslot, prog: :alu, sched: "whole", spent: spent, slot: i).value } }
    assert_equal [12, 10, 0], state.(2)
    assert_equal [12, 10, 12], state.(3)
    assert_equal [12, 10, 8], state.(4)
    assert_equal [14, 10, 8], state.(5)
    assert_equal [14, 10, 0], state.(6)
    assert_equal [14, 1, 0], state.(7)
    assert_equal [7, 1, 0], state.(8)
    assert_equal [7, 1, 0], state.(9)
    assert_equal [[7, 10]], m.rows(:outcome, prog: :alu, sched: "whole").map { [_1.result, _1.fuel] }
    (1..16).each do |g|
      assert_equal [[7, 10]], m.rows(:outcome, prog: :alu, sched: "u#{g}").map { [_1.result, _1.fuel] }
    end
  end

  # ---- the golden program ------------------------------------------------

  GOLDEN_TRACE = [
    # n, pc, op, r0, r1, r2, fuel spent before the step
    [0, 0, 0x01, 0, 0, 0, 0], [1, 2, 0x01, 3, 0, 0, 1], [2, 4, 0x01, 3, 0, 0, 2],
    [3, 6, 0x03, 3, 0, 1, 3], [4, 7, 0x04, 3, 3, 1, 4], [5, 8, 0x05, 2, 3, 1, 5],
    [6, 6, 0x03, 2, 3, 1, 6], [7, 7, 0x04, 2, 5, 1, 7], [8, 8, 0x05, 1, 5, 1, 8],
    [9, 6, 0x03, 1, 5, 1, 9], [10, 7, 0x04, 1, 6, 1, 10], [11, 8, 0x05, 0, 6, 1, 11],
    [12, 10, 0x07, 0, 6, 1, 12]
  ].freeze

  def test_golden_is_clean
    assert_equal [], findings(db("golden"))
  end

  def test_golden_decoding
    m = model("golden")
    assert_equal 11, m.fetch(:code_length, prog: :golden).units
    assert_equal [0, 2, 4, 6, 7, 8, 10], m.rows(:start, prog: :golden).map(&:pc)
    assert_equal [[0, 1, 0, 0, 3, 2], [2, 1, 1, 0, 0, 2], [4, 1, 2, 0, 1, 2], [6, 3, 1, 0, 0, 1],
                  [7, 4, 0, 2, 0, 1], [8, 5, 0, 0, -4, 2], [10, 7, 1, 0, 0, 1]],
                 m.rows(:instr, prog: :golden).map { [_1.pc, _1.op, _1.a, _1.b, _1.imm, _1.units] }
    assert_equal [[8, 6]], m.rows(:branch, prog: :golden).map { [_1.pc, _1.target] }
  end

  def test_golden_bytes_are_little_endian
    m = model("golden")
    bytes = m.rows(:code_byte, prog: :golden).sort_by(&:offset).map(&:value)
    assert_equal 22, bytes.size
    assert_equal [0x00, 0x01, 0x03, 0x00, 0x10, 0x01], bytes.first(6)
    assert_equal [0x00, 0x05, 0xFC, 0xFF, 0x10, 0x07], bytes.last(6)
  end

  def test_golden_trace
    m = model("golden")
    rows = m.rows(:trace, prog: :golden).sort_by(&:n).map { [_1.n, _1.pc, _1.op, _1.r0, _1.r1, _1.r2, _1.fuel] }
    assert_equal GOLDEN_TRACE, rows
  end

  def test_golden_result_and_fuel
    m = model("golden")
    assert_equal [[6, 13]], m.rows(:outcome, prog: :golden, sched: "whole").map { [_1.result, _1.fuel] }
  end

  def test_golden_grants_of_four
    m = model("golden")
    stops = m.rows(:stop, prog: :golden, sched: "four_then_one").sort_by(&:gi).map { [_1.gi, _1.pc, _1.spent] }
    assert_equal [[1, 7, 4], [2, 8, 8], [3, 10, 12]], stops
    assert_equal [[6, 13]], m.rows(:outcome, prog: :golden, sched: "four_then_one").map { [_1.result, _1.fuel] }
  end

  def test_golden_fuel_partition_invariance
    m = model("golden")
    (1..16).each do |g|
      out = m.rows(:outcome, prog: :golden, sched: "u#{g}").map { [_1.result, _1.fuel] }
      assert_equal [[6, 13]], out, "grant size #{g}"
    end
    assert_equal 18, m.rows(:outcome, prog: :golden).count
  end

  def test_broken_resume_violates_partition_invariance
    # Resume one unit too far after a stop: the run depends on the grants.
    rules = patched("mstate(prog: p, sched: s, spent: sp, gi: g2, left: z, pc: pc) if" =>
                    "mstate(prog: p, sched: s, spent: sp, gi: g2, left: z, pc: pc + 1) if")
    labels = findings(db("golden", rules: rules)).select { _1[0] == :violation }.map { _1[1] }.uniq
    assert_includes labels, :partition_dependent_result
    assert_includes labels, :partition_dependent_fuel
  end
end
