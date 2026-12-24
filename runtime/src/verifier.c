/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The verifier (verifier.h).  The balance check is two walks over admitted
 * code in code order.  The first marks
 * in the scratch map every instruction that an edge reaches; the second
 * carries one number, the balance, through each function from its start:
 * zero at the start and at every marked instruction, and otherwise what
 * the instruction before left, as the opcode's row says (spec/isa
 * `balance_effect`, a column of the generated table).  Since every
 * instruction that two paths reach is marked, no balance is ever merged.
 *
 * The code is admitted, so every read here is of an instruction start that
 * admission found whole (load.h), every branch lands on a start of its own
 * function, and every shape an allocation names is of the table.  The
 * public smlm_verify over a whole image is not offered: the host tools
 * verify through smlm_verify_code once the container reader and admission
 * have admitted the image.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "defs.h"
#include "load.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "units.h"
#include "verifier.h"

/*
 * The seeded fault SMLM_VERIFIER_SEED_SKIP_TARGET (test/CMakeLists.txt):
 * the balance pass carries the balance past every edge target.
 */
#ifdef SMLM_VERIFIER_SEED_SKIP_TARGET
#define	SEED_SKIP_TARGET	true
#else
#define	SEED_SKIP_TARGET	false
#endif

/*
 * An instruction of admitted code: its trailing kind, what it does to the
 * balance and whether it branches, from its row; its trailing unit (0 without
 * one); and the PC just past it.
 */
typedef struct instruction {
	smlm_isa_trailing_t		 trailing;
	smlm_isa_balance_action_t	 balance_effect;
	bool				 branches;
	uint32_t			 unit;
	uint32_t			 end;
} instruction_t;

static uint32_t	constant_word(const smlm_constants_t *k, uint32_t at);
static uint32_t	figure(const smlm_code_t *code, const instruction_t *in);
static void	mark_edges(const smlm_code_t *code, uint8_t *map);
static bool	names_start(const smlm_constants_t *k, uint32_t value);
static bool	references_start(const smlm_code_t *code, uint32_t *offset);
static void	read_at(const smlm_code_t *code, uint32_t pc,
    instruction_t *in);
static bool	walk_balance(const smlm_code_t *code,
    const smlm_function_t *function, const uint8_t *map, uint32_t *pc);

smlm_err
smlm_verify(const void *image SMLM_UNUSED, size_t bytes SMLM_UNUSED,
    void *scratch SMLM_UNUSED, size_t scratch_bytes SMLM_UNUSED)
{
	return (SMLM_ERR_UNSUPPORTED);
}

size_t
smlm_verifier_scratch_bytes(const smlm_code_t *code)
{
	return (((size_t)smlm_code_length(code).raw + 7) / 8);
}

smlm_verifier_outcome_t
smlm_verify_code(const smlm_code_t *code, void *scratch, size_t scratch_bytes,
    smlm_breach_t *breach)
{
	smlm_function_t function;
	uint32_t id, offset, pc;
	uint8_t *map;
	size_t i, map_bytes;

	map_bytes = smlm_verifier_scratch_bytes(code);
	if (scratch_bytes < map_bytes)
		return (SMLM_VERIFIER_SCRATCH_TOO_SMALL);
	map = scratch;
	for (i = 0; i < map_bytes; i++)
		map[i] = 0;

	if (!references_start(code, &offset)) {
		*breach = (smlm_breach_t){ .kind = SMLM_BREACH_CONSTANT,
		    .constant = {
			.rule = SMLM_IMAGE_CONSTANT_RULE_CONSTANT_REFERENCE_NOT_START,
			.offset = offset,
		    } };
		return (SMLM_BREACHED);
	}
	mark_edges(code, map);
	for (id = 0; id < smlm_code_function_count(code); id++) {
		(void)smlm_code_function(code, smlm_function_id(id), &function);
		if (!walk_balance(code, &function, map, &pc)) {
			*breach = (smlm_breach_t){ .kind = SMLM_BREACH_INSTRUCTION,
			    .instruction = {
				.rule = SMLM_ISA_VERIFIER_RULE_ALLOCATION_EXCEEDS_RESERVATION,
				.function = smlm_function_id(id),
				.pc = smlm_code_units(pc),
			    } };
			return (SMLM_BREACHED);
		}
	}
	return (SMLM_VERIFIED);
}

/*
 * constant_reference_not_start: whether every reference word of every
 * constant is null or an image reference to the header of a constant, as
 * the start map records.  False with *offset the byte offset of the first
 * constant, in section order, that holds one which is not: a process block
 * word, an offset inside an object or at no word, or past the section.
 * Admission kept every constant complete under a shape it describes, so the
 * walk by header sizes meets every object, and a reference lies where the
 * shape's bitmap marks one: each payload word of a bitmap shape, or each
 * slot of each element of a run, which repeats the element's bitmap.
 */
static bool
references_start(const smlm_code_t *code, uint32_t *offset)
{
	smlm_constants_t k;
	smlm_description_t d;
	uint32_t at, header, i, size, slot, slots, value;

	k = smlm_code_constants(code);
	for (at = 0; at < k.words; at += 1 + size) {
		header = constant_word(&k, at);
		size = header &
		    ((UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS) - 1);
		/* Admission described every header; no description, no slot. */
		if (!smlm_code_describe(code, smlm_shape_id(header >>
		    SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT), &d))
			d = (smlm_description_t){ .count_word = true };
		/* Strings and elements of no slot hold no reference. */
		slots = !d.element ? d.shape.slots : d.count_word ? 0 : d.slots;
		for (i = 0; slots > 0 && i < size; i++) {
			slot = i % slots;
			if ((smlm_code_shape_bitmap(code, d.stated_by, slot / 32) >>
			    slot % 32 & 1) == 0)
				continue;
			value = constant_word(&k, at + 1 + i);
			if (value != 0 && !names_start(&k, value)) {
				*offset = at * SMLM_IMAGE_WORD_BYTES;
				return (false);
			}
		}
	}
	return (true);
}

/*
 * Whether value is an image reference to the header of a constant: the
 * image bit, then a byte offset that is a whole word below the section's
 * end whose start bit is set.  The seeded fault
 * SMLM_VERIFIER_SEED_ANY_IMAGE_WORD drops the start map test, so a reference
 * into the middle of a constant passes.
 */
static bool
names_start(const smlm_constants_t *k, uint32_t value)
{
	uint32_t w;

	if (value >> SMLM_IMAGE_IMAGE_REFERENCE_BIT == 0)
		return (false);
	value &= ~(UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT);
	w = value / SMLM_IMAGE_WORD_BYTES;
	if (value % SMLM_IMAGE_WORD_BYTES != 0 || w >= k->words)
		return (false);
#ifdef SMLM_VERIFIER_SEED_ANY_IMAGE_WORD
	return (true);
#else
	return ((k->starts[w / 32] >> w % 32 & 1) != 0);
#endif
}

/* Word at of the constant section, below its words. */
static uint32_t
constant_word(const smlm_constants_t *k, uint32_t at)
{
	return (smlm_load_le(k->bytes + (size_t)at * SMLM_IMAGE_WORD_BYTES,
	    SMLM_IMAGE_WORD_BYTES));
}

/*
 * Reads the instruction that starts at pc, a start admission found whole:
 * its opcode has a row, and all the bytes of the row's length lie in the code.
 */
static void
read_at(const smlm_code_t *code, uint32_t pc, instruction_t *in)
{
	const uint8_t *bytes = smlm_code_bytes(code);
	smlm_isa_opcode_info_t row = { .length = 0 };
	smlm_operands_t o;

	(void)smlm_isa_opcode_lookup(smlm_opcode_at(bytes, pc), &row);
	smlm_operands_at(bytes + pc, &row, &o);
	*in = (instruction_t){
		.trailing = row.trailing,
		.balance_effect = row.balance_effect,
		.branches = smlm_branches(&row),
		.unit = row.trailing == SMLM_ISA_TRAILING_NONE ? 0 :
		    smlm_trailing_unit(&o),
		.end = pc + row.length,
	};
}

/*
 * Marks every instruction that an edge reaches: the target of every branch, by
 * the one target calculation
 * (load.h).  Admission proved each target a start of its own function, so
 * each lies inside the map.
 */
static void
mark_edges(const smlm_code_t *code, uint8_t *map)
{
	instruction_t in;
	uint32_t at, target;

	for (at = 0; at < smlm_code_length(code).raw; at = in.end) {
		read_at(code, at, &in);
		if (!in.branches)
			continue;
		target = smlm_branch_target(at, in.unit);
		map[target / 8] |= (uint8_t)(1u << (target % 8));
	}
}

/*
 * The words an instruction takes from the reservation: those of the object
 * it creates, with the header (spec/isa `figure`).  A shape operand that
 * names no shape of the table, which admission refuses, takes more than
 * any balance holds, so the pass fails closed.  A receive takes the words of
 * the largest message of the descriptor it names, and fails closed likewise.
 */
static uint32_t
figure(const smlm_code_t *code, const instruction_t *in)
{
	smlm_message_figures_t message;
	smlm_shape_t shape;

	if (in->trailing == SMLM_ISA_TRAILING_DESCRIPTOR)
		return (smlm_code_message(code, in->unit, &message) ?
		    message.words : UINT32_MAX);
	if (!smlm_code_shape(code, smlm_shape_id(in->unit), &shape))
		return (UINT32_MAX);
	return (shape.slots + SMLM_IMAGE_OBJECT_HEADER_WORDS);
}

/*
 * The balance through one function in code order.  Returns false with *pc
 * at the first instruction whose figure exceeds its balance.  A balance is
 * at most the largest count of RESERVE, a trailing unit, and a figure is
 * subtracted only where it fits, so nothing wraps.
 */
static bool
walk_balance(const smlm_code_t *code, const smlm_function_t *function,
    const uint8_t *map, uint32_t *pc)
{
	instruction_t in;
	uint32_t at, balance, need;

	balance = 0;
	for (at = function->entry.raw; at < function->end.raw; at = in.end) {
		if (!SEED_SKIP_TARGET && ((map[at / 8] >> (at % 8)) & 1u))
			balance = 0;
		read_at(code, at, &in);
		switch (in.balance_effect) {
		case SMLM_ISA_BALANCE_ACTION_SETS:
			balance = in.unit;
			break;
		case SMLM_ISA_BALANCE_ACTION_TAKES:
			need = figure(code, &in);
			if (need > balance) {
				*pc = at;
				return (false);
			}
			balance -= need;
			break;
		case SMLM_ISA_BALANCE_ACTION_ENDS:
			balance = 0;
			break;
		case SMLM_ISA_BALANCE_ACTION_PASSES:
			break;
		}
	}
	return (true);
}
