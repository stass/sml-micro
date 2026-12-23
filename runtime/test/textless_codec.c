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

#include "fuzz_decode.h"
#include "utf8.h"

static bool
any_bytes(const uint8_t *bytes, uint32_t count)
{
	(void)bytes;
	(void)count;
	return (true);
}

#define	smlm_utf8_valid		any_bytes
#define	smlm_message_size	textless_message_size
#define	smlm_message_encode	textless_message_encode
#include "../src/codec.c"
