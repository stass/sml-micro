/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The EasyDMA range check (dma.h) on the host, at the bounds of the RAM the
 * port links: ranges that start or end on a bound are accepted, ranges
 * that start below the start, reach past the end by one byte, start at
 * the end or wrap past the address space's end are refused, as are empty
 * ranges and ranges in RRAM.  Built also with the end bound's seed, where
 * the range ending one byte past RAM is accepted and the test fails.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "dma.h"

/*
 * Sample bounds, the linked RAM's as the sections script places it: past
 * the key push area, to the end of 192 KB.  The check takes its bounds as
 * arguments, so its behavior at a bound does not depend on these values.
 */
#define	RAM_START	((uintptr_t)0x20000060u)
#define	RAM_END		((uintptr_t)0x20030000u)
#define	RRAM_ADDRESS	((uintptr_t)0x00001000u)

static int failures;

static void
expect(const char *name, uintptr_t address, size_t bytes, uintptr_t start,
    uintptr_t end, bool want)
{
	bool got = smlm_nrf54l15_dma_range_ok(address, bytes, start, end);

	if (got != want) {
		printf("test_dma: %s: got %s, want %s\n", name,
		    got ? "accepted" : "refused", want ? "accepted" : "refused");
		failures++;
	}
}

static void
test_ram_bounds(void)
{
	expect("whole ram", RAM_START, RAM_END - RAM_START, RAM_START,
	    RAM_END, true);
	expect("first byte", RAM_START, 1, RAM_START, RAM_END, true);
	expect("last byte", RAM_END - 1, 1, RAM_START, RAM_END, true);
	expect("ends at the end", RAM_END - 16, 16, RAM_START, RAM_END, true);
	expect("one byte past the end", RAM_END - 16, 17, RAM_START, RAM_END,
	    false);
	expect("whole ram and one byte", RAM_START, RAM_END - RAM_START + 1,
	    RAM_START, RAM_END, false);
	expect("starts at the end", RAM_END, 1, RAM_START, RAM_END, false);
	expect("starts below the start", RAM_START - 1, 2, RAM_START, RAM_END,
	    false);
	expect("empty", RAM_START, 0, RAM_START, RAM_END, false);
	expect("rram", RRAM_ADDRESS, 16, RAM_START, RAM_END, false);
	expect("largest size", RAM_START, SIZE_MAX, RAM_START, RAM_END, false);
}

/* A RAM that ends at the address space's end: no range wraps past it. */
static void
test_address_space_end(void)
{
	uintptr_t start = UINTPTR_MAX - 0xffu;

	expect("to the space's end", UINTPTR_MAX - 1, 1, start, UINTPTR_MAX,
	    true);
	expect("wraps past the space's end", UINTPTR_MAX - 1, 3, start,
	    UINTPTR_MAX, false);
}

int
main(void)
{
	test_ram_bounds();
	test_address_space_end();
	if (failures == 0)
		printf("test_dma: ok\n");
	return (failures == 0 ? 0 : 1);
}
