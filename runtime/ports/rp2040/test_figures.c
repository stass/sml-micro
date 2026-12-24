/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's measurement firmware: the interpreter over compiled programs
 * (measure_programs.h), run after the runner's start line inside its result
 * block.  The interpreter and everything it writes lie in SRAM, the programs'
 * images in flash, read through its cache.  Every cycle count lies in a
 * window checked against the timer (measure.h); a refused window ends the
 * run as failed.
 *
 * The watchdog is fed between calls of the interpreter and by every line
 * written, never inside a call: one that does not return ends in BOOTSEL.
 *
 * A status per failure: 3, a window refused; 4, a quantity that cannot be, a
 * program with another result among them.
 */

#include <stddef.h>
#include <stdint.h>

#include "hardware/structs/xip_ctrl.h"

#include "measure.h"
#include "measure_programs.h"
#include "rp2040.h"

enum {
	STARTED = 1,
	ENDED = 2,
};

const uint32_t smlm_rp2040_run_deadline_us = SMLM_RP2040_RUN_DEADLINE_US;

/* The cycles up to SysTick's last reading, and that reading. */
static struct {
	uint32_t	cycles;
	uint32_t	reading;
} counter;

void
smlm_measure_cycles_start(void)
{
	SysTick->LOAD = SysTick_LOAD_RELOAD_Msk;
	SysTick->VAL = 0;
	SysTick->CTRL = SysTick_CTRL_CLKSOURCE_Msk | SysTick_CTRL_ENABLE_Msk;
	counter.cycles = 0;
	counter.reading = SysTick->VAL;
}

/* SysTick counts down. */
uint32_t
smlm_measure_cycles(void)
{
	uint32_t now = SysTick->VAL;

	counter.cycles += (counter.reading - now) & SysTick_VAL_CURRENT_Msk;
	counter.reading = now;
	return (counter.cycles);
}

void
smlm_measure_between_calls(void)
{
	(void)smlm_measure_cycles();
	smlm_rp2040_feed();
}

/*
 * Waits for the timer's next tick, interrupts masked.  The tick came after
 * the reading of the timer before the last, which began after earlier.
 */
smlm_measure_edge_t
smlm_measure_edge(void)
{
	uint32_t primask = __get_PRIMASK();
	uint32_t earlier, last, cycles;
	uint64_t old, now;

	__disable_irq();
	last = smlm_measure_cycles();
	old = smlm_measure_now();
	cycles = smlm_measure_cycles();
	do {
		earlier = last;
		last = cycles;
		now = smlm_measure_now();
		cycles = smlm_measure_cycles();
	} while (now == old);
	__set_PRIMASK(primask);
	return ((smlm_measure_edge_t){
		.ticks = now,
		.cycles = cycles,
		.late = cycles - earlier,
	});
}

void
smlm_measure_write(const char *text)
{
	smlm_rp2040_run_out(text);
}

/* The runner sends the board to BOOTSEL, or the run deadline does. */
void
smlm_measure_give_up(uint32_t status, const char *what)
{
	smlm_measure_write(what);
	smlm_rp2040_run_end(SMLM_RUN_RESULT_FAILED, status);
	for (;;)
		smlm_rp2040_feed();
}

/*
 * The events are the flash cache's: it counts the accesses, and the hits
 * among them, an interrupt's fetch of its vector too.  Every run counts
 * both; counted is the one asked for.
 */
static const char *const events[] = { "cache_hits", "cache_misses" };

static size_t counted;

const char *
smlm_measure_event_name(size_t event)
{
	return (event < sizeof(events) / sizeof(events[0]) ?
	    events[event] : NULL);
}

/* A write of any value clears a counter. */
void
smlm_measure_event_start(size_t event)
{
	counted = event;
	xip_ctrl_hw->ctr_hit = 0;
	xip_ctrl_hw->ctr_acc = 0;
}

uint32_t
smlm_measure_event_stop(void)
{
	uint32_t hits = xip_ctrl_hw->ctr_hit;

	return (counted == 0 ? hits : xip_ctrl_hw->ctr_acc - hits);
}

/*
 * That a first read of flash after the cache is emptied counts as a miss, a
 * second as a hit, and that a start clears both, interrupts masked.  Reading
 * the flush register waits for the flush to end.
 */
static void
check_counters(void)
{
	/* The programs' table lies in flash, at an address of the link's. */
	const volatile size_t *word = &smlm_measure_programs[0].bytes;
	uint32_t primask = __get_PRIMASK();
	uint32_t hits, misses;

	__disable_irq();
	xip_ctrl_hw->flush = 1;
	(void)xip_ctrl_hw->flush;
	smlm_measure_event_start(1);
	(void)*word;
	misses = smlm_measure_event_stop();
	smlm_measure_event_start(0);
	(void)*word;
	hits = smlm_measure_event_stop();
	__set_PRIMASK(primask);
	if (misses != 1 || hits != 1)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the flash cache's counters do not count");
}

void
smlm_rp2040_main(void)
{
	smlm_rp2040_console_init();
	smlm_rp2040_run_begin(SMLM_RP2040_BUILD);
	smlm_rp2040_progress(STARTED);
	smlm_measure_cycles_start();
	check_counters();
	smlm_measure_run_programs();
	smlm_rp2040_run_end(SMLM_RUN_RESULT_PASSED, 0);
	smlm_rp2040_progress(ENDED);
}
