/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Compiled programs' cycles under Zephyr (measure_programs.h), on the engine
 * thread and without an engine, as the bare-metal port measures them.
 */

#include <stdbool.h>
#include <stdint.h>

#include "measure.h"
#include "measure_programs.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_run.h"
#include "test_radio.h"

uint32_t smlm_zephyr_no_stack_limit[1];

smlm_measure_edge_t
smlm_measure_edge(void)
{
	uint32_t key = smlm_zephyr_mask(), before, cycles;
	uint64_t tick = smlm_zephyr_now(), now;

	do {
		before = smlm_zephyr_cycles();
		now = smlm_zephyr_now();
	} while (now == tick);
	cycles = smlm_zephyr_cycles();
	smlm_zephyr_unmask(key);
	return ((smlm_measure_edge_t){ .ticks = now, .cycles = cycles,
	    .late = cycles - before });
}

void
smlm_measure_write(const char *text)
{
	smlm_zephyr_run_say(text);
}

[[noreturn]] void
smlm_measure_give_up(uint32_t status, const char *what)
{
	smlm_zephyr_run_say(what);
	smlm_zephyr_run_end(SMLM_RUN_RESULT_FAILED, status);
	__builtin_unreachable();
}

/* The kernel's build counts no event of the board. */
const char *
smlm_measure_event_name(size_t event)
{
	(void)event;
	return (NULL);
}

void
smlm_measure_event_start(size_t event)
{
	(void)event;
}

uint32_t
smlm_measure_event_stop(void)
{
	return (0);
}

/*
 * The figures of every program; in a firmware with a radio twice, before it
 * is started and beside it, so that both are of one link.
 */
void
smlm_zephyr_main(void)
{
	bool passed = true;

	smlm_zephyr_run_begin(SMLM_ZEPHYR_BUILD);
	smlm_zephyr_cycles_start();
	smlm_measure_wait("wait_1ms", smlm_port_test_ms);
	smlm_measure_run_programs();
#ifdef SMLM_ZEPHYR_RADIO
	passed = smlm_zephyr_on_air();
	/* The wait for the radio slept, which stops the counter. */
	smlm_zephyr_cycles_start();
	if (passed)
		smlm_measure_run_programs();
	passed = passed && smlm_zephyr_stayed_on_air();
	smlm_zephyr_off_air();
#endif
	smlm_zephyr_run_end(passed ? SMLM_RUN_RESULT_PASSED :
	    SMLM_RUN_RESULT_FAILED, 0);
}
