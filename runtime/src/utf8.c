/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The judge of a text's bytes (utf8.h). */

#include "utf8.h"

/* The top bit of each byte of a word, clear in every ASCII character. */
#define	ABOVE_ASCII	UINT32_C(0x80808080)

/* The values of a byte that continues a sequence. */
enum { LEAST = 0x80, MOST = 0xBF };

/*
 * The bytes that follow lead in its sequence, or 0 for a byte above ASCII
 * that leads none, with the least and the most value of the first of them:
 * narrower than any other continuation's where the rest would be an overlong
 * form, a surrogate or a code point above the last.  Part of the loop below,
 * which calls it for each character above ASCII.
 */
[[gnu::always_inline]] static inline uint32_t
followers(uint8_t lead, uint8_t *least, uint8_t *most)
{
	*least = LEAST;
	*most = MOST;
	/* 0xC0 and 0xC1 lead the overlong forms of ASCII alone. */
	if (lead < 0xC2)
		return (0);
	if (lead < 0xE0)
		return (1);
	if (lead < 0xF0) {
#ifndef SMLM_UTF8_SEED_OVERLONG
		if (lead == 0xE0)
			*least = 0xA0;
#endif
#ifndef SMLM_UTF8_SEED_SURROGATE
		if (lead == 0xED)
			*most = 0x9F;
#endif
		return (2);
	}
	if (lead > 0xF4)
		return (0);
	if (lead == 0xF0)
		*least = 0x90;
	if (lead == 0xF4)
		*most = 0x8F;
	return (3);
}

bool
smlm_utf8_valid(const uint8_t *bytes, uint32_t count)
{
	uint32_t follow, i = 0, word;
	uint8_t least, most;

	while (i < count) {
		if (bytes[i] < LEAST) {
			/* Most text is ASCII, four characters at a time. */
			for (i++; count - i >= sizeof(word); i += sizeof(word)) {
				__builtin_memcpy(&word, bytes + i, sizeof(word));
				if ((word & ABOVE_ASCII) != 0)
					break;
			}
			continue;
		}
		follow = followers(bytes[i], &least, &most);
		if (follow == 0 || follow >= count - i || bytes[i + 1] < least ||
		    bytes[i + 1] > most)
			return (false);
		for (uint32_t k = 2; k <= follow; k++)
			if (bytes[i + k] < LEAST || bytes[i + k] > MOST)
				return (false);
		i += 1 + follow;
	}
	return (true);
}
