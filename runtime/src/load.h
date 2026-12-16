/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The one load function of the bytes of admitted code, and the fields of a
 * code unit.  Admission and the interpreter read every code unit and every
 * function word through smlm_load_le and nothing else (design section 9
 * "Execution contract"): the bytes are little-endian at any address, so
 * they need no alignment and the host's byte order does not matter.  The
 * positions and widths of a unit's fields are those of the generated
 * table; called with a constant field, a lookup folds to a constant.
 */

#ifndef SMLM_LOAD_H
#define SMLM_LOAD_H

#include <stddef.h>
#include <stdint.h>

#include "smlm_isa.h"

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

#endif
