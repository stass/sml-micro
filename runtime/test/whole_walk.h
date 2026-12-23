/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The walk of a message from its first step to its last (codec.h), for a test
 * that asks what it makes of a value.
 */

#ifndef WHOLE_WALK_H
#define WHOLE_WALK_H

#include <stdint.h>

#include "codec.h"

/*
 * Packs the value into record in steps of units units and returns the last
 * one's answer, with the bytes of the encoding in *bytes where it is packed.
 */
static inline smlm_packing_t
whole_walk(const smlm_objects_t *objects, uint32_t descriptor,
    const uint32_t *slots, uint32_t limit, uint32_t units, uint8_t *record,
    uint32_t *bytes)
{
	smlm_message_walk_t w;
	smlm_packing_t answer;

	w.units = units;
	answer = smlm_message_pack_first(&w, objects, descriptor, slots, limit,
	    record);
	while (answer == SMLM_PACKING_GOES_ON) {
		const smlm_message_place_t place = w.place;

		w.units = units;
		answer = smlm_message_pack_next(&w, objects, descriptor, &place);
	}
	if (answer == SMLM_PACKED)
		*bytes = (uint32_t)(w.place.to - record);
	return (answer);
}

#endif /* !WHOLE_WALK_H */
