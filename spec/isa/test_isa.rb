# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/isa/test_isa.rb
require "minitest/autorun"
require "strata"
require_relative "float_vectors"
require_relative "integer_vectors"
require_relative "samples"

class TestIsa < Minitest::Test
  DIR = __dir__
  RULES = IsaSamples::RULES
  CODE_UNIT = IsaSamples::CODE_UNIT
  PROGRAM = IsaSamples.program
  MODELS = {}

  # A case is a facts file. The table cases add rows to `opcode`; the program
  # cases are valid programs, each with its processes.
  def db(*names, rules: PROGRAM) = IsaSamples.database(*names, rules:)

  # A model is checked once per set of cases and shared by the tests.
  def model(*names) = MODELS[names] ||= db(*names).check!

  # A refused program is a valid case with one edit (samples.rb), so each
  # refusal belongs to that edit alone.
  def sample(name) = IsaSamples.sample(name).first

  def recode(database, prog, at, bytes) = IsaSamples.recode(database, prog, at, bytes)
  def cut(database, prog, at) = IsaSamples.cut(database, prog, at)

  # A program of one function and a process :x of it, as text; each
  # instruction is its bytes in hex.
  def one(name, last_slot, instructions)
    at = 0
    code = instructions.map do |hex|
      size = hex.split.size
      at += size
      "code(at: #{at - size}, size: #{size}, value: 0x#{hex.delete(' ')})."
    end
    "program(id: :#{name}, role: :test) { function(id: 0, last_slot: #{last_slot}) { #{code.join(' ')} } }\n" \
      "process(id: :x, prog: :#{name}, entry: 0, scratch: 0).\n"
  end

  ENTER_FIRST = ["09 00", "0A", "07 00"].freeze
  LEAVE_UNOPENED = ["0A", "07 00"].freeze

  # isa.dl with pieces of its own text changed. A rules source's rows cannot
  # be removed by an edit (Strata R57), so a broken table or rule is a patch.
  def patched(changes)
    text = changes.reduce(File.read(RULES)) do |t, (old, new)|
      n = t.scan(old).size
      raise ArgumentError, "isa.dl has #{n} of #{old.inspect}, not one" unless n == 1

      t.sub(old) { new }
    end
    Strata.program(files: [CODE_UNIT, IsaSamples::OBJECT], text: text, name: "isa.dl (patched)")
  end

  # isa.dl without the one rule whose text begins with start (which holds
  # no period that ends a line): up to the first line after start that ends
  # in a period.
  def without_rule(start)
    text = File.read(RULES)
    from = text.index(start) or raise ArgumentError, "isa.dl has no #{start.inspect}"
    patched(text[from...(text.index(/\.\n/, from + start.size) + 2)] => "")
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

  # The kinds of finding, each with its relation or label, once each: the
  # complete list for a broken variant whose findings run into the hundreds
  # (one for each call of each schedule).
  def kinds(database)
    database.check.findings.map do |f|
      case f
      when Strata::Violation then [:violation, f.label]
      when Strata::Duplicate then [:duplicate, f.relation]
      when Strata::Missing then [:missing, f.relation]
      when Strata::Misfit then [:misfit, f.row.class.relation.name]
      when Strata::Dangling then [:dangling, f.row.class.relation.name]
      end
    end.uniq.sort
  end

  # ---- what tests read from a model -----------------------------------------

  def refusals(m, prog) = m.rows(:refusal, prog: prog).map { [_1.fn, _1.pass, _1.pc, _1.reason] }.sort

  # The refused form name of prog breaks these rules at pc of function 0, the
  # first of them reported, and no other.
  def assert_breaches(name, prog, pc, reasons)
    m = sample(name).check!
    assert_equal reasons.map { [0, pc, _1] }, refusals(m, prog).map { _1.values_at(0, 2, 3) }.sort_by { reasons.index(_1[2]) || 9 }, name
    assert_equal [[0, pc, reasons.first]], first(m, prog), name
  end

  def first(m, prog) = m.rows(:first_refusal, prog: prog).map { [_1.fn, _1.pc, _1.reason] }
  def calls(m, proc, sched) = m.rows(:call, proc: proc, sched: sched).sort_by(&:index).map { [_1.result, _1.left, _1.needed, _1.spent] }
  def final(m, proc, sched) = m.rows(:final, proc: proc, sched: sched).map { [_1.calls, _1.spent] }
  def points(m, proc) = m.rows(:point, proc: proc).sort_by(&:spent).map { [_1.spent, _1.pc, _1.status] }
  def slots(m, proc, spent) = m.rows(:slot, proc: proc, spent: spent).sort_by(&:slot).map(&:value)
  def ending(m, proc) = points(m, proc).last

  # A refused program: no finding, its complete refusal rows and its first.
  def assert_refused(database, prog, rows, first_row)
    m = database.check!
    assert_equal rows.sort, refusals(m, prog)
    assert_equal [first_row], first(m, prog)
    assert_equal [], m.rows(:admitted, prog: prog).to_a
    m
  end

  # ---- the table ------------------------------------------------------------

  def test_table_alone_is_clean
    assert_equal [], findings(db)
  end

  def test_table_shape
    m = model
    assert_equal [*0x00..0x0A, *0x0C..0x26, *0x30..0x3F, 0x40, *0x50..0x58, *0x60..0x6E, 0x70, *0x80..0xAF, *0xB0..0xB4, *0xC0..0xDF, *0xE0..0xEB], m.rows(:opcode).map(&:number).sort
    assert_equal({ maxstep: 16, poll: 32, turn_size: 512, trailing_unit_bytes: 2, slot_bits: 32,
                   region_marks: 16, operand_values: 256, call_words: 13, creation_chunk: 12, bulk_chunk: 8, walk_units: 16, walk_object: 2, walk_elements: 4, walk_text: 4, walk_bytes: 64, walk_commit: 2, origin_words: 3, record_pc_bits: 24,
                   device_argument_slots: 3, device_result_slots: 2, device_units_max: 13,
                   canonical_nan_f32: 0x7FC00000,
                   canonical_nan_real_high: 0x7FF80000, window_bits_max: 64, window_displacement_max: 1023 },
                 m.rows(:constant).to_h { [_1.name, _1.value] })
    assert_equal ["HALT"], m.rows(:opcode, test_only: 1).map(&:mnemonic)
    assert_equal %w[ALLOCN BUILD RESERVE], m.rows(:opcode, collection_point: 1).map(&:mnemonic).sort
    assert_equal %w[ALLOC ALLOCN ALLOCR ALLOCRN BUILD PUTV PUTZ RECV RECVBY RECVR REPLY RESERVE SEND SENDS SLEEP TIMER TRYALLOCRN WATCH], m.rows(:opcode, resumes: 1).map(&:mnemonic).sort
    assert_equal %w[RET TAILCALL TAILCALLC], m.rows(:opcode, pricing: :table_plus_count).map(&:mnemonic).sort
    assert_equal [0x09, 0x0A, *0x14..0x19, *0x30..0x34, 0x38, 0x39, 0x3A, 0x40, 0x52, 0x65, 0x83, 0x84, *0x88..0x8A, *0x94..0x97, *0xA0..0xA7, *0xAC..0xB3, 0xC9, 0xCC, 0xEB], m.rows(:opcode).select { _1.cost == 2 }.map(&:number).sort
    assert_equal [0x35, 0x36, 0x37, 0x3B, 0x3C, 0x3F, 0x57, 0x67, 0x8B, 0x8C, *0xCD..0xD2, 0xE0, 0xE1, 0xE4, 0xE5], m.rows(:opcode).select { _1.cost == 4 }.map(&:number).sort
    assert_equal [0x56], m.rows(:opcode).select { _1.cost == 8 }.map(&:number).sort
    assert_equal [0x62, 0x63, 0x66], m.rows(:opcode, pricing: :record).select { _1.cost == 9 }.map(&:number).sort
    assert_equal 10, m.rows(:family).count
    assert_equal [*0..10, *12..15], m.rows(:family_of, family: :bringup).map(&:number).sort
    assert_equal [*0x10..0x1F, *0xC0..0xDF], m.rows(:family_of, family: :integers).map(&:number).sort
    assert_equal [[0x10, 0x1F], [0xC0, 0xDF]],
                 m.rows(:family_range, family: :integers).map { [_1.lo, _1.hi] }.sort
    assert_equal [*0xB0..0xB4], m.rows(:family_of, family: :compare_branch).map(&:number).sort
  end

  # The places of the operand bytes, and the bytes of an instruction: seven
  # forms, by the operands and the trailing kind of the row, and the length
  # that each gives.
  def test_instruction_bytes
    m = model
    assert_equal({ a: 1, b: 2 }, m.rows(:operand_field).to_h { [_1.name, _1.at] })
    kinds = m.rows(:trailing).to_h { [_1.name, _1.bytes] }
    forms = m.rows(:opcode).map do |row|
      [[row.a, row.b].count { _1 != :none }, kinds.fetch(row.trailing), m.fetch(:length, mnemonic: row.mnemonic).bytes]
    end
    assert_equal({ [0, 0, 1] => 3, [1, 0, 2] => 11, [2, 0, 3] => 112, [0, 2, 3] => 2, [1, 2, 4] => 8, [1, 3, 5] => 1, [2, 2, 5] => 20,
                   [2, 3, 6] => 16, [2, 4, 7] => 4 }, forms.tally)
  end

  # The roles of an operand field, the bytes each trailing kind adds, and the
  # roles and range of two rows.
  def test_operands
    m = model
    assert_equal({ none: [0, 0, 0, 0], read: [1, 0, 0, 0], write: [0, 1, 0, 0], update: [1, 1, 0, 0],
                   immediate: [0, 0, 1, 0], read_pair: [2, 0, 0, 0], read_triple: [3, 0, 0, 0], write_triple: [0, 3, 0, 0],
                   update_pair: [2, 2, 0, 0], compare_pair: [2, 1, 0, 0], write_pair: [0, 2, 0, 0],
                   moved: [0, 0, 0, 1], payload: [1, 0, 0, 0], element_in: [1, 0, 0, 0],
                   element_out: [0, 1, 0, 0], record_closure: [2, 1, 0, 0],
                   base: [2, 0, 0, 0], window_out: [0, 1, 0, 0], view_out: [0, 3, 0, 0], view_in: [3, 0, 0, 0],
                   message_in: [1, 0, 0, 0], message_out: [0, 3, 0, 0], send_address: [2, 1, 0, 0], found_out: [0, 3, 0, 0],
                   message_by: [3, 4, 0, 0], timer_request: [3, 1, 0, 0], watched_device: [1, 1, 0, 0], target_out: [0, 4, 0, 0], reply_address: [3, 1, 0, 0], device_values: [1, 1, 0, 0],
                   scope: [5, 5, 0, 0], scope_result: [2, 1, 0, 0] },
                 m.rows(:operand).to_h { [_1.name, [_1.reads, _1.writes, _1.immediate, _1.counted]] })
    assert_equal({ none: 0, k: 2, s: 2, fn: 2, shape: 2, field: 3, window: 2, indexed: 3, descriptor: 2, operation: 3, field_addend: 4, indexed_addend: 4, byte_at: 2 }, m.rows(:trailing).to_h { [_1.name, _1.bytes] })
    ldw = m.fetch(:opcode, mnemonic: "LDW")
    assert_equal [0x40, :window, :window_out, :base, :table], [ldw.number, ldw.trailing, ldw.a, ldw.b, ldw.pricing]
    # The window unit: the width less one in 6 bits, so 1 to 64, and the
    # displacement in the other 10, so 0 to 1023.
    assert_equal [64, 1023], %i[window_bits_max window_displacement_max].map { m.fetch(:constant, name: _1).value }
    shr = m.fetch(:opcode, mnemonic: "SHR")
    assert_equal [:none, :update, :immediate, 0, 31], [shr.trailing, shr.a, shr.b, shr.low, shr.high]
    assert_equal %w[ADDO ADDO64 ADDOF ADDOI ALLOC ALLOCN ALLOCR ALLOCRN BUILD BUILDR BUILDW CALL CALLC CLOSE D2IM D2IN D2IP D2IZ D2LM D2LN D2LP D2LZ DEVICE DIV DIV64 DIVU DIVU64 ENTER EXPECT F2IM F2IN
                    F2IP F2IZ F2LM F2LN F2LP F2LZ FAULT FITS FITS64 FITU FITU64 FREEZE LDBY LDE LDEB LDED LDEH LDEHS LDEW LDF LDF2 LDF3 LDW LEAVE LEN MOD MOD64 MULO
                    MULO64 OPEN PUT PUT64 PUTV PUTZ QUOT QUOT64 RECV RECVBY RECVR REM REM64 REMU REMU64 REPLY RESERVE SEAL SEND SENDS STE STEB STED STEH STEW STF STF2 STF3 SUBO SUBO64 TAG TAILCALL TAILCALLC TIMER TRUNCW TRYALLOCRN WATCH],
                 m.rows(:opcode, faults: 1).map(&:mnemonic).sort
    # Every immediate and its range: shift counts below the width of A,
    # extensions from 1 to 31 bits, fits to 0 bits and up to below the width,
    # RET's count up to MAXSTEP less its cost of 3, derived, and FAULT's
    # fault numbers 1 to 11; a build's string, bytes or bits, and an integer
    # write's width less one. A compared constant takes every value of its field.
    immediates = (m.rows(:opcode, a: :immediate) + m.rows(:opcode, b: :immediate)).map(&:mnemonic)
    assert_equal({ "SHR" => [0, 31], "SHL" => [0, 31], "SAR" => [0, 31], "SEXT" => [1, 31],
                   "ZEXT" => [1, 31], "FITS" => [0, 31], "FITU" => [0, 31], "FAULT" => [1, 11], "SHL64" => [0, 63],
                   "SHR64" => [0, 63], "SAR64" => [0, 63], "FITS64" => [0, 63], "FITU64" => [0, 63],
                   "RET" => [0, 13], "TAILCALL" => [0, 13], "TAILCALLC" => [1, 13], "REV" => [2, 4], "REV64" => [2, 8],
                   "BUILD" => [0, 1], "BUILDR" => [0, 1], "PUT" => [0, 31], "PUT64" => [0, 63],
                   "JEQI" => [0, 255], "JLTI" => [0, 255] },
                 m.rows(:range).select { immediates.include?(_1.mnemonic) }
                  .to_h { [_1.mnemonic, [_1.low, _1.high]] })
    ret = m.fetch(:opcode, mnemonic: "RET")
    assert_equal [:none, :moved, :immediate, 3, :table_plus_count, 0],
                 [ret.trailing, ret.a, ret.b, ret.cost, ret.pricing, ret.high]
    # CALL names its record slot and a function; TAILCALL moves a count.
    assert_equal [[:fn, :write, :none, 3, :table], [:fn, :moved, :immediate, 3, :table_plus_count]],
                 %w[CALL TAILCALL].map { m.fetch(:opcode, mnemonic: _1) }.map { [_1.trailing, _1.a, _1.b, _1.cost, _1.pricing] }
    # A fit reads A and writes nothing.
    assert_equal [[:read, :immediate]] * 2, %w[FITS FITU].map { m.fetch(:opcode, mnemonic: _1) }.map { [_1.a, _1.b] }
    # The second forms: pairs, a count in one slot, a comparison writing the
    # first slot of A, a fit reading a pair.
    assert_equal({ update_pair: 19, compare_pair: 3, read_pair: 2, update: 1 },
                 m.rows(:opcode).select { (0xC7..0xDF).cover?(_1.number) }.map(&:a).tally)
    assert_equal %w[SARV64 SHLV64 SHRV64], m.rows(:opcode, a: :update_pair, b: :read).map(&:mnemonic).sort
    lih = m.fetch(:opcode, mnemonic: "LIH")
    assert_equal [:k, :update, :none], [lih.trailing, lih.a, lih.b]
  end

  # Only JMP, HALT, RET, TAILCALL and TAILCALLC cannot fall through; only
  # HALT and YIELD end a call whatever the frame. CALL and CALLC fall
  # through: the continuation is the next instruction.
  def test_flows
    m = model
    flow = ->(op) { m.fetch(:flow, name: op.flow) }
    assert_equal %w[FAULT HALT JMP RET TAILCALL TAILCALLC], m.rows(:opcode).reject { flow.(_1).falls_through == 1 }.map(&:mnemonic).sort
    assert_equal %w[FAULT HALT YIELD], m.rows(:opcode).reject { flow.(_1).continues == 1 }.map(&:mnemonic).sort
    assert_equal({ "JNZ" => :differs, "JEQ" => :equals, "JLT" => :below, "JEQI" => :equals, "JLTI" => :below },
                 m.rows(:branch_test).to_h { [_1.mnemonic, _1.jumps_if] })
    assert_equal %w[JEQI JLTI], m.rows(:compares_constant).map(&:mnemonic).sort
  end

  # Broken variants: a row that leaves out a fact of its step does not build.
  def test_a_row_must_state_every_fact_of_its_step
    %w[trailing: a: b: low: high: flow: faults: cost: pricing: collection_point: resumes:].each do |column|
      row = 'opcode(number: 0x00, mnemonic: "NOP",   trailing: :none, a: :none, b: :none, low: 0, ' \
            "high: 0, flow: :seq, faults: 0, cost: 1, pricing: :table, collection_point: 0, resumes: 0, test_only: 0)."
      cut = row.sub(/ #{column} [^,]+,/, "")
      refute_equal row, cut
      error = assert_raises(Strata::ProgramError) { patched(row => cut) }
      assert_match(/a fact of opcode lacks column #{column.delete_suffix(':')}\z/, error.message)
    end
  end

  def test_closed_sets
    m = model
    assert_equal [[:undefined_opcode, 1], [:truncated_instruction, 1],
                  [:unused_field_nonzero, 1], [:immediate_out_of_range, 1], [:slot_out_of_frame, 1],
                  [:function_id_out_of_range, 1], [:shape_not_accepted, 1], [:field_outside_shape, 1], [:descriptor_out_of_range, 1],
                  [:need_out_of_range, 1], [:operation_out_of_range, 1], [:operation_of_other_form, 1], [:test_only_in_app, 1], [:branch_target_not_start, 2],
                  [:runs_off_end, 2], [:scoped_call_apart, 2]],
                 m.rows(:reason).sort_by(&:rank).map { [_1.name, _1.pass] }
    assert_equal %i[entry_function_missing entry_frame_exceeds_stack entry_arguments_exceed_frame],
                 m.rows(:class_rule).sort_by(&:rank).map(&:name)
    assert_equal %i[overflow divide_by_zero bounds region_limit heap_limit object_too_large stack_limit loan_expired quota
                    unreachable bad_message],
                 m.rows(:fault).sort_by(&:number).map(&:name)
    assert_equal (1..11).to_a, m.rows(:fault).map(&:number).sort
    assert_equal({ out_of_fuel: 1, yielded: 1, waiting: 1, halted: 0, faulted: 0, returned: 0, stopped: 1 },
                 m.rows(:result).to_h { [_1.name, _1.ready] })
    assert_equal({ ready: 1, halted: 0, faulted: 0, returned: 0 }, m.rows(:status).to_h { [_1.name, _1.ready] })
  end

  # A rule or constraint that names a member of a closed domain the
  # specification does not state is refused when the program is built
  # (Strata R62).
  def test_misspelt_names_do_not_build
    { 'mnemonic: "LI", a: a, imm: imm)' => 'mnemonic: "LII", a: a, imm: imm)',
      "opcode(mnemonic: name, flow: :jump)" => "opcode(mnemonic: name, flow: :jmp)",
      "opcode(mnemonic: m, trailing: :s)." => "opcode(mnemonic: m, trailing: :sign).",
      "field: :b, value: v, operand: :payload), v != 0," => "field: :b, value: v, operand: :payloads), v != 0,",
      "program(id: p, role: :app)" => "program(id: p, role: :application)",
      "family: :poll_profile)" => "family: :poll)",
      "reason: :runs_off_end) if" => "reason: :runs_of_end) if",
      "result: :yielded, left: l" => "result: :yield, left: l",
      "fault: :bounds) if\n  window_load(proc: x, spent: sp, owner: ow, first: q, width: w)," =>
        "fault: :bound) if\n  window_load(proc: x, spent: sp, owner: ow, first: q, width: w),",
      "status: :halted) if" => "status: :ended) if",
      "message_span(prog: p, fn: f, pc: pc, field: :b, slots: n) if" => "message_span(prog: p, fn: f, pc: pc, field: :c, slots: n) if" }.each do |old, new|
      assert_raises(Strata::ProgramError, new) { patched(old => new) }
    end
  end

  def test_duplicate_opcode_number
    assert_equal [[:duplicate, :opcode, { number: 3 }]], findings(db("dup_opcode"))
  end

  def test_cost_17
    assert_equal [[:violation, :cost_above_maxstep, { n: 0x2E, c: 17, m: 16 }]], findings(db("cost_17"))
  end

  def test_cost_0
    assert_equal [[:violation, :cost_below_one, { n: 0x2F, c: 0 }]], findings(db("cost_0"))
  end

  def test_opcode_outside_ranges
    assert_equal [[:violation, :opcode_outside_ranges, { n: 0xEC }]], findings(db("opcode_out_of_range"))
  end

  # A kind of one byte, whose unit would reach into the next instruction.
  def test_trailing_kinds
    rules = patched("trailing(name: :k, bytes: 2)." => "trailing(name: :k, bytes: 1).")
    assert_equal [[:violation, :trailing_not_a_unit, { t: :k, k: 1, u: 2 }]], findings(db(rules:))
  end

  # A row that names B and no A: its B byte would stand where A's does in every
  # other row.
  def test_b_without_a
    rules = patched('mnemonic: "FAULT", trailing: :none, a: :immediate, b: :none' =>
                    'mnemonic: "FAULT", trailing: :none, a: :none, b: :immediate')
    assert_equal [[:violation, :b_without_a, { n: 0x70, r: :immediate }]], findings(db(rules:))
  end

  # A fit to 32 bits would always pass, but its row would let C shift a
  # word by 32.
  def test_immediate_reaches_width
    rules = patched("\"FITU\",  trailing: :none, a: :read, b: :immediate, low: 0, high: 31" =>
                    "\"FITU\",  trailing: :none, a: :read, b: :immediate, low: 0, high: 32")
    assert_equal [[:violation, :immediate_reaches_width,
                   { n: 0xC5, ra: :read, r: :immediate, hi: 32, x: 1, y: 0, m: "FITU", w: 32 }]],
                 findings(db(rules: rules))
    # The width is that of A: 64 for a pair.
    rules = patched("\"FITU64\", trailing: :none, a: :read_pair, b: :immediate, low: 0, high: 63" =>
                    "\"FITU64\", trailing: :none, a: :read_pair, b: :immediate, low: 0, high: 64")
    assert_equal [[:violation, :immediate_reaches_width,
                   { n: 0xDD, ra: :read_pair, r: :immediate, hi: 64, x: 2, y: 0, m: "FITU64", w: 32 }]],
                 findings(db(rules: rules))
  end

  # The exception for a compared constant holds for a row that is a
  # conditional branch with a test, and for no row that only claims to be
  # one. Each edit widens a shift or a fit to 255, or gives a branch a slot to
  # write, and then adds what would make the row look like a branch: the flow,
  # and then a test. The bound fires in each, and the other constraints with
  # it where the row is no branch. One edit for each column that makes a branch
  # leaves that column alone wrong; a shift and a fit that are a branch in
  # every column keep the bound by their numbers, and a branch whose test takes
  # B for a count of bits by its test.
  def test_only_a_compared_constant_is_exempt
    shr = 'mnemonic: "SHR",   trailing: :none, a: :update, b: :immediate, low: 0, high: 31, flow: :seq,'
    wide_shr = shr.sub("high: 31", "high: 255")
    fitu = 'mnemonic: "FITU",  trailing: :none, a: :read, b: :immediate, low: 0, high: 31, flow: :seq, faults: 1'
    fits = "faults: 1"
    below = "comparison(name: :below, of_numbers: 1)"
    wide_fitu = fitu.sub("high: 31", "high: 255")
    jlti = 'mnemonic: "JLTI", trailing: :s, a: :read,'
    tests = 'branch_test(mnemonic: "JLTI", jumps_if: :below).'
    tested = ->(name) { { tests => "#{tests} branch_test(mnemonic: \"#{name}\", jumps_if: :below)." } }
    { { shr => wide_shr } => [],
      { shr => wide_shr.sub(":seq", ":cond") } => [:conditional_without_test],
      { shr => wide_shr, **tested.("SHR") } => [:test_without_its_branch],
      { shr => wide_shr.sub(":seq", ":cond"), **tested.("SHR") } => [:test_without_its_branch],
      { shr => wide_shr.sub(":seq", ":cond").sub(":none", ":s"), **tested.("SHR") } => [:test_without_its_branch],
      { fitu => wide_fitu.sub(":seq", ":cond").sub(":none", ":s"), **tested.("FITU") } => [:test_without_its_branch],
      { fitu => wide_fitu.sub(":none", ":s").sub(fits, "faults: 0"), **tested.("FITU") } => [:edge_without_its_flow, :test_without_its_branch],
      { fitu => wide_fitu.sub(":seq", ":cond").sub(fits, "faults: 0"), **tested.("FITU") } => [:test_without_its_branch],
      { fitu => wide_fitu.sub(":seq", ":cond").sub(":none", ":s").sub(fits, "faults: 0"), **tested.("FITU") } => [],
      { shr => wide_shr.sub(":seq", ":cond").sub(":none", ":s").sub(":update", ":read"), **tested.("SHR") } => [],
      { below => below.sub("1", "0") } => [],
      { jlti => jlti.sub(":read", ":read_pair") } => [:test_without_its_branch],
      { jlti => jlti.sub(":read", ":update") } => [:test_without_its_branch],
      { tests => "" } => [:conditional_without_test] }.each do |edits, others|
      labels = kinds(db(rules: patched(edits))).map(&:last)
      assert_equal [:immediate_reaches_width, *others].sort, labels.uniq.sort, edits.values.first
    end
  end

  # A compared constant has the range of its field, from both ends.
  def test_compared_range
    { "JEQI" => ["low: 0", "low: 1"], "JLTI" => ["high: 255", "high: 254"] }.each do |name, (old, new)|
      row = "mnemonic: \"#{name}\", trailing: :s, a: :read, b: :immediate, low: 0, high: 255,"
      assert_equal [[:violation, :compared_range_not_the_field]],
                   kinds(db(rules: patched(row => row.sub(old, new))))
    end
  end

  def test_halt_must_be_test_only
    rules = patched('collection_point: 0, resumes: 0, test_only: 1' =>
                    'collection_point: 0, resumes: 0, test_only: 0')
    assert_equal [[:violation, :halt_not_test_only, { n: 7 }]], findings(db(rules: rules))
  end

  def test_collection_point_must_resume
    rules = patched('cost: 2, pricing: :table, collection_point: 1, resumes: 1' =>
                    'cost: 2, pricing: :table, collection_point: 1, resumes: 0')
    assert_equal [[:violation, :collection_point_not_resumable, { n: 0x34 }]], findings(db(rules: rules))
  end

  def test_families_overlap
    rules = patched("lo: 0x20, hi: 0x2F" => "lo: 0x1F, hi: 0x2F")
    assert_equal [[:violation, :families_overlap,
                   { a: :integers, l1: 0x10, h1: 0x1F, b: :calls, l2: 0x1F, h2: 0x2F }]],
                 findings(db(rules: rules))
  end

  # A frame record whose PC takes 25 bits leaves A 7 bits, too few for its
  # 256 values: a return would read back a smaller A and restore a base
  # above its caller's.
  def test_record_slot_does_not_fit
    rules = patched("constant(name: :record_pc_bits, value: n) if pc(bits: n)." =>
                    "constant(name: :record_pc_bits, value: 25).")
    assert_equal [[:violation, :record_slot_does_not_fit, { v: 256, s: 32, r: 25 }]],
                 findings(db(rules: rules))
  end

  def test_poll_and_turn_constants
    rules = patched("constant(name: :poll, value: 32)" => "constant(name: :poll, value: 15)",
                    "constant(name: :turn_size, value: 512)" => "constant(name: :turn_size, value: 8)")
    assert_equal [[:violation, :poll_below_maxstep, { p: 15, m: 16 }],
                  [:violation, :turn_below_maxstep, { t: 8, m: 16 }]],
                 findings(db(rules: rules))
  end

  # Each constraint on the window unit and the reversal's range, broken
  # alone: a width field of 5 bits leaves a bit and holds 32 widths; a
  # displacement field from bit 7 runs past the unit, and one from bit 5
  # overlaps the width; REV by up to 5 bytes, and REV64 from 1.
  def test_window_unit_and_reversal_constraints
    width = "window_field(name: :width,        shift: 0, width: 6)."
    displacement = "window_field(name: :displacement, shift: 6, width: 10)."
    rev = 'mnemonic: "REV",    trailing: :none, a: :update, b: :immediate, low: 2, high: 4,'
    rev64 = 'mnemonic: "REV64",  trailing: :none, a: :update_pair, b: :immediate, low: 2, high: 8,'
    {
      { width => width.sub("width: 6", "width: 5") } => %i[window_fields_leave_a_bit window_not_two_slots],
      { displacement => displacement.sub("shift: 6", "shift: 7") } => %i[window_field_outside_unit],
      { displacement => displacement.sub("shift: 6", "shift: 5") } => %i[window_fields_overlap],
      { rev => rev.sub("high: 4", "high: 5") } => %i[reversal_range_not_bytes_of_a],
      { rev64 => rev64.sub("low: 2", "low: 1") } => %i[reversal_range_not_bytes_of_a]
    }.each do |edits, names|
      assert_equal names, findings(db(rules: patched(edits))).map { _1[1] }.sort, edits.inspect
    end
  end

  def test_test_only_outside_70_7f
    assert_equal [[:violation, :test_only_outside_70_7f, { n: 0x4F, m: "X4F" }]],
                 findings(db("test_only_misplaced"))
  end

  # ---- programs: what a case can state ----------------------------------------

  # A code fact starts where another ends: one past the end of the code, one
  # inside another, and one whose value has more bytes than it states.
  def test_code_facts
    { "at: 25, size: 1, value: 0x00" => [:code_gap, { p: :golden, f: 0, a: 25 }],
      "at: 1, size: 3, value: 0x000300" => [:code_gap, { p: :golden, f: 0, a: 1 }],
      "at: 24, size: 1, value: 0x100" => [:code_value_outside_its_bytes, { p: :golden, f: 0, a: 24, n: 1, v: 0x100 }] }
      .each do |fact, (rule, bindings)|
      found = findings(db("golden").with(text: "code(prog: :golden, fn: 0, #{fact})."))
      assert_includes found, [:violation, rule, bindings], fact
      assert_equal [rule], found.filter_map { _1[1] if _1[0] == :violation }, fact
    end
  end

  def test_function_gap
    assert_equal [[:violation, :function_gap, { p: :golden, f: 2, g: 1 }]],
                 findings(db("golden").with(text: "function(prog: :golden, id: 2, last_slot: 0) { code(at: 0, size: 2, value: 0x0700). }"))
  end

  def test_function_without_code
    assert_equal [[:missing, :code, { prog: :golden, fn: 1 }]],
                 findings(db("golden").with(text: "function(prog: :golden, id: 1, last_slot: 0)."))
  end

  def test_code_before_zero
    assert_equal [[:misfit, { prog: :golden, fn: 0, at: -1, size: 1, value: 0 }, :at]],
                 findings(db("golden").with(text: "code(prog: :golden, fn: 0, at: -1, size: 1, value: 0x00)."))
  end

  # A role other than :test or :app names no row of `role`.
  def test_role_unknown
    assert_equal [[:dangling, { id: :golden, role: :lab }, :role]], findings(IsaSamples.rerole(db("golden"), :golden, :lab))
  end

  # ---- the decoder ----------------------------------------------------------

  def test_golden_decoding
    m = model("golden")
    assert_equal [[0, 0, 24]], m.rows(:span, prog: :golden).map { [_1.fn, _1.lo, _1.hi] }
    assert_equal [0, 4, 8, 12, 15, 18, 22], m.rows(:start, prog: :golden).map(&:pc).sort
    assert_equal [[0, "LI", 0, 0, 3, 4], [4, "LI", 1, 0, 0, 4], [8, "LI", 2, 0, 1, 4], [12, "ADD", 1, 0, 0, 3],
                  [15, "SUB", 0, 2, 0, 3], [18, "JNZ", 0, 0, -6, 4], [22, "HALT", 1, 0, 0, 2]],
                 m.rows(:instr, prog: :golden).sort_by(&:pc).map { [_1.pc, _1.mnemonic, _1.a, _1.b, _1.imm, _1.bytes] }
    assert_equal [[18, 12]], m.rows(:branch, prog: :golden).map { [_1.pc, _1.target] }
    assert_equal [:golden], m.rows(:admitted).map(&:prog)
  end

  # InstructionLayout writes every instruction of every admitted program of the
  # cases as the rules read it, and finds the target that they find.
  def test_the_layout_agrees_with_the_decoder
    layout = InstructionLayout.new(model("golden"))
    (IsaSamples::PROGRAM_CASES + IsaSamples::DESCRIPTOR_CASES).each do |name|
      m = model(name)
      code = m.rows(:code_byte).group_by(&:prog).transform_values { |rows| rows.sort_by(&:pc).map(&:value) }
      targets = m.rows(:branch).to_h { [[_1.prog, _1.pc], _1.target] }
      kinds = m.rows(:opcode).to_h { [_1.mnemonic, _1.trailing] }
      thirds = (m.rows(:index_slot) + m.rows(:field_index)).to_h { [[_1.prog, _1.pc], _1.to_h.values.last] }
      addends = m.rows(:addend).to_h { [[_1.prog, _1.pc], _1.value & 0xFF] }
      admitted = m.rows(:admitted).map(&:prog)
      m.rows(:instr).select { admitted.include?(_1.prog) }.each do |i|
        # The unit of a byte_at holds the index slot and the constant itself.
        after = kinds.fetch(i.mnemonic) == :byte_at ? [] : [*thirds[[i.prog, i.pc]], *addends[[i.prog, i.pc]]]
        trailing = kinds.fetch(i.mnemonic) == :none ? [] : [i.imm & 0xFFFF, *after]
        where = "#{i.prog}, PC #{i.pc}: #{i.mnemonic}"
        assert_equal code.fetch(i.prog)[i.pc, i.bytes], layout.bytes(i.mnemonic, i.a, i.b, *trailing), where
        assert_equal i.bytes, layout.length(i.mnemonic), where
        target = targets[[i.prog, i.pc]]
        assert_equal target, layout.target(i.pc, i.imm), where if target
      end
    end
  end

  # The golden program in its 24 bytes, a trailing unit with its low byte first.
  def test_golden_bytes
    assert_equal %w[01 00 03 00  01 01 00 00  01 02 01 00  03 01 00  04 00 02  05 00 FA FF  07 01],
                 model("golden").rows(:code_byte, prog: :golden).sort_by(&:pc).map { format("%02X", _1.value) }
  end

  # Byte fixture of the integers: LI r0,1; LIH r0,0x8000; MOV r1,r0;
  # SHL r1,0; MOV r2,r0; SHL r2,31, as the first bytes of
  # the shifts program, and the decoder's reading of them.
  def test_integer_bytes
    m = model("shifts")
    assert_equal %w[01 00 01 00  C6 00 00 80  02 01 00  1B 01 00  02 02 00  1B 02 1F],
                 m.rows(:code_byte, prog: :shifts).sort_by(&:pc).first(20).map { format("%02X", _1.value) }
    assert_equal [[0, "LI", 0, 0, 1, 4], [4, "LIH", 0, 0, 0x8000, 4], [8, "MOV", 1, 0, 0, 3],
                  [11, "SHL", 1, 0, 0, 3], [14, "MOV", 2, 0, 0, 3], [17, "SHL", 2, 31, 0, 3]],
                 m.rows(:instr, prog: :shifts).select { _1.fn.zero? }.sort_by(&:pc).first(6)
                  .map { [_1.pc, _1.mnemonic, _1.a, _1.b, _1.imm, _1.bytes] }
  end

  # A jump whose delta is its own length lands from its first byte, so the ADD
  # after it runs. Seeded failure: a delta counted from the end of its
  # instruction jumps over the ADD, and no rule of admission refuses it.
  def test_a_delta_counts_from_the_first_byte
    m = model("jump_own_length")
    assert_equal [[8, 11]], m.rows(:branch, prog: :jump_own_length).map { [_1.pc, _1.target] }
    assert_equal 3, m.fetch(:halt_value, proc: :jump_own_length).value
    rules = patched("target: pc + imm) if\n  instr(prog: p, fn: f, pc: pc, mnemonic: m, imm: imm)," =>
                    "target: pc + n + imm) if\n  instr(prog: p, fn: f, pc: pc, mnemonic: m, imm: imm, bytes: n),",
                    "ex_next(proc: x, spent: sp, pc: pc + imm) if\n  ex(proc: x, spent: sp, pc: pc, mnemonic: name, imm: imm)," =>
                    "ex_next(proc: x, spent: sp, pc: pc + n + imm) if\n  ex(proc: x, spent: sp, pc: pc, mnemonic: name, imm: imm, bytes: n),")
    seeded = db("jump_own_length", rules:).check!
    assert_equal [], refusals(seeded, :jump_own_length)
    assert_equal 1, seeded.fetch(:halt_value, proc: :jump_own_length).value
  end

  # The ends of a delta's range. Seeded failure: a unit read without its sign.
  def test_delta_range
    m = model("refusals")
    assert_equal [[32_767]], m.rows(:branch, prog: :jmp_far_ahead).map { [_1.target - _1.pc] }
    assert_equal [[-32_768]], m.rows(:branch, prog: :jmp_far_back).map { [_1.target - _1.pc] }
    rules = patched("value: k - shl(shr(k, w - 1), w)) if" => "value: k + 0 * w) if")
    assert_equal [[32_768]], db("refusals", rules:).check!.rows(:branch, prog: :jmp_far_back).map { [_1.target - _1.pc] }
  end

  def test_wide_frame_decoding
    m = model("wide_frame")
    assert_equal [0, 4, 7, 10, 14, 15], m.rows(:start, prog: :wide_frame).map(&:pc).sort
    assert_equal [[0, "LI", 255, 0], [4, "MOV", 200, 255], [7, "ADD", 16, 200], [10, "JNZ", 16, 0],
                  [14, "NOP", 0, 0], [15, "HALT", 16, 0]],
                 m.rows(:instr, prog: :wide_frame).sort_by(&:pc).map { [_1.pc, _1.mnemonic, _1.a, _1.b] }
  end

  # Function 1 is the bytes 6 to 11 of the code section; a PC counts from
  # the start of the section.
  def test_two_functions_decode
    m = model("two")
    assert_equal [[0, 0, 6], [1, 6, 12]], m.rows(:span, prog: :two).sort_by(&:fn).map { [_1.fn, _1.lo, _1.hi] }
    assert_equal [[0, 0], [0, 4], [1, 6], [1, 9]], m.rows(:start, prog: :two).map { [_1.fn, _1.pc] }.sort
    assert_equal [[1, 9, 6]], m.rows(:branch, prog: :two).map { [_1.fn, _1.pc, _1.target] }
  end

  # ---- admission: refusals are rows -------------------------------------------

  # End to end: the golden program cut after byte 20 is a
  # database with no finding, whose model gives the refusal rows and no run.
  def test_golden_cut_after_byte_20
    m = assert_refused(sample(:golden_cut_20), :golden,
                       [[0, 1, 18, :truncated_instruction], [0, 2, 18, :runs_off_end]], [0, 18, :truncated_instruction])
    assert_equal [], m.rows(:point, proc: :golden).to_a
    assert_equal [], m.rows(:call, proc: :golden).to_a
  end

  # Without its HALT the golden program falls through after JNZ.
  def test_runs_off_end
    assert_refused(sample(:golden_cut_22), :golden, [[0, 2, 18, :runs_off_end]], [0, 18, :runs_off_end])
  end

  # JNZ at 18: delta -9 lands on 9, inside LI r2,1.
  def test_branch_into_an_instruction
    assert_refused(sample(:golden_into_li), :golden,
                   [[0, 2, 18, :branch_target_not_start]], [0, 18, :branch_target_not_start])
  end

  # Delta +6 gives 24, just past the last instruction, which is no start.
  def test_branch_just_past_last_instruction
    assert_refused(sample(:golden_past_end), :golden,
                   [[0, 2, 18, :branch_target_not_start]], [0, 18, :branch_target_not_start])
  end

  def test_halt_in_app
    assert_refused(sample(:golden_app), :golden,
                   [[0, 1, 22, :test_only_in_app]], [0, 22, :test_only_in_app])
  end

  # LI r2 and SUB r0,r2 name slot 2 in a frame whose last slot is 1.
  def test_golden_with_last_slot_1
    assert_refused(sample(:golden_last_slot_1), :golden,
                   [[0, 1, 8, :slot_out_of_frame], [0, 1, 15, :slot_out_of_frame]], [0, 8, :slot_out_of_frame])
  end

  # 0x2F is in the range of the calls but not in the table (in place of NOP).
  def test_undefined_opcode
    assert_refused(sample(:alu_undefined), :alu, [[0, 1, 27, :undefined_opcode]], [0, 27, :undefined_opcode])
  end

  # SHR r1,32 in place of SHR r1,31 is above the top of its range. With A also
  # past the frame the instruction breaks two rules, and the immediate's ranks
  # first, so a count is judged before a span is derived.
  def test_immediate_out_of_range
    assert_refused(sample(:immediates_shr_32), :immediates,
                   [[0, 1, 10, :immediate_out_of_range]], [0, 10, :immediate_out_of_range])
    assert_refused(sample(:immediates_shr_32_slot_2), :immediates,
                   [[0, 1, 10, :immediate_out_of_range], [0, 1, 10, :slot_out_of_frame]],
                   [0, 10, :immediate_out_of_range])
  end

  # The top of SHR's range is admitted and shifts.
  def test_immediates
    m = model("immediates")
    assert_equal [[1, 0x8000], [1, 0]], [3, 4].map { slots(m, :immediates, _1) }
    assert_equal [5, 13, :halted], ending(m, :immediates)
    assert_equal 1, m.fetch(:halt_value, proc: :immediates).value
  end

  # ---- RET in the entry frame ------------------

  # Each RET moves its words to slot 0 upward, reading every source first,
  # and ends the process with the count returned; its price is 3 plus B,
  # also for a word already in place. Functions 0 to 3 of ret start at PCs
  # 0, 15, 18 and 25.
  def test_ret
    m = model("ret")
    assert_equal [5, 6, 7, 7], last_slots(m, :ret_three)[0, 4]
    assert_equal [9, 12, :returned], ending(m, :ret_three)
    assert_equal [3, 15, :returned], ending(m, :ret_none)
    assert_equal [5, 22, :returned], ending(m, :ret_in_place)
    assert_equal [4] + [0] * 15, last_slots(m, :ret_in_place)
    assert_equal [17, 29, :returned], ending(m, :ret_thirteen)
    assert_equal [1] + [0] * 15 + [1] + [0] * 15, last_slots(m, :ret_thirteen)
    assert_equal({ ret_three: 3, ret_none: 0, ret_in_place: 1, ret_thirteen: 13 },
                 m.rows(:returned_count).to_h { [_1.proc, _1.count] })
    # A RET of thirteen words needs MAXSTEP: a quantum of 15 runs the LI and
    # stops out of fuel needing 16; a quantum of 16 runs it.
    assert_equal [[:out_of_fuel, 14, 16, 1], [:out_of_fuel, 15, 16, 1]], calls(m, :ret_thirteen, "u15")[0, 2]
    assert_equal [[:out_of_fuel, 15, 16, 1], [:returned, 0, 0, 17]], calls(m, :ret_thirteen, "u16")[0, 2]
    assert_equal [[:returned, 79, 0, 17]], calls(m, :ret_thirteen, "whole")
  end

  # The counts and spans of RET: a count above its top is refused before a
  # span is derived from it; a span past the frame; an A that
  # names no slot.
  def test_ret_refusals
    assert_refused(sample(:ret_count_14), :ret, [[2, 1, 22, :immediate_out_of_range]],
                   [2, 22, :immediate_out_of_range])
    assert_refused(sample(:ret_count_16), :ret, [[3, 1, 29, :immediate_out_of_range]],
                   [3, 29, :immediate_out_of_range])
    assert_refused(sample(:ret_span_past_frame), :ret, [[2, 1, 22, :slot_out_of_frame]],
                   [2, 22, :slot_out_of_frame])
    assert_refused(sample(:ret_a_without_count), :ret, [[1, 1, 15, :unused_field_nonzero]],
                   [1, 15, :unused_field_nonzero])
  end

# The rules on a counted operand, each fired by a RET row broken in one
  # column: priced by the table alone, its A not counted, its B not an
  # immediate, its B counted, a top stated for its count.
  def test_count_rules
    ret = 'opcode(number: 0x22, mnemonic: "RET",   trailing: :none, a: :moved, b: :immediate, low: 0, high: 0, flow: :return, faults: 0, cost: 3, pricing: :table_plus_count,'
    broken = ->(old, new) { findings(db(rules: patched(ret => ret.sub(old, new)))) }
    assert_equal [[:violation, :count_without_its_price, { n: 0x22, r: :moved, k: :table }]],
                 broken.("pricing: :table_plus_count", "pricing: :table")
    assert_equal [[:violation, :price_without_its_count, { n: 0x22, r: :update }]],
                 broken.("a: :moved", "a: :update")
    assert_equal [[:violation, :count_not_in_b, { n: 0x22, r: :moved, rb: :read }]],
                 broken.("b: :immediate", "b: :read")
    assert_equal [[:violation, :count_top_stated, { n: 0x22, h: 13 }]], broken.("high: 0", "high: 13")
    assert_equal [[:violation, :count_not_in_b, { n: 0x22, r: :moved, rb: :moved }],
                  [:violation, :counted_in_b, { n: 0x22, r: :moved }]],
                 broken.("b: :immediate", "b: :moved").sort_by { _1[1] }
  end
  
  # Seeded failures. A RET that costs 4 plus its count moves at most 12
  # words: the move limit refuses the profile. A price without its count:
  # the thirteen-word RET runs in the first quantum of 4. A slot rule that
  # judges a span from a count above its top: the refusal of RET r15,14 also
  # names slot_out_of_frame.
  def test_ret_variants
    rules = patched("flow: :return, faults: 0, cost: 3," => "flow: :return, faults: 0, cost: 4,")
    assert_equal [[:violation, :moves_below_call_words, { n: 0x22, c: 4, m: 16, w: 13 }]],
                 findings(db(rules:))
    rules = patched("cost: c + b) if" => "cost: c) if")
    assert_equal [[:returned, 0, 0, 4]], calls(db("ret", rules:).check!, :ret_thirteen, "u4")[0, 1]
    rules = patched("  head(prog: p, fn: f, pc: pc, mnemonic: name), range(mnemonic: name, low: lo, high: hi),\n  n >= lo, n <= hi,\n  n > 0," => "  n > 0,")
    m = IsaSamples.sample(:ret_count_14, rules:).first.check!
    assert_equal [[2, 1, 22, :immediate_out_of_range], [2, 1, 22, :slot_out_of_frame]], refusals(m, :ret)
  end

  # ---- call and return below the entry frame ---------------------

  def stack_at(m, proc, spent) = m.rows(:stack_word, proc: proc, spent: spent).sort_by(&:index).map(&:value)
  def base_at(m, proc, spent) = m.fetch(:base, proc: proc, spent: spent).base
  def bases(m, proc) = points(m, proc).map { base_at(m, proc, _1[0]) }

  # CALL r2,1 writes its record, record slot 2 above the continuation PC 12,
  # and moves the base to 3, where function 1 finds its arguments 5 and 6;
  # its RET below the entry frame restores the base and the PC from the
  # record, and the caller finds the sum in slot 3. The functions of calls
  # start at PCs 0, 15, 21, 28, 41, 54 and 57.
  def test_call_and_return
    m = model("calls")
    assert_equal [[0, 0, :ready], [1, 4, :ready], [2, 8, :ready], [5, 15, :ready], [6, 18, :ready],
                  [10, 12, :ready], [14, 12, :returned]], points(m, :call_sum)
    assert_equal [0, 0, 0, 3, 3, 0, 0], bases(m, :call_sum)
    assert_equal [0, 0, 0x0200_000C, 5, 6, 0, 0, 0], stack_at(m, :call_sum, 5)
    assert_equal [5, 6], slots(m, :call_sum, 5)
    assert_equal [11, 0, 0x0200_000C, 11, 6, 0, 0, 0], stack_at(m, :call_sum, 14)
    assert_equal [[:returned, 82, 0, 14]], calls(m, :call_sum, "whole")
    # The CALL costs 3, and it ends the call of the interpreter only when
    # the next step does not fit.
    assert_equal [[:out_of_fuel, 1, 3, 2], [:out_of_fuel, 0, 1, 5]], calls(m, :call_sum, "u3")[0, 2]
  end

  # A CALL whose callee's frame would end past the stack faults with
  # StackLimit, paid, and writes nothing: function 2 calls itself with its
  # record in slot 1, at bases 2, 4 and 6 of a stack of 8 words, and the
  # fourth CALL, whose frame would end at word 10, faults.
  def test_call_stack_limit
    m = model("calls")
    assert_equal [[0, 21, :ready], [3, 21, :ready], [6, 21, :ready], [9, 21, :ready], [12, 21, :faulted]],
                 points(m, :call_deep)
    assert_equal [0, 2, 4, 6, 6], bases(m, :call_deep)
    record = 0x0100_0019
    assert_equal [0, record, 0, record, 0, record, 0, 0], stack_at(m, :call_deep, 12)
    assert_equal stack_at(m, :call_deep, 9), stack_at(m, :call_deep, 12)
    assert_equal :stack_limit, m.fetch(:fault_name, proc: :call_deep).fault
    assert_equal [[:faulted, 84, 0, 12]], calls(m, :call_deep, "whole")
  end

  # TAILCALL r2,2,1 moves its two words to slots 0 and 1 and continues in
  # function 1 at the same base, which returns from the entry frame. Called
  # from function 6, function 3's tail call leaves the record below its
  # frame alone, so function 1 returns to function 6.
  def test_tail_call
    m = model("calls")
    assert_equal [[0, 28, :ready], [1, 32, :ready], [2, 36, :ready], [7, 15, :ready], [8, 18, :ready],
                  [12, 18, :returned]], points(m, :tail_sum)
    assert_equal [0] * 6, bases(m, :tail_sum)
    assert_equal [15, 8, 7, 8], stack_at(m, :tail_sum, 12)
    assert_equal [[0, 57], [1, 61], [2, 65], [5, 28], [6, 32], [7, 36], [12, 15], [13, 18], [17, 69], [21, 69]],
                 points(m, :nested_tail).map { _1[0, 2] }
    assert_equal [0, 0, 0, 3, 3, 3, 3, 3, 0, 0], bases(m, :nested_tail)
    assert_equal [15, 0, 0x0200_0045, 15, 8, 7, 8, 0], stack_at(m, :nested_tail, 21)
    assert_equal({ tail_sum: 1, nested_tail: 1, call_sum: 1, two_levels: 1 },
                 m.rows(:returned_count).to_h { [_1.proc, _1.count] })
  end

  # Two levels: function 1 returns to function 0 at base 2, function 0 to
  # function 7 at base 0; function 8's RET moves its word from slot 1 to
  # slot 0, where function 7 finds it in slot 4.
  def test_return_to_a_called_frame
    m = model("calls")
    assert_equal [[0, 72], [3, 0], [4, 4], [5, 8], [8, 15], [9, 18], [13, 12], [17, 76], [18, 79], [19, 83],
                  [22, 90], [23, 93], [27, 87], [31, 87]], points(m, :two_levels).map { _1[0, 2] }
    assert_equal [0, 2, 2, 2, 5, 5, 2, 0, 0, 0, 4, 4, 0, 0], bases(m, :two_levels)
    assert_equal [0, 0x0100_004C, 0, 0, 0x0200_000C, 11, 6, 0, 0, 0], stack_at(m, :two_levels, 13)
    assert_equal [15, 0x0100_004C, 11, 0x0300_0057, 15, 15, 6, 0, 0, 0], stack_at(m, :two_levels, 31)
    assert_equal [[:returned, 65, 0, 31]], calls(m, :two_levels, "whole")
  end

  # Two LIs, then a TAILCALL of
  # thirteen words to a function whose 32 slots do not fit a stack of 16.
  # At a quantum of 2 + 15 the LIs commit and the call needs 16; at 2 + 16
  # the TAILCALL faults with StackLimit, leaving no fuel and the stack as
  # the LIs left it.
  def test_tail_call_stack_limit
    m = model("calls")
    assert_equal [[:out_of_fuel, 15, 16, 2]], calls(m, :tail_limit, "seventeen")
    assert_equal [[:faulted, 0, 0, 18]], calls(m, :tail_limit, "eighteen")
    assert_equal [18, 49, :faulted], ending(m, :tail_limit)
    assert_equal :stack_limit, m.fetch(:fault_name, proc: :tail_limit).fault
    assert_equal [0, 0, 9] + [0] * 11 + [10, 0], stack_at(m, :tail_limit, 18)
    assert_equal stack_at(m, :tail_limit, 2), stack_at(m, :tail_limit, 18)
  end

  # Admission of the call family: a function ID past the functions, of a
  # CALL and of a TAILCALL; a record slot past the frame beside an ID past
  # the functions (slot_out_of_frame ranks first); a CALL that ends its
  # function; a TAILCALL's count above 13 and its A with no count.
  def test_call_refusals
    assert_refused(sample(:calls_call_id_9), :calls, [[0, 1, 8, :function_id_out_of_range]],
                   [0, 8, :function_id_out_of_range])
    assert_refused(sample(:calls_tail_id_ffff), :calls, [[3, 1, 36, :function_id_out_of_range]],
                   [3, 36, :function_id_out_of_range])
    assert_refused(sample(:calls_slot_and_id), :calls,
                   [[0, 1, 8, :slot_out_of_frame], [0, 1, 8, :function_id_out_of_range]], [0, 8, :slot_out_of_frame])
    assert_refused(sample(:calls_call_last), :calls, [[0, 2, 8, :runs_off_end]], [0, 8, :runs_off_end])
    assert_refused(sample(:calls_tail_count_14), :calls, [[3, 1, 36, :immediate_out_of_range]],
                   [3, 36, :immediate_out_of_range])
    assert_refused(sample(:calls_tail_a_without_count), :calls, [[3, 1, 36, :unused_field_nonzero]],
                   [3, 36, :unused_field_nonzero])
  end

  # Seeded failures. A CALL that commits without its StackLimit check, and
  # a TAILCALL that checks a frame of one slot: the frame they make has
  # slots with no word of the stack under them (Missing slot, the coverage
  # that states the frame invariant), and the CALL writes past the stack. A
  # record holding the PC of the CALL itself: return_not_to_its_call. A RET
  # that restores the base without the record slot: the caller's frame,
  # two words too high, runs past the stack. A RET that resets the base to
  # the start of the stack: function 0 resumes in function 7's frame.
  def test_call_variants
    call = "  opcode(mnemonic: name, flow: :call), constant(name: :record_pc_bits, value: r),\n" \
           "  callee_frame(proc: x, spent: sp, hi: hi), stack_words(proc: x, words: w), hi <= w.\n"
    limit = "fault_of(proc: x, spent: sp, fault: :stack_limit) if\n" \
            "  callee_frame(proc: x, spent: sp, hi: hi), stack_words(proc: x, words: w), hi > w.\n"
    rules = patched(call => "  opcode(mnemonic: name, flow: :call), constant(name: :record_pc_bits, value: r).\n",
                    limit => "")
    assert_equal [%i[dangling stack_word], %i[missing outcome], %i[missing slot]], kinds(db("calls", rules:))
    rules = patched("callee_frame(proc: x, spent: sp, lo: b, hi: b + l + 1) if" =>
                    "callee_frame(proc: x, spent: sp, lo: b, hi: b + 1 + 0 * l) if")
    assert_equal [%i[missing slot]], kinds(db("calls", rules:))
    rules = patched("value: shl(a, r) + pc + n) if" => "value: shl(a, r) + pc + 0 * n) if")
    assert_equal [%i[violation return_not_to_its_call]], kinds(db("calls", rules:))
    rules = patched("base: b - 1 - shr(r, w)) if" => "base: b - 1 - 0 * shr(r, w)) if")
    assert_equal [%i[dangling stack_word], %i[missing slot], %i[missing stack_word], %i[missing step]],
                 kinds(db("calls", rules:))
    rules = patched("base: b - 1 - shr(r, w)) if" => "base: 0 * (b - 1 - shr(r, w))) if")
    assert_equal [%i[violation return_not_to_its_call]], kinds(db("calls", rules:))
  end

  # ---- a named language fault -------------------------------------

  # FAULT n ends the process with the fault numbered n, paid: after LI r0,7
  # the FAULT 3 of function 0 faults with Bounds at PC 4 and writes nothing,
  # and the RET after it never runs. FAULT 1 and FAULT 10, the ends of the
  # range, fault with Overflow and Unreachable. The FAULT is paid before it
  # faults: a quantum of 0 runs nothing and leaves it pending, needing 1; a
  # quantum that pays for the LI alone stops before it.
  def test_named_faults
    m = model("faults")
    assert_equal [:faults], m.rows(:admitted).map(&:prog)
    assert_equal [[0, 0, :ready], [1, 4, :ready], [2, 4, :faulted]], points(m, :fault_bounds)
    assert_equal [7], slots(m, :fault_bounds, 2)
    assert_equal [[0, 9, :ready], [1, 9, :faulted]], points(m, :fault_overflow)
    assert_equal [[0, 11, :ready], [1, 11, :faulted]], points(m, :fault_unreachable)
    assert_equal({ fault_bounds: :bounds, fault_overflow: :overflow, fault_unreachable: :unreachable },
                 m.rows(:fault_name).to_h { [_1.proc, _1.fault] })
    assert_equal [[:out_of_fuel, 0, 1, 1]], calls(m, :fault_bounds, "one")
    # A call of an ended process pays nothing and answers its end again.
    assert_equal [[:faulted, 0, 0, 2]] + [[:faulted, 2, 0, 2]] * 2, calls(m, :fault_bounds, "twos")
    assert_equal [[:faulted, 94, 0, 2]], calls(m, :fault_bounds, "whole")
    assert_equal [[:out_of_fuel, 0, 1, 0]], calls(m, :fault_unreachable, "zero")
    assert_equal [[:faulted, 0, 0, 1]], calls(m, :fault_unreachable, "one")
  end

  # Admission: FAULT 0, FAULT 12 and FAULT 19 name no fault,
  # refused as immediates out of their range.
  def test_fault_refusals
    %i[faults_fault_0 faults_fault_12 faults_fault_19].each do |name|
      assert_refused(sample(name), :faults, [[0, 1, 4, :immediate_out_of_range]], [0, 4, :immediate_out_of_range])
    end
  end

  # Byte fixture of the faults program and the decoder's reading of it:
  # FAULT's number is its one operand, in A.
  def test_fault_bytes
    m = model("faults")
    assert_equal %w[01 00 07 00  70 03  22 00 01  70 01  70 0A],
                 m.rows(:code_byte, prog: :faults).sort_by(&:pc).map { format("%02X", _1.value) }
    assert_equal [[0, "LI", 0, 0, 7, 4], [4, "FAULT", 3, 0, 0, 2], [6, "RET", 0, 1, 0, 3],
                  [9, "FAULT", 1, 0, 0, 2], [11, "FAULT", 10, 0, 0, 2]],
                 m.rows(:instr, prog: :faults).sort_by(&:pc).map { [_1.pc, _1.mnemonic, _1.a, _1.b, _1.imm, _1.bytes] }
  end

  # ---- the object family's first rows ---------------------------

  def test_fields_admitted
    m = model("fields")
    assert_equal [], refusals(m, :fields)
    assert_equal [[:fields]], m.rows(:admitted).map { [_1.prog] }
    assert_equal [[3, 1], [9, 0], [25, 0], [31, 1]],
                 m.rows(:field_index, prog: :fields).map { [_1.pc, _1.index] }.sort
    assert_equal [3, 6, 6, 5, 5, 6], m.rows(:head, prog: :fields).sort_by(&:pc).first(6).map(&:bytes)
  end

  # Each sample breaks one rule at one instruction: a shape of a kind the row
  # does not accept, a built-in shape (the loan descriptor, the byte string),
  # an ID past the table, a field past its shape's payload (into a slot above
  # 15, at a word index whose sum with the width passes 8 bits, a store at word 1 of
  # a cell of one word and at word 0 of a cell of none), and the code ending
  # before the word index of a field.
  def test_fields_refused
    {
      fields_store_constructor: [9, :shape_not_accepted],
      fields_load_loan_descriptor: [3, :shape_not_accepted],
      fields_store_loan_descriptor: [9, :shape_not_accepted],
      fields_load_array: [3, :shape_not_accepted],
      fields_length_byte_string: [15, :shape_not_accepted],
      fields_length_past_table: [15, :shape_not_accepted],
      fields_load_past_payload: [3, :field_outside_shape],
      fields_load_index_255: [3, :field_outside_shape],
      fields_store_index_1: [9, :field_outside_shape],
      fields_store_empty_cell: [9, :field_outside_shape]
    }.each do |name, (pc, reason)|
      assert_refused(sample(name), :fields, [[0, 1, pc, reason]], [0, pc, reason])
    end
    assert_refused(sample(:fields_cut_in_field), :fields,
                   [[0, 1, 3, :truncated_instruction], [0, 2, 3, :runs_off_end]],
                   [0, 3, :truncated_instruction])
  end

  # ---- static allocation and the reservation balance ---------------------

  def balances(m, prog) = m.rows(:balance, prog: prog).map { [_1.pc, _1.words] }.sort

  def verifier_breaches(m, prog) = m.rows(:verifier_breach, prog: prog).map { [_1.fn, _1.pc, _1.rule] }.sort

  # RESERVE 6 covers 3 + 2 + 1 words to the last word; each instruction has
  # one balance, and HALT, which does not fall through, follows the last
  # allocation at zero.
  def test_allocation_admitted_and_verified
    m = model("allocation")
    assert_equal [], refusals(m, :allocation)
    assert_equal [[0, 0], [3, 6], [8, 3], [13, 1], [18, 0]], balances(m, :allocation)
    assert_equal [[3, 3], [8, 2], [13, 1]], m.rows(:figure, prog: :allocation).map { [_1.pc, _1.words] }.sort
    assert_equal [], verifier_breaches(m, :allocation)
    assert_equal %i[allocation], m.rows(:verified).map(&:prog).select { _1 == :allocation }
  end

  # The verifier's forbidden samples: the loop (the back edge
  # makes the allocation's balance zero), an allocation at the target of a
  # conditional branch after a RESERVE (the one on the fall-through
  # admitted), a RESERVE one word short and a RESERVE of zero. Each is
  # admitted by admission and refused by the verifier; past a refusal the
  # pass carries zero, so after RESERVE 0 every allocation is refused.
  def test_allocation_exceeds_reservation
    m = model("allocation")
    assert_equal [[0, 3, :allocation_exceeds_reservation]], verifier_breaches(m, :reservation_loop)
    assert_equal [[0, 0], [3, 0], [8, 0], [12, 0]], balances(m, :reservation_loop)
    assert_equal [[0, 12, :allocation_exceeds_reservation]], verifier_breaches(m, :reservation_branch)
    assert_equal [[0, 0], [3, 4], [7, 4], [12, 0], [17, 0]], balances(m, :reservation_branch)
    { allocation_short_reserve: [13], allocation_unreserved: [3, 8, 13] }.each do |name, pcs|
      s = sample(name).check!
      assert_equal [], refusals(s, :allocation), name
      assert_equal(pcs.map { [0, _1, :allocation_exceeds_reservation] }, verifier_breaches(s, :allocation), name)
      assert_equal [], s.rows(:verified).select { _1.prog == :allocation }, name
    end
  end

  # Admission's samples: an allocation naming an array shape, a payload
  # whose second word lies past the frame (its first slot in it), and a
  # nonzero B for a shape of no payload words, which names no slot.
  def test_allocation_refused
    assert_refused(sample(:allocation_array), :allocation, [[0, 1, 3, :shape_not_accepted]], [0, 3, :shape_not_accepted])
    assert_refused(sample(:allocation_payload_past_frame), :allocation,
                   [[0, 1, 3, :slot_out_of_frame]], [0, 3, :slot_out_of_frame])
    assert_equal [], verifier_breaches(sample(:allocation_array).check!, :allocation)
    assert_refused(sample(:allocation_zero_payload_b), :allocation,
                   [[0, 1, 13, :unused_field_nonzero]], [0, 13, :unused_field_nonzero])
  end

  # The choice falls on the side that costs the other programs nothing: a row
  # that no fact places in the loop stands outside it.
  def test_a_step_stands_outside_the_loop_unless_it_is_placed_there
    assert_equal 1, db.check!.fetch(:in_loop, mnemonic: "MOV").holds
    seeded = db(rules: patched('loop_step(mnemonic: "MOV").' => "")).check!
    assert_equal 0, seeded.fetch(:in_loop, mnemonic: "MOV").holds
  end

  # The heap allocation of computed length: admitted with its inputs' span
  # ending in the frame's last slot, and with an
  # element of no slot; it ends a reservation and takes none. Refused: naming
  # a bitmap shape, and a span one slot past the frame. Seeded failures of the row's rules: ALLOCN also accepting a cell
  # (both forms), or a vector (no inputs of that kind).
  def test_computed_allocation
    m = model("allocation")
    assert_equal [], refusals(m, :computed_allocation)
    assert_equal [], verifier_breaches(m, :computed_allocation)
    assert_equal :ends, m.fetch(:balance_effect, mnemonic: "ALLOCN").effect
    assert_equal [[0, 0, 4], [0, 5, 1], [0, 10, 2], [1, 17, 4]],
                 m.rows(:inputs, prog: :computed_allocation).map { [_1.fn, _1.pc, _1.span] }.sort
    assert_refused(sample(:computed_allocation_bitmap), :computed_allocation,
                   [[0, 1, 0, :shape_not_accepted]], [0, 0, :shape_not_accepted])
    assert_refused(sample(:computed_allocation_past_frame), :computed_allocation,
                   [[0, 1, 0, :slot_out_of_frame]], [0, 0, :slot_out_of_frame])
    assert_refused(sample(:computed_allocation_packed_past_frame), :computed_allocation,
                   [[0, 1, 10, :slot_out_of_frame]], [0, 10, :slot_out_of_frame])
    both = 'accepts(mnemonic: "ALLOCN", kind: :array).'
    assert_equal [%i[violation creation_of_both_forms]],
                 kinds(db(rules: patched(both => "#{both} accepts(mnemonic: \"ALLOCN\", kind: :cell).")))
    assert_equal [%i[violation payload_of_unsized_kind]],
                 kinds(db(rules: patched(both => "#{both} accepts(mnemonic: \"ALLOCN\", kind: :vector).")))
  end

  # The builder rows: the program that reserves in one function and seals in
  # another is admitted, as is one whose write and seal follow no reserve,
  # since no rule judges their order; BUILD ends the reservation as the
  # collection point it is, and the others pass it on. Each operand past its
  # bound is refused by the rule of any instruction's operand.
  def test_build
    m = model("build")
    assert_equal [], refusals(m, :build)
    assert_equal [], verifier_breaches(m, :build)
    assert_equal %i[ends passes passes passes passes passes passes passes passes],
                 %w[BUILD BUILDR PUT PUT64 SEAL PUTV PUTZ BUILDW TRUNCW].map { m.fetch(:balance_effect, mnemonic: _1).effect }
    assert_equal [3, 3, 2, 3, 3, 12, 8, 4, 3], %w[BUILD BUILDR PUT PUT64 SEAL PUTV PUTZ BUILDW TRUNCW].map { m.fetch(:opcode, mnemonic: _1).cost }
    assert_equal %w[PUTV PUTZ], m.rows(:bulk_write).map(&:mnemonic).sort
    assert_equal({ committed: 0, too_large: 1, full: 2 }, m.rows(:append_outcome).to_h { [_1.name, _1.number] })
    { build_no_string: [0, 4, :immediate_out_of_range],
      build_count_past_frame: [1, 27, :slot_out_of_frame],
      build_put_33_bits: [1, 27, :immediate_out_of_range],
      build_put_65_bits: [1, 27, :immediate_out_of_range],
      build_pair_past_frame: [1, 27, :slot_out_of_frame],
      build_view_past_frame: [1, 33, :slot_out_of_frame],
      build_writer_past_frame: [4, 51, :slot_out_of_frame],
      build_truncate_past_frame: [4, 63, :slot_out_of_frame],
      build_append_past_frame: [4, 51, :slot_out_of_frame],
      build_refusal_inside: [4, 51, :branch_target_not_start],
      build_refusal_outside: [4, 51, :branch_target_not_start],
      build_copy_past_frame: [3, 45, :slot_out_of_frame],
      build_zeros_past_frame: [3, 47, :slot_out_of_frame] }.each do |name, (fn, pc, reason)|
      pass = reason == :branch_target_not_start ? 2 : 1
      assert_refused(sample(name), :build, [[fn, pass, pc, reason]], [fn, pc, reason])
    end
  end

  # Each constraint on the builder rows, broken alone: a reserve of either
  # space that names a third string, one that names only the second, a heap reserve that is no collection
  # point, and writes of up to 31 bits of a slot and from 2 bits of a pair; a
  # copy and a zero fill each priced a unit below its chunk's words; a reserve
  # that is refused with no edge, an edge on a row that goes on in sequence, and such a refusal on a row of
  # the integers.
  def test_build_constraints
    build = 'mnemonic: "BUILD", trailing: :none, a: :read, b: :immediate, low: 0, high: 1,'
    buildr = build.sub('"BUILD"', '"BUILDR"')
    heap = 'cost: 3, pricing: :table, collection_point: 1,'
    put = 'mnemonic: "PUT", trailing: :none, a: :read, b: :immediate, low: 0, high: 31,'
    put64 = 'mnemonic: "PUT64", trailing: :none, a: :read_pair, b: :immediate, low: 0, high: 63,'
    putv = 'cost: 12, pricing: :table, collection_point: 0, resumes: 1'
    buildw = 'mnemonic: "BUILDW", trailing: :s,'
    append = 'a: :update, b: :read_pair, low: 0, high: 0, flow: :refusal,'
    fits = 'mnemonic: "FITS64", trailing: :none, a: :read_pair, b: :immediate, low: 0, high: 63, flow: :seq,'
    putz = 'cost: 8, pricing: :table, collection_point: 0, resumes: 1'
    { { build => build.sub("high: 1", "high: 2") } => :build_range_not_the_strings,
      { build => build.sub("low: 0", "low: 1") } => :build_range_not_the_strings,
      { buildr => buildr.sub("high: 1", "high: 2") } => :build_range_not_the_strings,
      { heap => heap.sub("collection_point: 1", "collection_point: 0") } => :heap_build_not_collection_point,
      { put => put.sub("high: 31", "high: 30") } => :put_range_not_bits_of_a,
      { put64 => put64.sub("low: 0", "low: 1") } => :put_range_not_bits_of_a,
      { putv => putv.sub("cost: 12", "cost: 7") } => :bulk_chunk_unpaid,
      { putz => putz.sub("cost: 8", "cost: 7") } => :bulk_chunk_unpaid,
      { buildw => buildw.sub("trailing: :s", "trailing: :k") } => :refusal_without_its_edge,
      { append => append.sub(":refusal", ":seq") } => :edge_without_its_flow,
      { fits => fits.sub("trailing: :none", "trailing: :s").sub(":seq", ":refusal") } => :refusal_outside_the_builders }.each do |edits, label|
      assert_equal [[:violation, label]], kinds(db(rules: patched(edits)))
    end
  end

  # The region allocation of computed length: ALLOCN's inputs, admitted with
  # the span ending in the frame's last slot, and
  # with an element of no slot. It is no collection point and passes the
  # reservation on, so the ALLOC after it takes from the RESERVE before it.
  # Refused: naming a bitmap shape, and a span one slot past the frame. Seeded failure: the passing clause excluding every
  # creation leaves the row no balance_effect.
  def test_region_allocation
    m = model("allocation")
    assert_equal [], refusals(m, :region_allocation)
    assert_equal [], verifier_breaches(m, :region_allocation)
    assert_equal :passes, m.fetch(:balance_effect, mnemonic: "ALLOCRN").effect
    assert_equal [[0, 3, 4], [0, 8, 1], [0, 13, 1], [1, 20, 4]],
                 m.rows(:inputs, prog: :region_allocation).map { [_1.fn, _1.pc, _1.span] }.sort
    assert_equal [[0, 0], [3, 2], [8, 2], [13, 0], [18, 0], [20, 0], [25, 0]], balances(m, :region_allocation)
    assert_refused(sample(:region_allocation_bitmap), :region_allocation,
                   [[0, 1, 3, :shape_not_accepted]], [0, 3, :shape_not_accepted])
    assert_refused(sample(:region_allocation_past_frame), :region_allocation,
                   [[0, 1, 3, :slot_out_of_frame]], [0, 3, :slot_out_of_frame])
    clause = "collection_point: 0), not heap_fixed_payload(mnemonic: m),"
    assert_equal [%i[missing balance_effect]],
                 kinds(db(rules: patched(clause => "collection_point: 0), not opcode(mnemonic: m, b: :payload),")))
  end

  # The region allocation of fixed payload (ALLOCR) and the checked region
  # allocation of computed length (TRYALLOCRN): ALLOC's and ALLOCN's inputs,
  # no collection point, and the reservation passed on, so the ALLOC after
  # them takes from the RESERVE before them. Refused: ALLOCR naming an array
  # shape, its payload one slot past the frame, and TRYALLOCRN naming a
  # bitmap shape. Seeded failure: ALLOCR left out of the region creations
  # takes from the reservation as ALLOC does, which the verifier then finds
  # short at the ALLOC after it; ALLOCR made a collection point breaks
  # region_creation_collects.
  def test_region_creation
    m = model("allocation")
    assert_equal [], refusals(m, :region_creation)
    assert_equal [], verifier_breaches(m, :region_creation)
    assert_equal %w[ALLOCR ALLOCRN BUILDR RECVR TRYALLOCRN], m.rows(:region_creation).map(&:mnemonic).sort
    assert_equal :passes, m.fetch(:balance_effect, mnemonic: "ALLOCR").effect
    assert_equal :passes, m.fetch(:balance_effect, mnemonic: "TRYALLOCRN").effect
    assert_equal [[0, 3, 1], [0, 8, 4], [0, 13, 1]],
                 m.rows(:inputs, prog: :region_creation).map { [_1.fn, _1.pc, _1.span] }.sort
    assert_equal [[0, 0], [3, 2], [8, 2], [13, 2], [18, 0]], balances(m, :region_creation)
    assert_refused(sample(:region_creation_array), :region_creation,
                   [[0, 1, 3, :shape_not_accepted]], [0, 3, :shape_not_accepted])
    assert_refused(sample(:region_creation_past_frame), :region_creation,
                   [[0, 1, 3, :slot_out_of_frame]], [0, 3, :slot_out_of_frame])
    assert_refused(sample(:region_creation_checked_bitmap), :region_creation,
                   [[0, 1, 8, :shape_not_accepted]], [0, 8, :shape_not_accepted])
    seeded = db("allocation", rules: patched('region_creation(mnemonic: "ALLOCR"). ' => "")).check!
    assert_equal :takes, seeded.fetch(:balance_effect, mnemonic: "ALLOCR").effect
    refute_empty verifier_breaches(seeded, :region_creation)
    row = 'mnemonic: "ALLOCR", trailing: :shape, a: :write, b: :payload, low: 0, high: 0, flow: :seq, faults: 1, cost: 4, pricing: :creation, collection_point: 0,'
    assert_includes kinds(db(rules: patched(row => row.sub("collection_point: 0", "collection_point: 1")))),
                    %i[violation region_creation_collects]
  end

  # Element loads and stores: admitted with the value ending in the frame's
  # last slot and overlapping the reference and index, through a vector, a
  # packed element and one of no slot; they take
  # no reservation. Refused: the bit string shape and a cell named, a store
  # naming the vector, the value or the index one slot past the
  # frame, and a nonzero A for an element of no slot.
  def test_elements
    m = model("elements")
    assert_equal [], refusals(m, :elements)
    assert_equal [], verifier_breaches(m, :elements)
    assert_equal %i[passes passes], %w[LDE STE].map { m.fetch(:balance_effect, mnemonic: _1).effect }
    {
      elements_bit_string: [0, 0, :shape_not_accepted],
      elements_cell: [0, 0, :shape_not_accepted],
      elements_store_vector: [0, 6, :shape_not_accepted],
      elements_value_past_frame: [0, 0, :slot_out_of_frame],
      elements_reference_past_frame: [0, 0, :slot_out_of_frame],
      elements_index_past_frame: [0, 0, :slot_out_of_frame],
      elements_zero_slot_a: [0, 30, :unused_field_nonzero]
    }.each do |name, (fn, pc, reason)|
      assert_refused(sample(name), :elements, [[fn, 1, pc, reason]], [fn, pc, reason])
    end
    # Both rules are judged at one PC, and the refusal is the one of lower rank.
    assert_refused(sample(:elements_cell_index_past_frame), :elements,
                   [[0, 1, 0, :shape_not_accepted], [0, 1, 0, :slot_out_of_frame]], [0, 0, :slot_out_of_frame])
  end

  # The rows of one-word elements: a packed element, one of two words, another
  # kind and a slot outside the frame are refused, and a row of them whose value
  # is two slots or that takes a cell breaks its rule.
  def test_word_elements
    m = model("word_elements")
    assert_equal [], refusals(m, :word_elements)
    assert_equal [], verifier_breaches(m, :word_elements)
    { word_elements_packed: [0, :shape_not_accepted], word_elements_packed_vector: [0, :shape_not_accepted],
      word_elements_pair: [0, :shape_not_accepted], word_elements_cell: [0, :shape_not_accepted],
      word_elements_store_vector: [12, :shape_not_accepted],
      word_elements_store_packed: [12, :shape_not_accepted],
      word_elements_index_past_frame: [0, :slot_out_of_frame],
      word_elements_store_index_past_frame: [12, :slot_out_of_frame],
      word_elements_value_past_frame: [0, :slot_out_of_frame] }.each do |name, (pc, reason)|
      assert_refused(sample(name), :word_elements, [[0, 1, pc, reason]], [0, pc, reason])
    end
    assert_refused(sample(:word_elements_cut_before_index), :word_elements,
                   [[0, 1, 12, :truncated_instruction], [0, 2, 12, :runs_off_end]], [0, 12, :truncated_instruction])
    row = 'mnemonic: "LDEW", trailing: :indexed, a: :write,'
    assert_equal [%i[violation stated_element_of_other_span]],
                 kinds(db(rules: patched(row => row.sub("a: :write", "a: :write_pair"))))
    store = 'accepts(mnemonic: "STEW", kind: :array).'
    assert_equal [%i[violation stated_element_of_unsized_kind]],
                 kinds(db(rules: patched(store => "#{store} accepts(mnemonic: \"STEW\", kind: :cell).")))
  end

  # The rows of two and three fields: a run past the payload, by one word and
  # at word 255, whose sum with the count passes 8 bits, slots past the frame,
  # and a kind the row does not accept. The words each row moves are its value
  # operand's span, and its price is 2 and those words, that of the single rows
  # it stands for or less.
  def test_field_runs
    m = model("field_runs")
    assert_equal [], refusals(m, :field_runs)
    assert_equal [], verifier_breaches(m, :field_runs)
    { field_runs_load_pair_past_payload: [0, :field_outside_shape],
      field_runs_load_pair_index_255: [0, :field_outside_shape],
      field_runs_load_triple_past_payload: [6, :field_outside_shape],
      field_runs_load_triple_of_two: [6, :field_outside_shape],
      field_runs_load_pair_past_frame: [0, :slot_out_of_frame],
      field_runs_load_triple_past_frame: [6, :slot_out_of_frame],
      field_runs_load_pair_array: [0, :shape_not_accepted],
      field_runs_load_triple_loan: [6, :shape_not_accepted],
      field_runs_store_pair_past_payload: [12, :field_outside_shape],
      field_runs_store_triple_past_payload: [18, :field_outside_shape],
      field_runs_store_pair_past_frame: [12, :slot_out_of_frame],
      field_runs_store_triple_past_frame: [18, :slot_out_of_frame],
      field_runs_store_pair_constructor: [12, :shape_not_accepted],
      field_runs_store_triple_closure: [18, :shape_not_accepted] }.each do |name, (pc, reason)|
      assert_refused(sample(name), :field_runs, [[0, 1, pc, reason]], [0, pc, reason])
    end
    moved = m.rows(:moves).to_h { [_1.mnemonic, _1.words] }
    assert_equal({ "ADDOF" => 1, "LDF" => 1, "LDF2" => 2, "LDF3" => 3, "STF" => 1, "STF2" => 2, "STF3" => 3 }, moved)
    single = m.fetch(:opcode, mnemonic: "LDF").cost
    moved.each do |mnemonic, words|
      next if words == 1

      cost = m.fetch(:opcode, mnemonic:).cost
      assert_equal 2 + words, cost
      assert_operator cost, :<=, words * single
    end
  end

  # An index that is a slot and a constant: an element of another form, a kind
  # that no store takes and a slot past the frame are refused, and code that
  # ends before the constant is cut. The constant is read signed, and a byte of
  # a byte string costs what the window load of it does.
  def test_indexed_addends
    m = model("indexed_addends")
    assert_equal [], refusals(m, :indexed_addends)
    assert_equal [], verifier_breaches(m, :indexed_addends)
    assert_equal [0, -1, 127, -128, 1], m.rows(:addend, prog: :indexed_addends).sort_by(&:pc).map(&:value)
    assert_equal [3, 5, 3, 5, 3], m.rows(:index_slot, prog: :indexed_addends).sort_by(&:pc).map(&:slot)
    { indexed_addends_of_bytes: [0, :shape_not_accepted],
      indexed_addends_signed_of_words: [7, :shape_not_accepted],
      indexed_addends_store_vector: [14, :shape_not_accepted],
      indexed_addends_index_past_frame: [0, :slot_out_of_frame],
      indexed_addends_result_past_frame: [7, :slot_out_of_frame],
      indexed_addends_byte_index_past_frame: [21, :slot_out_of_frame],
      indexed_addends_byte_owner_past_frame: [21, :slot_out_of_frame] }.each do |name, (pc, reason)|
      assert_refused(sample(name), :indexed_addends, [[0, 1, pc, reason]], [0, pc, reason])
    end
    assert_refused(sample(:indexed_addends_cut_before_constant), :indexed_addends,
                   [[0, 1, 14, :truncated_instruction], [0, 2, 14, :runs_off_end]], [0, 14, :truncated_instruction])
    price = ->(mnemonic) { m.fetch(:opcode, mnemonic:).cost }
    assert_equal price["LDEB"], price["LDEH"]
    assert_equal price["LDW"], price["LDBY"]
  end

  # The constant added to a field: a word past the payload, a slot past the
  # frame and a kind that no store takes are refused, and code that ends before
  # the constant is cut. The constant is read signed, and the price is no more
  # than that of the load, the addition and the store in its place.
  def test_added_field
    m = model("added_field")
    assert_equal [], refusals(m, :added_field)
    assert_equal [], verifier_breaches(m, :added_field)
    assert_equal [1, -1, 127, -128], m.rows(:addend, prog: :added_field).sort_by(&:pc).map(&:value)
    { added_field_past_payload: [7, :field_outside_shape],
      added_field_index_255: [0, :field_outside_shape],
      added_field_sum_past_frame: [0, :slot_out_of_frame],
      added_field_reference_past_frame: [0, :slot_out_of_frame],
      added_field_constructor: [0, :shape_not_accepted],
      added_field_closure: [0, :shape_not_accepted] }.each do |name, (pc, reason)|
      assert_refused(sample(name), :added_field, [[0, 1, pc, reason]], [0, pc, reason])
    end
    last = "code_place(index: 6)."
    assert_equal [[:violation, :code_place_missing]], kinds(db("added_field", rules: patched(last => "")))
    assert_refused(sample(:added_field_cut_before_constant), :added_field,
                   [[0, 1, 21, :truncated_instruction], [0, 2, 21, :runs_off_end]], [0, 21, :truncated_instruction])
    price = ->(mnemonic) { m.fetch(:opcode, mnemonic:).cost }
    assert_equal 4, price["ADDOF"]
    assert_operator price["ADDOF"], :<=, price["LDF"] + price["ADDOI"] + price["STF"]
  end

  # The rows of two-word and byte elements: a shape of any other element, a
  # vector to store into and a slot outside the frame are refused. A row priced
  # apart from LDE's of the same element, an indexed row that states no form
  # and a form stated by a row with no index each break their rule.
  def test_stated_elements
    m = model("stated_elements")
    assert_equal [], refusals(m, :stated_elements)
    assert_equal [], verifier_breaches(m, :stated_elements)
    { stated_elements_pair_word: [0, :shape_not_accepted],
      stated_elements_pair_wide: [0, :shape_not_accepted],
      stated_elements_pair_packed: [0, :shape_not_accepted],
      stated_elements_pair_cell: [0, :shape_not_accepted],
      stated_elements_pair_past_frame: [0, :slot_out_of_frame],
      stated_elements_pair_index_past_frame: [0, :slot_out_of_frame],
      stated_elements_store_pair_vector: [12, :shape_not_accepted],
      stated_elements_store_pair_word: [12, :shape_not_accepted],
      stated_elements_store_pair_past_frame: [12, :slot_out_of_frame],
      stated_elements_byte_word: [18, :shape_not_accepted],
      stated_elements_byte_half: [18, :shape_not_accepted],
      stated_elements_byte_pair_vector: [24, :shape_not_accepted],
      stated_elements_byte_past_frame: [18, :slot_out_of_frame],
      stated_elements_store_byte_vector: [30, :shape_not_accepted],
      stated_elements_store_byte_word: [30, :shape_not_accepted],
      stated_elements_store_byte_index_past_frame: [30, :slot_out_of_frame] }.each do |name, (pc, reason)|
      assert_refused(sample(name), :stated_elements, [[0, 1, pc, reason]], [0, pc, reason])
    end
    assert_equal({ unstated: [0, 0], word: [0, 1], pair: [0, 2], byte: [1, 0], half: [2, 0] },
                 m.rows(:element_form).to_h { [_1.name, [_1.width, _1.words]] })
    assert_equal({ "LDEW" => :word, "STEW" => :word, "LDED" => :pair, "STED" => :pair, "LDEB" => :byte, "STEB" => :byte,
                   "LDEH" => :half, "LDEHS" => :half, "STEH" => :half },
                 m.rows(:stated_element).to_h { [_1.mnemonic, _1.form] }.reject { _2 == :unstated })
    row = 'mnemonic: "LDEB", trailing: :indexed, a: :write, b: :read, low: 0, high: 0, flow: :seq, faults: 1, cost: 3,'
    assert_equal [%i[violation stated_element_of_other_price]],
                 kinds(db(rules: patched(row => row.sub("cost: 3", "cost: 4"))))
    form = 'states_element(mnemonic: "LDEB", form: :byte).'
    assert_equal [%i[violation element_without_form]], kinds(db(rules: patched(form => "")))
    assert_includes kinds(db(rules: patched(form => "#{form} states_element(mnemonic: \"TAG\", form: :word)."))),
                    %i[violation stated_element_without_index]
  end

  # The element price and the element bound: LDE and STE are priced by the
  # element kind. Seeded failures: a cost of 5, so the widest element costs
  # MAXSTEP plus one; LDE priced by the table; LEN priced by the element;
  # LDE without the slot of its index; STE accepting the cell; LDE naming no shape;
  # LEN's B an element value; a packed shape that is not an array of one slot.
  def test_element_rules
    assert_equal %w[LDE STE], model.rows(:opcode, pricing: :element).map(&:mnemonic).sort
    lde = 'mnemonic: "LDE", trailing: :indexed, a: :element_out, b: :read, low: 0, high: 0, flow: :seq, faults: 1, cost: 2, pricing: :element,'
    # The rows that state LDE's forms then cost other than it does, which is a
    # finding of their own.
    assert_includes findings(db(rules: patched(lde => lde.sub("cost: 2", "cost: 5")))),
                    [:violation, :element_above_maxstep, { n: 0x38, c: 5, m: 16, e: 12 }]
    assert_equal [%i[violation element_without_its_price]],
                 kinds(db(rules: patched(lde => lde.sub(":element,", ":table,"))))
    len = 'mnemonic: "LEN",   trailing: :shape, a: :write, b: :read, low: 0, high: 0, flow: :seq, faults: 1, cost: 2, pricing: :table,'
    assert_equal [%i[violation price_without_its_element]],
                 kinds(db(rules: patched(len => len.sub(":table,", ":element,"))))
    assert_equal [%i[violation element_without_index]],
                 kinds(db(rules: patched(lde => lde.sub("trailing: :indexed", "trailing: :shape"))))
    store = 'accepts(mnemonic: "STE", kind: :array).'
    assert_equal [%i[violation element_of_unsized_kind]],
                 kinds(db(rules: patched(store => "#{store} accepts(mnemonic: \"STE\", kind: :cell).")))
    lde_kinds = 'accepts(mnemonic: "LDE", kind: :array). accepts(mnemonic: "LDE", kind: :vector).'
    assert_equal [%i[violation element_without_index], %i[violation element_without_shape]],
                 kinds(db(rules: patched(lde => lde.sub("trailing: :indexed", "trailing: :k"), lde_kinds => ""))).sort
    assert_equal [%i[violation element_value_in_b]],
                 kinds(db(rules: patched(len => len.sub("b: :read", "b: :element_in")))).sort
    assert_equal [%i[violation packed_not_one_slot_array]],
                 kinds(db("elements").with(text: "packed(prog: :elements, shape: 4, width: 2)."))
  end

  # The freeze: FREEZE names the vector shape and reads its reference from A;
  # it is priced by the table, takes no
  # reservation, is no collection point and faults. Refused: a closure, the
  # array itself and the bit string shape named; the reference one slot past
  # the frame. Seeded failure: the
  # freeze accepting the array, a kind that names no array.
  def test_freeze
    m = model("freeze")
    assert_equal [], refusals(m, :freeze)
    assert_equal [], verifier_breaches(m, :freeze)
    row = m.fetch(:opcode, mnemonic: "FREEZE")
    assert_equal [0x3A, :table, 2, 1, 0], [row.number, row.pricing, row.cost, row.faults, row.collection_point]
    assert_equal :passes, m.fetch(:balance_effect, mnemonic: "FREEZE").effect
    {
      freeze_closure: [0, 0, :shape_not_accepted],
      freeze_array: [0, 0, :shape_not_accepted],
      freeze_bit_string: [0, 0, :shape_not_accepted],
      freeze_past_frame: [0, 0, :slot_out_of_frame]
    }.each do |name, (fn, pc, reason)|
      assert_refused(sample(name), :freeze, [[fn, 1, pc, reason]], [fn, pc, reason])
    end
    freeze = 'accepts(mnemonic: "FREEZE", kind: :vector).'
    assert_equal [%i[violation freeze_of_unnamed_array]],
                 kinds(db(rules: patched(freeze => "#{freeze} accepts(mnemonic: \"FREEZE\", kind: :array).")))
  end

  # The messaging rows: each form admitted with its spans ending in the
  # frame's last slot, priced by its descriptor, and a receive into the heap
  # charged to the reservation before it. Refused: a message, an address, a
  # service, a found address and the origin of a receive past the frame, each
  # alone; a message of no slot whose B names one; a number that is no
  # descriptor's.
  # Seeded failure: a receive's span without the origin admits a write past
  # the frame.
  def test_messages
    m = model("messages")
    assert_equal [], refusals(m, :messages)
    assert_equal [], verifier_breaches(m, :messages)
    assert_equal({ "SEND" => :passes, "SENDS" => :passes, "RECV" => :takes, "RECVR" => :passes, "SELF" => :passes, "WHEREIS" => :passes },
                 %w[SEND SENDS RECV RECVR SELF WHEREIS].to_h { [_1, m.fetch(:balance_effect, mnemonic: _1).effect] })
    {
      send_message_past_frame: [0, 0], send_nine_past_frame: [0, 0], send_address_past_frame: [0, 0],
      service_past_frame: [0, 5], self_past_frame: [0, 16], whereis_past_frame: [0, 18],
      receive_origin_past_frame: [1, 23], receive_region_origin_past_frame: [1, 27],
      receive_nine_past_frame: [2, 33], receive_no_slot_past_frame: [2, 33]
    }.each { |name, (fn, pc)| assert_refused(sample(name), :messages, [[fn, 1, pc, :slot_out_of_frame]], [fn, pc, :slot_out_of_frame]) }
    { send_no_slot_names_one: [0, 11, :unused_field_nonzero], send_descriptor_unknown: [0, 0, :descriptor_out_of_range], receive_descriptor_unknown: [1, 23, :descriptor_out_of_range]
    }.each { |name, (fn, pc, rule)| assert_refused(sample(name), :messages, [[fn, 1, pc, rule]], [fn, pc, rule]) }
  end

  # A reservation a word short of the descriptor's largest message is admitted
  # and refused by the balance.
  def test_receive_takes_its_reservation
    short = sample(:receive_reservation_short).check!
    assert_equal [], refusals(short, :messages)
    assert_equal [[3, 42, :allocation_exceeds_reservation]], verifier_breaches(short, :messages)
  end

  # What the rows share with other specifications: the longest message is
  # spec/image's, the outcomes of a send are spec/mailbox's less its fault, and
  # the refusals stand in the order of the language's constructors.
  def test_message_facts_agree
    m = model("messages")
    image = File.read(File.expand_path("../image/image.dl", __dir__))
    assert_equal image[/greatest_message_limit, value: (\d+)/, 1].to_i, m.rows(:longest_message).first.bytes
    kinds = File.read(File.expand_path("../mailbox/mailbox.dl", __dir__)).scan(/^send_order\(kind: :send_(\w+),/).flatten
    assert_equal (kinds - %w[ok fault]).sort, m.rows(:send_outcome).map { _1.name.to_s }.sort - %w[sent]
    assert_equal({ sent: 0, full: 1, closed: 2, too_large: 3 }, m.rows(:send_outcome).to_h { [_1.name, _1.number] })
  end

  # An instant and the receive with a deadline, as the messaging rows above: the
  # span of the receive holds its outcome beside the message and the origin. Its
  # samples keep the message and the origin inside the frame, exactly for nine
  # slots, so each is refused for the outcome alone.
  # Seeded failure: a span without the outcome admits the first two; the row of
  # its operand already keeps four words in the frame.
  def test_deadlines
    m = model("deadlines")
    assert_equal [], refusals(m, :deadlines)
    assert_equal [], verifier_breaches(m, :deadlines)
    assert_equal({ "RECVBY" => :takes, "DUE" => :passes, "SLEEP" => :passes },
                 %w[RECVBY DUE SLEEP].to_h { [_1, m.fetch(:balance_effect, mnemonic: _1).effect] })
    assert_equal({ message_out: 3, message_by: 4 }, m.rows(:destination).to_h { [_1.name, _1.beside] })
    {
      due_instant_past_frame: [0, 0, :slot_out_of_frame], due_duration_past_frame: [0, 0, :slot_out_of_frame],
      receive_by_outcome_past_frame: [0, 3, :slot_out_of_frame], receive_by_nine_past_frame: [1, 9, :slot_out_of_frame],
      receive_by_no_slot_past_frame: [1, 13, :slot_out_of_frame], sleep_instant_past_frame: [1, 17, :slot_out_of_frame],
      receive_by_descriptor_unknown: [0, 3, :descriptor_out_of_range]
    }.each { |name, (fn, pc, rule)| assert_refused(sample(name), :deadlines, [[fn, 1, pc, rule]], [fn, pc, rule]) }
    short = sample(:receive_by_reservation_short).check!
    assert_equal [], refusals(short, :deadlines)
    assert_equal [[2, 24, :allocation_exceeds_reservation]], verifier_breaches(short, :deadlines)
    narrow = patched("destination(name: :message_by, beside: k + 1)" => "destination(name: :message_by, beside: k)")
    %i[receive_by_outcome_past_frame receive_by_nine_past_frame].each do |name|
      assert_equal [], refusals(IsaSamples.sample(name, rules: narrow).first.check!, :deadlines), name
    end
  end

  # The registrations of a timer and of a watch and their end, whose spans are those of a send.
  def test_timers
    m = model("timers")
    assert_equal [], refusals(m, :timers)
    assert_equal [], verifier_breaches(m, :timers)
    assert_equal({ "TIMER" => :passes, "CANCEL" => :passes, "WATCH" => :passes },
                 %w[TIMER CANCEL WATCH].to_h { [_1, m.fetch(:balance_effect, mnemonic: _1).effect] })
    assert_equal({ peer: 0, timer: 1, reply: 2, device: 3 }, m.rows(:origin_kind).to_h { [_1.name, _1.number] })
    {
      timer_request_past_frame: [1, 9, :slot_out_of_frame], timer_message_past_frame: [0, 0, :slot_out_of_frame],
      timer_no_slot_names_one: [1, 9, :unused_field_nonzero], timer_descriptor_unknown: [0, 0, :descriptor_out_of_range],
      cancel_past_frame: [0, 5, :slot_out_of_frame], watch_device_past_frame: [2, 16, :slot_out_of_frame],
      watch_message_past_frame: [2, 16, :slot_out_of_frame], watch_descriptor_unknown: [2, 16, :descriptor_out_of_range]
    }.each { |name, (fn, pc, rule)| assert_refused(sample(name), :timers, [[fn, 1, pc, rule]], [fn, pc, rule]) }
  end

  # The opening of a reply target writes four slots, and a reply reads three
  # beside its message.
  def test_replies
    m = model("replies")
    assert_equal [], refusals(m, :replies)
    assert_equal [], verifier_breaches(m, :replies)
    assert_equal({ "EXPECT" => :passes, "REPLY" => :passes },
                 %w[EXPECT REPLY].to_h { [_1, m.fetch(:balance_effect, mnemonic: _1).effect] })
    {
      expect_past_frame: [0, 0, :slot_out_of_frame],
      reply_address_past_frame: [1, 9, :slot_out_of_frame], reply_message_past_frame: [0, 2, :slot_out_of_frame],
      reply_no_slot_names_one: [1, 9, :unused_field_nonzero], reply_descriptor_unknown: [0, 2, :descriptor_out_of_range]
    }.each { |name, (fn, pc, rule)| assert_refused(sample(name), :replies, [[fn, 1, pc, rule]], [fn, pc, rule]) }
  end

  def assert_violates(label, edits)
    found = findings(patched(edits).database)
    assert_equal [label], found.select { _1.first == :violation }.map { _1[1] }.uniq, label
    assert_equal [:violation], found.map(&:first).uniq, label
  end

  # A call on a device: its spans follow from the operation's row in the table of
  # kinds, and so does its price. Each sample breaks one rule.
  # Seeded failure: a span of the shorter of the two admits the results past the
  # frame, a price without the operation's units is the row's cost, and forms that
  # nothing compares admit the call of a take.
  def test_devices
    m = model("devices")
    assert_equal [], refusals(m, :devices)
    assert_equal [], verifier_breaches(m, :devices)
    assert_equal :passes, m.fetch(:balance_effect, mnemonic: "DEVICE").effect
    assert_equal [[0, 0, 4], [0, 6, 8], [0, 12, 3], [0, 18, 5], [1, 26, 4]],
                 m.rows(:device_price, prog: :devices).map { [_1.fn, _1.pc, _1.fuel] }.sort
    {
      device_argument_past_frame: [0, 0, :slot_out_of_frame], device_arguments_past_frame: [0, 6, :slot_out_of_frame],
      device_results_past_frame: [0, 12, :slot_out_of_frame], device_word_past_frame: [0, 6, :slot_out_of_frame],
      device_no_slot_names_one: [0, 18, :unused_field_nonzero], device_need_unknown: [0, 6, :need_out_of_range],
      device_need_unknown_by_high_byte: [0, 6, :need_out_of_range],
      device_operation_unknown: [0, 6, :operation_out_of_range],
      device_operation_of_other_form: [0, 6, :operation_of_other_form],
      device_operation_of_another_kind: [0, 6, :operation_out_of_range]
    }.each { |name, (fn, pc, rule)| assert_refused(sample(name), :devices, [[fn, 1, pc, rule]], [fn, pc, rule]) }
    assert_refused(sample(:device_cut), :devices, [[0, 1, 18, :truncated_instruction], [0, 2, 18, :runs_off_end]],
                   [0, 18, :truncated_instruction])
    assert_refused(sample(:device_last), :devices, [[0, 2, 18, :runs_off_end]], [0, 18, :runs_off_end])
    narrow = patched("device_span(prog: p, fn: f, pc: pc, slots: max(n, r))" => "device_span(prog: p, fn: f, pc: pc, slots: min(n, r))")
    model = IsaSamples.sample(:device_results_past_frame, rules: narrow).first.check!
    refute_includes refusals(model, :devices).flatten, :slot_out_of_frame
    formless = patched('runs_form(mnemonic: "DEVICE", form: :call).' =>
                       'runs_form(mnemonic: "DEVICE", form: :call). runs_form(mnemonic: "DEVICE", form: :take).')
    model = IsaSamples.sample(:device_operation_of_other_form, rules: formless).first.check!
    assert_equal [], refusals(model, :devices)
  end

  # A scoped call: what each of its instructions may name, and that the three
  # stand together, whichever of them is missing, moved or jumped to.
  def test_scoped_calls
    m = model("devices")
    assert_equal [], refusals(m, :scoped_calls)
    assert_equal [], verifier_breaches(m, :scoped_calls)
    assert_equal({ "OPEN" => :ends, "CALLC" => :ends, "CLOSE" => :passes },
                 %w[OPEN CALLC CLOSE].to_h { [_1, m.fetch(:balance_effect, mnemonic: _1).effect] })
    assert_equal [[0, 0, 5], [0, 8, 5], [0, 17, 16], [0, 25, 16], [0, 30, 3], [1, 38, 5], [1, 46, 5],
                  [2, 53, 7], [2, 61, 7]],
                 m.rows(:device_price, prog: :scoped_calls).map { [_1.fn, _1.pc, _1.fuel] }.sort
    {
      scope_past_frame: [17, :slot_out_of_frame], scope_device_past_frame: [0, :slot_out_of_frame],
      scope_need_unknown: [0, :need_out_of_range], scope_operation_unknown: [0, :operation_out_of_range],
      scope_of_a_call: [0, :operation_of_other_form], close_of_a_call: [8, :operation_of_other_form],
      call_of_a_take: [30, :operation_of_other_form], call_of_a_fill: [30, :operation_of_other_form],
      scope_result_past_frame: [25, :slot_out_of_frame]
    }.each do |name, (pc, rule)|
      program = sample(name).check!
      assert_includes refusals(program, :scoped_calls), [0, 1, pc, rule], name
      assert_equal [[0, pc, rule]], first(program, :scoped_calls), name
    end
    {
      close_of_another_form: [[0, :scoped_call_apart], [8, :scoped_call_apart]],
      scope_of_a_fill_alone: [[0, :scoped_call_apart], [8, :scoped_call_apart]],
      close_of_a_fill_alone: [[0, :scoped_call_apart], [8, :scoped_call_apart]],
      close_of_another_need: [[0, :scoped_call_apart], [8, :scoped_call_apart]],
      close_at_another_slot: [[0, :scoped_call_apart], [8, :scoped_call_apart]],
      callback_at_another_slot: [[0, :scoped_call_apart], [8, :scoped_call_apart]],
      scope_without_callback: [[0, :scoped_call_apart], [8, :scoped_call_apart]],
      scope_not_closed: [[17, :scoped_call_apart]], close_alone: [[8, :scoped_call_apart]],
      branch_to_callback: [[13, :branch_target_not_start]], branch_to_closing: [[13, :branch_target_not_start]],
      scope_opened_last: [[17, :runs_off_end], [17, :scoped_call_apart]],
      scope_called_last: [[17, :scoped_call_apart], [23, :runs_off_end]],
      scope_closed_last: [[25, :runs_off_end]]
    }.each { |name, rows| assert_refused(sample(name), :scoped_calls, rows.map { [0, 2, *_1] }, [0, *rows.first]) }
  end

  # The table of kinds and the needs of an image, each constraint broken by one
  # added fact, and the row's two by a patched row.
  def test_device_constraints
    file = File.join(__dir__, "cases", "devices.dl")
    { operation_past_registers: "device_operation(kind: :more, number: 0, form: :call, arguments: 4, results: 0, units: 1).",
      operation_above_maxstep: "device_operation(kind: :more, number: 0, form: :call, arguments: 0, results: 0, units: 14).",
      operation_gap: "device_operation(kind: :more, number: 1, form: :call, arguments: 0, results: 0, units: 1).",
      scoped_operation_without_refusal: "device_operation(kind: :more, number: 0, form: :take, arguments: 0, results: 0, units: 1).",
      need_gap: "need(prog: :devices, number: 5, kind: :pin).",
      need_of_no_kind: "need(prog: :devices, number: 4, kind: :none)." }.each do |label, fact|
      database = IsaSamples.program.database(files: [file], text: [fact], name: label.to_s)
      assert_equal [label], findings(database).map { _1[1] }, label
    end
    row = 'mnemonic: "DEVICE", trailing: :operation, a: :device_values, b: :read, low: 0, high: 0, flow: :seq, faults: 1, cost: 3, pricing: :operation'
    assert_violates :operation_without_its_price, row => row.sub("pricing: :operation", "pricing: :table")
    cancel = 'mnemonic: "CANCEL", trailing: :none, a: :read, b: :none, low: 0, high: 0, flow: :seq, faults: 0, cost: 3, pricing: :table'
    assert_violates :operation_of_no_form, 'runs_form(mnemonic: "DEVICE", form: :call).' => ""
    tail = 'mnemonic: "TAILCALLC", trailing: :none, a: :moved, b: :immediate, low: 1'
    assert_includes findings(patched(tail => tail.sub(":moved", ":record_closure")).database).map { _1[1] }, :scoped_call_of_two_rows
    closes = 'runs_form(mnemonic: "CLOSE", form: f) if operation_form(name: f), f != :call'
    assert_violates :scope_opened_not_closed, closes => "#{closes}, f != :fill"
    assert_violates :price_without_its_operation, cancel => cancel.sub("pricing: :table", "pricing: :operation")
  end

  def test_message_row_constraints
    recv = 'mnemonic: "RECV",  trailing: :descriptor, a: :message_out, b: :none, low: 0, high: 0, flow: :seq, faults: 1, cost: 9, pricing: :record, collection_point: 0, resumes: 1'
    { message_without_descriptor: ["trailing: :descriptor", "trailing: :k"],
      message_without_its_price: ["pricing: :record", "pricing: :message"],
      message_without_resumes: ["resumes: 1", "resumes: 0"] }.each do |label, (from, to)|
      assert_violates label, recv => recv.sub(from, to)
    end
    send = 'mnemonic: "SEND",  trailing: :descriptor, a: :send_address, b: :message_in, low: 0, high: 0, flow: :seq, faults: 1, cost: 12, pricing: :message, collection_point: 0, resumes: 1'
    assert_violates :message_without_resumes, send => send.sub("resumes: 1", "resumes: 0")
  end

  # A step of a walk pays for the largest visit, for the longest commit and for a
  # character, each at its bound and one past it.
  def test_walk_constraints
    constant = ->(name, value) { "constant(name: :#{name}, value: #{value})" }
    assert_empty findings(patched(constant.(:walk_object, 2) => constant.(:walk_object, 11), constant.(:walk_commit, 2) => constant.(:walk_commit, 12)).database)
    { walk_piece_above_step: [:walk_object, 2, 12], walk_commit_above_step: [:walk_commit, 2, 13], walk_text_below_character: [:walk_text, 4, 3] }.each do |label, (name, is, past)|
      assert_violates label, constant.(name, is) => constant.(name, past)
    end
  end

  # The closure calls: CALLC names the record slot and the closure above
  # it, TAILCALLC moves 1 to 13 words, the closure first; neither has a trailing unit, both fault, and each ends the
  # reservation. Refused: a closure slot past the frame; a CALLC that ends its function; a TAILCALLC
  # count of 0, of 14, a span past the frame, and a count of 0 with A
  # nonzero, which unused_field_nonzero reports first.
  # Seeded failure: TAILCALLC's range from 0 admits a closure call that
  # passes no closure.
  def test_closure_calls
    m = model("closure_calls")
    assert_equal [], refusals(m, :closure_calls)
    assert_equal [], verifier_breaches(m, :closure_calls)
    callc = m.fetch(:opcode, mnemonic: "CALLC")
    tail = m.fetch(:opcode, mnemonic: "TAILCALLC")
    assert_equal [0x23, :table, 3, 1, :call, :none], [callc.number, callc.pricing, callc.cost, callc.faults, callc.flow, callc.trailing]
    assert_equal [0x24, :table_plus_count, 3, 1, :tail, :none], [tail.number, tail.pricing, tail.cost, tail.faults, tail.flow, tail.trailing]
    assert_equal [1, 13], [m.fetch(:range, mnemonic: "TAILCALLC").low, m.fetch(:range, mnemonic: "TAILCALLC").high]
    assert_equal %i[ends ends], %w[CALLC TAILCALLC].map { m.fetch(:balance_effect, mnemonic: _1).effect }
    {
      closure_calls_call_past_frame: [0, 1, 0, :slot_out_of_frame],
      closure_calls_call_last: [0, 2, 0, :runs_off_end],
      closure_calls_tail_count_0: [1, 1, 4, :immediate_out_of_range],
      closure_calls_tail_count_14: [1, 1, 4, :immediate_out_of_range],
      closure_calls_tail_past_frame: [1, 1, 4, :slot_out_of_frame]
    }.each do |name, (fn, pass, pc, reason)|
      assert_refused(sample(name), :closure_calls, [[fn, pass, pc, reason]], [fn, pc, reason])
    end
    assert_refused(sample(:closure_calls_tail_count_0_a), :closure_calls,
                   [[1, 1, 4, :unused_field_nonzero], [1, 1, 4, :immediate_out_of_range]],
                   [1, 4, :unused_field_nonzero])
    row = 'mnemonic: "TAILCALLC", trailing: :none, a: :moved, b: :immediate, low: 1'
    seeded = IsaSamples.sample(:closure_calls_tail_count_0, rules: patched(row => row.sub("low: 1", "low: 0"))).first
    assert_equal [], refusals(seeded.check!, :closure_calls)
  end

  # The creation price: the five allocations are priced by it. Seeded
  # failures: a chunk one word larger, so a full step costs MAXSTEP plus one;
  # ALLOC priced by the table alone; TAG priced as a creation; ALLOC not
  # resuming.
  def test_creation_price_rules
    assert_equal %w[ALLOC ALLOCN ALLOCR ALLOCRN TRYALLOCRN], model.rows(:opcode, pricing: :creation).map(&:mnemonic).sort
    chunk = "constant(name: :creation_chunk, value: 12)."
    assert_equal [[:violation, :creation_above_maxstep, { n: 0x35, c: 4, m: 16, k: 13 }],
                  [:violation, :creation_above_maxstep, { n: 0x36, c: 4, m: 16, k: 13 }],
                  [:violation, :creation_above_maxstep, { n: 0x37, c: 4, m: 16, k: 13 }],
                  [:violation, :creation_above_maxstep, { n: 0x3B, c: 4, m: 16, k: 13 }],
                  [:violation, :creation_above_maxstep, { n: 0x3C, c: 4, m: 16, k: 13 }]],
                 findings(db(rules: patched(chunk => chunk.sub("12", "13"))))
    alloc = 'mnemonic: "ALLOC", trailing: :shape, a: :write, b: :payload, low: 0, high: 0, flow: :seq, faults: 1, cost: 4, pricing: :creation,'
    assert_equal [[:violation, :payload_without_its_price, { n: 0x35, k: :table }]],
                 findings(db(rules: patched(alloc => alloc.sub(":creation", ":table"))))
    resumes = "#{alloc} collection_point: 0, resumes: 1,"
    assert_equal [[:violation, :creation_without_resumes, { n: 0x35 }]],
                 findings(db(rules: patched(resumes => resumes.sub("resumes: 1", "resumes: 0"))))
    tag = 'mnemonic: "TAG",   trailing: :none, a: :write, b: :read, low: 0, high: 0, flow: :seq, faults: 1, cost: 2, pricing: :table, collection_point: 0, resumes: 0,'
    assert_equal [[:violation, :creation_without_payload, { n: 0x30, r: :read }]],
                 findings(db(rules: patched(tag => tag.sub(":table", ":creation").sub("resumes: 0", "resumes: 1"))))
  end

  # Seeded failures: an allocation of fixed payload also accepting the
  # array (both forms) or the vector (no inputs of that kind); a payload
  # operand, priced as a creation, on a row that names no shape, which
  # accepts no kind and so has neither form and no balance effect either.
  def test_allocation_variants
    row = 'accepts(mnemonic: "ALLOC", kind: :closure).'
    assert_equal [%i[violation creation_of_both_forms]],
                 kinds(db("allocation", rules: patched(row => "#{row} accepts(mnemonic: \"ALLOC\", kind: :array).")))
    assert_equal [%i[violation payload_of_unsized_kind]],
                 kinds(db("allocation", rules: patched(row => "#{row} accepts(mnemonic: \"ALLOC\", kind: :vector).")))
    tag = 'mnemonic: "TAG",   trailing: :none, a: :write, b: :read, low: 0, high: 0, flow: :seq, faults: 1, cost: 2, pricing: :table, collection_point: 0, resumes: 0,'
    payload = tag.sub("b: :read", "b: :payload").sub(":table", ":creation").sub("resumes: 0", "resumes: 1")
    assert_equal [%i[violation payload_without_shape]],
                 kinds(db("allocation", rules: patched(tag => payload)))
  end

  # Seeded failures, each breaking one constraint on the rows or the table:
  # a store row accepting the constructor; a field row accepting the array;
  # LEN accepting nothing; TAG accepting a kind with no shape operand; a
  # shape at a built-in's ID and after a gap.
  def test_fields_variants
    store = 'accepts(mnemonic: "STF", kind: :cell).'
    assert_equal [%i[violation store_accepts_unwritable]],
                 kinds(db("fields", rules: patched(store => "#{store} accepts(mnemonic: \"STF\", kind: :constructor).")))
    assert_equal [%i[violation field_of_unsized_kind]],
                 kinds(db("fields", rules: patched(store => "#{store} accepts(mnemonic: \"LDF\", kind: :array).")))
    length = 'accepts(mnemonic: "LEN", kind: :array). accepts(mnemonic: "LEN", kind: :vector).'
    assert_equal [%i[violation shape_row_accepts_nothing]], kinds(db("fields", rules: patched(length => "")))
    assert_equal [%i[violation accepts_without_shape_operand]],
                 kinds(db("fields", rules: patched(store => "#{store} accepts(mnemonic: \"TAG\", kind: :constructor).")))
    {
      "shape(prog: :fields, id: 3, kind: :cell, words: 1)." => :shape_id_builtin,
      "shape(prog: :fields, id: 11, kind: :cell, words: 1)." => :shape_gap
    }.each do |fact, rule|
      assert_equal [[:violation, rule]], kinds(db("fields").with(text: fact)), fact
    end
  end

  # Seeded failures. FAULT's range one past the faults, or starting at 0:
  # fault_range_not_the_faults. Unreachable numbered 12, leaving 10 unnamed:
  # fault_number_gap alone in the table, and in the case FAULT 10 then has
  # no fault, so its step has no outcome. FAULT with no fault of its own:
  # no outcome either.
  def test_fault_variants
    row = 'mnemonic: "FAULT", trailing: :none, a: :immediate, b: :none, low: 1, high: 11,'
    rules = patched(row => row.sub("high: 11", "high: 12"))
    assert_equal [%i[violation fault_range_not_the_faults]], kinds(db("faults", rules:))
    rules = patched(row => row.sub("low: 1", "low: 0"))
    assert_equal [%i[violation fault_range_not_the_faults]], kinds(db("faults", rules:))
    rules = patched("fault(name: :unreachable,      number: 10)." => "fault(name: :unreachable,      number: 12).")
    assert_equal [%i[violation fault_number_gap]], kinds(db(rules:))
    assert_equal [%i[missing outcome], %i[violation fault_number_gap]], kinds(db("faults", rules:))
    rules = without_rule("fault_of(proc: x, spent: sp, fault: f) if\n  ex(proc: x, spent: sp, mnemonic: \"FAULT\"")
    assert_equal [%i[missing outcome]], kinds(db("faults", rules:))
  end

  # ---- the class rules ----------------------------

  def class_refusals(m) = m.rows(:class_refusal).to_h { [_1.proc, _1.rule] }
  def class_breaches(m, proc) = m.rows(:class_breach, proc: proc).map(&:rule).sort

  # The class vectors: each rule alone, the frame judged before the
  # argument words (n = 3, F = 2, W = 1), and the entry before both. A
  # class whose entry is not a function has no frame to judge. The class
  # n = F = W = 2 starts with its argument words in slots 0 and 1.
  def test_class_rules
    m = model("classes")
    assert_equal({ arguments_exceed: :entry_arguments_exceed_frame, frame_exceeds: :entry_frame_exceeds_stack,
                   frame_first: :entry_frame_exceeds_stack, entry_missing: :entry_function_missing,
                   entry_first: :entry_function_missing }, class_refusals(m))
    assert_equal %i[entry_arguments_exceed_frame entry_frame_exceeds_stack], class_breaches(m, :frame_first)
    assert_equal %i[entry_function_missing], class_breaches(m, :entry_first)
    assert_equal %i[two_arguments], m.rows(:started).map(&:proc)
    assert_equal [[0, 3, :ready], [5, 3, :returned]], points(m, :two_arguments)
    assert_equal [7, 9], slots(m, :two_arguments, 0)
    assert_equal [7, 9], stack_at(m, :two_arguments, 5)
    assert_equal 2, m.fetch(:returned_count, proc: :two_arguments).count
  end

  # Only case classes states classes that are refused or have argument
  # words, so a mistyped entry or stack elsewhere fails here instead of
  # dropping its process from the runtime's vectors.
  def test_classes_only_in_their_case
    (IsaSamples::PROGRAM_CASES - %w[classes]).each do |file|
      m = model(file)
      admitted = m.rows(:admitted).map(&:prog)
      assert_equal [], m.rows(:class_breach).map(&:proc), file
      assert_equal [], m.rows(:argument).map(&:proc), file
      assert_equal m.rows(:process).select { admitted.include?(_1.prog) }.map(&:id).sort,
                   m.rows(:started).map(&:proc).sort, file
    end
  end

  # Every refusal of a function comes before every refusal of a class: in
  # refused code no class is judged and no process starts.
  def test_class_after_code
    m = assert_refused(sample(:classes_code_refused), :classes, [[0, 1, 0, :unused_field_nonzero]],
                       [0, 0, :unused_field_nonzero])
    assert_equal [], m.rows(:class_breach).to_a
    assert_equal [], m.rows(:started).to_a
  end

  # Seeded failures, one class rule removed each. Without the entry rule a
  # process starts with no entry PC (Missing entry_pc). Without the frame
  # rule a frame of two slots starts on a stack of one word (Missing slot,
  # the frame invariant). Without the argument rule an argument word lies
  # past the entry frame and past the stack (Dangling start_word and
  # stack_word).
  def test_class_variants
    rules = without_rule("class_breach(proc: x, rule: :entry_function_missing) if")
    assert_equal [%i[missing entry_pc]], kinds(db("classes", rules:))
    rules = without_rule("class_breach(proc: x, rule: :entry_frame_exceeds_stack) if")
    assert_equal [%i[missing slot]], kinds(db("classes", rules:))
    rules = without_rule("class_breach(proc: x, rule: :entry_arguments_exceed_frame) if")
    assert_equal [%i[dangling stack_word], %i[dangling start_word]], kinds(db("classes", rules:))
  end

  # ---- vectors ----------------------------------------
  # Each expected result is written here from the language's definitions, as
  # an integer of either sign; a slot holds its u32 word.

  def words(*values) = values.map { _1 & 0xFFFF_FFFF }
  def last_slots(m, proc) = slots(m, proc, ending(m, proc)[0])

  # A process that ends in one fault: the fault, and the slots as they were
  # before the faulting step.
  def assert_faults(m, proc, fault, slots_before)
    spent, = ending(m, proc)
    assert_equal :faulted, ending(m, proc)[2], proc
    assert_equal fault, m.fetch(:fault_name, proc: proc).fault, proc
    assert_equal words(*slots_before), slots(m, proc, spent), proc
  end

  MIN = -0x8000_0000
  MAX = 0x7FFF_FFFF

  # 7 op 2, -7 op 2, 7 op -2, -7 op -2: quot rounds toward zero and rem has
  # the dividend's sign; div rounds toward negative infinity and mod has the
  # divisor's sign; DIVU and REMU read both words unsigned.
  def test_divisions
    m = model("division")
    { quot: [3, -3, -3, 3], rem: [1, -1, 1, -1], div: [3, -4, -4, 3], mod: [1, 1, -1, -1],
      divu: [3, 0x7FFF_FFFC, 0, 0], remu: [1, 1, 7, 0xFFFF_FFF9] }.each do |proc, results|
      assert_equal :halted, ending(m, proc)[2], proc
      assert_equal words(7, -7, 2, -2, *results), last_slots(m, proc), proc
    end
  end

  # The minimum by -1: rem and mod 0, the unsigned quotient 0 and remainder
  # 2^31; quot and div Overflow. A zero divisor is DivideByZero for each
  # division, the minimum dividend included.
  def test_division_edges
    m = model("division_edges")
    assert_equal words(MIN, -1, 0, 0, 0, MIN), last_slots(m, :min_by_minus_one)
    %i[quot_min div_min].each { assert_faults(m, _1, :overflow, [MIN, -1]) }
    %i[quot rem div mod divu remu].each { assert_faults(m, :"#{_1}_zero", :divide_by_zero, [MIN, 0]) }
  end

  # Checked sums, differences and products at the edges of the signed range
  # commit inside it and fault outside it; the modular product wraps.
  def test_checked_arithmetic
    m = model("checked")
    assert_equal words(MAX, MIN, -1, MAX + MIN, MIN + 1, 0, 0x10000, -0x8000, MIN, MIN, 0, 1),
                 last_slots(m, :checked)
    { addo_max: [MAX, 1], addo_min: [MIN, -1], subo_min: [MIN, 1], subo_max: [MAX, -1],
      subo_negate_min: [0, MIN], mulo_max: [0x10000, 0x8000], mulo_min: [MIN, -1] }.each do |proc, before|
      assert_faults(m, proc, :overflow, before)
    end
  end

  def test_comparisons
    m = model("checked")
    # -1 < 1 signed but not unsigned, and the other way round; -1 < -1 is
    # false; -1 xor 1; the minimum is below the maximum signed, above it
    # unsigned.
    assert_equal words(-1, 1, 1, 0, 0, 1, 0, -2, MIN, MAX, 1, 1), last_slots(m, :compare)
  end

  # 0x80000001 shifted by 0, 1 and 31 (and 0x40000000 arithmetically by 30);
  # by a count in a slot of 0, 31, 32
  # and 2^32 - 1, which give 0 or the sign fill at and past the width; the
  # maximum by 32.
  def test_shifts
    m = model("shifts")
    v = 0x8000_0001
    assert_equal words(v, v, 0x8000_0000, 1, -1, v, 0xC000_0000, 1), last_slots(m, :shift_imm)
    counts = [v, 0, 31, 32, -1, MAX]
    { shlv: [v, 0x8000_0000, 0, 0, 0], shrv: [v, 1, 0, 0, 0], sarv: [v, -1, -1, -1, 0] }.each do |proc, results|
      assert_equal words(*counts, *results), last_slots(m, proc), proc
    end
    # A narrow right shift reads the extension that matches it: the u8 0x80
    # arithmetically by one is 0xC0, the i8 -128 logically by one is 64.
    assert_equal [0xC0, 64], last_slots(m, :narrow_shift)
  end

  # Extensions at both edges of w bits; LIH keeps the low half (7fc00042).
  def test_extensions
    m = model("widths")
    assert_equal words(0x7F, -0x80, -0x4000_0000, 0x3FFF_FFFF, -1, 0, 0xFF, MAX, 1, 0x7FC0_0042),
                 last_slots(m, :extend)
  end

  # Fits that pass write nothing; each that fails is Overflow. The u32
  # 2^32 - 1 passes the signed fit to 8 bits as -1, which is why u32 to i8
  # is the unsigned fit to 7 bits, and that one fails.
  def test_fits
    m = model("widths")
    assert_equal words(127, -128, 0, 255, 0x3FFF_FFFF, -0x4000_0000, MAX, -1), last_slots(m, :fit)
    { fits_8_128: 128, fits_8_minus_129: -129, fits_0_minus_1: -1, fits_31_top: 0x4000_0000,
      fitu_8_256: 256, fitu_0_1: 1, fitu_7_u32_max: -1, fitu_31_minus_1: -1 }.each do |proc, value|
      assert_faults(m, proc, :overflow, [value])
    end
  end

  # The top of every immediate's range is admitted (the cases above), and one
  # step above it, or SEXT and ZEXT from 0 bits, is refused by
  # immediate_out_of_range alone. A PC counts from the start of the code
  # section, and function 0 of widths is 93 bytes.
  def test_immediates_of_the_integers
    { shifts_shl_32: [:shifts, 0, 17], shifts_sar_32: [:shifts, 0, 29], widths_sext_32: [:widths, 0, 22],
      widths_zext_32: [:widths, 0, 69], widths_fits_32: [:widths, 1, 93 + 39], widths_fitu_32: [:widths, 1, 93 + 61],
      widths_sext_0: [:widths, 0, 4], widths_zext_0: [:widths, 0, 58] }.each do |name, (prog, fn, pc)|
      assert_refused(sample(name), prog, [[fn, 1, pc, :immediate_out_of_range]], [fn, pc, :immediate_out_of_range])
    end
  end

  # Seeded failures the vectors must catch. div computed as quot: -7 div 2
  # gives -3 where -4 is expected. A checked result written without its
  # range test: the minimum quot -1 both writes and faults, two outcomes of
  # one step and two points after it.
  def test_integer_variants
    rules = patched("value: s / t - 1) if" => "value: s / t) if")
    assert_equal words(-3, -3), slots(m = db("division", rules:).check!, :div, ending(m, :div)[0])[5, 2]
    rules = patched("  v >= -h, v < h.\n" => "  v >= -h.\n")
    assert_equal [[:duplicate, :outcome], [:duplicate, :point]], kinds(db("division_edges", rules:))
  end

  # ---- 0, 1, -1, the minimum and the maximum ---------

  # The float vectors (float_vectors.txt), run by spec/isa's rules from the
  # case that float_vectors.rb lays out, end with each expected pattern; a
  # process whose last vector faults ends in Overflow, every other one halts.
  def test_float_vectors
    m = model("float_vectors")
    FloatVectors.functions(model).each_with_index do |f, i|
      proc = :"float_vectors_#{i}"
      assert_equal FloatVectors.slots(f), last_slots(m, proc), proc
      assert_equal f.faults? ? :faulted : :halted, ending(m, proc)[2], proc
      assert_equal :overflow, m.fetch(:fault_name, proc: proc).fault, proc if f.faults?
    end
  end

  # A seeded failure caught by the vectors: a comparison by pattern instead
  # of value (-0 below +0, -1 below -2). The seeded key is the pattern v
  # itself: "0 * s * w" adds nothing and leaves s and w in the rule.
  def test_float_vectors_seeded
    rules = patched("key: (1 - 2 * s) * band(v, shl(1, w - 1) - 1)" => "key: v + 0 * s * w")
    m = db("float_vectors", rules:).check!
    ends = FloatVectors.functions(model).each_index.map { last_slots(m, :"float_vectors_#{_1}") }
    refute_equal FloatVectors.functions(model).map { FloatVectors.slots(_1) }, ends
  end

  # Seeded failures of the conversions' one rounding, each caught by the
  # vectors: a tie rounded away from zero (2^24 + 1 to f32 gives 4b800001),
  # and a subnormal quantum one bit too coarse (2^-149 to f32 gives
  # 00800000, the least normal). "0 * t" leaves t in the rule.
  def test_float_conversions_seeded
    expected = FloatVectors.functions(model).map { FloatVectors.slots(_1) }
    [{ "t: t, u: band(t, 1)) if" => "t: t, u: 1 + 0 * t) if" },
     { "d: max(l - p, 2 - q - p - e)) if" => "d: max(l - p, 3 - q - p - e)) if" }].each do |seed|
      m = db("float_vectors", rules: patched(seed)).check!
      ends = expected.each_index.map { last_slots(m, :"float_vectors_#{_1}") }
      refute_equal expected, ends, seed.keys.first
    end
  end

  # Seeded failures of the conversions to an integer, each caught by the
  # vectors: a range one too wide at the top (2^31 to i32 commits with
  # 80000000), a tie to nearest rounded away from zero (1.5 and 2.5 alike
  # give 2 and 3); and a NaN that does not fault, which leaves its step with
  # no outcome. "0 * t" leaves t in the rule.
  def test_float_to_integer_seeded
    ends = ->(m) { FloatVectors.functions(model).each_index.map { ending(m, :"float_vectors_#{_1}")[2] } }
    expected = ends.(model("float_vectors"))
    [{ "lo: 0 - h, hi: h - 1) if" => "lo: 0 - h, hi: h) if" },
     { "integer_up(proc: x, spent: sp, up: band(t, 1)) if" => "integer_up(proc: x, spent: sp, up: 1 + 0 * t) if" }].each do |seed|
      m = db("float_vectors", rules: patched(seed)).check!
      got = FloatVectors.functions(model).each_index.map { last_slots(m, :"float_vectors_#{_1}") }
      refute_equal [FloatVectors.functions(model).map { FloatVectors.slots(_1) }, expected], [got, ends.(m)],
                   seed.keys.first
    end
    rules = patched("  c != :finite.\nfault_of" => "  c = :infinite.\nfault_of")
    assert_equal [%i[missing outcome]], kinds(db("float_vectors", rules:))
  end

  # Seeded failures of rounding to an integral value, each caught by the
  # vectors: a NaN written as it is, its payload kept; and a rounded result
  # that drops B's sign (-0.5 under ceiling gives +0, under floor +1). The
  # ties and the steps of each rounding are integer_up's, which the seeds of
  # the conversions to an integer above break.
  def test_integral_rounding_seeded
    nan = "  integral_from(proc: x, spent: sp, a: a, format: f, pattern: v),\n  float_decoded(format: f, pattern: v, kind: :nan)"
    expected = FloatVectors.functions(model).map { FloatVectors.slots(_1) }
    [{ "value: r) if\n#{nan}, float_nan(format: f, pattern: r)." => "value: v) if\n#{nan}." },
     { "format: f, sign: s, n: t + u) if" => "format: f, sign: 0 * s, n: t + u) if" }].each do |seed|
      m = db("float_vectors", rules: patched(seed)).check!
      got = FloatVectors.functions(model).each_index.map { last_slots(m, :"float_vectors_#{_1}") }
      refute_equal expected, got, seed.keys.first
    end
  end

  # The float rules, each fired by one broken fact: a canonical NaN with a
  # payload, a real square root whose A is read as well as written, a
  # conversion from a real that reads one word of it, and a vector whose
  # NaN result keeps its operand's payload.
  def test_float_rules
    rules = patched("constant(name: :canonical_nan_f32, value: 0x7FC00000)" =>
                    "constant(name: :canonical_nan_f32, value: 0x7FC00001)")
    assert_equal [%i[violation canonical_nan_misstated]], kinds(db(rules:))
    row = 'mnemonic: "FSQRT64", trailing: :none, a: :write_pair,'
    rules = patched(row => row.sub(":write_pair", ":update_pair"))
    assert_equal [%i[violation float_row_unlike_its_operation]], kinds(db(rules:))
    row = 'mnemonic: "D2F",     trailing: :none, a: :write, b: :read_pair,'
    rules = patched(row => row.sub(":read_pair", ":read"))
    assert_equal [%i[violation float_row_unlike_its_operation]], kinds(db(rules:))
    payload = "float_result(mnemonic: \"FADD\", x: 0x7FC00042, y: 0x0, value: 0x7FC00042)."
    assert_equal [%i[violation float_nan_not_canonical]], kinds(db.with(text: payload))
  end

  # Real operands at 252 and 254 in a frame of 256 slots are admitted and run;
  # a pair moved to 255, as A of a sum, a comparison, a square root, a
  # conversion to a real or one to an i64, or as B of a sum, of a conversion
  # from an i64 or of one from a real to an i32, is refused by
  # slot_out_of_frame alone.
  def test_float_frame
    m = model("float_frame")
    assert_equal 0, m.fetch(:halt_value, proc: :float_frame).value
    { float_frame_add_255: 0, float_frame_b_255: 0, float_frame_compare_255: 3,
      float_frame_sqrt_255: 6, float_frame_widen_255: 12, float_frame_narrow_255: 15,
      float_frame_to_pair_255: 18, float_frame_from_pair_255: 21, float_frame_integral_255: 24,
      float_frame_integral_b_255: 24 }.each do |name, pc|
      assert_refused(sample(name), :float_frame, [[0, 1, pc, :slot_out_of_frame]], [0, pc, :slot_out_of_frame])
    end
  end

  # Every function of integer_vectors.rb halts with its five values and the
  # result that the language's definitions give for each operation on them, at
  # 32 bits (edges) and on 64-bit pairs (pair_edges).
  def test_integer_edges
    models = { 32 => model("edges"), 64 => model("pair_edges") }
    IntegerVectors::FUNCTIONS.each do |proc, width, ops|
      m = models.fetch(width)
      assert_equal :halted, ending(m, proc)[2], proc
      assert_equal IntegerVectors.slots(width, ops), last_slots(m, proc), proc
    end
  end

  # ---- compare and branch, add a constant ----------------------------------

  # Every test of integer_vectors.rb goes where the language's equality and
  # signed order send it, and the words compared stay as they were.
  def test_branches
    m = model("compare_branch")
    IntegerVectors::BRANCHES.each do |proc, op, values, tests|
      assert_equal :halted, ending(m, proc)[2], proc
      assert_equal IntegerVectors.branch_slots(op, values, tests), last_slots(m, proc), proc
    end
  end

  # A branch to the first instruction of its function and one to the last: the
  # counter in r0 stops at the limit, and the LI that the forward branch skips
  # leaves r4 at 0. A branch to itself pays 2 a step and changes nothing, for
  # as long as the fuel lasts.
  def test_branch_ends
    m = model("compare_branch")
    { ends_jeq: [2, 1], ends_jlt: [2, 2], ends_jeqi: [2, 1], ends_jlti: [2, 2] }.each do |proc, (count, limit)|
      spent, pc, status = ending(m, proc)
      assert_equal [11, 23, :halted], [spent, pc - points(m, proc)[0][1], status], proc
      assert_equal [count, limit, 0, 0, 0], last_slots(m, proc), proc
    end
    %i[self_jeq self_jlt self_jeqi self_jlti].each do |proc|
      loads = proc == :self_jlt ? 1 : 0
      at = points(m, proc).drop(loads)
      assert_equal (loads..96).step(2).to_a, at.map(&:first), proc
      assert_equal [at[0].drop(1)], at.map { _1.drop(1) }.uniq, proc
      assert_equal [0, loads], last_slots(m, proc), proc
    end
  end

  # Slots 254 and 255 in A alone, in B alone and in both, and the largest constant in
  # a frame of one slot, which a slot of that number would lie outside.
  def test_branch_operands
    m = model("compare_branch")
    assert_equal [], refusals(m, :compare_branch)
    assert_equal [], verifier_breaches(m, :compare_branch)
    slots = last_slots(m, :branch_wide)
    assert_equal [5, 9, 0, 1, 0, 1, 0, 0, 1, 6], slots[0, 10]
    assert_equal [6, 4], slots[254, 2]
    assert_equal [9, :halted], ending(m, :branch_one_slot).values_at(0, 2)
  end

  # Each sum of integer_vectors.rb in its slot, its source as it was; and
  # beside the range Overflow with the step paid and both slots kept.
  def test_add_constant
    m = model("add_constant")
    assert_equal [], refusals(m, :add_constant)
    assert_equal :halted, ending(m, :add_constant)[2]
    assert_equal IntegerVectors.sum_slots, last_slots(m, :add_constant)
    { one: [MAX], less_one: [MIN], most: [MAX, MAX - 32_766], least: [MIN, MIN + 32_767] }.each do |name, values|
      %w[apart in_place].product(values.zip(["", "_edge"])).each do |how, (value, edge)|
        proc = :"add_#{name}_#{how}#{edge}"
        paid = points(m, proc).map(&:first)
        assert_equal [1, :faulted], [paid[-1] - paid[-2], ending(m, proc)[2]], proc
        assert_equal :overflow, m.fetch(:fault_name, proc: proc).fault, proc
        assert_equal words(value, 7), last_slots(m, proc), proc
      end
    end
  end

  # Each operand past its bound, each delta to a byte that starts no
  # instruction and each function that ends too early is refused by the rule
  # of any instruction and by no other, except that code cut inside an
  # instruction that falls through also runs off its end, which ranks later;
  # the programs they come from are admitted.
  def test_compare_branch_refusals
    m = model("branch_operands")
    %i[admit_jeq admit_jlt admit_jeqi admit_jlti].each { assert_equal [], refusals(m, _1) }
    forms = { cut_in_branch: %i[truncated_instruction runs_off_end], branch_last: [:runs_off_end],
              a_past_frame: [:slot_out_of_frame], b_past_frame: [:slot_out_of_frame],
              into_operands: [:branch_target_not_start], into_unit: [:branch_target_not_start] }
    IsaSamples::BRANCH_SAMPLES.each_key do |name|
      _, row, form = *name.to_s.match(/\A([a-z]+)_(.*)\z/)
      assert_breaches(name, :"admit_#{row}", 0, forms.fetch(form.to_sym))
    end
    { addoi_a_past_frame: [10, :slot_out_of_frame], addoi_b_past_frame: [10, :slot_out_of_frame],
      addoi_cut: [10, :truncated_instruction, :runs_off_end], addoi_last: [10, :runs_off_end],
      compare_branch_undefined: [15, :undefined_opcode] }.each do |name, (pc, *reasons)|
      assert_breaches(name, :admit_jeq, pc, reasons)
    end
  end

  # Broken variants of the run. A test that reads its words unsigned takes -1
  # for above 0; a constant read unsigned adds 65535 for -1; a row whose test
  # has no outcome leaves its step without one.
  def test_branch_variants
    rules = patched("compared(proc: x, spent: sp, a_signed: s, b_signed: t) if\n  conditional_step(proc: x, spent: sp), word_operands(proc: x, spent: sp, a_signed: s, b_signed: t)." =>
                    "compared(proc: x, spent: sp, a_signed: s, b_signed: t) if\n  conditional_step(proc: x, spent: sp), word_operands(proc: x, spent: sp, a_word: s, b_word: t).")
    m = rules.database(files: [File.join(IsaSamples::DIR, "cases", "compare_branch.dl")]).check!
    refute_equal IntegerVectors.branch_slots(*IntegerVectors::BRANCHES[1][1..]), last_slots(m, :branch_below)
    assert_equal IntegerVectors.branch_slots(*IntegerVectors::BRANCHES[0][1..]), last_slots(m, :branch_equal)
    rules = patched("mnemonic: name, b_signed: s, unit_signed: k - shl(1, w)) if" =>
                    "mnemonic: name, b_signed: s, unit_signed: k) if")
    m = rules.database(files: [File.join(IsaSamples::DIR, "cases", "add_constant.dl")]).check!
    refute_equal IntegerVectors.sum_slots, last_slots(m, :add_constant)
    rules = without_rule("branch_taken(proc: x, spent: sp, taken: 0) if\n  jump_test(proc: x, spent: sp, jumps_if: :equals")
    assert_includes findings(rules.database(text: one(:p, 0, ["B2 00 01 05 00", "07 00"]))),
                    [:missing, :branch_taken, { proc: :x, spent: 0 }]
  end

  # ---- 64-bit values ----------------------------------
  # A 64-bit value is a pair of slots, low word first.

  def pair(*values) = values.flat_map { IntegerVectors.words(_1, 64) }

  MIN64 = -(1 << 63)
  MAX64 = (1 << 63) - 1

  # Carries and borrows across the words, products that need both words, a
  # checked product at the minimum, quotients by a divisor whose low word is
  # 0 (no DivideByZero), and comparisons that the high words decide, each
  # keeping A's high word: 0xFFFFFFFF = -1 compares their low words only;
  # 2^32 <u 0xFFFFFFFF is false; 0xFFFFFFFF < 2^32; 2^32 < -1 is false.
  def test_pair_carries
    m = model("pairs")
    loads = [0xFFFF_FFFF, 1, 1 << 32, -1, -(1 << 31)]
    assert_equal pair(*loads, 1 << 32, 0xFFFF_FFFF, 1 << 32, 0xFFFF_FFFF, 0xFFFF_FFFE_0000_0001, MIN64),
                 last_slots(m, :pair_carry)
    assert_equal pair(*loads, 0xFFFF_FFFF, 0xFFFF_FFFF, 1, -1) + [0, 0, 0, 1, 1, 0, 0, 1],
                 last_slots(m, :pair_carry_divide)
  end

  # 0x8000000180000001 shifted by an immediate 0, 1, 31, 32 and 63, and by a
  # count in a slot of 0, 1, 31, 32, 63, 64 and 2^32 - 1, which give 0 or the
  # sign fill at and past 64. Bits cross from one word to the other: by 1
  # to the left, 0x0000000300000002; to the right, 0x40000000C0000000.
  def test_pair_shifts
    m = model("pairs")
    v = 0x8000_0001_8000_0001 - (1 << 64)
    shifted = %w[SHL64 SHR64 SAR64].flat_map { |op| [0, 1, 31, 32, 63].map { IntegerVectors.result(op, v, _1, 64) } }
    assert_equal pair(v, *shifted), last_slots(m, :pair_shift_cross)
    assert_equal pair(0x0000_0003_0000_0002, 0x4000_0000_C000_0000), [*last_slots(m, :pair_shift_cross)[4, 2],
                                                                      *last_slots(m, :pair_shift_cross)[14, 2]]
    counts = [1, 31, 32, 63, 64, 0xFFFF_FFFF]
    %w[SHLV64 SHRV64 SARV64].each do |op|
      proc = :"pair_#{op.delete_suffix('64').downcase}_counts"
      results = [0, *counts].map { IntegerVectors.result(op, v, _1, 64) }
      assert_equal pair(v) + counts + [0] + pair(*results), last_slots(m, proc), proc
    end
  end

  # Fits at both edges of 32 and 63 bits and to 0 bits: those that pass
  # write nothing; each that fails is Overflow. The i64 -1 to u64 and the
  # u64 2^63 to i64 are the unsigned fit to 63 bits, which both fail, and a
  # fit to 0 bits of 2^32 fails on its high word.
  def test_pair_fits
    m = model("pairs")
    assert_equal pair((1 << 31) - 1, -(1 << 31), (1 << 62) - 1, -(1 << 62), 0, 0xFFFF_FFFF, MAX64),
                 last_slots(m, :pair_fits)
    { fits64_32_top: 1 << 31, fits64_32_bottom: -(1 << 31) - 1, fits64_63_max: MAX64, fits64_0_minus_1: -1,
      fitu64_32_top: 1 << 32, fitu64_63_minus_1: -1, fitu64_63_min: MIN64, fitu64_0_high: 1 << 32 }.each do |proc, value|
      assert_faults(m, proc, :overflow, pair(value))
    end
  end

  # Checked sums, differences and products just outside the signed range of
  # 64 bits (the minimum plus itself, -2^64, included), the minimum quot and
  # div -1, and a product whose top digit is far from 0 or -1 (MAX64 squared,
  # MIN64 squared) or -1 with a middle digit below half (MIN64 times 2, which
  # is -2^64): each is Overflow. A zero divisor is DivideByZero for each
  # division, the minimum dividend included.
  def test_pair_faults
    m = model("pairs")
    { addo64_max: [MAX64, 1], addo64_min: [MIN64, -1], addo64_min_min: [MIN64, MIN64], subo64_min: [MIN64, 1],
      subo64_max: [MAX64, -1], subo64_negate_min: [0, MIN64], mulo64_min: [MIN64, -1],
      mulo64_2_63: [1 << 32, 1 << 31], mulo64_low_words: [0xFFFF_FFFF, 0xFFFF_FFFF], mulo64_max: [MAX64, MAX64],
      mulo64_min_2: [MIN64, 2], mulo64_min_min: [MIN64, MIN64], quot64_min: [MIN64, -1],
      div64_min: [MIN64, -1] }.each do |proc, before|
      assert_faults(m, proc, :overflow, pair(*before))
    end
    %i[quot64 rem64 div64 mod64 divu64 remu64].each { assert_faults(m, :"#{_1}_zero", :divide_by_zero, pair(MIN64, 0)) }
    # Where the minimum by -1 does not fault: REM64 and MOD64 give 0, DIVU64
    # of 2^63 by 2^64 - 1 gives 0 and REMU64 2^63.
    assert_equal pair(MIN64, -1, 0, 0, 0, MIN64), last_slots(m, :pair_min_by_minus_one)
  end

  # Operands that overlap read every source first. ADD64 r0,r0 doubles
  # 0x180000000; ADD64 r2,r3 (B = A + 1) adds 0x200000001 to 0x180000000 and
  # keeps r4; ADD64 r6,r5 (A = B + 1, A's low word is B's high word) adds
  # 0x8000000000000001 to 0x280000000. LT64 r9,r8 (0 < 5) and LT64 r11,r12
  # (0 < 2^32) write 1 and keep A's high word; EQ64 r14,r14 is 1. SHLV64
  # r16,r16 shifts 4 by its own low word, SHLV64 r18,r19 shifts
  # 0x2100000001 by its own high word, 33, and SHLV64 r21,r20 shifts
  # 0x80000000 by the slot below it, 1.
  def test_pair_overlap
    assert_equal [0, 3, 0x8000_0001, 3, 2, 1, 0x8000_0001, 0x8000_0002, 5, 1, 0, 1, 0, 1, 1, 0, 0x40, 0, 0, 2, 1, 0, 1],
                 last_slots(model("pairs"), :pair_overlap)
  end

  # Pairs that start at 254 in a frame of 256 slots are admitted and run
  # (0xFFFFFFFF + 1, 1 <u 2^32, the fit of 2^32 to 33 bits, 2^32 shifted by
  # 1); a pair that starts at 255, a comparison whose A is the last slot, B's
  # pair or a fit's pair past the frame, and a pair in the last slot of a
  # smaller frame, are each refused by slot_out_of_frame alone. A 64-bit
  # immediate of 64 is refused by immediate_out_of_range.
  def test_pair_frame
    m = model("pair_frame")
    assert_equal [1, 0, 0, 2], last_slots(m, :pair_frame)[252, 4]
    assert_equal 2, m.fetch(:halt_value, proc: :pair_frame).value
    { pair_frame_add_255: 12, pair_frame_compare_255: 15, pair_frame_b_255: 15, pair_frame_fit_255: 18 }.each do |name, pc|
      assert_refused(sample(name), :pair_frame, [[0, 1, pc, :slot_out_of_frame]], [0, pc, :slot_out_of_frame])
    end
    start = ->(fn) { model("pairs").fetch(:span, prog: :pairs, fn: fn).lo }
    { pairs_b_in_last_slot: [8, 20, :slot_out_of_frame], pairs_fit_in_last_slot: [28, 4, :slot_out_of_frame],
      pairs_shl64_64: [2, 53, :immediate_out_of_range],
      pairs_fitu64_64: [6, 77, :immediate_out_of_range] }.each do |name, (fn, at, reason)|
      pc = start.(fn) + at
      assert_refused(sample(name), :pairs, [[fn, 1, pc, reason]], [fn, pc, reason])
    end
  end

  # Seeded failures. A span taken as the slots a step writes: the comparison
  # whose A is the last slot is admitted, and its run reads past the frame
  # (no outcome for the step). A sum that drops the carry from
  # the low words: 0xFFFFFFFF + 1 gives 0. A checked product that tests its
  # middle digit and not its top: MAX64 squared commits with 1.
  def test_pair_variants
    rules = patched("operand(name: r, reads: rd, writes: wr), n = max(rd, wr), n > 0," =>
                    "operand(name: r, writes: wr), n = wr, n > 0,")
    database, = IsaSamples.sample(:pair_frame_compare_255, rules:)
    assert_equal [%i[missing outcome], %i[missing slot], %i[missing stack_word]], kinds(database)
    rules = patched("high: sa + sb + (al + bl) / m, low: (al + bl) mod m, checked: 0) if" =>
                    "high: sa + sb, low: (al + bl) mod m, checked: 0) if")
    assert_equal [0, 0], last_slots(db("pairs", rules:).check!, :pair_carry)[10, 2]
    rules = patched("high: max(min(k, 1), -2) * m + e, low: l, checked: 1) if" => "high: 0 * k * m + e, low: l, checked: 1) if")
    m = db("pairs", rules:).check!
    assert_equal [:halted, [1, 0]], [ending(m, :mulo64_max)[2], last_slots(m, :mulo64_max)[0, 2]]
  end

  # Starts are one sequential pass, not cut at terminators: a forward jump
  # after JMP is admitted, and an unreachable HALT after it is decoded, so in
  # an app it is refused.
  def test_unreachable_halt_after_jmp_decoded
    assert_equal [], refusals(sample(:jmps_app).check!, :jmps)
    assert_refused(sample(:jmps_app_halt), :jmps,
                   [[0, 1, 6, :test_only_in_app]], [0, 6, :test_only_in_app])
  end

  # Function 1's JMP lands on PC 4, a start of function 0 only.
  def test_branch_into_another_function
    assert_refused(sample(:two_into_function_0), :two,
                   [[1, 2, 9, :branch_target_not_start]], [1, 9, :branch_target_not_start])
  end

  # The second pass of function 0 comes before the first pass
  # of function 1. With function 0 ending in HALT, function 1 is first.
  def test_refusal_order_over_functions
    assert_refused(db("refusals"), :g3, [[0, 2, 0, :runs_off_end], [1, 1, 1, :undefined_opcode]], [0, 0, :runs_off_end])
    assert_refused(sample(:g3_halt), :g3, [[1, 1, 3, :undefined_opcode]], [1, 3, :undefined_opcode])
  end

  # Two rules broken at one instruction: the lower rank is the refusal.
  def test_refusal_order_at_one_pc
    assert_refused(sample(:halt_r16_15_app), :halt_r16_15,
                   [[0, 1, 0, :slot_out_of_frame], [0, 1, 0, :test_only_in_app]], [0, 0, :slot_out_of_frame])
    assert_refused(sample(:golden_cut_22_into_li), :golden,
                   [[0, 2, 18, :branch_target_not_start], [0, 2, 18, :runs_off_end]], [0, 18, :branch_target_not_start])
  end

  # Inputs that break several rules: every rule broken at every
  # instruction that can be decoded, and the first by the order.
  OVERLAPS = {
    add_halt: [[], nil],
    add_alone: [[[0, 2, 0, :runs_off_end]], :runs_off_end],
    undefined: [[[0, 1, 0, :undefined_opcode]], :undefined_opcode],
    cut_before_operand: [[[0, 1, 0, :truncated_instruction]], :truncated_instruction],
    cut_in_unit: [[[0, 1, 0, :truncated_instruction], [0, 2, 0, :runs_off_end]], :truncated_instruction],
    cut_before_third_byte: [[[0, 1, 0, :truncated_instruction], [0, 2, 0, :runs_off_end]], :truncated_instruction],
    jmp_far_ahead: [[[0, 2, 0, :branch_target_not_start]], :branch_target_not_start],
    jmp_far_back: [[[0, 2, 0, :branch_target_not_start]], :branch_target_not_start],
    jmp_to_end: [[[0, 2, 0, :branch_target_not_start]], :branch_target_not_start],
    halt_r16_15: [[[0, 1, 0, :slot_out_of_frame]], :slot_out_of_frame],
    halt_r16: [[], nil],
    ldw_r254: [[], nil],
    ldw_r255: [[[0, 1, 0, :slot_out_of_frame]], :slot_out_of_frame],
    ldw_a16_32: [[], nil],
    ldw_a16_33: [[[0, 1, 0, :slot_out_of_frame]], :slot_out_of_frame],
    ldw_b16: [[[0, 1, 0, :slot_out_of_frame]], :slot_out_of_frame],
    yield_alone: [[[0, 2, 0, :runs_off_end]], :runs_off_end]
  }.freeze

  def test_refusals_that_overlap
    m = model("refusals")
    OVERLAPS.each do |prog, (rows, reason)|
      assert_equal rows.sort, refusals(m, prog), prog
      assert_equal (reason ? [[0, 0, reason]] : []), first(m, prog), prog
      assert_equal (reason ? [] : [prog]), m.rows(:admitted, prog: prog).map(&:prog), prog
    end
    assert_equal [1, 0, :halted], ending(m, :halt_r16)
    assert_equal 0, m.fetch(:halt_value, proc: :halt_r16).value
  end

  # Seeded failures of the decoder. An end judged a byte late: the LDF without
  # its word index is not found cut. A trailing unit read with its high byte
  # first: LI r0,3 loads 0x300. B read from A's place: the ADD adds r1 to
  # itself.
  def test_decoder_variants
    late = patched("span(prog: p, fn: f, hi: hi), pc + n > hi." => "span(prog: p, fn: f, hi: hi), pc + n > hi + 1.")
    assert_equal [[0, 2, 0, :runs_off_end]], refusals(db("refusals", rules: late).check!, :cut_before_third_byte)
    swapped = patched("value: low + shl(high, 8)) if" => "value: high + shl(low, 8)) if")
    assert_equal 0x300, db("golden", rules: swapped).check!.fetch(:instr, prog: :golden, pc: 0).imm
    place = patched("operand_field(name: :b, at: i)" => "operand_field(name: :b, at: j), i = j - 1")
    assert_equal [1, 1], db("golden", rules: place).check!.fetch(:instr, prog: :golden, pc: 12).to_h.values_at(:a, :b)
  end

  # A process of a refused program has no run, and no finding.
  def test_refused_program_has_no_run
    m = assert_refused(sample(:golden_app), :golden, [[0, 1, 22, :test_only_in_app]], [0, 22, :test_only_in_app])
    assert_equal [], m.rows(:started).to_a
    assert_equal [], m.rows(:point, proc: :golden).to_a
    assert_equal [], m.rows(:call, proc: :golden).to_a
  end

  # ---- the run ----------------------------------------------------------------

  GOLDEN_TRACE = [
    # n, pc, mnemonic, r0, r1, r2, fuel spent before the step
    [0, 0, "LI", 0, 0, 0, 0], [1, 4, "LI", 3, 0, 0, 1], [2, 8, "LI", 3, 0, 0, 2],
    [3, 12, "ADD", 3, 0, 1, 3], [4, 15, "SUB", 3, 3, 1, 4], [5, 18, "JNZ", 2, 3, 1, 5],
    [6, 12, "ADD", 2, 3, 1, 6], [7, 15, "SUB", 2, 5, 1, 7], [8, 18, "JNZ", 1, 5, 1, 8],
    [9, 12, "ADD", 1, 5, 1, 9], [10, 15, "SUB", 1, 6, 1, 10], [11, 18, "JNZ", 0, 6, 1, 11],
    [12, 22, "HALT", 0, 6, 1, 12]
  ].freeze

  def test_golden_trace
    m = model("golden")
    rows = m.rows(:trace, proc: :golden).sort_by(&:n).map { [_1.n, _1.pc, _1.mnemonic, *slots(m, :golden, _1.fuel), _1.fuel] }
    assert_equal GOLDEN_TRACE, rows
    assert_equal [13, 22, :halted], ending(m, :golden)
    assert_equal [0, 6, 1], slots(m, :golden, 13)
    assert_equal 6, m.fetch(:halt_value, proc: :golden).value
  end

  # Quanta of four stop with the next PC at 15, 18 and 22, each out of fuel with
  # one needed, and a last quantum of one completes it.
  def test_golden_quanta_of_four
    m = model("golden")
    assert_equal [[:out_of_fuel, 0, 1, 4], [:out_of_fuel, 0, 1, 8], [:out_of_fuel, 0, 1, 12], [:halted, 0, 0, 13]],
                 calls(m, :golden, "four_then_one")
    assert_equal [15, 18, 22], [4, 8, 12].map { m.fetch(:point, proc: :golden, spent: _1).pc }
  end

  # Every quantum size from 1 to 16 halts with 6 after 13, and every call
  # after the end returns it again and spends nothing.
  def test_golden_every_quantum_size
    m = model("golden")
    (1..16).each do |g|
      runs = calls(m, :golden, "u#{g}")
      halted = runs.index { _1.first == :halted }
      assert_equal 13, runs[halted].last, "quantum #{g}"
      assert_equal [[:halted, g, 0, 13]] * (runs.size - halted - 1), runs[(halted + 1)..], "quantum #{g}"
      assert_equal [[[64, 96 / g].min, 13]], final(m, :golden, "u#{g}"), "quantum #{g}"
    end
  end

  def test_alu_semantics
    m = model("alu")
    state = ->(spent) { slots(m, :alu, spent) }
    assert_equal [[12, 10, 0], [12, 10, 12], [12, 10, 8], [14, 10, 8], [14, 10, 0], [14, 1, 0], [7, 1, 0], [7, 1, 0]],
                 (2..9).map { state.(_1) }
    assert_equal [11, 28, :halted], ending(m, :alu)
    assert_equal 7, m.fetch(:halt_value, proc: :alu).value
  end

  # ENTER r0, LEAVE, HALT r0 under finite schedules.
  def test_enter_first
    m = model("enter_first")
    assert_equal [[:out_of_fuel, 1, 2, 0]] * 64, calls(m, :enter_first, "u1")
    assert_equal [[:out_of_fuel, 0, 2, 2], [:out_of_fuel, 0, 1, 4], [:halted, 1, 0, 5]], calls(m, :enter_first, "twos")
    assert_equal [[:out_of_fuel, 0, 2, 0], [:out_of_fuel, 0, 2, 2], [:out_of_fuel, 0, 1, 4], [:halted, 0, 0, 5]],
                 calls(m, :enter_first, "zero_twos_one")
    assert_equal [[0, 0, :ready], [2, 2, :ready], [4, 3, :ready], [5, 3, :halted]], points(m, :enter_first)
    assert_equal 0, m.fetch(:halt_value, proc: :enter_first).value
  end

  # LI r0,7, YIELD, HALT r0 under finite schedules.
  def test_yield
    m = model("yield")
    assert_equal [], calls(m, :yield, "none")
    assert_equal [[0, 0]], final(m, :yield, "none")
    assert_equal [[:out_of_fuel, 0, 1, 0]], calls(m, :yield, "zero")
    assert_equal [[:out_of_fuel, 0, 1, 1]], calls(m, :yield, "one")
    assert_equal [[:yielded, 14, 0, 2]], calls(m, :yield, "sixteen")
    assert_equal [[:yielded, 14, 0, 2], [:out_of_fuel, 0, 1, 2]], calls(m, :yield, "sixteen_zero")
    assert_equal [[:yielded, 14, 0, 2], [:halted, 15, 0, 3]], calls(m, :yield, "sixteens")
    assert_equal [[:yielded, 94, 0, 2]], calls(m, :yield, "whole")
    assert_equal [[0, 0, :ready], [1, 4, :ready], [2, 5, :ready], [3, 5, :halted]], points(m, :yield)
  end

  # Each reversal gives its low n bytes in reverse order and zeros above
  # them: REV by 2, 3 and 4 of ABCD1234, REV64 by 8 and 5 of 9ABC5678ABCD1234.
  def test_reversal
    m = model("reversal")
    assert_equal [15, 46, :halted], ending(m, :reversal)
    assert_equal [0x3412, 0x3412CD, 0x3412CDAB, 0x7856BC9A, 0x3412CDAB, 0x12CDAB78, 0x34],
                 (0..6).map { m.fetch(:slot, proc: :reversal, spent: 14, slot: _1).value }
  end

  # A fault is paid for and ends the process at the instruction, with the
  # slots as they were.
  def test_zero_view
    m = model("zero_view")
    assert_equal [[:out_of_fuel, 1, 2, 0], [:faulted, 0, 0, 2]], calls(m, :zero_view, "one_two")
    assert_equal [[0, 0, :ready], [2, 0, :faulted]], points(m, :zero_view)
    assert_equal [[0, 0, 0, 0], [0, 0, 0, 0]], [0, 2].map { slots(m, :zero_view, _1) }
    assert_equal :bounds, m.fetch(:fault_name, proc: :zero_view).fault
  end

  def test_leave_unopened
    m = model("leave_unopened")
    assert_equal [[0, 0, :ready], [2, 0, :faulted]], points(m, :leave_unopened)
    assert_equal :region_limit, m.fetch(:fault_name, proc: :leave_unopened).fault
    assert_equal [[:out_of_fuel, 1, 2, 0]], calls(m, :leave_unopened, "one")
    assert_equal [[:faulted, 94, 0, 2]], calls(m, :leave_unopened, "whole")
  end

  def test_regions_and_marks
    m = model("regions")
    state = ->(sp) { m.rows(:region, proc: :regions, spent: sp).map { [_1.depth, _1.ceiling] } }
    assert_equal [[[0, 262_144]], [[1, 70_000]], [[2, 16]], [[3, 16]], [[2, 16]], [[1, 70_000]], [[0, 262_144]], [[0, 262_144]]],
                 [0, 4, 7, 10, 12, 14, 16, 17].map { state.(_1) }
    marks = ->(sp) { m.rows(:mark, proc: :regions, spent: sp).sort_by(&:level).map { [_1.level, _1.ceiling] } }
    assert_equal [[1, 262_144], [2, 70_000], [3, 16]], marks.(10)
    assert_equal [[1, 262_144]], marks.(14)
    assert_equal [], marks.(16)
    assert_equal [17, 25, :halted], ending(m, :regions)
    assert_equal 128, m.fetch(:halt_value, proc: :regions).value
  end

  # The seventeenth ENTER finds every mark in use; with sixteen it halts.
  def test_region_marks_full
    m = model("region_marks_full")
    assert_equal [34, 32, :faulted], ending(m, :full)
    assert_equal :region_limit, m.fetch(:fault_name, proc: :full).fault
    assert_equal [[16, 0]], [32, 34].flat_map { |sp| m.rows(:region, proc: :full, spent: sp).map { [_1.depth, _1.ceiling] } }.uniq
    assert_equal [16, 16], [32, 34].map { m.rows(:mark, proc: :full, spent: _1).count }
    sixteen = recode(cut(db("region_marks_full"), :full, 34), :full, 32, "07 00").check!
    assert_equal [33, 32, :halted], ending(sixteen, :full)
    assert_equal 0, sixteen.fetch(:halt_value, proc: :full).value
  end

  # ENTER reads its limit from slot A, which must lie in the frame.
  def test_enter_limit_slot_in_frame
    assert_refused(sample(:enter_r1), :enter_first, [[0, 1, 0, :slot_out_of_frame]], [0, 0, :slot_out_of_frame])
  end

  # One program, three processes: each names a byte string constant of the
  # program by its header's image reference, or a word that names none. The
  # 64-bit window at bit 4 reads nine bytes, and overruns the string of four
  # though more constant words follow it.
  def test_window_owner_names_a_constant
    m = model("window")
    assert_equal [[0, 5], [5, 3]], m.rows(:string_words).map { [_1.at, _1.words] }.sort
    assert_equal [11, 30, :halted], ending(m, :window)
    assert_equal 0x55, m.fetch(:halt_value, proc: :window).value
    assert_equal [0x56677889, 0x12233445], [4, 5].map { m.fetch(:slot, proc: :window, spent: 11, slot: _1).value }
    assert_equal [9, 54, :faulted], ending(m, :window_other)
    assert_equal [0x01, 0x04], [0, 3].map { m.fetch(:slot, proc: :window_other, spent: 9, slot: _1).value }
    assert_equal [0, 0], [4, 5].map { m.fetch(:slot, proc: :window_other, spent: 9, slot: _1).value }
    assert_equal [5, 76, :faulted], ending(m, :window_none)
    %i[window_other window_none].each { assert_equal :bounds, m.fetch(:fault_name, proc: _1).fault }
  end

  # Edits of window, each asserting its end: the halt value is slot 0 plus
  # slot 3, or the step that faults with Bounds and its spent fuel.
  def test_window_edits
    edit = ->(*pairs) { pairs.each_slice(2).reduce(db("window")) { |d, (at, bytes)| recode(d, :window, at, bytes) }.check! }
    halts = lambda do |value, *pairs|
      e = edit.(*pairs)
      assert_equal [[11, 30, :halted], value], [ending(e, :window), e.fetch(:halt_value, proc: :window).value], pairs.inspect
      e
    end
    faults = lambda do |spent, pc, *pairs|
      e = edit.(*pairs)
      assert_equal [[spent, pc, :faulted], :bounds], [ending(e, :window), e.fetch(:fault_name, proc: :window).fault], pairs.inspect
      e
    end
    halts.(0x45, 12, "40 00 01 C0 00")               # one bit, bit 3 of 11
    halts.(0x11223388, 12, "40 00 01 1F 00")         # 32 bits from bit 0
    halts.(0xAA, 8, "01 02 01 00")                   # offset 1: 22 and 88
    whole = halts.(0x55, 22, "40 04 01 3F 02")       # 64 bits from bit 8: ends at the last bit
    assert_equal [0x66778899, 0x22334455], [4, 5].map { whole.fetch(:slot, proc: :window, spent: 11, slot: _1).value }
    over = faults.(9, 22, 22, "40 04 01 7F 02")      # 64 bits from bit 9: one bit past the end
    assert_equal [0, 0], [4, 5].map { over.fetch(:slot, proc: :window, spent: 9, slot: _1).value }
    faults.(5, 12, 0, "01 01 08 00")                 # word 2, a payload word, names nothing
    faults.(5, 12, 4, "C6 01 00 00")                 # the null owner word
    faults.(5, 12, 4, "C6 01 00 00", 0, "01 01 04 00")  # the word 4, outside the image, names nothing
    faults.(5, 12, 8, "C6 02 FF FF")                 # offset FFFF0000, negative as an int
    halts.(0x12233456, 22, "40 02 01 3F 01")         # LDW r2,r1,64,4: A is B + 1
  end

  def test_wide_frame_run
    m = model("wide_frame")
    assert_equal [5, 15, :halted], ending(m, :wide_frame)
    assert_equal 5, m.fetch(:halt_value, proc: :wide_frame).value
    assert_equal 256, m.rows(:slot, proc: :wide_frame, spent: 5).count
    assert_equal [5, 5, 5], [16, 200, 255].map { m.fetch(:slot, proc: :wide_frame, spent: 5, slot: _1).value }
  end

  # One process from each function. The one from function 1 never ends.
  def test_two_processes
    m = model("two")
    assert_equal [2, 4, :halted], ending(m, :two)
    assert_equal 9, m.fetch(:halt_value, proc: :two).value
    loop_points = points(m, :two_1)
    assert_equal (0..96).to_a, loop_points.map(&:first)
    assert_equal (0..96).map { [_1.even? ? 6 : 9, :ready] }, loop_points.map { _1.drop(1) }
    assert_equal [[0, 0]], (0..96).map { slots(m, :two_1, _1) }.uniq
    assert_equal [[:out_of_fuel, 0, 1, 96]], calls(m, :two_1, "whole")
    assert_equal [], m.rows(:halts, proc: :two_1).to_a
  end

  # JMP +3, JMP +0: every call runs one JMP and is out of fuel, and from 1
  # fuel on every point is ready at PC 3 with the same slots.
  def test_jump_to_itself
    m = model("jump_forward_after_jmp")
    assert_equal (1..64).map { [:out_of_fuel, 0, 1, _1] }, calls(m, :jmps, "u1")
    assert_equal [[3, :ready]], points(m, :jmps).drop(1).map { _1.drop(1) }.uniq
    assert_equal [[0]], (0..64).map { slots(m, :jmps, _1) }.uniq
    assert_equal [[:out_of_fuel, 0, 1, 0]], calls(m, :jmps, "zero")
    assert_equal [[:out_of_fuel, 0, 1, 96]], calls(m, :jmps, "whole")
  end

  # ---- broken variants: each declaration and constraint of the run fires ------

  # The unread destination of G1R finding M3: no slot 0 after the MOV.
  def test_variant_lost_destination
    rules = without_rule("ex_write(proc: x, spent: sp, slot: a, value: v) if\n  ex(proc: x, spent: sp, mnemonic: \"MOV\"")
    assert_equal [[:missing, :stack_word, { proc: :x, spent: 2, index: 0 }], [:missing, :stack_word, { proc: :x, spent: 3, index: 0 }],
                  [:missing, :slot, { proc: :x, spent: 2, slot: 0 }], [:missing, :slot, { proc: :x, spent: 3, slot: 0 }]],
                 findings(rules.database(text: one(:mov, 1, ["01 01 07 00", "02 00 01", "07 01"])))
  end

  def test_variant_fuel_kept_between_calls
    rules = patched("at(proc: x, sched: s, index: d, spent: sp, left: z) if\n  call(proc: x, sched: s, index: c, spent: sp), d = c + 1," =>
                    "at(proc: x, sched: s, index: d, spent: sp, left: z + e) if\n  call(proc: x, sched: s, index: c, spent: sp, left: e), d = c + 1,")
    assert_equal [%i[violation spent_is_not_fuel_paid]], kinds(rules.database(text: one(:p, 0, ENTER_FIRST)))
  end

  # ENTER is paid with one fuel less than its cost; every fuel left stays
  # within its quantum.
  def test_variant_step_paid_with_less_than_its_cost
    rules = patched("  at(proc: x, sched: s, index: c, spent: sp, left: l),\n  step(proc: x, spent: sp, cost: k), k <= l.\n" =>
                    "  at(proc: x, sched: s, index: c, spent: sp, left: l),\n  step(proc: x, spent: sp, mnemonic: name, cost: k), k <= l, name != \"ENTER\".\n" \
                    "paid(proc: x, sched: s, index: c, spent: sp, left: l - k + 1, after: sp + k) if\n" \
                    "  at(proc: x, sched: s, index: c, spent: sp, left: l),\n  step(proc: x, spent: sp, mnemonic: \"ENTER\", cost: k), k <= l.\n")
    assert_equal [%i[violation spent_is_not_fuel_paid]], kinds(rules.database(text: one(:p, 0, ENTER_FIRST)))
  end

  # A call starts one fuel past where the last one stopped: the run stalls
  # at a fuel count with no point.
  def test_variant_call_resumes_too_far
    rules = patched("  call(proc: x, sched: s, index: c, spent: sp), d = c + 1,\n  quantum(sched: s, index: d, size: z)." =>
                    "  call(proc: x, sched: s, index: c, spent: r), sp = r + 1, d = c + 1,\n  quantum(sched: s, index: d, size: z).")
    assert_equal [%i[missing call]], kinds(rules.database(text: one(:p, 0, ["00", "00", "00", "07 00"])))
  end

  # Only a call whose quantum is zero loses its result.
  def test_variant_zero_quantum_without_result
    rules = patched("  step(proc: x, spent: sp, cost: k), k > l." =>
                    "  step(proc: x, spent: sp, cost: k), k > l, quantum(sched: s, index: c, size: z), z > 0.")
    missing = findings(rules.database(text: one(:p, 0, ["01 00 07 00", "08", "07 00"])))
    assert_equal [:missing], missing.map(&:first).uniq
    assert_equal %w[sixteen_zero zero zero_twos_one], missing.map { _1[2][:sched] }.uniq.sort
  end

  # A result whose `ready` disagrees with the run: YIELD's says ended.
  def test_variant_result_contradicts_status
    rules = patched("result(name: :yielded,     ready: 1)." => "result(name: :yielded,     ready: 0).")
    assert_equal [%i[violation result_contradicts_status]],
                 kinds(rules.database(text: one(:p, 0, ["01 00 07 00", "08", "07 00"])))
  end

  # A step runs when it costs one more than what is left: a negative `left`
  # in every relation that carries it, and two results for the call.
  def test_variant_step_runs_short_of_its_cost
    rules = patched("  step(proc: x, spent: sp, cost: k), k <= l.\n" => "  step(proc: x, spent: sp, cost: k), k <= l + 1.\n")
    database = rules.database(text: one(:p, 0, ENTER_FIRST))
    assert_equal [%i[duplicate call], %i[misfit at], %i[misfit call], %i[misfit paid]], kinds(database)
    misfits = database.check.findings.grep(Strata::Misfit)
    assert_equal [[:left, -1]], misfits.map { [_1.column, _1.row.left] }.uniq
  end

  # An immediate before another operand, and a B that writes, are refused by the
  # table's constraints.
  def test_immediate_not_last_and_b_written
    rules = patched('mnemonic: "SHR",   trailing: :none, a: :update, b: :immediate' =>
                    'mnemonic: "SHR",   trailing: :none, a: :immediate, b: :immediate')
    assert_equal [[:violation, :immediate_not_last, { n: 14, r: :immediate, rb: :immediate }]], findings(rules.database)
    rules = patched('mnemonic: "MOV",   trailing: :none, a: :write, b: :read' =>
                    'mnemonic: "MOV",   trailing: :none, a: :write, b: :update')
    assert_equal [[:violation, :b_written, { n: 2, r: :update, w: 1 }]], findings(rules.database)
  end

  # LDW marked as an opcode that cannot fault: a step that faults also
  # commits, two outcomes at one point.
  def test_variant_ldw_without_faults
    rules = patched('a: :window_out, b: :base, low: 0, high: 0, flow: :seq, faults: 1,' =>
                    'a: :window_out, b: :base, low: 0, high: 0, flow: :seq, faults: 0,')
    assert_includes kinds(rules.database(text: File.read(File.join(DIR, "cases/zero_view.dl")))), %i[duplicate outcome]
  end

  def test_variant_leave_unopened_also_commits
    rules = patched("  region(proc: x, spent: sp, depth: d), d > 0." => "  region(proc: x, spent: sp, depth: d), d >= 0.")
    assert_equal [%i[duplicate outcome], %i[duplicate point]], kinds(rules.database(text: one(:p, 0, LEAVE_UNOPENED)))
  end

  # A JNZ on a zero slot is also taken: two points at one fuel count, and
  # what follows from them in the same recursion.
  def test_variant_jnz_on_zero_also_taken
    rules = patched("jumps_if: :differs, a_signed: s, b_signed: t), s != t." =>
                    "jumps_if: :differs, a_signed: s, b_signed: t), s >= t.")
    assert_equal [%i[duplicate branch_taken], %i[duplicate ex], %i[duplicate point], %i[duplicate step]],
                 kinds(rules.database(text: one(:p, 0, ["05 00 05 00", "00", "07 00"])))
  end

  # A taken JNZ lands one byte too far, inside LI r0,7.
  def test_variant_branch_lands_too_far
    rules = patched("ex_next(proc: x, spent: sp, pc: pc + imm) if\n  ex(proc: x, spent: sp, pc: pc, imm: imm), branch_taken" =>
                    "ex_next(proc: x, spent: sp, pc: pc + imm + 1) if\n  ex(proc: x, spent: sp, pc: pc, imm: imm), branch_taken")
    assert_equal [[:missing, :step, { proc: :x, spent: 2 }]],
                 findings(rules.database(text: one(:p, 0, ["01 00 01 00", "05 00 04 00", "01 00 07 00", "07 00"])))
  end

  def test_variant_region_after_leave_lost
    rules = without_rule("region(proc: x, spent: sp + k, depth: d - 1, ceiling: ce) if")
    assert_equal [[:missing, :region, { proc: :x, spent: 4 }], [:missing, :region, { proc: :x, spent: 5 }]],
                 findings(rules.database(text: one(:p, 0, ENTER_FIRST)))
  end

  # The mark at level 1 is not kept across the NOP.
  def test_variant_mark_not_kept
    rules = patched("  q = sp + k, live(proc: x, spent: q, level: lv)." => "  q = sp + k, live(proc: x, spent: q, level: lv), lv > 1.")
    assert_equal [[:missing, :region, { proc: :x, spent: 5 }], [:missing, :region, { proc: :x, spent: 6 }],
                  [:missing, :mark, { proc: :x, spent: 3, level: 1 }]],
                 findings(rules.database(text: one(:p, 0, ["09 00", "00", "0A", "07 00"])))
  end

  def test_variant_halt_value_lost
    rules = without_rule("halt_value(proc: x, value: v) if")
    assert_equal [[:missing, :halt_value, { proc: :x }]], findings(rules.database(text: one(:p, 0, ENTER_FIRST)))
  end

  def test_variant_fault_name_lost
    rules = without_rule("fault_name(proc: x, fault: f) if")
    assert_equal [[:missing, :fault_name, { proc: :x }]], findings(rules.database(text: one(:p, 0, LEAVE_UNOPENED)))
  end

  # The words of the point after a paid fault are not carried.
  def test_variant_slots_after_fault_lost
    rules = without_rule("# A faulting step writes no word.\nstack_word(")
    assert_equal [[:missing, :stack_word, { proc: :x, spent: 2, index: 0 }], [:missing, :slot, { proc: :x, spent: 2, slot: 0 }]],
                 findings(rules.database(text: one(:p, 0, LEAVE_UNOPENED)))
  end

  def test_variant_final_of_the_empty_schedule_lost
    rules = without_rule("final(proc: x, sched: s, calls: 0, spent: 0) if")
    assert_equal [[:missing, :final, { proc: :x, sched: "none" }]], findings(rules.database(text: one(:p, 0, ENTER_FIRST)))
  end

  # ---- malformed cases are findings, and have no model --------------------------

  def test_malformed_inputs
    base = db.with(text: one(:p, 0, ENTER_FIRST))
    { "byte_string(prog: :p, at: 0) { string_byte(index: 0, value: 1). string_byte(index: 2, value: 3). }" =>
        [[:violation, :byte_gap, { p: :p, a: 0, i: 2, j: 1 }]],
      "byte_string(prog: :p, at: 0) { string_byte(index: 0, value: 1). } byte_string(prog: :p, at: 4)." =>
        [[:violation, :string_not_packed, { p: :p, a: 4 }]],
      "string_byte(prog: :p, at: 0, index: 0, value: 1)." => [[:dangling, { prog: :p, at: 0, index: 0, value: 1 }, :prog, :at]],
      %(sched(name: "same") { quantum(index: 1, size: 1). quantum(index: 1, size: 2). }) =>
        [[:duplicate, :quantum, { sched: "same", index: 1 }]],
      %(sched(name: "many") { #{(1..65).map { "quantum(index: #{_1}, size: 0)." }.join(' ')} }) =>
        [[:violation, :schedule_above_call_bound, { s: "many", n: 65, m: 64 }]],
      %(sched(name: "long") { quantum(index: 1, size: 96). quantum(index: 2, size: 1). }) =>
        [[:violation, :schedule_above_fuel_bound, { s: "long", t: 97, m: 96 }]],
      # The call after the gap has no call before it to start from.
      %(sched(name: "gap") { quantum(index: 1, size: 1). quantum(index: 3, size: 1). }) =>
        [[:violation, :quantum_gap, { s: "gap", i: 3, j: 2 }], [:missing, :call, { proc: :x, sched: "gap", index: 3 }]],
      # A process whose entry is not a function is refused by a class rule,
      # not a finding; argument words with a gap are a finding (two of them
      # exceed the one-slot frame, so the process does not run).
      "argument(proc: :x, index: 1, value: 5). argument(proc: :x, index: 2, value: 6)." =>
        [[:violation, :argument_gap, { x: :x, i: 1, j: 0 }]] }.each do |text, expected|
      assert_equal expected, findings(base.with(text: text)), text
    end
  end
end
