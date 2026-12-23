/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * UTF-8, the one rule of the runtime on the bytes of a text.
 */

#ifndef SMLM_UTF8_H
#define SMLM_UTF8_H

#include <stdbool.h>
#include <stdint.h>

/*
 * Whether the count bytes at bytes are UTF-8: sequences whose lengths and
 * code points are those of the definition, so no overlong form, no surrogate
 * and nothing above U+10FFFF.  Reads each byte a bounded number of times and
 * stops in the first sequence that is none.  The seeded faults SMLM_UTF8_SEED_SURROGATE
 * and SMLM_UTF8_SEED_OVERLONG (test/CMakeLists.txt) each accept one kind of
 * such a sequence.
 */
bool		smlm_utf8_valid(const uint8_t *bytes, uint32_t count);

/* Whether byte is one that continues a character and begins none. */
static inline bool
smlm_utf8_continues(uint8_t byte)
{
	return ((byte & 0xC0) == 0x80);
}

#endif /* !SMLM_UTF8_H */
