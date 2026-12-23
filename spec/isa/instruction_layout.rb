# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# How an instruction lies in code, for the Ruby that writes code or follows
# its branches: the units that hold it and where its branch goes. Every
# position, width and count is a row of model, the checked model of spec/isa's
# rules; the order of an instruction's parts and the PC that a delta counts
# from are stated here alone, and test_isa.rb holds them against what the
# rules decode.
class InstructionLayout
  def initialize(model)
    @fields = model.rows(:word_field).to_h { [_1.name, _1] }
    @wide_prefix = model.rows(:constant).find { _1.name == :wide_prefix }.value
    @opcodes = model.rows(:opcode).to_h { [_1.mnemonic, _1] }
    @trailing_units = model.rows(:trailing).to_h { [_1.name, _1.unit] }
  end

  # The units of an instruction: a prefix with the high part of A and B when
  # either is wider than its field, the instruction word, then trailing, the
  # value of each unit of the opcode's trailing kind.
  def units(mnemonic, a, b, *trailing)
    unless trailing.size == trailing_units(mnemonic)
      raise ArgumentError, "#{mnemonic} has #{trailing_units(mnemonic)} trailing units, not #{trailing.size}"
    end

    [*(word(@wide_prefix, high(:a, a), high(:b, b)) if wide?(a, b)),
     word(@opcodes.fetch(mnemonic).number, low(:a, a), low(:b, b)), *trailing]
  end

  # How many units an instruction takes.
  def length(mnemonic, a, b) = (wide?(a, b) ? 1 : 0) + 1 + trailing_units(mnemonic)

  # The PC that the branch at pc goes to: delta counts from its end.
  def target(pc, mnemonic, a, b, delta) = pc + length(mnemonic, a, b) + delta

  private

  def trailing_units(mnemonic) = @trailing_units.fetch(@opcodes.fetch(mnemonic).trailing)
  def wide?(a, b) = high(:a, a).positive? || high(:b, b).positive?

  # What the prefix holds of an operand: as many bits as the field itself.
  def high(field, value)
    width = @fields.fetch(field).width
    raise ArgumentError, "operand #{field} cannot hold #{value}" unless (0...(1 << (2 * width))).cover?(value)

    value >> width
  end

  def low(field, value) = value & ((1 << @fields.fetch(field).width) - 1)
  def word(op, a, b) = { op:, a:, b: }.sum { |field, value| value << @fields.fetch(field).shift }
end
