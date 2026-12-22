/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The period of the engine's clock (src/period.h) against the division it
 * stands for: after every reading of a clock that never goes back, the
 * period is the reading divided by the length, and it is entered exactly
 * when that quotient grows.  Every pair of readings of short clocks, then
 * readings at and beside the boundaries of long ones, up to the clock's end,
 * and random ones with the jumps of a device that slept.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "period.h"
#include "unit.h"

/* The quotient a reading must give; no length is one period for ever. */
static uint64_t
quotient(uint64_t clock, uint64_t length)
{
	return (length != 0 ? clock / length : 0);
}

/* Takes p to clock: whether what it says then is what the division says. */
static bool
follows(smlm_period_t *p, uint64_t clock)
{
	uint64_t before = p->index;
	uint64_t want = quotient(clock, p->length);
	bool entered = smlm_period_advance(p, clock);

	return (p->index == want && entered == (want != before) &&
	    clock < p->end);
}

static void
test_every_pair(smlm_unit_t *unit)
{
	for (uint64_t length = 0; length <= 12; length++)
		for (uint64_t first = 0; first <= 60; first++)
			for (uint64_t second = first; second <= 60; second++) {
				smlm_period_t p = smlm_period_first(length);

				SMLM_CHECK(unit, follows(&p, first));
				SMLM_CHECK(unit, follows(&p, second));
			}
}

/* The lengths where a word fills, a 1 ms period at 400 MHz, and the last. */
static const uint64_t lengths[] = {
	1, 2, 3, 400000, UINT32_MAX, (uint64_t)1 << 32,
	((uint64_t)1 << 32) + 1, ((uint64_t)1 << 61) - 1, (uint64_t)1 << 61,
	SMLM_CLOCK_END / 2, SMLM_CLOCK_END / 2 + 1, SMLM_CLOCK_END - 1,
	SMLM_CLOCK_END,
};

/*
 * From the clock's start, from past 2^32 and from near its end: the readings
 * just before, at and after a boundary, the same reading again, and one many
 * periods on.
 */
static void
test_boundaries(smlm_unit_t *unit)
{
	static const uint64_t from[] = { 0, UINT32_MAX,
	    ((uint64_t)1 << 32) + 12345, SMLM_CLOCK_END - 3, SMLM_CLOCK_END };

	for (size_t l = 0; l < sizeof(lengths) / sizeof(lengths[0]); l++)
		for (size_t f = 0; f < sizeof(from) / sizeof(from[0]); f++) {
			smlm_period_t p = smlm_period_first(lengths[l]);
			uint64_t clock = from[f];

			for (uint32_t i = 0; i < 40; i++) {
				SMLM_CHECK(unit, follows(&p, clock));
				SMLM_CHECK(unit, follows(&p, clock));
				if (i % 4 == 0)
					clock = p.end - 1;
				else if (i % 4 == 3)
					clock += lengths[l] / 2 * 5 + 1;
				else
					clock++;
				if (clock > SMLM_CLOCK_END)
					clock = SMLM_CLOCK_END;
			}
		}
}

/* A xorshift generator: the same readings on every run. */
static uint64_t
next_random(uint64_t *state)
{
	*state ^= *state << 13;
	*state ^= *state >> 7;
	*state ^= *state << 17;
	return (*state);
}

/* A value of 1 to 62 random bits, so short ones are as frequent as long. */
static uint64_t
random_ticks(uint64_t *state)
{
	uint64_t bits = next_random(state);

	return (bits >> (2 + next_random(state) % 62));
}

static void
test_random(smlm_unit_t *unit)
{
	uint64_t state = 0x9e3779b97f4a7c15u;

	for (uint32_t run = 0; run < 20000; run++) {
		uint64_t length = random_ticks(&state);
		smlm_period_t p = smlm_period_first(length);
		uint64_t clock = random_ticks(&state);

		for (uint32_t i = 0; i < 50; i++) {
			SMLM_CHECK(unit, follows(&p, clock));
			clock += random_ticks(&state);
			if (clock > SMLM_CLOCK_END)
				clock = SMLM_CLOCK_END;
		}
	}
}

/*
 * The counting test of the division: a reading inside the period leaves its
 * number alone, a wrong one here, so nothing is divided for it; the first
 * reading past the period divides and puts it right.
 */
static void
test_divides_once(smlm_unit_t *unit)
{
	smlm_period_t p = smlm_period_first(10);

	p.index = 77;
	for (uint64_t clock = 0; clock < 10; clock++) {
		SMLM_CHECK(unit, !smlm_period_advance(&p, clock));
		SMLM_CHECK(unit, p.index == 77);
	}
	SMLM_CHECK(unit, smlm_period_advance(&p, 35));
	SMLM_CHECK(unit, p.index == 3);
}

/* No length: one period, which no clock value ends. */
static void
test_no_period(smlm_unit_t *unit)
{
	smlm_period_t p = smlm_period_first(0);

	SMLM_CHECK(unit, follows(&p, 0));
	SMLM_CHECK(unit, follows(&p, SMLM_CLOCK_END));
	SMLM_CHECK(unit, p.end == UINT64_MAX);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_every_pair),
	SMLM_UNIT_CASE(test_boundaries),
	SMLM_UNIT_CASE(test_random),
	SMLM_UNIT_CASE(test_divides_once),
	SMLM_UNIT_CASE(test_no_period),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
