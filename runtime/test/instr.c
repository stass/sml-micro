/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "instr.h"
#include "load.h"
#include "smlm_isa.h"

bool
smlm_test_instr_at(const smlm_code_t *code, uint32_t pc,
    smlm_test_instr_t *instr)
{
	smlm_test_instr_t got = { .units = 0 };
	const uint8_t *bytes;
	smlm_operands_t o;
	uint32_t trailing, units;

	*instr = got;
	bytes = smlm_code_bytes(code);
	units = smlm_code_length(code).raw;
	/* smlm_operands_at reads the units at pc and at the word. */
	if (pc >= units || smlm_word_at(bytes, pc) >= units)
		return (false);
	smlm_operands_at(bytes, pc, &o);
	if (o.op > UINT8_MAX ||
	    !smlm_isa_opcode_lookup((uint8_t)o.op, &got.opcode) ||
	    !smlm_isa_form_lookup(got.opcode.form, &got.form))
		return (false);
	got.a = o.a;
	got.b = o.b;
	got.units = o.word_at - pc + (uint32_t)got.form.units;
	if (got.units > units - pc)
		return (false);
	/* The trailing unit, where the form has one, follows the word. */
	trailing = got.form.trailing == SMLM_ISA_TRAILING_NONE ? 0 :
	    smlm_code_unit_at(bytes, o.word_at + 1);
	got.imm = got.form.trailing == SMLM_ISA_TRAILING_S ?
	    smlm_branch_delta(trailing) : (int32_t)trailing;
	*instr = got;
	return (true);
}
