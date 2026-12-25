/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * How the runtime reads admitted code: the load of a little-endian number of
 * any size, the one reader of a function word and the one reader of an
 * instruction, whose trailing unit is loaded whole.  Every number lies at any
 * address, its low byte first, so the bytes need no alignment and the host's
 * byte order does not matter.  The positions and widths of the fields of a
 * function word, the places of an instruction's operands and the bytes it
 * takes are those of the generated tables; called with a constant field or a
 * constant row, a lookup folds to a constant.  Admission and the interpreter
 * find an instruction's operands through smlm_operands_at and nothing else.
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
 * The unsigned little-endian integer in count bytes, at most four: a whole word
 * in one load, any other count one byte at a time.
 */
static inline uint32_t
smlm_load_le(const uint8_t *bytes, uint32_t count)
{
	uint32_t i, value;

	if (count == sizeof(uint32_t)) {
		value = smlm_load_word(bytes);
		return (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__ ?
		    __builtin_bswap32(value) : value);
	}
	value = 0;
	for (i = count; i > 0; i--)
		value = value << 8 | bytes[i - 1];
	return (value);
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
 * The operands of an instruction as smlm_operands_at() reads them: its opcode;
 * A and B, 0 where its row gives the field no role; and trailing, its first
 * byte after them, where its trailing kind begins, which smlm_trailing_unit()
 * and smlm_trailing_byte() read.  It is the address and no offset, so no reader
 * can count it from another byte than the one it was found from.
 * smlm_operands_at() leaves element alone: a step that runs an element access
 * inline sets it as it reads the price (step_price() in steps.h), and its
 * meaning reads the shape table no second time.  No other step reads it.
 */
typedef struct smlm_operands smlm_operands_t;

struct smlm_operands {
	uint32_t		op;
	uint32_t		a;
	uint32_t		b;
	const uint8_t		*trailing;
	smlm_element_form_t	element;
};

/*
 * The opcode of the instruction that starts at pc, which the caller knows is
 * below the bytes of the code.
 */
static inline uint8_t
smlm_opcode_at(const uint8_t *code, uint32_t pc)
{
	return (code[pc]);
}

/*
 * The operand byte that field names, of the instruction whose first byte at
 * points at.  The caller knows that the instruction's row gives field a role
 * and that the instruction lies in the code: the byte after a shorter
 * instruction may lie past the code.
 */
[[gnu::always_inline]] static inline uint32_t
smlm_operand_at(const uint8_t *at, smlm_isa_operand_field_t field)
{
	smlm_isa_operand_field_info_t info = { .at = 0 };

	/* Every member of the enumeration has its row. */
	(void)smlm_isa_operand_field_lookup(field, &info);
	return (at[info.at]);
}

/*
 * The one reader of an instruction's operands: admission judges the operands
 * it returns, and the interpreter's steps index slots with them, so the slots
 * admission keeps in the frame are the slots a step uses.  Reads the
 * instruction whose first byte at points at and which has the given row, the
 * row of the opcode there; all row->length bytes of it lie in the code.
 * Admission checks both before it reads; the interpreter reads only at
 * instruction starts admission found whole.  Reads the bytes of A and B that the row names and no other.
 * Always inlined: with a constant row, each operand is one load at a constant
 * distance from at.
 */
[[gnu::always_inline]] static inline void
smlm_operands_at(const uint8_t *at, const smlm_isa_opcode_info_t *row,
    smlm_operands_t *o)
{
	smlm_isa_trailing_info_t trailing = { .bytes = 0 };

	/* Every trailing kind has its row. */
	(void)smlm_isa_trailing_lookup(row->trailing, &trailing);
	o->op = row->number;
	o->a = row->a == SMLM_ISA_OPERAND_NONE ? 0 :
	    smlm_operand_at(at, SMLM_ISA_OPERAND_FIELD_A);
	o->b = row->b == SMLM_ISA_OPERAND_NONE ? 0 :
	    smlm_operand_at(at, SMLM_ISA_OPERAND_FIELD_B);
	o->trailing = at + row->length - trailing.bytes;
}

/*
 * The trailing unit of the instruction whose operands are *o, which the caller
 * knows has one: a constant, a branch delta, a function, a shape, a descriptor,
 * a need or a window.  A copy of a constant size is one load on a core that loads an
 * unaligned halfword, and a load for each byte on another.
 */
static_assert(SMLM_ISA_TRAILING_UNIT_BYTES == sizeof(uint16_t),
    "a trailing unit is loaded as a halfword");

static inline uint32_t
smlm_trailing_unit(const smlm_operands_t *o)
{
	uint16_t unit;

	__builtin_memcpy(&unit, o->trailing, sizeof(unit));
	if (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
		unit = __builtin_bswap16(unit);
	return (unit);
}

/*
 * The byte after the trailing unit of the instruction whose operands are *o,
 * which the caller knows its trailing kind has: a field's word index, the slot of
 * an element's index or the number of an operation on a device.
 */
static inline uint32_t
smlm_trailing_byte(const smlm_operands_t *o)
{
	return (o->trailing[SMLM_ISA_TRAILING_UNIT_BYTES]);
}

/*
 * The constant that a step adds to a field or to the slot of an index, a shape
 * named before both, the last byte of its instruction, read as two's
 * complement.
 */
static inline int32_t
smlm_trailing_addend(const smlm_operands_t *o)
{
	return ((int8_t)o->trailing[SMLM_ISA_TRAILING_UNIT_BYTES + 1]);
}

/*
 * The slot of a byte's index and the constant added to it, the two bytes of a
 * trailing unit, the second read as two's complement.
 */
static inline uint32_t
smlm_byte_slot(const smlm_operands_t *o)
{
	return (o->trailing[0]);
}

static inline int32_t
smlm_byte_addend(const smlm_operands_t *o)
{
	return ((int8_t)o->trailing[1]);
}

/*
 * A trailing unit read as two's complement: the delta of a branch, or the
 * constant of a signed addition.  unit is as smlm_trailing_unit() returns it,
 * below 2^16.
 */
static inline int32_t
smlm_signed_unit(uint32_t unit)
{
	return ((int16_t)unit);
}

/*
 * Where a branch lands: its trailing unit is a delta that counts from its own
 * first byte, whatever its length.  Both forms below move the place of that
 * byte by smlm_signed_unit() and by nothing else.  smlm_branch_target() gives
 * the target as a PC, the sum taken modulo 2^32: admission refuses a branch
 * unless it is an instruction start of the branch's function.
 * smlm_branch_from() gives it as an address, from that of the branch, and the
 * interpreter's branch steps go there unchecked, so the target admission proves
 * is the target a step takes.  A branch that is not taken goes on past its
 * row's length.
 */
static inline uint32_t
smlm_branch_target(uint32_t pc, uint32_t unit)
{
	return (pc + (uint32_t)smlm_signed_unit(unit));
}

static inline const uint8_t *
smlm_branch_from(const uint8_t *at, uint32_t unit)
{
	return (at + smlm_signed_unit(unit));
}

#endif
