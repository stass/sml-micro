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
 * An instruction: the rows of its opcode and its form, and the rest of its
 * normal form as admission.c's smlm_decoded_t defines it (the opcode is
 * opcode.number).
 */
typedef struct smlm_test_instr smlm_test_instr_t;

struct smlm_test_instr {
	smlm_isa_opcode_info_t	opcode;
	smlm_isa_form_info_t	form;
	int32_t			imm;
	uint32_t		a;
	uint32_t		b;
	uint32_t		units;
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

#endif /* !SMLM_INSTR_H */
