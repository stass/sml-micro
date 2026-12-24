# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# How an instruction lies in code, for the Ruby that writes code or follows
# its branches: the bytes that hold it and where its branch goes. Every
# place and count is a row of model, the checked model of spec/isa's rules;
# the order of the bytes of a trailing unit and the PC that a delta counts
# from are stated here alone, and test_isa.rb holds them against what the
# rules decode.
class InstructionLayout
  def initialize(model)
    @opcodes = model.rows(:opcode).to_h { [_1.mnemonic, _1] }
    @lengths = model.rows(:length).to_h { [_1.mnemonic, _1.bytes] }
    @places = model.rows(:operand_field).to_h { [_1.name, _1.at] }
    @trailing_bytes = model.rows(:trailing).to_h { [_1.name, _1.bytes] }
    @unit_bytes = model.fetch(:constant, name: :trailing_unit_bytes).value
  end

  # The bytes of an instruction: a and b are given for every row, and a field
  # without a role has no byte; trailing is the value of the row's trailing
  # unit and then, for the kinds that have them, of each byte after it.
  def bytes(mnemonic, a, b, *trailing)
    row = @opcodes.fetch(mnemonic)
    operands = { a:, b: }.reject { |field, _| row.public_send(field) == :none }
    tail = trailing.each_with_index.flat_map { |value, i| i.zero? ? unit(value) : [value] }
    unless tail.size == @trailing_bytes.fetch(row.trailing)
      raise ArgumentError, "#{mnemonic} does not take the trailing operands #{trailing.inspect}"
    end

    out = [row.number]
    operands.each { |field, value| out[@places.fetch(field)] = value }
    (out + tail).each { |byte| raise ArgumentError, "#{mnemonic}: no byte holds #{byte.inspect}" unless byte in 0..255 }
  end

  # How many bytes an instruction takes: its opcode alone gives it.
  def length(mnemonic) = @lengths.fetch(mnemonic)

  # The PC that the branch at pc goes to: delta counts from its first byte,
  # whatever the instruction is.
  def target(pc, delta) = pc + delta

  private

  # A trailing unit, the low byte first.
  def unit(value)
    raise ArgumentError, "no trailing unit holds #{value}" unless (0...(1 << (8 * @unit_bytes))).cover?(value)

    Array.new(@unit_bytes) { (value >> (8 * _1)) & 0xFF }
  end
end
