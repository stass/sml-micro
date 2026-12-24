/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of the app slot's header: what the first erase unit of the slot
 * says of the image after it.  The unit is untrusted input.  Freestanding,
 * with no static state.
 */

#ifndef SMLM_SLOT_HEADER_H
#define SMLM_SLOT_HEADER_H

#include <stddef.h>
#include <stdint.h>

#include "smlm_slot.h"

/* The image that a present header states: its bytes and their SHA-256. */
typedef struct smlm_slot_program smlm_slot_program_t;

struct smlm_slot_program {
	uint32_t	length;
	uint8_t		digest[SMLM_SLOT_HEADER_DIGEST_SIZE];
};

/*
 * The slot's state from the unit_bytes bytes of its first erase unit, with no
 * look at the image.  For SMLM_SLOT_SLOT_STATE_PRESENT it fills *out, whose
 * length is at most capacity; for any other state it leaves *out alone.
 */
smlm_slot_slot_state_t	smlm_slot_read_header(const uint8_t *unit,
    size_t unit_bytes, uint32_t capacity, smlm_slot_program_t *out);

#endif /* !SMLM_SLOT_HEADER_H */
