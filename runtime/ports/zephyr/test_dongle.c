/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The code of the nRF52840 Dongle's firmware (app.c), with its table, its arena and
 * its program, on a machine of the same core that has none of its pads: the glue's
 * pins are here, and tell of LD1 alone.  A failure that the board would flash
 * fails the run.
 */

#include "app.h"
#include "board.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_run.h"

/* The firmware's code, whose name app.c's build changed. */
[[noreturn]] void	smlm_zephyr_app_main(void);

enum { CHANGES = 9 };

/* A quarter of a second, and how much later the engine may serve it. */
#define	QUARTER		(smlm_zephyr_tick_hz / 4)
#define	LATE		(smlm_zephyr_tick_hz / 100)

static uint32_t changed;
static uint64_t last;

void
smlm_zephyr_main(void)
{
	smlm_zephyr_run_begin(SMLM_ZEPHYR_BUILD);
	smlm_zephyr_app_main();
}

void
smlm_zephyr_app_failed(uint32_t flashes)
{
	smlm_zephyr_run_value("flashes", flashes);
	smlm_zephyr_run_end(SMLM_RUN_RESULT_FAILED, flashes);
}

void
smlm_zephyr_pin_drive(uint32_t pin, bool high)
{
	const uint64_t now = smlm_zephyr_now();
	const uint64_t took = now - last;

	smlm_zephyr_run_value(high ? "dark after ticks" : "lit after ticks",
	    changed == 0 ? 0 : (uint32_t)took);
	if (pin != SMLM_ZEPHYR_LD1 || high != (changed % 2 != 0) ||
	    (changed != 0 && (took < QUARTER || took > QUARTER + LATE)))
		smlm_zephyr_run_end(SMLM_RUN_RESULT_FAILED, changed);
	last = now;
	if (++changed == CHANGES)
		smlm_zephyr_run_end(SMLM_RUN_RESULT_PASSED, 0);
}

void
smlm_zephyr_pin_release(uint32_t pin)
{
	(void)pin;
}

void
smlm_zephyr_pin_claim(uint32_t pin, bool up, bool down)
{
	(void)pin;
	(void)up;
	(void)down;
}

bool
smlm_zephyr_pin_high(uint32_t pin)
{
	(void)pin;
	return (false);
}

void
smlm_zephyr_pin_ask(uint32_t pin, bool high)
{
	(void)pin;
	(void)high;
}

void
smlm_zephyr_pin_forget(uint32_t pin)
{
	(void)pin;
}
