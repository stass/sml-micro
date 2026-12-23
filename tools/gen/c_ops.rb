# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "c"

module Gen
  # Renders the opcodes of spec/isa as the C header smlm_ops.h: for each a
  # function that appends one instruction to a program that a test writes by
  # hand; runtime/test/assembly.h declares the program and includes the header.
  # A function takes one argument for each operand of
  # the opcode's row, so a call with another count does not compile. A program
  # that a build needs as constant data takes its bytes from loop. This is the
  # one place that knows how hand-written code is laid out.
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
      { HEADER => [C.banner(tables), head, word(tables), window(tables), any, *functions,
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

    # The fields of a unit by name: [shift, width].
    def fields(tables, relation)
      tables.enums.find { _1.name.snake == relation }.members.to_h do |member|
        name, shift, width = member.cells
        [name, [shift, width]]
      end
    end

    # The opcode and its two operand fields in one unit, behind the unit of
    # the prefix when an operand is wider than its field.
    def word(tables)
      op, a, b = fields(tables, "word_field").values_at("op", "a", "b")
      unit = lambda do |opcode, high_a, high_b|
        "(uint32_t)#{opcode} << #{op[0]} | #{high_a} << #{a[0]} | #{high_b} << #{b[0]}"
      end
      <<~C
        /* The opcode and the operands A and B of an instruction, 0 for one unused. */
        static inline void
        smlm_op_word(smlm_asm_t *p, const char *name, smlm_isa_opcode_t opcode,
            uint32_t a, uint32_t b)
        {
        \tconst uint32_t high_a = a >> #{a[1]}, low_a = a & #{mask(a[1])};
        \tconst uint32_t high_b = b >> #{b[1]}, low_b = b & #{mask(b[1])};

        \tsmlm_asm_fits(name, "A", a, SMLM_ISA_A_VALUES - 1);
        \tsmlm_asm_fits(name, "B", b, SMLM_ISA_B_VALUES - 1);
        \tif ((high_a | high_b) != 0)
        \t\tsmlm_asm_put(p, #{unit.call('SMLM_ISA_WIDE_PREFIX', 'high_a', 'high_b')},
        \t\t    SMLM_ISA_CODE_UNIT_BYTES);
        \tsmlm_asm_put(p, #{unit.call('opcode', 'low_a', 'low_b')},
        \t    SMLM_ISA_CODE_UNIT_BYTES);
        }

        /* A trailing unit that holds the operand what. */
        static inline void
        smlm_op_unit(smlm_asm_t *p, const char *name, const char *what, uint32_t value)
        {
        \tsmlm_asm_fits(name, what, value, UINT16_MAX);
        \tsmlm_asm_put(p, value, SMLM_ISA_CODE_UNIT_BYTES);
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
        \t    SMLM_ISA_CODE_UNIT_BYTES);
        }
      C
    end

    # The instruction of an opcode that a test draws or keeps in a table.
    def any
      <<~C
        /*
         * An instruction of opcode, for a test that holds the opcode as a value:
         * a and b in the fields of its row, 0 for one unused; k its constant, its
         * function, or the width of its window, whose displacement is the next;
         * and the target of a branch. It reads those that the opcode has. An
         * opcode that names a shape, a descriptor or a need stops the program.
         */
        static inline void
        smlm_op_any(smlm_asm_t *p, smlm_isa_opcode_t opcode, uint32_t a, uint32_t b,
            uint32_t k, uint32_t displacement, smlm_label_t target)
        {
        \tconst char *name = "an instruction by its opcode";
        \tsmlm_isa_opcode_info_t info = { .cost = 0 };

        \tif (!smlm_isa_opcode_lookup((uint8_t)opcode, &info))
        \t\tsmlm_asm_stop("no such opcode");
        \tsmlm_op_word(p, name, opcode, a, b);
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
        \tcase SMLM_ISA_TRAILING_S:
        \t\tsmlm_asm_put_delta(p, target,
        \t\t    p->size + SMLM_ISA_CODE_UNIT_BYTES, SMLM_ISA_CODE_UNIT_BYTES);
        \t\tbreak;
        \tcase SMLM_ISA_TRAILING_SHAPE:
        \tcase SMLM_ISA_TRAILING_FIELD:
        \tcase SMLM_ISA_TRAILING_INDEXED:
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
      size = body.size + instruction(tables, "jnz", slot, 0, 0).size
      # The delta counts code units from the end of the JNZ.
      before + body + instruction(tables, "jnz", slot, 0, -size / unit_bytes(tables)) + after
    end

    # One instruction as bytes: the operands of its two fields and the value
    # of each trailing unit.
    def instruction(tables, mnemonic, a, b = 0, *trailing)
      opcode = tables.enums.find { _1.name.snake == "opcode" }.members.find { _1.name.snake == mnemonic }
      op, *operands = fields(tables, "word_field").values_at("op", "a", "b")
      unit = [a, b].zip(operands).sum(opcode.key << op[0]) do |value, (shift, width)|
        raise Error, "#{mnemonic}: #{value} needs a prefix" unless value < 1 << width

        value << shift
      end
      raise Error, "#{mnemonic}: a unit is too narrow" unless trailing.all? { (-0x8000..0xFFFF).cover?(_1) }

      [unit, *trailing].flat_map { |value| Array.new(unit_bytes(tables)) { value >> 8 * _1 & 0xFF } }
    end

    def unit_bytes(tables) = tables.constants.find { _1.name.snake == "code_unit_bytes" }.value

    def mask(width) = format("0x%X", (1 << width) - 1)

    # The parameter for the operand field letter of the role: n for a number,
    # the field's letter for a slot, nil for a field that carries nothing.
    def operand(tables, letter, role)
      enum = tables.enums.find { _1.name.snake == "operand" }
      cells = enum.members.find { _1.cells.first == role }.cells
      does = enum.columns.map { _1.name.snake }.zip(cells).to_h
      return "n" if does["immediate"] == 1

      letter if does.except("name").values.any?(&:positive?)
    end

    def function(tables, mnemonic, row)
      name = %("#{mnemonic.upper}")
      a, b = %w[a b].map { operand(tables, _1, row[_1]) }
      trailing = trailing(row["trailing"], name)
      params = ["smlm_asm_t *p", *[a, b].compact.map { "uint32_t #{_1}" }, *trailing.params]
      <<~C
        static inline void
        #{C.signature("smlm_op_#{mnemonic.snake}", params)}
        {
        \tsmlm_op_word(p, #{name}, SMLM_ISA_OPCODE_#{mnemonic.upper}, #{a || 0}, #{b || 0});
        #{trailing.body.map { "\t#{_1}\n" }.join}}
      C
    end

    # What follows the first unit, by the trailing kind. A kind without a
    # case stops the generator.
    def trailing(kind, name)
      case kind
      when "none" then Trailing.new(params: [], body: [])
      when "k", "shape", "descriptor" then units(name, kind)
      when "fn" then units(name, "function")
      when "field" then units(name, "shape", "index")
      when "operation" then units(name, "need", "operation")
      when "indexed"
        # The index's operand is a slot, as A and B are.
        slot = units(name, "shape", "slot")
        slot.with(body: [%(smlm_asm_fits(#{name}, "slot", slot, SMLM_ISA_B_VALUES - 1);), *slot.body])
      when "window"
        Trailing.new(params: ["uint32_t width", "uint32_t displacement"],
                     body: ["smlm_op_window(p, #{name}, width, displacement);"])
      when "s"
        # A delta counts from the end of its instruction, which it ends.
        Trailing.new(params: ["smlm_label_t target"],
                     body: ["smlm_asm_put_delta(p, target, p->size + SMLM_ISA_CODE_UNIT_BYTES,",
                            "    SMLM_ISA_CODE_UNIT_BYTES);"])
      else raise Error, "no encoder for the trailing kind #{kind}"
      end
    end

    def units(name, *operands)
      Trailing.new(params: operands.map { "uint32_t #{_1}" },
                   body: operands.map { %(smlm_op_unit(p, #{name}, "#{_1}", #{_1});) })
    end
  end
end
