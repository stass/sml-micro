/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The code of the nRF52840 Dongle's firmware (app.c), with its table, its arena and
 * its program, on a machine of the same core that has none of its pads: the glue's
 * pins and channels are here.  Either program passes the run, one by the changes of
 * LD1 and the other by one fade of LD2.  A failure that the board would flash fails
 * the run.
 */

#include "app.h"
#include "board.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_run.h"

/* The firmware's code, whose name app.c's build changed. */
[[noreturn]] void	smlm_zephyr_app_main(void);

enum { CHANGES = 9, FADE_STEPS = 250 };

/* A quarter of a second, and how much later the engine may serve it. */
#define	QUARTER		(smlm_zephyr_tick_hz / 4)
#define	LATE		(smlm_zephyr_tick_hz / 100)

/* The same of a fade, a step at each hundredth of a second. */
#define	FADE		(smlm_zephyr_tick_hz / 100 * FADE_STEPS)
#define	FADE_LATE	(smlm_zephyr_tick_hz / 10)

static uint32_t changed;
static uint64_t last;

/* What LD2 did: the waves of its red, and the steps of the last that were lit. */
static uint32_t waves, lit = UINT32_MAX;
static uint64_t first;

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

/* No unit runs here, so none has to stop. */
void
smlm_zephyr_pwm_later(uint32_t output, uint64_t at)
{
	if (at != UINT64_MAX)
		smlm_zephyr_pwm_due(output);
}

/*
 * The red is lit throughout and then a step darker at each tick, until it is dark
 * throughout, 250 ticks after the first.
 */
void
smlm_zephyr_pwm_set(uint32_t output, uint32_t period, uint32_t pulse,
    bool inverted)
{
	const uint32_t low = inverted ? pulse : period - pulse;
	uint64_t took;

	if (output != 0 || pulse == 0)
		return;
	if (waves == 0)
		first = smlm_zephyr_now();
	waves++;
	if (low >= lit) {
		smlm_zephyr_run_value("a step that is no darker", waves);
		smlm_zephyr_run_end(SMLM_RUN_RESULT_FAILED, waves);
	}
	lit = low;
	if (low != 0)
		return;
	took = smlm_zephyr_now() - first;
	smlm_zephyr_run_value("a fade's ticks", (uint32_t)took);
	if (waves != FADE_STEPS + 1 || took < FADE || took > FADE + FADE_LATE)
		smlm_zephyr_run_end(SMLM_RUN_RESULT_FAILED, waves);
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
