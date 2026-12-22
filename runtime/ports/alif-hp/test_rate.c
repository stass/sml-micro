/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The clock's rate, against the host's.  The block gives two marks of the
 * engine's clock SMLM_ALIF_HP_WAIT_SECONDS apart, each sent as soon as it is
 * read, and the tick's rate as built; the runner's host compares the ticks
 * between the marks with its own time.  Between them the firmware reads no
 * clock and arms nothing, so only the settlings that the compare brings
 * keep the time across the counter's wraps; the first comes just after the
 * first mark.  The wait is on the core's cycle counter, whose cycles across
 * it the block gives too.  An alarm disarmed throughout must not stop.
 *
 * The seeds: a compare that interrupts only while a deadline is set loses the
 * periods, and a tick rate halved is off by a factor of two.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "test_support.h"

/* Counts the core's cycles until this many have passed. */
static uint64_t
wait_cycles(uint64_t cycles)
{
	uint32_t last = DWT->CYCCNT;
	uint64_t waited = 0;

	while (waited < cycles) {
		uint32_t count = DWT->CYCCNT;

		waited += (uint32_t)(count - last);
		last = count;
	}
	return (waited);
}

void
smlm_alif_hp_firmware(void)
{
	smlm_alif_hp_run_t run;
	smlm_engine_t *engine;
	uint64_t cycles;
	uint32_t since;

	smlm_alif_hp_clock_start(0);
	run = smlm_alif_hp_run_begin(SMLM_ALIF_HP_BUILD);
	__enable_irq();
	engine = smlm_alif_hp_test_engine(&run);
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
	since = DWT->CYCCNT;
	__ISB();
	if (DWT->CYCCNT == since)
		smlm_alif_hp_test_fail(&run, "the cycle counter stands still",
		    since);

	smlm_alif_hp_test_word(&run, "tick hz", SMLM_ALIF_HP_TICK_HZ);
	smlm_alif_hp_test_near_wrap(SMLM_ALIF_HP_BUS_HZ / 100);
	smlm_alif_hp_alarm(SMLM_NEVER);
	smlm_alif_hp_test_time(&run, "mark", smlm_alif_hp_now());
	cycles = wait_cycles((uint64_t)SMLM_ALIF_HP_WAIT_SECONDS *
	    SMLM_ALIF_HP_BUS_HZ);
	smlm_alif_hp_test_time(&run, "mark", smlm_alif_hp_now());
	smlm_alif_hp_test_time(&run, "cycles", cycles);
	if (smlm_alif_hp_test_stopped(engine))
		smlm_alif_hp_test_fail(&run, "a disarmed alarm stopped", 0);
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}
