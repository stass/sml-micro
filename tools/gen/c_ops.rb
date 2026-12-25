# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "c"

module Gen
  # Renders the opcodes of spec/isa as the C header smlm_ops.h: for each a
  # function that appends one instruction to a program that a test writes by
  # hand; runtime/test/assembly.h declares the program and includes the header.
  # A function takes one argument for each operand of
  # the opcode's row, so a call with another count does not compile. This is
  # the one place that knows how hand-written code is laid out.
  module COps
    module_function

    # What a trailing kind adds to a function: its parameters and the lines
    # that append them.
    Trailing = Data.define(:params, :body)

    HEADER = "smlm_ops.h"

    # Nothing for a specification without opcodes, which is all but spec/isa.
    def render(tables)
      opcode = tables.enums.find { _1.name.snake == "opcode" }
      return {} unless opcode

      columns = opcode.columns.map { _1.name.snake }
      functions = opcode.members.select(&:runs).map do |member|
        function(tables, member.name, columns.zip(member.cells).to_h)
      end
      { HEADER => [C.banner(tables), head, bytes, window(tables), any, *functions,
                   "#endif /* !SMLM_OPS_H */\n"].join("\n") }
    end

    def head
      <<~C
        #ifndef SMLM_OPS_H
        #define\tSMLM_OPS_H

        #ifndef SMLM_TEST_ASSEMBLY_H
        #error "include assembly.h, which includes this header"
        #endif

        #include <stdint.h>

        #include "smlm_isa.h"
      C
    end

    # The fields of a trailing unit by name: [shift, width].
    def fields(tables, relation)
      tables.enums.find { _1.name.snake == relation }.members.to_h do |member|
        name, shift, width = member.cells
        [name, [shift, width]]
      end
    end

    # One operand byte, and a trailing unit.
    def bytes
      <<~C
        /* The byte that holds the operand what: a slot, a number or an index. */
        static inline void
        smlm_op_byte(smlm_asm_t *p, const char *name, const char *what, uint32_t value)
        {
        \tsmlm_asm_fits(name, what, value, SMLM_ISA_OPERAND_VALUES - 1);
        \tsmlm_asm_put(p, value, 1);
        }

        /* A trailing unit that holds the operand what, its low byte first. */
        static inline void
        smlm_op_unit(smlm_asm_t *p, const char *name, const char *what, uint32_t value)
        {
        \tsmlm_asm_fits(name, what, value, UINT16_MAX);
        \tsmlm_asm_put(p, value, SMLM_ISA_TRAILING_UNIT_BYTES);
        }

        /* The byte that holds a constant in two's complement. */
        static inline void
        smlm_op_addend(smlm_asm_t *p, const char *name, int32_t value)
        {
        \tsmlm_asm_fits(name, "the constant and 128", (uint32_t)value + 128,
        \t    UINT8_MAX);
        \tsmlm_asm_put(p, (uint8_t)value, 1);
        }
      C
    end

    def window(tables)
      width, displacement = fields(tables, "window_field").values_at("width", "displacement")
      <<~C
        /* The trailing unit of a window of width bits, displacement bits on. */
        static inline void
        smlm_op_window(smlm_asm_t *p, const char *name, uint32_t width,
            uint32_t displacement)
        {
        \tsmlm_asm_fits(name, "the width less one", width - 1, #{mask(width[1])});
        \tsmlm_asm_fits(name, "the displacement", displacement, #{mask(displacement[1])});
        \tsmlm_asm_put(p, (width - 1) << #{width[0]} | displacement << #{displacement[0]},
        \t    SMLM_ISA_TRAILING_UNIT_BYTES);
        }
      C
    end

    def mask(width) = format("0x%X", (1 << width) - 1)

    # The instruction of an opcode that a test draws or keeps in a table.
    def any
      <<~C
        /*
         * An instruction of opcode, for a test that holds the opcode as a value:
         * a and b its operand bytes, 0 for one that it has not; k its constant, its
         * function, the width of its window, whose displacement is the next, or
         * the slot of its byte's index, to which the next is added as a signed
         * number; and the target of a branch. It reads those that the opcode has. An
         * opcode that names a shape, a descriptor or a need stops the program.
         */
        static inline void
        smlm_op_any(smlm_asm_t *p, smlm_isa_opcode_t opcode, uint32_t a, uint32_t b,
            uint32_t k, uint32_t displacement, smlm_label_t target)
        {
        \tconst char *name = "an instruction by its opcode";
        \tsmlm_isa_opcode_info_t info = { .cost = 0 };
        \tuint32_t start;

        \tif (!smlm_isa_opcode_lookup((uint8_t)opcode, &info))
        \t\tsmlm_asm_stop("no such opcode");
        \tstart = p->size;
        \tsmlm_asm_put(p, opcode, 1);
        \tif (info.a != SMLM_ISA_OPERAND_NONE)
        \t\tsmlm_op_byte(p, name, "a", a);
        \tif (info.b != SMLM_ISA_OPERAND_NONE)
        \t\tsmlm_op_byte(p, name, "b", b);
        \tswitch (info.trailing) {
        \tcase SMLM_ISA_TRAILING_NONE:
        \t\tbreak;
        \tcase SMLM_ISA_TRAILING_K:
        \tcase SMLM_ISA_TRAILING_FN:
        \t\tsmlm_op_unit(p, name, "k", k);
        \t\tbreak;
        \tcase SMLM_ISA_TRAILING_WINDOW:
        \t\tsmlm_op_window(p, name, k, displacement);
        \t\tbreak;
        \tcase SMLM_ISA_TRAILING_BYTE_AT:
        \t\tsmlm_op_byte(p, name, "slot", k);
        \t\tsmlm_op_addend(p, name, (int32_t)displacement);
        \t\tbreak;
        \tcase SMLM_ISA_TRAILING_S:
        \t\tsmlm_asm_put_delta(p, target, start, SMLM_ISA_TRAILING_UNIT_BYTES);
        \t\tbreak;
        \tcase SMLM_ISA_TRAILING_SHAPE:
        \tcase SMLM_ISA_TRAILING_FIELD:
        \tcase SMLM_ISA_TRAILING_FIELD_ADDEND:
        \tcase SMLM_ISA_TRAILING_INDEXED:
        \tcase SMLM_ISA_TRAILING_INDEXED_ADDEND:
        \tcase SMLM_ISA_TRAILING_DESCRIPTOR:
        \tcase SMLM_ISA_TRAILING_OPERATION:
        \t\tsmlm_asm_stop("an opcode that names a shape, a descriptor or a need");
        \t}
        }
      C
    end

    # The bytes of a loop: the instructions before it, its body with a JNZ of
    # slot back to its start, and those after.
    def loop(tables, before:, body:, slot:, after:)
      before, body, after = [before, body, after].map do |instructions|
        instructions.flat_map { instruction(tables, *_1) }
      end
      # The delta counts from the first byte of the JNZ, which ends the body.
      before + body + instruction(tables, "jnz", slot, -body.size) + after
    end

    # One instruction as bytes: its operands, then the value of its trailing
    # unit where it has one.
    def instruction(tables, mnemonic, *values)
      opcode = tables.enums.find { _1.name.snake == "opcode" }
      member = opcode.members.find { _1.name.snake == mnemonic }
      row = opcode.columns.map { _1.name.snake }.zip(member.cells).to_h
      operands = values.shift(%w[a b].count { operand(tables, _1, row[_1]) })
      wanted = row["trailing"] == "none" ? 0 : 1
      raise Error, "#{mnemonic}: #{values.size} trailing values, not #{wanted}" unless values.size == wanted
      raise Error, "#{mnemonic}: an operand is no byte" unless operands.all? { (0..0xFF).cover?(_1) }
      raise Error, "#{mnemonic}: a unit is too narrow" unless values.all? { (-0x8000..0xFFFF).cover?(_1) }

      [member.key, *operands, *values.flat_map { [_1 & 0xFF, _1 >> 8 & 0xFF] }]
    end

    # The parameter for the operand field letter of the role: n for a number,
    # the field's letter for a slot, nil for a field that carries nothing.
    def operand(tables, letter, role)
      enum = tables.enums.find { _1.name.snake == "operand" }
      cells = enum.members.find { _1.cells.first == role }.cells
      does = enum.columns.map { _1.name.snake }.zip(cells).to_h
      return "n" if does["immediate"] == 1

      letter if does.except("name").values.any?(&:positive?)
    end

    # An instruction in the order of its bytes: the opcode, a byte for each
    # operand field with a role, A before B, then what its trailing kind holds.
    # A delta counts from the first of them.
    def function(tables, mnemonic, row)
      name = %("#{mnemonic.upper}")
      operands = %w[a b].filter_map { operand(tables, _1, row[_1]) }
      trailing = trailing(row["trailing"], name)
      params = ["smlm_asm_t *p", *operands.map { "uint32_t #{_1}" }, *trailing.params]
      body = ["smlm_asm_put(p, SMLM_ISA_OPCODE_#{mnemonic.upper}, 1);",
              *operands.map { %(smlm_op_byte(p, #{name}, "#{_1}", #{_1});) }, *trailing.body]
      body.unshift("const uint32_t start = p->size;", "") if row["trailing"] == "s"
      <<~C
        static inline void
        #{C.signature("smlm_op_#{mnemonic.snake}", params)}
        {
        #{body.map { _1.empty? ? "\n" : "\t#{_1}\n" }.join}}
      C
    end

    # What follows the operand bytes, by the trailing kind. A kind without a
    # case stops the generator.
    def trailing(kind, name)
      case kind
      when "none" then Trailing.new(params: [], body: [])
      when "k", "shape", "descriptor" then unit(name, kind)
      when "fn" then unit(name, "function")
      when "field" then unit(name, "shape", "index")
      when "field_addend"
        field = unit(name, "shape", "index")
        Trailing.new(params: [*field.params, "int32_t addend"],
                     body: [*field.body, "smlm_op_addend(p, #{name}, addend);"])
      when "indexed" then unit(name, "shape", "slot")
      when "indexed_addend"
        index = unit(name, "shape", "slot")
        Trailing.new(params: [*index.params, "int32_t addend"],
                     body: [*index.body, "smlm_op_addend(p, #{name}, addend);"])
      when "byte_at"
        Trailing.new(params: ["uint32_t slot", "int32_t addend"],
                     body: [%(smlm_op_byte(p, #{name}, "slot", slot);), "smlm_op_addend(p, #{name}, addend);"])
      when "operation" then unit(name, "need", "operation")
      when "window"
        Trailing.new(params: ["uint32_t width", "uint32_t displacement"],
                     body: ["smlm_op_window(p, #{name}, width, displacement);"])
      when "s"
        Trailing.new(params: ["smlm_label_t target"],
                     body: ["smlm_asm_put_delta(p, target, start, SMLM_ISA_TRAILING_UNIT_BYTES);"])
      else raise Error, "no encoder for the trailing kind #{kind}"
      end
    end

    # A trailing unit that holds the operand what, and the byte after it for
    # the kinds that name a third operand.
    def unit(name, what, third = nil)
      Trailing.new(params: [what, *third].map { "uint32_t #{_1}" },
                   body: [%(smlm_op_unit(p, #{name}, "#{what}", #{what});),
                          *(%(smlm_op_byte(p, #{name}, "#{third}", #{third});) if third)])
    end
  end
end
