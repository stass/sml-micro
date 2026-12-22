/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The check of a measurement window (measure_window.h) on the host: windows
 * that agree with the clock to within the slack are accepted, and a stopped
 * counter, one stopped for part of the window, a core at half its clock, a
 * window too short to tell and a window past the counter's wrap are
 * refused.  They are run for a clock of many cycles a tick, whose slack is
 * a tick, and for one that ticks with the core, whose slack is many ticks.
 * Built also with the wrap's seed, where the last is accepted and the test
 * fails.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#include "measure_window.h"

/* A core at 128 MHz against a tick of a microsecond. */
#define	PER_TICK	((uint32_t)128)
/* The first whole tick past the 32-bit counter's wrap: 33.5 seconds. */
#define	WRAP_TICKS	(((uint64_t)1 << 32) / PER_TICK)
/* The slack of a clock that ticks once a cycle. */
#define	SLACK		((uint32_t)64)

static int failures;

static void
expect_at(const char *name, uint64_t ticks, uint32_t cycles,
    uint32_t per_tick, uint32_t slack, uint32_t drift, bool want)
{
	bool got = smlm_measure_window_agrees(ticks, cycles, per_tick, slack,
	    drift);

	if (got != want) {
		printf("test_measure_window: %s: got %s, want %s\n", name,
		    got ? "accepted" : "refused", want ? "accepted" : "refused");
		failures++;
	}
}

static void
expect(const char *name, uint64_t ticks, uint32_t cycles, bool want)
{
	expect_at(name, ticks, cycles, PER_TICK, PER_TICK, 0, want);
}

static void
expect_same_rate(const char *name, uint64_t ticks, uint32_t cycles, bool want)
{
	expect_at(name, ticks, cycles, 1, SLACK, 0, want);
}

/* A clock that may part from the core by 50 millionths. */
static void
expect_drift(const char *name, uint64_t ticks, uint32_t cycles, bool want)
{
	expect_at(name, ticks, cycles, PER_TICK, PER_TICK, 50, want);
}

int
main(void)
{
	expect("exact", 1000, 128000, true);
	expect("a tick over", 1000, 128128, true);
	expect("a tick under", 1000, 127872, true);
	expect("a cycle more than a tick over", 1000, 128129, false);
	expect("a cycle more than a tick under", 1000, 127871, false);
	expect("counter stopped", 1000, 0, false);
	expect("counter stopped for two ticks", 1000, 127744, false);
	expect("core at half its clock", 1000, 64000, false);
	expect("no tick", 0, 0, false);
	expect("one tick, counter stopped", 1, 0, false);
	expect("one tick, counter running", 1, 128, false);
	expect("two ticks", 2, 256, true);
	expect("last tick before the wrap", WRAP_TICKS - 1, UINT32_MAX - 127,
	    true);
	expect("a second past the wrap", WRAP_TICKS + 1000000, 128000000,
	    false);
	expect_same_rate("same rate, exact", 1000, 1000, true);
	expect_same_rate("same rate, the slack over", 1000, 1064, true);
	expect_same_rate("same rate, the slack under", 1000, 936, true);
	expect_same_rate("same rate, more than the slack over", 1000, 1065, false);
	expect_same_rate("same rate, more than the slack under", 1000, 935, false);
	expect_same_rate("same rate, as short as the slack", SLACK, 0, false);
	expect_same_rate("same rate, core at half its clock", 1000, 500, false);
	expect_same_rate("same rate, past the wrap", ((uint64_t)1 << 32) + 1000,
	    1000, false);
	expect_drift("drift over a second", 1000000, 128000000 + 128 + 6400,
	    true);
	expect_drift("a cycle past the drift", 1000000, 128000000 + 128 + 6401,
	    false);
	expect_drift("a cycle short of it", 1000000, 128000000 - 128 - 6401,
	    false);
	expect_drift("a short window drifts by nothing", 100, 12800 + 129, false);
	if (failures == 0)
		printf("test_measure_window: ok\n");
	return (failures == 0 ? 0 : 1);
}
