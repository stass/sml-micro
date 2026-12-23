/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The judge of a text's bytes (utf8.h), against a reference that decodes each
 * sequence by its lengths and its code point.  The compiler's test of
 * String.fromBytes makes the same strings of boundary bytes in the same order
 * and expects the same two figures of the Basis's judge in the evaluator.
 */

#include <string.h>

#include "unit.h"
#include "utf8.h"

/* The bytes of the sequence at bytes, of count bytes, or 0 where it is none. */
static uint32_t
sequence(const uint8_t *bytes, uint32_t count)
{
	static const uint32_t least[] = { 0, 0, 0x80, 0x800, 0x10000 };
	const uint8_t lead = bytes[0];
	const uint32_t length = lead < 0x80 ? 1 : lead >> 5 == 6 ? 2 :
	    lead >> 4 == 14 ? 3 : lead >> 3 == 30 ? 4 : 0;
	uint32_t code = length == 1 ? lead : length == 0 ? 0 :
	    lead & (0x7Fu >> length);

	if (length == 0 || length > count)
		return (0);
	for (uint32_t i = 1; i < length; i++) {
		if (bytes[i] >> 6 != 2)
			return (0);
		code = code << 6 | (bytes[i] & 0x3Fu);
	}
	if (code < least[length] || code > 0x10FFFF ||
	    (code >= 0xD800 && code <= 0xDFFF))
		return (0);
	return (length);
}

static bool
reference(const uint8_t *bytes, uint32_t count)
{
	uint32_t taken;

	for (uint32_t i = 0; i < count; i += taken) {
		taken = sequence(bytes + i, count - i);
		if (taken == 0)
			return (false);
	}
	return (true);
}

/* Every string of one, two and three bytes. */
static void
test_short_strings(smlm_unit_t *unit)
{
	uint32_t differing = 0;

	for (uint32_t count = 1; count <= 3; count++)
		for (uint32_t n = 0; n < UINT32_C(1) << 8 * count; n++) {
			const uint8_t bytes[] = { (uint8_t)n,
			    (uint8_t)(n >> 8), (uint8_t)(n >> 16) };

			differing += smlm_utf8_valid(bytes, count) !=
			    reference(bytes, count);
		}
	SMLM_CHECK_EQ(unit, differing, 0);
}

/*
 * Every first byte at a boundary of the rule, every second one, and every
 * third and fourth at a boundary of a continuation, whole and cut after each
 * byte.  The strings lie behind each count of ASCII bytes below eight, so a
 * sequence starts at every place in a word.
 */
static void
test_boundaries(smlm_unit_t *unit)
{
	static const uint8_t firsts[] = { 0x7F, 0x80, 0xBF, 0xC0, 0xC1, 0xC2,
	    0xDF, 0xE0, 0xE1, 0xEC, 0xED, 0xEE, 0xEF, 0xF0, 0xF1, 0xF3, 0xF4,
	    0xF5, 0xFF };
	static const uint8_t seconds[] = { 0x7F, 0x80, 0x8F, 0x90, 0x9F, 0xA0,
	    0xBF, 0xC0 };
	static const uint8_t others[] = { 0x7F, 0x80, 0xBF, 0xC0 };
	uint32_t differing = 0, digest = 0, valid = 0;

	for (uint32_t n = 0; n < sizeof(firsts) * sizeof(seconds) * 16; n++) {
		const uint8_t bytes[] = {
		    firsts[n / 16 / sizeof(seconds)],
		    seconds[n / 16 % sizeof(seconds)],
		    others[n / 4 % 4], others[n % 4] };

		for (uint32_t count = 1; count <= sizeof(bytes); count++) {
			const bool want = reference(bytes, count);

			for (uint32_t before = 0; before < 8; before++) {
				uint8_t text[8 + sizeof(bytes)];

				memset(text, 'a', before);
				memcpy(text + before, bytes, count);
				differing += smlm_utf8_valid(text,
				    before + count) != want;
			}
			valid += want;
			digest = (digest * 31 + want) % 65521;
		}
	}
	SMLM_CHECK_EQ(unit, differing, 0);
	SMLM_CHECK_EQ(unit, valid, 773);
	SMLM_CHECK_EQ(unit, digest, 14049);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_short_strings),
	SMLM_UNIT_CASE(test_boundaries),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
