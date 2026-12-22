/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The check of a measurement window (window.h) on the host: windows that
 * agree with the GRTC to within a tick are accepted, and a stopped counter,
 * one stopped for part of the window, a core at half its clock, a window
 * too short to tell and a window past the counter's wrap are refused.
 * Built also with the wrap's seed, where the last is accepted and the test
 * fails.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#include "window.h"

/* The core at 128 MHz against a tick of a microsecond. */
#define	PER_TICK	((uint32_t)128)
/* The first whole tick past the 32-bit counter's wrap: 33.5 seconds. */
#define	WRAP_TICKS	(((uint64_t)1 << 32) / PER_TICK)

static int failures;

static void
expect(const char *name, uint64_t ticks, uint32_t cycles, bool want)
{
	bool got = smlm_nrf54l15_window_agrees(ticks, cycles, PER_TICK);

	if (got != want) {
		printf("test_window: %s: got %s, want %s\n", name,
		    got ? "accepted" : "refused", want ? "accepted" : "refused");
		failures++;
	}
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
	if (failures == 0)
		printf("test_window: ok\n");
	return (failures == 0 ? 0 : 1);
}
