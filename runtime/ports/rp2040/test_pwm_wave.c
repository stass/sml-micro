/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The counts of a PWM wave (pwm_wave.h) on the host, over each period about the
 * longest of each divider and many between, up to the greatest 32-bit number, and
 * the high times about both ends of each: the wave is judged in 64 bits by what
 * it promises, the nearest that the least divider makes.  The seed makes each
 * high time one count longer, and the test fails.
 */

#include <stdio.h>

#include "pwm_wave.h"

static unsigned wrong;

static uint64_t
distance(uint64_t a, uint64_t b)
{
	return (a > b ? a - b : b - a);
}

/* What the wave of a period must be, stated apart from the code under test. */
static bool
right(uint32_t period, uint32_t high)
{
	smlm_rp2040_wave_t wave = { .divider = 0 };
	const bool made = smlm_rp2040_wave_of(period, high, &wave);
	uint64_t count, level, period_ns, high_ns;

	if (period < 1000 || period > UINT64_C(255) * 8 * 65535)
		return (!made && wave.divider == 0);
	if (!made) {
		/* The nearest count to the high time is an end it is not at. */
		count = (period + UINT64_C(8) * 65535 - 1) / (8 * 65535) * 8;
		level = (2 * (uint64_t)high + count) / (2 * count);
		return (high != 0 && high != period && (level == 0 ||
		    level == (2 * (uint64_t)period + count) / (2 * count)));
	}
	count = wave.divider * UINT64_C(8);
	period_ns = wave.counts * count;
	high_ns = wave.level * count;
	return (wave.divider != 0 && 2 * distance(period_ns, period) <= count &&
	    2 * distance(high_ns, high) <= count &&
	    (wave.divider == 1 || (count - 8) * 65535 < period) &&
	    (wave.level == 0) == (high == 0) &&
	    (wave.level == wave.counts) == (high == period));
}

static void
about(uint32_t period)
{
	const uint32_t highs[] = { 0, 1, 3, 4, 5, 8, 1019, 1020, 1021, 2040,
	    period / 3, period / 2, period - 2041, period - 1021, period - 1020,
	    period - 8, period - 5, period - 4, period - 3, period - 1, period };

	for (unsigned i = 0; i < sizeof(highs) / sizeof(highs[0]); i++)
		if (highs[i] <= period && !right(period, highs[i])) {
			if (wrong++ < 10)
				printf("wrong: %u high of %u\n", highs[i],
				    period);
		}
}

int
main(void)
{
	for (uint32_t divider = 0; divider <= 256; divider++)
		for (uint32_t near = 0; near < 9; near++)
			about(divider * 8 * 65535 + near - 4);
	for (uint32_t period = 0; period < 3000; period++)
		about(period);
	for (uint64_t period = 3000; period <= UINT32_MAX; period += 10007)
		about((uint32_t)period);
	about(INT32_MAX);
	about(UINT32_MAX);
	return (wrong != 0);
}
