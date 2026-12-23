# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# What a pattern of instructions is, and where a program's code holds one.

$LOAD_PATH.unshift(File.expand_path('../strata/lib', __dir__))
require_relative '../gen/tables'
require_relative '../../bench/starts'
require_relative 'words'

module IsaSearch
  # One opcode's row of the instruction table: the operand roles of its
  # fields A and B, its trailing kind and what a step does to control. A role
  # is a row of the table of operands, a trailing kind one of the table of
  # trailing units.
  Opcode = Data.define(:a, :b, :trailing, :flow) do
    # The slots that the instruction reads or writes through A and through B.
    # Where a shape or a window's width gives an operand's span, the role
    # states its least, and only those slots are known here. The slot of an
    # element's index goes with the array of B.
    def slots(instruction)
      spans = [[a, instruction.a], [b, instruction.b]].map do |role, first|
        Array.new(role.counted == 1 ? instruction.b : [role.reads, role.writes].max) { first + _1 }
      end
      spans.last << instruction.field if trailing.name == :indexed
      spans
    end

    def immediate? = b.immediate == 1 || trailing.name == :k
    def branch? = trailing.name == :s
    def units = 1 + trailing.unit
  end

  # The opcodes by mnemonic, from the checked model of the instruction set.
  def self.opcodes
    model = Gen::SOURCES.find { _1.spec == :isa }.program(BenchRun::REPO).database.check!
    operand, trailing = %i[operand trailing].map { |relation| model.rows(relation).to_h { [_1.name, _1] } }
    model.rows(:opcode).to_h do |row|
      [row.mnemonic, Opcode.new(a: operand.fetch(row.a), b: operand.fetch(row.b), trailing: trailing.fetch(row.trailing), flow: row.flow)]
    end
  end

  # One instruction of a pattern: its opcode, the letters of the slots that A
  # and B name, and whether it holds a number, whose value no pattern tells.
  Member = Data.define(:mnemonic, :a, :b, :immediate) do
    def to_s
      operands = [a, b].reject(&:empty?).map { operand(_1) }
      [mnemonic, [*operands, *('#' if immediate)].join(', ')].reject(&:empty?).join(' ')
    end

    def words = WORDS.fetch(mnemonic, "#{mnemonic} with %{a} and %{b}").then { format(_1, a: named(a), b: named(b)) }

    private

    def operand(letters) = letters.size == 1 ? letters.first : "[#{letters.join(' ')}]"
    def named(letters) = letters.empty? ? 'nothing' : letters.join(' and ')
  end

  # Consecutive instructions by their opcodes and by which slots they share.
  Pattern = Data.define(:members) do
    def to_s = members.join('; ')
    def words = members.map(&:words).join('; ')

    # What one start of it could remove at most: all of it but the one
    # instruction in its place.
    def removable = members.size - 1
  end

  # The patterns of one program's code. Where each occurs is a list of runs,
  # a run being its instructions in order.
  module Patterns
    # Code that is not of the instruction set.
    Unreadable = Class.new(StandardError)
    LENGTHS = [2, 3].freeze

    module_function

    # The runs of instructions, a whole program's code, by their pattern.
    def of(instructions, opcodes)
      rows = instructions.to_h do |i|
        [i, opcodes.fetch(i.mnemonic) { raise Unreadable, "PC #{i.pc}: the instruction set has no #{i.mnemonic}" }]
      end
      entered = targets(instructions, rows)
      LENGTHS.flat_map { |length| instructions.each_cons(length).to_a }
             .select { |run| whole?(run, rows, entered) && joined?(run, rows) }
             .group_by { |run| name(run, rows) }
    end

    # The PCs that a branch goes to. A delta counts from the end of its
    # instruction, which is where the next one starts. A branch that ends the
    # code is a jump: it has no operand, so no prefix, and its row gives its
    # length.
    def targets(instructions, rows)
      last = instructions.last or return []
      ends = [*instructions.drop(1).map(&:pc), last.pc + rows[last].units]
      reached = instructions.zip(ends).filter_map { |i, after| after + i.imm if rows[i].branch? }.uniq
      astray = reached - instructions.map(&:pc)
      raise Unreadable, "a branch to PC #{astray.first}, where no instruction starts" unless astray.empty?

      reached
    end

    # Whether each entry of the run runs all of it. An instruction after
    # which control always goes on to the next is no function's last, so such
    # a run lies in one function.
    def whole?(run, rows, entered)
      run[..-2].all? { rows[_1].flow == :seq } && run.drop(1).none? { entered.include?(_1.pc) }
    end

    # Whether each instruction of the run shares a slot with another of it.
    def joined?(run, rows)
      slots = run.map { rows[_1].slots(_1).flatten }
      slots.each_with_index.all? { |own, at| own.intersect?(slots.reject.with_index { |_, other| other == at }.flatten) }
    end

    # The run's pattern: its slots named a, b, c in order of first appearance.
    def name(run, rows)
      slots = run.map { rows[_1].slots(_1) }
      letters = slots.flatten.uniq.zip('a'..).to_h
      Pattern.new(members: run.zip(slots).map do |i, (a, b)|
        Member.new(mnemonic: i.mnemonic, a: letters.values_at(*a), b: letters.values_at(*b), immediate: rows[i].immediate?)
      end)
    end
  end
end
