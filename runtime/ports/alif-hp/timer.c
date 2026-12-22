/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The timer's decisions and its settling.  Each of the four seeds breaks
 * one of them.
 */

#include <stdbool.h>
#include <stdint.h>

#include "timer.h"

uint64_t
smlm_alif_hp_timer_form(uint64_t last, uint32_t count)
{
#ifndef SMLM_ALIF_HP_SEED_FORM_HIGH
	return (last + (uint32_t)(count - (uint32_t)last));
#else
	return ((last & ~(uint64_t)UINT32_MAX) | count);
#endif
}

/*
 * The compare to write at a time, for a deadline: the earlier of the
 * deadline and the horizon, but no nearer than the delta.
 */
static uint64_t
next_compare(uint64_t time, uint64_t deadline)
{
	uint64_t nearest = time + SMLM_ALIF_HP_DELTA_TICKS;
	uint64_t furthest = time + SMLM_ALIF_HP_HORIZON_TICKS;

	if (deadline < nearest)
		return (nearest);
	return (deadline < furthest ? deadline : furthest);
}

uint64_t
smlm_alif_hp_timer_now(smlm_alif_hp_timer_t *timer)
{
	timer->time = smlm_alif_hp_timer_form(timer->time,
	    smlm_alif_hp_counter());
	return (timer->time);
}

/* Takes the deadline when the time formed has reached it. */
static bool
take(smlm_alif_hp_timer_t *timer)
{
	uint64_t reached = timer->time;

#ifdef SMLM_ALIF_HP_SEED_TAKE_NEAR
	reached += SMLM_ALIF_HP_DELTA_TICKS;
#endif
	if (timer->deadline > reached)
		return (false);
	timer->deadline = UINT64_MAX;
	return (true);
}

/*
 * Whether the counter was still short of the compare when its write took
 * effect, by a reading issued after the write.
 */
static bool
still_ahead(smlm_alif_hp_timer_t *timer, uint64_t compare)
{
	uint64_t after = smlm_alif_hp_timer_now(timer);

#ifdef SMLM_ALIF_HP_SEED_LEAVE_ON_WRITE
	compare = UINT64_MAX;
#endif
	return (after + SMLM_ALIF_HP_POST_TICKS < compare);
}

bool
smlm_alif_hp_timer_settle(smlm_alif_hp_timer_t *timer)
{
	bool taken = false;
	uint64_t compare;

	/*
	 * First: an event this erases was raised before the time formed next,
	 * which therefore decides for it too.
	 */
#ifndef SMLM_ALIF_HP_SEED_CLEAR_LAST
	smlm_alif_hp_compare_event_clear();
#endif
	(void)smlm_alif_hp_timer_now(timer);
	do {
		if (take(timer))
			taken = true;
		compare = next_compare(timer->time, timer->deadline);
		smlm_alif_hp_compare_set((uint32_t)compare);
	} while (!still_ahead(timer, compare));
#ifdef SMLM_ALIF_HP_SEED_CLEAR_LAST
	smlm_alif_hp_compare_event_clear();
#endif
	return (taken);
}
