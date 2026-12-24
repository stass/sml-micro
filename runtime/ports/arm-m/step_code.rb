# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# What clang makes of the interpreter's fuel payment and of the switch loop's
# way to the next step, read from the code of a runtime archive for a core
# with Thumb-2.  The source asks for these forms and nothing in C promises
# them, and a build that has lost one gives the same answers, only slower:
#
#   payment   a step pays in two instructions, a subtraction from the window
#             that sets the flags and a branch on its borrow, or an IT block that
#             holds the rest of the step, with the window in a register and not
#             loaded from the stack for it.  There is at least one payment for
#             each opcode and, under the tail-call strategy, one in each step
#             function.
#   compared  steps do not compare the window with a price and subtract the
#             same price after it.  A few places compare and subtract another
#             value in the same way, so as many as one for ten opcodes pass.
#   dispatch  under the switch strategy the next opcode, the first byte of its
#             instruction, is loaded in the straight run of code that ends in
#             the jump through the table, with no jump out of or into the code
#             between the two and nothing read from the stack or written there:
#             what every step needs stays in registers.  The run starts at the
#             first place that a jump lands on, since what lies above it is one
#             step's own end, or the function's entry.  A port asks for it
#             with SMLM_STRAIGHT_DISPATCH.
#   one set   under the tail-call strategy there is one step function for each
#             opcode and no other.
#   priced    no step calls a function for its row of the opcode table or for
#             the price that the row gives: both are constants of a step.
#   size      a common step executes as many machine instructions as the port
#             states for it, one more or fewer allowed for the compiler's
#             version.  The count is of the shortest way through the code from
#             the step's first instruction to the jump to the next step, that
#             jump included, that calls no function and does what the step is
#             for: it writes a slot, or a branch reads its delta.  A draw, a
#             fault and a cold leg do neither or take longer.  A smaller count
#             fails too: the port states the new one, or the step could grow
#             back unseen.
#   own end   under the goto strategy, where the port asks for it with
#             SMLM_OWN_ENDS, the way of each step whose size it states, a
#             branch's when it is taken, runs to a jump to the next step that no
#             other step's way ends in, with no jump always taken on it: the shorter code of a loop that holds the common
#             steps alone, which clang gives up when it joins the ends of steps.
#             One more jump is within what a size allows, so the size does not
#             show it.
#
# CTest runs this file with OBJDUMP, SMLM_RUNTIME, the archive, SMLM_STRATEGY,
# its dispatch strategy, SMLM_ISA_HEADER, the generated opcodes,
# SMLM_STRAIGHT_DISPATCH, 1 or 0, and SMLM_STEP_SIZES, the steps whose size the
# port states, as "MOV=11 JNZ=14", or nothing, and SMLM_OWN_ENDS, 1 or 0.
require "minitest/autorun"
require "open3"

module StepCode
  Instruction = Data.define(:at, :name, :operands)

  LINE = /\A\s*(\h+):\s+(\S+)\s*(.*?)\s*(?:@.*)?\z/
  # A line of data between instructions, which objdump writes as words.
  WORD = /\A\s*(\h+):.*\s\.word\s+0x(\h{8})\z/
  # The highest price of a step.
  MAXSTEP = Integer(File.read(ENV.fetch("SMLM_ISA_HEADER"))[/^#define\s+SMLM_ISA_MAXSTEP\s+(\d+)$/, 1])
  # How far after a subtraction or a comparison its branch is looked for: the
  # scheduler puts a few instructions of the step between.
  NEAR = 4
  # What sets the flags anew, and any other branch.
  FLAGS = /\A(?:cmp|cmn|tst|teq|it|cb|b(?!lx?\z|ic|fc|fi)|adds|subs|rsbs|ands|orrs|eors|bics|lsls|lsrs|asrs|movs|mvns|muls|adcs|sbcs)/
  # Where a run of code ends: a jump that is always taken (leaves?).
  JUMP = /\A(?:b|b\.w|bx|tb[bh])\z/
  CALL = /\Ablx?\z/
  # Where the load of an opcode finds it: at a register, or at one that the load
  # moves on to the next instruction.
  OPCODE = /\[\w+(?:\]|, #\w+\]!)\z/
  CONDITION = "(?:eq|ne|hs|lo|mi|pl|vs|vc|hi|ls|ge|lt|gt|le)"
  # The jump to the next step, through a table or a register that holds what a
  # table gave.
  TO_NEXT = /\A(?:tbh |bx#{CONDITION}? (?!lr)|(?:mov|ldr)#{CONDITION}? pc, (?!\[sp))/
  # What a step is for: a slot written, or for a taken branch its delta read.
  WRITES_SLOT = /\Astr#{CONDITION}? \w+, \[\w+, \w+, lsl #(?:0x)?2\]\z/
  READS_DELTA = /\Aldrsh#{CONDITION}? /
  # Past what no way goes on: a jump to the next step, a call, a return or a
  # trap.
  NO_WAY = /\A(?:(?:tbh|blx?|bx|udf) |(?:mov|ldr) pc,|(?:pop|ldm(?:ia|db)?) .*\bpc\b)/
  # What writes no register that its operands name first.
  NO_RESULT = /\A(?:str|stm|push|vstr|cmp|cmn|tst|teq|cb|it|b(?!ic|fc|fi)|tb)/

  # The text of each function or table of a disassembly, by name.
  def self.bodies(text) = text.split(/^\h+ <([^>+]+)>:$/).drop(1).each_slice(2).to_h

  # The functions of a disassembly, by name.
  def self.functions(text) = bodies(text).transform_values { instructions(_1) }

  def self.instructions(body)
    body.lines(chomp: true).filter_map { _1.match(LINE)&.captures }.map { |at, name, operands| Instruction.new(at.hex, name, operands) }
  end

  # The shortest way from the instruction at entry to the jump to the next step,
  # that jump included, through an instruction that purpose matches, or nil when
  # each such way calls a function, returns or leaves the code.
  def self.way(code, entry, purpose)
    index = code.each_with_index.to_h { |instruction, i| [instruction.at, i] }
    ways = [[[index.fetch(entry)], false]]
    seen = Set[[index.fetch(entry), false]]
    until ways.empty?
      ways = ways.map { |way, served| [way, served || written(code[way.last]).match?(purpose)] }
      done = ways.find { |way, served| served && written(code[way.last]).match?(TO_NEXT) }
      return done.first.map { code[_1] } if done
      ways = ways.flat_map { |way, served| after(code, index, way.last).map { [way + [_1], served] } }
                 .select { |way, served| seen.add?([way.last, served]) }
    end
  end

  # The names among ways, by step, that end where another ends or jump on their
  # way.
  def self.joined(ways, names = ways.keys)
    ends = ways.transform_values { _1.last.at }
    shared = ends.values.tally
    names.select { |name| shared[ends[name]] > 1 || ways[name].any? { |i| written(i).start_with?("b ") } }
  end

  # Whether control always leaves the run of code at instruction: a computed
  # goto is a move to the PC, and what follows it is another step.
  def self.leaves?(instruction)
    instruction.name.match?(JUMP) || (instruction.name.start_with?("mov") && instruction.operands.start_with?("pc,"))
  end

  # An instruction as text, with no mark of its width.
  def self.written(instruction) = "#{instruction.name.sub(/\.[nw]\z/, '')} #{instruction.operands}"

  # The places in code where control goes after the instruction at place i.
  def self.after(code, index, i)
    text = written(code[i])
    return [] if text.match?(NO_WAY)
    return [i + 1].select { _1 < code.size } unless text.match?(/\A(?:b#{CONDITION}?|cbn?z) /)
    target = index[text[/\b0x(\h+)(?: <|\z)/, 1].hex]
    [target, (i + 1 unless text.start_with?("b "))].compact
  end

  # The entry of each step in the switch loop, by opcode byte: its jump goes
  # through the table of halfwords after it, each half the distance from there.
  def self.switch_entries(body)
    base = instructions(body).find { _1.name == "tbh" }.at + 4
    words = body.lines(chomp: true).filter_map { _1.match(WORD)&.captures&.map(&:hex) }
    table = words.drop_while { |at, _| at < base }.each_with_index.take_while { |(at, _), i| at == base + (4 * i) }
    table.flat_map { |(_, word), _| [word & 0xffff, word >> 16] }.map { base + (2 * _1) }
  end

  # The entry of each step in the code of the goto strategy, by opcode byte: its
  # table is of addresses, which objdump writes as the halfwords of Thumb code.
  def self.goto_entries(body)
    halves = body.lines.flat_map { _1[/\A\s*\h+: ((?:\h{4} )+)/, 1].to_s.split }
    halves.map(&:hex).each_slice(2).map { |low, high| ((high << 16) | low) & ~1 }
  end

  # The payments in code: each subtraction that sets the flags, whose flags
  # the next instruction to touch them reads as a borrow, from a register that
  # was not loaded from the stack in the same run of code.
  def self.payments(code)
    code.each_index.count { |at| payment?(code, at) }
  end

  def self.payment?(code, at)
    return false unless code[at].name.match?(/\Asubs(?:\.w)?\z/)
    reader = (at + 1..at + NEAR).find { code[_1]&.name&.match?(FLAGS) }
    return false unless reader && (code[reader].name.match?(/\Ab(?:lo|hs)(?:\.w)?\z/) || rest_of_step?(code[reader..]))
    !from_stack?(code, at, minuend(code[at]))
  end

  # Whether code starts with IT blocks on no borrow that hold the rest of a
  # short step, up to its jump to the next.  A block that only selects a value,
  # as that of a subtraction that stops at zero, goes on below it.
  def self.rest_of_step?(code)
    block = code.take_while { _1.name.match?(/hs(?:\.[nw])?\z/) || (_1.name.start_with?("it") && _1.operands == "hs") }
    block.any? && block.first.name.start_with?("it") && block.any? { written(_1).match?(TO_NEXT) }
  end

  # The register that a subtraction subtracts from.
  def self.minuend(subtraction)
    registers = subtraction.operands.split(", ")
    registers.size == 3 ? registers[1] : registers[0]
  end

  # Whether what register holds at code[at] was loaded from the stack in the
  # run of code that leads there.
  def self.from_stack?(code, at, register)
    writer = code[0...at].reverse.take_while { !leaves?(_1) }.find { writes?(_1, register) }
    !writer.nil? && writer.name.start_with?("ldr") && writer.operands.include?("[sp")
  end

  def self.writes?(instruction, register)
    return false if instruction.name.match?(NO_RESULT)
    results = instruction.operands.split(", ")
    results.first(instruction.name.start_with?("ldrd") ? 2 : 1).include?(register)
  end

  # The comparisons of a register with a price that a branch follows and then,
  # in the same run of code, the subtraction of that price from it.
  def self.compared(code)
    code.each_index.count do |at|
      next false unless (price = price_compared(code[at]))
      register, amount = price
      rest = code[at + 1..].take_while { !leaves?(_1) }.first(2 * NEAR)
      taken = rest.index { _1.name.match?(/\Asubs?(?:\.w)?\z/) && minuend(_1) == register && _1.operands.end_with?(", ##{amount}") }
      taken && rest[0...taken].any? { _1.name.match?(/\Ab(?:lo|hs|eq|ne)(?:\.w)?\z/) } || (taken && code[at].name == "cbz")
    end
  end

  # The register and the price of a comparison: a window that is compared with
  # zero does not hold a price of one.  An amount above the highest price is
  # none: a draw compares and subtracts so what a call has left.
  def self.price_compared(instruction)
    register, amount = instruction.operands.split(", ")
    return [register, "0x1"] if instruction.name == "cbz" || (instruction.name.start_with?("cmp") && amount == "#0x0")
    return unless instruction.name.start_with?("cmp") && amount&.start_with?("#")
    [register, amount.delete_prefix("#")] if amount.delete_prefix("#").hex <= MAXSTEP
  end

  # Whether a jump through a table stands at the end of a run of code that
  # loads the byte of the opcode, the first of its instruction, so at a place
  # that a register holds or is moved to by the load, and no such run reads the
  # stack or writes it.  A run reaches up to a jump or a call, or only to the
  # highest place below it that a jump lands on, the end that several steps
  # share.  What a step reloads after its own call is its own work.
  def self.straight_dispatch?(code)
    landings = code.filter_map { _1.operands[/\b0x(\h+)/, 1]&.hex if _1.name.match?(/\A(?:cb|b(?!lx?\z|x\z|ic|fc|fi))/) }
    runs = code.each_index.select { code[_1].name == "tbh" }
               .map { |jump| code[0...jump].reverse.take_while { !leaves?(_1) && !_1.name.match?(CALL) } }
               .map { |run| run.first((run.rindex { landings.include?(_1.at) } || run.size) + 1) }
               .select { |run| run.any? { _1.name.start_with?("ldrb") && _1.operands.match?(OPCODE) } }
    below = runs.flat_map { |run| run.take_while { !(_1.name.start_with?("ldrb") && _1.operands.match?(OPCODE)) } }
    runs.any? && below.none? { landings.include?(_1.at) } && runs.flatten.none? { _1.name.match?(/\A(?:ldr|str)/) && _1.operands.include?("[sp") }
  end
end

class TestStepCode < Minitest::Test
  # The functions of a row and of its price.
  ROW = /<smlm_(?:isa_opcode_lookup|price\w*|pricing|row_cost)>/
  STRATEGY = ENV.fetch("SMLM_STRATEGY")
  # The strategy's functions: the loop and the steps outside it, or a function
  # for each step.
  NAMES = { "switch" => /\Aswitch_(?:call|outside)\z/, "goto" => /\A(?:goto_call|switch_outside)\z/, "tail" => /\Atail_step_/ }.freeze

  # The machine instructions of a step that the port states.
  SIZES = ENV.fetch("SMLM_STEP_SIZES").split.to_h { |size| size.split("=").then { |name, count| [name, Integer(count)] } }
  OWN_ENDS = ENV.fetch("SMLM_OWN_ENDS") == "1"
  # How far a count may be from the one stated.
  ALLOWANCE = 1

  def disassembly(*options)
    text, errors, status = Open3.capture3(ENV.fetch("OBJDUMP"), *options, ENV.fetch("SMLM_RUNTIME"))
    assert status.success?, "objdump of #{ENV.fetch('SMLM_RUNTIME')} failed: #{errors}"
    StepCode.bodies(text)
  end

  def bodies = @bodies ||= disassembly("-d", "--no-show-raw-insn").select { |name, _| name.match?(NAMES.fetch(STRATEGY)) }
  def code = bodies.transform_values { StepCode.instructions(_1) }
  def numbers = File.read(ENV.fetch("SMLM_ISA_HEADER")).scan(/^\s*SMLM_ISA_OPCODE_(\w+) = (0x\h+),/).to_h { |name, byte| [name, Integer(byte)] }
  def opcodes = numbers.size

  # The code that holds the step of the opcode of that name, and its entry.
  def step(name)
    case STRATEGY
    when "tail" then code.fetch("tail_step_#{name.downcase}").then { [_1, _1.first.at] }
    when "goto" then [code.fetch("goto_call"), StepCode.goto_entries(goto_table).fetch(numbers.fetch(name))]
    when "switch" then [code.fetch("switch_call"), StepCode.switch_entries(bodies.fetch("switch_call")).fetch(numbers.fetch(name))]
    end
  end

  def goto_table = disassembly("-D", "--disassemble-symbols=goto_call.steps").fetch("goto_call.steps")

  def test_a_common_step_has_the_size_that_the_port_states
    skip "the port states none" if SIZES.empty?
    wrong = SIZES.filter_map do |name, stated|
      size = way(name)&.size
      "#{name} takes #{size || 'no way that calls nothing and does its work'}, stated #{stated}" unless size && (size - stated).abs <= ALLOWANCE
    end
    assert_empty wrong, "machine instructions of a step under the #{STRATEGY} strategy"
  end

  def test_a_common_step_ends_in_a_jump_of_its_own
    skip "the port does not ask for it" unless STRATEGY == "goto" && OWN_ENDS
    assert_empty StepCode.joined(numbers.keys.to_h { [_1, way(_1)] }.compact, SIZES.keys),
      "steps of the goto loop that share their end or jump to it: see SMLM_LOOP_IN_RAM and which steps the loop holds"
  end

  def test_every_step_pays_in_two_instructions
    found = code.values.sum { StepCode.payments(_1) }
    assert_operator found, :>=, opcodes,
      "the #{STRATEGY} strategy has #{found} payments of a subtraction and a branch or a block on its borrow, with the window " \
      "in a register, for #{opcodes} opcodes: see smlm_fuel_window_pay() and what may hold the hot state's address"
    return unless STRATEGY == "tail"
    assert_empty code.select { |_, step| StepCode.payments(step).zero? }.keys, "step functions with no such payment"
  end

  def test_an_opcode_has_one_step_function
    assert_equal opcodes, code.size, "step functions of the tail-call strategy" if STRATEGY == "tail"
  end

  def test_steps_do_not_compare_before_they_subtract
    found = code.values.sum { StepCode.compared(_1) }
    assert_operator found, :<=, opcodes / 10,
      "the #{STRATEGY} strategy compares a register with a value and then subtracts it at #{found} places"
  end

  def test_a_step_of_the_switch_loop_is_one_jump_from_the_table
    skip "the port does not ask for it" unless STRATEGY == "switch" && ENV.fetch("SMLM_STRAIGHT_DISPATCH") == "1"
    assert StepCode.straight_dispatch?(code.fetch("switch_call")),
      "the switch loop jumps between loading the next opcode and the jump through the table, or uses the stack there: " \
      "see SMLM_SWITCH_OPTIONS and which steps the loop holds (loop_step)"
  end

  def test_no_step_calls_for_its_row_or_price
    assert_empty code.select { |_, step| calls_for_row?(step) }.keys, "functions of steps that look up a row at run time"
  end

  def test_a_call_for_a_price_is_found
    assert calls_for_row?(sample("mov\tr0, r4\nbl\t0x4c8 <smlm_price>\nsubs\tr6, r6, r0"))
    refute calls_for_row?(sample("bl\t0x4c8 <smlm_code_element_words>\nadds\tr0, #0x2"))
  end

  # The forms that the check must refuse.
  LOST = {
    "a comparison before the subtraction" => "cmp\tr6, #0x2\nblo\t0x10\nsubs\tr6, #0x2\nstr\tr1, [r2]\nb\t0x20",
    "a window on the stack" => "ldr\tr5, [sp, #0x14]\ncmp\tr4, #0xff\nldrb.w\tr4, [r1, r3, lsl #1]\nbeq\t0x40\n" \
                               "lsr.w\tr12, r4, #0x4\nmov\tlr, r3\nand\tr4, r4, #0xf\nsubs\tr5, #0x1\nblo\t0x10",
    "a window loaded with another word" => "ldrd\tr5, r6, [sp, #20]\nsubs\tr6, #0x1\nblo\t0x10",
    "a borrow of another subtraction" => "subs\tr6, #0x1\ncmp\tr1, r2\nblo\t0x10",
    "a block that does not read the borrow" => "subs\tr6, #0x1\nitt\teq\naddeq\tr1, #0x1\nbxeq\tr0",
    "a block after a window on the stack" => "ldr\tr0, [sp, #0x20]\nsubs\tr5, r0, #0x1\nitt\ths\naddhs\tr6, #0x1\nbxhs\tr0",
    "a subtraction that stops at zero" => "subs\tr5, #0x1\nit\tlo\nmovlo\tr5, #0x0\nmov\tpc, r0",
    "a value kept unless it borrows" => "subs\tr0, r1, r2\nit\ths\nmovhs\tr3, r0\nmov\tpc, r0",
    "one of two values" => "subs\tr0, r1, r2\nite\ths\nmovhs\tr3, r0\nmovlo\tr3, #0x0\nmov\tpc, r0"
  }.freeze

  def test_a_lost_form_is_no_payment
    LOST.each { |name, body| assert_equal 0, payments_in(body), name }
    assert_equal 1, payments_in("subs.w\tr0, r6, #0x2\nldr\tr1, [sp, #0x4]\nblo.w\t0x10")
    assert_equal 1, payments_in("subs.w\tr11, r11, #0x1\nitt\ths\naddhs\tr6, #0x1\nbxhs\tr0")
    assert_equal 1, payments_in("subs\tr5, #0x1\nitttt\ths\naddhs\tr7, r6, #0x1\nmovhs\tr6, r7\nldrbhs\tr0, [r7]\n" \
                                "ldrhs.w\tr0, [r11, r0, lsl #2]\nit\ths\nmovhs\tpc, r0")
  end

  def test_a_price_compared_and_then_subtracted_is_found
    ["cmp\tr0, #0x2\nblo.w\t0x10\nsubs\tr0, #0x2", "cbz\tr4, 0x10\nldr\tr1, [r2]\nsubs\tr5, r4, #0x1",
     "cmp.w\tr10, #0x0\nbeq.w\t0x10\nsub.w\tr10, r10, #0x1"].each { assert_equal 1, StepCode.compared(sample(_1)), _1 }
    assert_equal 0, StepCode.compared(sample("cmp\tr4, #0x20\nblo\t0x10\nsub.w\tr3, r4, #0x20"))
    assert_equal 0, StepCode.compared(sample("subs.w\tr0, r6, #0x2\nblo.w\t0x10\ncmp\tr1, #0x2\nbeq\t0x20"))
  end

  def test_a_dispatch_behind_a_jump_is_refused
    load = "ldrb\tr1, [r0]\nmov\tr3, r1\n"
    range = "cmp\tr3, #0xff\nbhi.w\t0x10\ntbh\t[pc, r3, lsl #1]"
    assert StepCode.straight_dispatch?(sample(load + range))
    assert StepCode.straight_dispatch?(sample("ldrb\tr3, [r0, #3]!\n#{range}"))
    refute StepCode.straight_dispatch?(sample("ldrb\tr3, [r0, #0x1]\n#{range}"))
    refute StepCode.straight_dispatch?(sample("ldr\tr0, [sp, #0x28]\n#{load}#{range}"))
    refute StepCode.straight_dispatch?(sample("ldr\tr0, [sp, #0x28]\n#{load}#{range}\nb.w\t0x23a\n#{load}#{range}"))
    # The end of one step above the place that the others jump to, the load at
    # address 2; an end that others share, at address 0; and a jump past the load.
    assert StepCode.straight_dispatch?(sample("ldr\tr0, [sp, #0x28]\n#{load}#{range}\nb.w\t0x2"))
    refute StepCode.straight_dispatch?(sample("ldr\tr0, [sp, #0x28]\n#{load}#{range}\nb.w\t0x0"))
    refute StepCode.straight_dispatch?(sample("ldr\tr0, [sp, #0x28]\n#{load}#{range}\nb.w\t0x0\nb.w\t0x2"))
    after_call = "bl\t0x90\nldr\tr0, [sp, #0x28]\n#{load}#{range}\nb.w\t0x"
    assert StepCode.straight_dispatch?(sample("#{after_call}4\nb.w\t0x0"))
    refute StepCode.straight_dispatch?(sample("#{after_call}4\nb.w\t0x2"))
    %w[b.w bne blt.w ble bls blo].each do |jump|
      refute StepCode.straight_dispatch?(sample("#{load}#{range}\n#{jump}\t0x2")), jump
    end
    refute StepCode.straight_dispatch?(sample("#{load}strd\tr1, r2, [sp, #0x28]\n#{range}"))
    refute StepCode.straight_dispatch?(sample("#{range}\n#{load}b.w\t0x23a"))
    refute StepCode.straight_dispatch?(sample("#{load}b.w\t0x23a\n#{range}"))
  end

  def test_the_size_of_a_step_is_its_shortest_way_to_the_next
    write = "str.w\tr1, [r0, r4, lsl #2]\n"
    ["bx\tr3", "mov\tpc, r0", "ldr.w\tpc, [r1, r0, lsl #2]", "tbh\t[pc, r0, lsl #1]"].each do |jump|
      assert_equal 4, size_of("subs\tr2, #0x1\nblo\t0x99 <f+0x99>\n#{write}#{jump}"), jump
      # A shorter way writes no slot, and a longer one has a move.
      assert_equal 5, size_of("beq\t0x5 <f+0x5>\ncbz\tr4, 0x3 <f+0x3>\nmovs\tr1, #0x1\n#{write}nop\n#{jump}"), jump
      assert_nil size_of("#{jump}\n#{write}bx\tr3"), jump
    end
    assert_nil size_of("#{write}bl\t0x0 <g>\nbx\tr3")
    assert_nil size_of("#{write}pop.w\t{r4, pc}\nbx\tr3")
    assert_nil size_of("#{write}b\t0x0 <f>\nbx\tr3")
  end

  def test_a_shared_end_is_found
    own = "str.w\tr1, [r0, r4, lsl #2]\nbx\tr3\n"
    ways = ->(body, *entries) { entries.to_h { |at| [at, StepCode.way(sample(body, apart: 1), at, StepCode::WRITES_SLOT)] } }
    assert_empty StepCode.joined(ways[own + own, 0, 2])
    assert_equal [0, 2], StepCode.joined(ways["str.w\tr1, [r0, r4, lsl #2]\nbvc\t0x3 <f>\n#{own}", 0, 2])
    assert_equal [0], StepCode.joined(ways["str.w\tr1, [r0, r4, lsl #2]\nbvc\t0x3 <f>\n#{own}", 0, 2], [0])
    assert_equal [0], StepCode.joined(ways["str.w\tr1, [r0, r4, lsl #2]\nb.w\t0x3 <f>\nudf\t#0\nbx\tr3", 0])
  end

  private

  # The shortest way through the step of a name that does its work.
  def way(name) = StepCode.way(*step(name), name.start_with?("J") ? StepCode::READS_DELTA : StepCode::WRITES_SLOT)


  # The instructions of a body, each apart addresses after the one before.
  def sample(body, apart: 2) = StepCode.instructions(body.lines.each_with_index.map { |line, i| " #{(apart * i).to_s(16)}: \t#{line}" }.join)
  def size_of(body) = StepCode.way(sample(body, apart: 1), 0, StepCode::WRITES_SLOT)&.size
  def calls_for_row?(code) = code.any? { _1.name.start_with?("bl") && _1.operands.match?(ROW) }
  def payments_in(body) = StepCode.payments(sample(body))
end
