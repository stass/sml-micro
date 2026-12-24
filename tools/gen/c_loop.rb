# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "c"
require_relative "c_ops"

module Gen
  # Renders the loop of three steps that the Arm ports time as constant data,
  # the C header smlm_loop.h: a firmware times the loop where its link puts
  # constants, which the functions of smlm_ops.h, run there, could not write.
  # The program is stated here and its bytes come from COps, so no other text
  # holds their size.
  module CLoop
    module_function

    HEADER = "smlm_loop.h"
    ROUNDS = 10_000
    SLOTS = 3

    # Each instruction as COps.instruction takes it. The body ends in the JNZ
    # of slot 0 back to its start, which COps.loop appends.
    BEFORE = [["li", 0, 0, ROUNDS], ["li", 1, 0, 0], ["li", 2, 0, 1]].freeze
    BODY = [["add", 1, 0], ["sub", 0, 2]].freeze
    AFTER = [["halt", 1]].freeze
    DISPATCHES = BEFORE.size + ROUNDS * (BODY.size + 1) + AFTER.size

    # Nothing for a specification without opcodes, which is all but spec/isa.
    def render(tables)
      return {} if tables.enums.none? { _1.name.snake == "opcode" }

      bytes = COps.loop(tables, before: BEFORE, body: BODY, slot: 0, after: AFTER)
      { HEADER => "#{C.banner(tables)}\n#{header(bytes)}" }
    end

    def header(bytes)
      rows = bytes.map { format("0x%02X", _1) }.each_slice(8).map { "\t#{_1.join(', ')}" }
      <<~C
        #ifndef SMLM_LOOP_H
        #define\tSMLM_LOOP_H

        /*
         * The sum of the numbers from SMLM_LOOP_ROUNDS down to 1, modulo 2^32:
         *         LI r0,SMLM_LOOP_ROUNDS; LI r1,0; LI r2,1
         *   loop: ADD r1,r0; SUB r0,r2; JNZ r0,loop
         *         HALT r1
         * One function, its entry at 0, of SMLM_LOOP_SLOTS slots; it runs
         * SMLM_LOOP_DISPATCHES steps, and SMLM_LOOP_CODE initializes the
         * SMLM_LOOP_BYTES bytes of its code.
         */
        enum {
        \tSMLM_LOOP_ROUNDS = #{ROUNDS},
        \tSMLM_LOOP_SLOTS = #{SLOTS},
        \tSMLM_LOOP_DISPATCHES = #{DISPATCHES},
        \tSMLM_LOOP_BYTES = #{bytes.size},
        };
        #define\tSMLM_LOOP_CODE \\
        #{rows.join(", \\\n")}

        #endif /* !SMLM_LOOP_H */
      C
    end
  end
end
