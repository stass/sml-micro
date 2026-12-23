/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The one load function of the bytes of admitted code, the fields of a
 * code unit, the one reader of a function word and the one reader of an
 * instruction's operands.  Admission and the interpreter read every code
 * unit and every function word through smlm_load_le and nothing else:
 * the bytes are little-endian at any address, so they need no alignment
 * and the host's byte order does not matter.  The positions and widths of
 * the fields of a unit and of a function word are those of the generated
 * tables; called with a constant field, a lookup folds to a constant.
 * Admission and the interpreter find an instruction's operands, prefix
 * included, through smlm_operands_in and nothing else.
 */

#ifndef SMLM_LOAD_H
#define SMLM_LOAD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_image.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * The unsigned little-endian integer in count bytes, at most four, read one
 * byte at a time.
 */
static inline uint32_t
smlm_load_le(const uint8_t *bytes, uint32_t count)
{
	uint32_t i, value;

	value = 0;
	for (i = count; i > 0; i--)
		value = value << 8 | bytes[i - 1];
	return (value);
}

/*
 * The word whose bytes are in the order of the core, at any address.  A copy of
 * a constant size is one load on a core that loads an unaligned word.
 */
static inline uint32_t
smlm_load_word(const uint8_t *bytes)
{
	uint32_t word;

	__builtin_memcpy(&word, bytes, sizeof(word));
	return (word);
}

/*
 * The width bits of value from bit shift up; a field may be as wide as the
 * word, where a mask of (1 << width) - 1 would shift by 32.
 */
static inline uint32_t
smlm_bits(uint32_t value, uint32_t shift, uint32_t width)
{
	uint32_t mask;

	mask = width >= 32 ? UINT32_MAX : (UINT32_C(1) << width) - 1;
	return (value >> shift & mask);
}

/*
 * The code unit at pc of the bytes of a code section.  The caller knows pc
 * is below the count of units: admission checks it, and the interpreter
 * reads only where admission found an instruction.
 */
static inline uint32_t
smlm_code_unit_at(const uint8_t *code, uint32_t pc)
{
	return (smlm_load_le(code + (size_t)pc * SMLM_ISA_CODE_UNIT_BYTES,
	    SMLM_ISA_CODE_UNIT_BYTES));
}

/*
 * The generated lookups below are called with members of their
 * enumerations, and each member has its row, so they find it.
 */

static inline uint32_t
smlm_unit_field(uint32_t unit, smlm_isa_word_field_t field)
{
	smlm_isa_word_field_info_t info = { .width = 0 };

	(void)smlm_isa_word_field_lookup(field, &info);
	return (smlm_bits(unit, info.shift, info.width));
}

static inline uint32_t
smlm_unit_field_width(smlm_isa_word_field_t field)
{
	smlm_isa_word_field_info_t info = { .width = 0 };

	(void)smlm_isa_word_field_lookup(field, &info);
	return (info.width);
}

/*
 * The window that the trailing unit of a window load names: its width, the
 * width field plus one, from 1 to 64; its displacement in bits; and the
 * slots its value fills, one for a width up to a slot's bits and two above.
 * Every value of the unit names a window.
 */
static inline uint32_t
smlm_window_field(uint32_t unit, smlm_isa_window_field_t field)
{
	smlm_isa_window_field_info_t info = { .width = 0 };

	(void)smlm_isa_window_field_lookup(field, &info);
	return (smlm_bits(unit, info.shift, info.width));
}

static inline uint32_t
smlm_window_width(uint32_t unit)
{
	return (smlm_window_field(unit, SMLM_ISA_WINDOW_FIELD_WIDTH) + 1);
}

static inline uint32_t
smlm_window_displacement(uint32_t unit)
{
	return (smlm_window_field(unit, SMLM_ISA_WINDOW_FIELD_DISPLACEMENT));
}

static inline uint32_t
smlm_window_slots(uint32_t unit)
{
	return ((smlm_window_width(unit) + SMLM_ISA_SLOT_BITS - 1) /
	    SMLM_ISA_SLOT_BITS);
}

/*
 * The function table of a code section: count function words, one after
 * the other from words.
 */
typedef struct smlm_function_table smlm_function_table_t;

struct smlm_function_table {
	const uint8_t	*words;
	uint32_t	 count;
};

/* What a function word holds: the function's entry and its last slot. */
typedef struct smlm_function_word smlm_function_word_t;

struct smlm_function_word {
	smlm_code_units_t	entry;
	smlm_words_t		last_slot;
};

/* The bytes of a function word, or 0 without its row in the table. */
static inline uint32_t
smlm_function_word_bytes(void)
{
	smlm_image_word_info_t info = { .bytes = 0 };

	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &info);
	return (info.bytes);
}

/* The bits of field in word, a function word. */
static inline uint32_t
smlm_function_word_field(uint32_t word, smlm_image_word_field_t field)
{
	smlm_image_word_field_info_t info = { .width = 0 };

	(void)smlm_image_word_field_lookup(field, &info);
	return (smlm_bits(word, info.shift, info.width));
}

/*
 * The word of function id of table.  The caller knows id is below the
 * table's count.
 */
static inline smlm_function_word_t
smlm_function_word_at(smlm_function_table_t table, smlm_function_id_t id)
{
	uint32_t bytes, word;

	bytes = smlm_function_word_bytes();
	word = smlm_load_le(table.words + (size_t)id.raw * bytes, bytes);
	return ((smlm_function_word_t){
		.entry = smlm_code_units(smlm_function_word_field(word,
		    SMLM_IMAGE_WORD_FIELD_ENTRY)),
		.last_slot = smlm_words(smlm_function_word_field(word,
		    SMLM_IMAGE_WORD_FIELD_LAST_SLOT)),
	});
}

/*
 * How an array's element lies in the payload: packed, in width bytes, or, for
 * a width of 0, as a run of slots words, which may be none.
 */
typedef struct smlm_element_form {
	uint32_t	width;
	uint32_t	slots;
} smlm_element_form_t;

/*
 * The operands of an instruction as smlm_operands_in() reads them: the
 * opcode field of its instruction word, not yet looked up; A and B with a
 * prefix's nibbles above the word's fields; and word_at, the position of
 * the instruction word, which is the instruction's start or, after a WIDE
 * prefix, the unit after it.  smlm_instruction_end() and
 * smlm_trailing_unit() find the instruction's end and its trailing units.
 * smlm_operands_in() leaves element alone: a step that runs an element access
 * inline sets it as it reads the price (step_price() in steps.h), and its
 * meaning reads the shape table no second time.  No other step reads it.
 */
typedef struct smlm_operands smlm_operands_t;

struct smlm_operands {
	uint32_t		op;
	uint32_t		a;
	uint32_t		b;
	uint32_t		word_at;
	smlm_element_form_t	element;
};

/* Whether unit, the first of an instruction, is a WIDE prefix. */
static inline bool
smlm_is_prefix(uint32_t unit)
{
	return (smlm_unit_field(unit, SMLM_ISA_WORD_FIELD_OP) ==
	    SMLM_ISA_WIDE_PREFIX);
}

/*
 * The position of the instruction word of the instruction that starts at
 * pc: pc, or pc + 1 when pc holds a WIDE prefix, since a prefix and the
 * word after it are one instruction.  Reads the unit at pc alone, so the
 * caller needs to know only that pc is below the count of units.
 */
static inline uint32_t
smlm_word_at(const uint8_t *code, uint32_t pc)
{
	return (smlm_is_prefix(smlm_code_unit_at(code, pc)) ? pc + 1 : pc);
}

/*
 * The one reader of an instruction's operands: admission judges the operands
 * it returns, and the interpreter's steps index slots with them, so the slots
 * admission keeps in the frame are the slots a step uses.  Reads the
 * instruction that starts at pc, whose instruction word the caller knows lies
 * in the code: pc and smlm_word_at(code, pc) are below the count of units.
 * Admission checks both before it reads; the interpreter reads only at
 * instruction starts admission found whole.
 *
 * prefixed says whether the instruction starts with a WIDE prefix, which the
 * caller found by its first unit (smlm_is_prefix(), or an opcode byte that is
 * the prefix's).  A prefix's nibbles are the high nibbles of A and B.  The word
 * after a prefix is read as an instruction word whatever it holds; that a
 * second prefix there is no opcode is the caller's to judge.
 *
 * The interpreter passes a constant: a dispatch knows the form of the
 * instruction it selected, so a step tests for no prefix.  Always inlined: a
 * step that a profile finds rare is otherwise built to call it.
 */
[[gnu::always_inline]] static inline void
smlm_operands_in(const uint8_t *code, uint32_t pc, bool prefixed,
    smlm_operands_t *o)
{
	uint32_t prefix, word;

	o->word_at = prefixed ? pc + 1 : pc;
	word = smlm_code_unit_at(code, o->word_at);
	o->op = smlm_unit_field(word, SMLM_ISA_WORD_FIELD_OP);
	o->a = smlm_unit_field(word, SMLM_ISA_WORD_FIELD_A);
	o->b = smlm_unit_field(word, SMLM_ISA_WORD_FIELD_B);
	if (!prefixed)
		return;
	prefix = smlm_code_unit_at(code, pc);
	o->a |= smlm_unit_field(prefix, SMLM_ISA_WORD_FIELD_A) <<
	    smlm_unit_field_width(SMLM_ISA_WORD_FIELD_A);
	o->b |= smlm_unit_field(prefix, SMLM_ISA_WORD_FIELD_B) <<
	    smlm_unit_field_width(SMLM_ISA_WORD_FIELD_B);
}

/* smlm_operands_in() of an instruction whose form its first unit says. */
static inline void
smlm_operands_at(const uint8_t *code, uint32_t pc, smlm_operands_t *o)
{
	smlm_operands_in(code, pc,
	    smlm_is_prefix(smlm_code_unit_at(code, pc)), o);
}

/*
 * A trailing unit read as two's complement: the delta of a branch, or the
 * constant of a signed addition.  unit is a code unit, as
 * smlm_code_unit_at() returns it: below 2^(8 * SMLM_ISA_CODE_UNIT_BYTES).
 * A unit is narrower than 32 bits, so every value fits an int32_t.
 */
static_assert(SMLM_ISA_CODE_UNIT_BYTES < 4,
    "a signed unit must fit an int32_t");

static inline int32_t
smlm_signed_unit(uint32_t unit)
{
	uint32_t sign;

	sign = UINT32_C(1) << (8 * SMLM_ISA_CODE_UNIT_BYTES - 1);
	return ((int32_t)unit - (int32_t)((unit & sign) << 1));
}

/*
 * The one branch-target calculation.  A branch's trailing unit is a delta;
 * the branch lands at end, the PC just past it, moved by the delta, the sum
 * taken modulo 2^32.  Admission refuses a branch unless that target is an
 * instruction start of the branch's function, and the interpreter's branch
 * steps go there unchecked, so the target admission proves is the target a
 * step takes.
 */
static inline uint32_t
smlm_branch_target(uint32_t end, uint32_t unit)
{
	return (end + (uint32_t)smlm_signed_unit(unit));
}

/*
 * The trailing unit i, from 0, of the instruction whose operands are *o.  The
 * caller knows that its trailing kind has more than i units and that they lie
 * in the code.
 */
static inline uint32_t
smlm_trailing_unit(const uint8_t *code, const smlm_operands_t *o, uint32_t i)
{
	return (smlm_code_unit_at(code, o->word_at + 1 + i));
}

/*
 * The PC just past the instruction whose operands are *o, its trailing kind
 * having trailing units.
 */
static inline uint32_t
smlm_instruction_end(const smlm_operands_t *o, uint32_t trailing)
{
	return (o->word_at + 1 + trailing);
}

/*
 * Where the branch whose operands are *o goes: its delta is its one trailing
 * unit.
 */
static inline uint32_t
smlm_instruction_target(const uint8_t *code, const smlm_operands_t *o)
{
	return (smlm_branch_target(smlm_instruction_end(o, 1),
	    smlm_trailing_unit(code, o, 0)));
}

#endif
