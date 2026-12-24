# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# What clang makes of the interpreter's fuel payment and of the switch loop's
# way to the next step, read from the code of a runtime archive for a core
# with Thumb-2.  The source asks for these forms and nothing in C promises
# them, and a build that has lost one gives the same answers, only slower:
#
#   payment   a step pays in two instructions, a subtraction from the window
#             that sets the flags and a branch on its borrow, with the window
#             in a register and not loaded from the stack for it.  There is
#             at least one payment for each opcode and, under the tail-call
#             strategy, one in each step function.
#   compared  steps do not compare the window with a price and subtract the
#             same price after it.  A few places compare and subtract another
#             value in the same way, so as many as one for ten opcodes pass.
#   dispatch  under the switch strategy the byte of the next opcode is loaded
#             in the straight run of code that ends in the jump through the
#             table, with no jump between the two and nothing read from the
#             stack or written there: what every step needs stays in registers.  A port asks for it
#             (SMLM_STRAIGHT_DISPATCH) where switch is its default.
#   priced    no step calls a function for its row of the opcode table or for
#             the price that the row gives: both are constants of a step.
#
# CTest runs this file with OBJDUMP, SMLM_RUNTIME, the archive, SMLM_STRATEGY,
# its dispatch strategy, SMLM_ISA_HEADER, the generated opcodes, and
# SMLM_STRAIGHT_DISPATCH, 1 or 0.
require "minitest/autorun"
require "open3"

module StepCode
  Instruction = Data.define(:name, :operands)

  LINE = /\A\s*\h+:\s+(\S+)\s*(.*?)\s*(?:@.*)?\z/
  # The highest price of a step.
  MAXSTEP = Integer(File.read(ENV.fetch("SMLM_ISA_HEADER"))[/^#define\s+SMLM_ISA_MAXSTEP\s+(\d+)$/, 1])
  # How far after a subtraction or a comparison its branch is looked for: the
  # scheduler puts a few instructions of the step between.
  NEAR = 4
  # What sets the flags anew, and any other branch.
  FLAGS = /\A(?:cmp|cmn|tst|teq|it|cb|b(?!lx?\z|ic|fc|fi)|adds|subs|rsbs|ands|orrs|eors|bics|lsls|lsrs|asrs|movs|mvns|muls|adcs|sbcs)/
  # Where a run of code ends: a jump that is always taken (leaves?).
  JUMP = /\A(?:b|b\.w|bx|tb[bh])\z/
  # What writes no register that its operands name first.
  NO_RESULT = /\A(?:str|stm|push|vstr|cmp|cmn|tst|teq|cb|it|b(?!ic|fc|fi)|tb)/

  # The functions of a disassembly, by name.
  def self.functions(text)
    text.split(/^\h+ <([^>+]+)>:$/).drop(1).each_slice(2).to_h do |name, body|
      [name, body.lines(chomp: true).filter_map { |line| Instruction.new(*line.match(LINE).captures) if line.match?(LINE) }]
    end
  end

  # Whether control always leaves the run of code at instruction: a computed
  # goto is a move to the PC, and what follows it is another step.
  def self.leaves?(instruction)
    instruction.name.match?(JUMP) || (instruction.name.start_with?("mov") && instruction.operands.start_with?("pc,"))
  end

  # The payments in code: each subtraction that sets the flags, whose flags
  # the next instruction to touch them reads as a borrow, from a register that
  # was not loaded from the stack in the same run of code.
  def self.payments(code)
    code.each_index.count { |at| payment?(code, at) }
  end

  def self.payment?(code, at)
    return false unless code[at].name.match?(/\Asubs(?:\.w)?\z/)
    branch = code[at + 1, NEAR].find { _1.name.match?(FLAGS) }
    return false unless branch&.name&.match?(/\Ab(?:lo|hs)(?:\.w)?\z/)
    !from_stack?(code, at, minuend(code[at]))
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
  # loads the byte of the opcode at the PC, the second of its unit, and no such
  # run reads the stack or writes it.  The prefix's entry can have a jump of its
  # own, which says nothing of the loop's.
  def self.straight_dispatch?(code)
    runs = code.each_index.select { code[_1].name == "tbh" }
               .map { |jump| code[0...jump].reverse.take_while { !leaves?(_1) } }
               .select { |run| run.any? { _1.name.start_with?("ldrb") && _1.operands.end_with?("#0x1]") } }
    runs.any? && runs.flatten.none? { _1.name.match?(/\A(?:ldr|str)/) && _1.operands.include?("[sp") }
  end
end

class TestStepCode < Minitest::Test
  # The functions of a row and of its price.
  ROW = /<smlm_(?:isa_opcode_lookup|price\w*|pricing|row_cost)>/
  STRATEGY = ENV.fetch("SMLM_STRATEGY")
  # The strategy's functions: the loop and the steps outside it, or two
  # functions for each step.
  NAMES = { "switch" => /\Aswitch_(?:call|outside)\z/, "goto" => /\Agoto_call\z/, "tail" => /\Atail_(?:step|wide)_/ }.freeze

  def code
    text, status = Open3.capture2(ENV.fetch("OBJDUMP"), "-d", "--no-show-raw-insn", ENV.fetch("SMLM_RUNTIME"))
    assert status.success?, "objdump of #{ENV.fetch('SMLM_RUNTIME')} failed"
    StepCode.functions(text).select { |name, _| name.match?(NAMES.fetch(STRATEGY)) }
  end

  def opcodes = File.read(ENV.fetch("SMLM_ISA_HEADER")).scan(/^\s*(SMLM_ISA_OPCODE_\w+) = 0x\h+,/).size

  def test_every_step_pays_in_two_instructions
    found = code.values.sum { StepCode.payments(_1) }
    assert_operator found, :>=, opcodes,
      "the #{STRATEGY} strategy has #{found} payments of a subtraction and a branch on its borrow, with the window " \
      "in a register, for #{opcodes} opcodes: see smlm_fuel_window_pay() and what may hold the hot state's address"
    return unless STRATEGY == "tail"
    assert_empty code.select { |_, step| StepCode.payments(step).zero? }.keys, "step functions with no such payment"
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
    "a borrow of another subtraction" => "subs\tr6, #0x1\ncmp\tr1, r2\nblo\t0x10"
  }.freeze

  def test_a_lost_form_is_no_payment
    LOST.each { |name, body| assert_equal 0, payments_in(body), name }
    assert_equal 1, payments_in("subs.w\tr0, r6, #0x2\nldr\tr1, [sp, #0x4]\nblo.w\t0x10")
  end

  def test_a_price_compared_and_then_subtracted_is_found
    ["cmp\tr0, #0x2\nblo.w\t0x10\nsubs\tr0, #0x2", "cbz\tr4, 0x10\nldr\tr1, [r2]\nsubs\tr5, r4, #0x1",
     "cmp.w\tr10, #0x0\nbeq.w\t0x10\nsub.w\tr10, r10, #0x1"].each { assert_equal 1, StepCode.compared(sample(_1)), _1 }
    assert_equal 0, StepCode.compared(sample("cmp\tr4, #0x20\nblo\t0x10\nsub.w\tr3, r4, #0x20"))
    assert_equal 0, StepCode.compared(sample("subs.w\tr0, r6, #0x2\nblo.w\t0x10\ncmp\tr1, #0x2\nbeq\t0x20"))
  end

  def test_a_dispatch_behind_a_jump_is_refused
    load = "ldrb\tr1, [r0, #0x1]\nmov\tr3, r1\n"
    range = "cmp\tr3, #0xff\nbhi.w\t0x10\ntbh\t[pc, r3, lsl #1]"
    assert StepCode.straight_dispatch?(sample(load + range))
    refute StepCode.straight_dispatch?(sample("ldr\tr0, [sp, #0x28]\n#{load}#{range}"))
    refute StepCode.straight_dispatch?(sample("ldr\tr0, [sp, #0x28]\n#{load}#{range}\nb.w\t0x23a\n#{load}#{range}"))
    refute StepCode.straight_dispatch?(sample("#{load}strd\tr1, r2, [sp, #0x28]\n#{range}"))
    refute StepCode.straight_dispatch?(sample("#{range}\n#{load}b.w\t0x23a"))
    refute StepCode.straight_dispatch?(sample("#{load}b.w\t0x23a\n#{range}"))
  end

  private

  def sample(body) = StepCode.functions("00000000 <f>:\n#{body.lines.map { " 0: \t#{_1}" }.join}\n").fetch("f")
  def calls_for_row?(code) = code.any? { _1.name.start_with?("bl") && _1.operands.match?(ROW) }
  def payments_in(body) = StepCode.payments(sample(body))
end
