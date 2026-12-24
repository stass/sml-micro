/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The instructions of admitted code as the tests and the fuzz target read
 * them (hosted): through the runtime's one reader of operands (load.h,
 * smlm_operands_at) and the generated tables, the way the interpreter's
 * steps read them, without admission's decoder.
 */

#ifndef SMLM_INSTR_H
#define SMLM_INSTR_H

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "smlm_isa.h"

/*
 * An instruction: the row of its opcode and that of its trailing kind, and the
 * rest of its normal form as admission.c's smlm_decoded_t defines it (the
 * opcode is opcode.number); target is where a branch goes, 0 for any other.
 */
typedef struct smlm_test_instr smlm_test_instr_t;

struct smlm_test_instr {
	smlm_isa_opcode_info_t	opcode;
	smlm_isa_trailing_info_t trailing;
	int32_t			imm;
	uint32_t		field;
	int32_t			addend;
	uint32_t		a;
	uint32_t		b;
	uint32_t		units;
	uint32_t		target;
};

/*
 * Reads the instruction that starts at pc of the code into *instr.  Returns
 * false, with *instr zero, when pc is past the code, the instruction would
 * run past it, or its opcode has no row; at an instruction start that
 * admission found, it returns true.  At a pc that is no instruction start
 * the result is whatever the units there read as.
 */
bool	smlm_test_instr_at(const smlm_code_t *code, uint32_t pc,
    smlm_test_instr_t *instr);

/*
 * Whether each operand field of instr holds what its role admits in a frame
 * whose last slot is last_slot: zero where the role is unused, a value in
 * the opcode's range for an immediate, and a span inside the frame for a
 * slot operand, B slots for a counted one.  Stated from spec/isa's roles,
 * apart from admission.c.
 */
bool	smlm_test_operands_fit(const smlm_test_instr_t *instr,
    uint32_t last_slot);

/*
 * The operands of the instruction that starts at pc, a start that admission
 * found, as a step reads them: by the row of its opcode.
 */
void	smlm_test_operands_at(const smlm_code_t *code, uint32_t pc,
    smlm_operands_t *o);

#endif /* !SMLM_INSTR_H */
