/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "slot_header.h"
#include "load.h"

/* Whether every byte from first to the unit's end is erased flash. */
static bool
erased_from(const uint8_t *unit, size_t first, size_t unit_bytes)
{
	for (size_t i = first; i < unit_bytes; i++)
		if (unit[i] != SMLM_SLOT_ERASED_BYTE)
			return (false);
	return (true);
}

static_assert(SMLM_SLOT_HEADER_MAGIC_SIZE == sizeof(uint32_t));
static_assert(SMLM_SLOT_HEADER_FORMAT_SIZE == sizeof(uint32_t));
static_assert(SMLM_SLOT_HEADER_LENGTH_SIZE == sizeof(uint32_t));

/* The number of the header's field at offset. */
static uint32_t
field(const uint8_t *unit, size_t offset)
{
	return (smlm_load_le(unit + offset, sizeof(uint32_t)));
}

smlm_slot_slot_state_t
smlm_slot_read_header(const uint8_t *unit, size_t unit_bytes,
    uint32_t capacity, smlm_slot_program_t *out)
{
	uint32_t length;

	if (unit_bytes < SMLM_SLOT_HEADER_SIZE)
		return (SMLM_SLOT_SLOT_STATE_FOREIGN);
#ifndef SMLM_SLOT_SEED_REST
	if (!erased_from(unit, SMLM_SLOT_HEADER_SIZE, unit_bytes))
		return (SMLM_SLOT_SLOT_STATE_FOREIGN);
#endif
	if (erased_from(unit, 0, SMLM_SLOT_HEADER_SIZE))
		return (SMLM_SLOT_SLOT_STATE_NONE);
	if (field(unit, SMLM_SLOT_HEADER_MAGIC_OFFSET) != SMLM_SLOT_MAGIC)
		return (SMLM_SLOT_SLOT_STATE_FOREIGN);
#ifndef SMLM_SLOT_SEED_FORMAT
	if (field(unit, SMLM_SLOT_HEADER_FORMAT_OFFSET) != SMLM_SLOT_FORMAT)
		return (SMLM_SLOT_SLOT_STATE_FOREIGN);
#endif
	length = field(unit, SMLM_SLOT_HEADER_LENGTH_OFFSET);
#ifndef SMLM_SLOT_SEED_CAPACITY
	if (length > capacity)
		return (SMLM_SLOT_SLOT_STATE_FOREIGN);
#else
	(void)capacity;
#endif
	out->length = length;
	__builtin_memcpy(out->digest, unit + SMLM_SLOT_HEADER_DIGEST_OFFSET,
	    SMLM_SLOT_HEADER_DIGEST_SIZE);
	return (SMLM_SLOT_SLOT_STATE_PRESENT);
}
