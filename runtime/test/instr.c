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
	    !smlm_isa_trailing_lookup(got.opcode.trailing, &got.trailing))
		return (false);
	got.a = o.a;
	got.b = o.b;
	got.units = smlm_instruction_end(&o, got.trailing.unit) - pc;
	if (got.units > units - pc)
		return (false);
	/*
	 * The first trailing unit is the immediate, a branch's its delta, and
	 * the second a field's word index.
	 */
	trailing = got.trailing.unit == 0 ? 0 :
	    smlm_trailing_unit(bytes, &o, 0);
	got.field = got.trailing.unit < 2 ? 0 :
	    smlm_trailing_unit(bytes, &o, 1);
	got.imm = (int32_t)trailing;
	if (got.opcode.trailing == SMLM_ISA_TRAILING_S) {
		got.imm = smlm_signed_unit(trailing);
		got.target = smlm_instruction_target(bytes, &o);
	}
	*instr = got;
	return (true);
}

/*
 * Whether one operand field of an instruction of opcode holds v, where count
 * is the instruction's B: a count that the price includes runs to MAXSTEP
 * less the cost, and a counted operand spans count slots, none when it is 0.
 */
static bool
field_fits(const smlm_isa_opcode_info_t *opcode, smlm_isa_operand_t role,
    uint32_t v, uint32_t count, uint32_t last_slot)
{
	smlm_isa_operand_info_t info = { .immediate = false };
	uint32_t high, span;

	(void)smlm_isa_operand_lookup(role, &info);
	span = info.reads > info.writes ? info.reads : info.writes;
	if (info.counted)
		span = count;
	high = opcode->pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT ?
	    SMLM_ISA_MAXSTEP - (uint32_t)opcode->cost : (uint32_t)opcode->high;
	if (info.immediate)
		return (v >= opcode->low && v <= high);
	if (span == 0)
		return (v == 0);
	return (v + span - 1 <= last_slot);
}

bool
smlm_test_operands_fit(const smlm_test_instr_t *instr, uint32_t last_slot)
{
	return (field_fits(&instr->opcode, instr->opcode.a, instr->a,
	    instr->b, last_slot) && field_fits(&instr->opcode,
	    instr->opcode.b, instr->b, instr->b, last_slot));
}
