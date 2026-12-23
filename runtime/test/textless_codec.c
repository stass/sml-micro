/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The walks over a value with every byte string taken for a text
 * (fuzz_decode.h): a decode judges no text, so what it makes of any record it
 * accepts encodes to that record under these.
 */

#include "codec.h"
#include "fuzz_decode.h"
#include "utf8.h"

smlm_packing_t	textless_pack_first(smlm_message_walk_t *w,
    const smlm_objects_t *objects, uint32_t descriptor, const uint32_t *slots,
    uint32_t limit, uint8_t *record);
smlm_packing_t	textless_pack_next(smlm_message_walk_t *w,
    const smlm_objects_t *objects, uint32_t descriptor,
    const smlm_message_place_t *place);

static bool
any_bytes(const uint8_t *bytes, uint32_t count)
{
	(void)bytes;
	(void)count;
	return (true);
}

#define	smlm_utf8_valid		any_bytes
#define	smlm_message_pack_first	textless_pack_first
#define	smlm_message_pack_next	textless_pack_next
#include "../src/codec.c"
#include "whole_walk.h"

smlm_packing_t
textless_message_pack(const smlm_objects_t *objects, uint32_t descriptor,
    const uint32_t *slots, uint32_t limit, uint8_t *record, uint32_t *bytes)
{
	return (whole_walk(objects, descriptor, slots, limit,
	    SMLM_ISA_WALK_UNITS, record, bytes));
}
