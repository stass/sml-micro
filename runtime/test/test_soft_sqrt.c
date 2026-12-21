/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The runtime's own square root, which a build for a core with
 * no FPU computes, against this host's, which IEEE 754 requires correctly
 * rounded: the same pattern for every input, or a NaN for both.  The f32
 * root runs on every pattern whose low eight bits are those of a few
 * chosen bytes, which covers every exponent, both signs, subnormals,
 * infinities and NaNs; the real root runs on the edges of each exponent and
 * on patterns from a fixed-seed generator.  The float vectors' square roots
 * run through the runtime built this way in test_process_no_fpu.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "soft_sqrt.h"
#include "unit.h"

/*
 * The sanitizer build, much slower, runs the f32 patterns of one low byte
 * and fewer generated reals; the plain build runs them all.
 */
#ifdef SMLM_SANITIZED
#define	LOW_BYTES	1
#define	GENERATED	1000000
#else
#define	LOW_BYTES	5
#define	GENERATED	20000000
#endif

static bool
f32_agrees(uint32_t x)
{
	float in, out;
	uint32_t want, got;

	memcpy(&in, &x, sizeof(in));
	out = __builtin_sqrtf(in);
	memcpy(&want, &out, sizeof(want));
	got = smlm_soft_sqrt32(x);
	if (out != out ? (got & 0x7fffffffu) > 0x7f800000u : got == want)
		return (true);
	fprintf(stderr, "test_soft_sqrt: sqrt of f32 %08x: %08x, want %08x\n",
	    x, got, want);
	return (false);
}

static bool
f64_agrees(uint64_t x)
{
	double in, out;
	uint64_t want, got;
	const uint64_t magnitude = UINT64_C(0x7fffffffffffffff);
	const uint64_t infinity = UINT64_C(0x7ff0000000000000);

	memcpy(&in, &x, sizeof(in));
	out = __builtin_sqrt(in);
	memcpy(&want, &out, sizeof(want));
	got = smlm_soft_sqrt64(x);
	if (out != out ? (got & magnitude) > infinity : got == want)
		return (true);
	fprintf(stderr, "test_soft_sqrt: sqrt of real %016llx: %016llx, "
	    "want %016llx\n", (unsigned long long)x, (unsigned long long)got,
	    (unsigned long long)want);
	return (false);
}

/* Every f32 pattern whose low byte is one of a few, 2^24 inputs each. */
static void
test_f32(smlm_unit_t *unit)
{
	static const uint8_t low[] = { 0x00, 0x01, 0x55, 0xaa, 0xff };
	uint32_t high;
	size_t i;

	static_assert(LOW_BYTES <= sizeof(low), "a low byte for each run");
	for (i = 0; i < LOW_BYTES; i++) {
		high = 0;
		do {
			if (!f32_agrees(high << 8 | low[i])) {
				SMLM_CHECK(unit, false);
				return;
			}
			high++;
		} while (high < (UINT32_C(1) << 24));
	}
}

/* The step of a xorshift generator: fixed seed, so every run is the same. */
static uint64_t
next(uint64_t *state)
{
	*state ^= *state << 13;
	*state ^= *state >> 7;
	*state ^= *state << 17;
	return (*state);
}

/*
 * The edges of every exponent of the real (its least and greatest
 * significands and their neighbors, both signs), the subnormals near
 * zero, and patterns from the generator.
 */
static void
test_f64(smlm_unit_t *unit)
{
	static const uint64_t edges[] = { 0, 1, 2, 3,
	    UINT64_C(0x000fffffffffffff), UINT64_C(0x000ffffffffffffe),
	    UINT64_C(0x0008000000000000), UINT64_C(0x0007ffffffffffff) };
	uint64_t e, state = UINT64_C(0x9e3779b97f4a7c15), x;
	size_t i, n;

	for (e = 0; e < 0x800; e++) {
		for (i = 0; i < sizeof(edges) / sizeof(edges[0]); i++) {
			x = e << 52 | edges[i];
			if (!f64_agrees(x) || !f64_agrees(x | UINT64_C(1) << 63)) {
				SMLM_CHECK(unit, false);
				return;
			}
		}
	}
	for (n = 0; n < GENERATED; n++) {
		if (!f64_agrees(next(&state))) {
			SMLM_CHECK(unit, false);
			return;
		}
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_f32),
	SMLM_UNIT_CASE(test_f64),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
