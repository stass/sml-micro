/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The first firmware: an engine initialized in arenas the linker script
 * places (FAST in DTCM, NORMAL in SRAM) and run once with no app loaded, on
 * the core as built.  Passes, with status 0, when every call returns
 * what the interface promises for an engine with nothing loaded: the run
 * ends IDLE with no fuel spent and no wake time.
 *
 * The clock and the alarm are this test's own: the clock stands still and
 * the alarm is never armed, because a run with nothing to do hands out no
 * fuel (design section 14, "The alarm").  test_clock.c tests the port's
 * own clock and alarm.
 */

#include <stddef.h>
#include <stdint.h>

#include "an547.h"
#include "smlmicro.h"

static uint64_t
test_now(void *ctx)
{
	(void)ctx;
	return 1;
}

static void
test_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	(void)at;
	smlm_an547_puts("engine: alarm armed by a run that has no work\n");
	smlm_an547_exit(SMLM_AN547_EXIT_FAIL);
}

static int
fail(const char *what, uint32_t value)
{
	smlm_an547_puts("engine: ");
	smlm_an547_puts(what);
	smlm_an547_puts(" ");
	smlm_an547_put_hex(value);
	smlm_an547_puts("\n");
	return SMLM_AN547_EXIT_FAIL;
}

int
smlm_an547_main(void)
{
	static const smlm_port_t port = {
		.now = test_now,
		.alarm = test_alarm,
		.tick_hz = 1000,
	};
	const smlm_config_t config = { .apps = 1 };
	size_t fast = smlm_required(&config, SMLM_MEMORY_FAST);
	size_t normal = smlm_required(&config, SMLM_MEMORY_NORMAL);
	smlm_an547_arena_t place = smlm_an547_arenas();
	const smlm_arena_t arenas[] = {
		{ place.fast, fast, SMLM_MEMORY_FAST },
		{ place.normal, normal, SMLM_MEMORY_NORMAL },
	};
	smlm_engine_t *engine = NULL;
	smlm_err err;
	smlm_result_t result;

	if (fast > place.fast_bytes || normal > place.normal_bytes)
		return fail("arenas too small, FAST needs",
		    (uint32_t)fast);
	err = smlm_init(&engine, arenas, 2, &config, &port);
	if (err != SMLM_OK)
		return fail("smlm_init", (uint32_t)err);
	result = smlm_run(engine, 1000, SMLM_NEVER);
	if (result.reason != SMLM_RUN_IDLE)
		return fail("smlm_run reason", (uint32_t)result.reason);
	if (result.spent != 0)
		return fail("smlm_run spent", (uint32_t)result.spent);
	if (result.wake != SMLM_NEVER)
		return fail("smlm_run wake", (uint32_t)result.wake);
	smlm_an547_puts("engine: initialized and idle\n");
	return SMLM_AN547_EXIT_PASS;
}
