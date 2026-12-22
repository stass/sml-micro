/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The idle's firmware: with no source but the clock, an idle returns at its
 * wake time, no earlier and within the bound, from 0 to twice the delta
 * ahead, a millisecond ahead, and more than half a period ahead across a
 * wrap, where the settling in between must not end it; and one entered with
 * the doorbell rung returns at once.  The block gives the latest return.
 * The seed's idle does not set its deadline and sleeps on to the settling
 * that keeps the clock.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "test_support.h"

#define	NEAR_TICKS	(2u * SMLM_ALIF_HP_TEST_DELTA)
#define	MS		(SMLM_ALIF_HP_TICK_HZ / 1000u)

static smlm_alif_hp_run_t run;
static uint32_t latest;

static void
wakes_at(const char *what, uint64_t distance)
{
	uint64_t wake = smlm_alif_hp_now() + distance, woke;

	smlm_alif_hp_idle_until(wake);
	woke = smlm_alif_hp_now();
	if (woke < wake)
		smlm_alif_hp_test_fail(&run, "woke early",
		    (uint32_t)(wake - woke));
	if (woke - wake > SMLM_ALIF_HP_TEST_LATE)
		smlm_alif_hp_test_fail(&run, what, (uint32_t)(woke - wake));
	if (woke - wake > latest)
		latest = (uint32_t)(woke - wake);
}

void
smlm_alif_hp_firmware(void)
{
	uint64_t before;

	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	__enable_irq();
	smlm_alif_hp_doorbell_clear();
	smlm_alif_hp_test_near_wrap(MS / 2);
	wakes_at("a millisecond ahead", MS);
	for (uint32_t distance = 0; distance <= NEAR_TICKS; distance++) {
		smlm_alif_hp_test_near_wrap(NEAR_TICKS);
		wakes_at("near", distance);
	}
	smlm_alif_hp_test_near_wrap(MS);
	wakes_at("past half a period", ((uint64_t)1 << 31) + 500 * MS);
	smlm_alif_hp_test_word(&run, "latest", latest);

	smlm_alif_hp_doorbell_ring();
	before = smlm_alif_hp_now();
	smlm_alif_hp_idle_until(SMLM_NEVER);
	if (smlm_alif_hp_now() - before > SMLM_ALIF_HP_TEST_LATE)
		smlm_alif_hp_test_fail(&run, "a rung doorbell slept", 0);
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}
