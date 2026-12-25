/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The restarts of a process slot: restarts.h.
 */

#include <stdbool.h>
#include <stdint.h>

#include "defs.h"
#include "restarts.h"
#include "ticks.h"

#define	US_PER_MS	1000u

static_assert(SMLM_IMAGE_GREATEST_RESTART_LIMIT < 32,
    "the first wait, a word, doubled for each restart held fits 64 bits");
static_assert(sizeof(smlm_restarts_t) % alignof(smlm_restarts_t) == 0 &&
    alignof(smlm_restarts_t) == alignof(uint64_t),
    "a record follows the history of the one before it aligned");

static uint32_t	within_window(const smlm_restarts_t *r);
static void	charge(smlm_restarts_t *r);

void
smlm_restarts_init(smlm_restarts_t *r, const smlm_restart_t *stated,
    uint32_t tick_hz)
{
	*r = (smlm_restarts_t){
		.window = smlm_ticks((uint64_t)stated->window_ms * US_PER_MS,
		    tick_hz),
		.first_wait = (uint32_t)smlm_ticks(US_PER_MS, tick_hz),
		.limit = stated->limit,
		.on_fault = stated->on_fault == SMLM_IMAGE_FAULT_POLICY_RESTART,
		.on_exit = stated->on_exit == SMLM_IMAGE_EXIT_POLICY_RESTART,
	};
}

/* The restarts held that are less than a window of time alive ago. */
static uint32_t
within_window(const smlm_restarts_t *r)
{
	uint32_t count = 0;

	/* The latest come first, so the first that is out ends the count. */
	while (count < r->held && r->alive - r->times[count] < r->window)
		count++;
	return (count);
}

/* Puts a restart asked for now ahead of those held, below the limit. */
static void
charge(smlm_restarts_t *r)
{
	for (uint32_t i = r->held; i > 0; i--)
		r->times[i] = r->times[i - 1];
	r->times[0] = r->alive;
	r->held++;
}

smlm_after_end_t
smlm_restarts_end(smlm_restarts_t *r, smlm_end_kind_t how, bool ran,
    uint64_t clock, bool retired)
{
#ifdef SMLM_RESTARTS_SEED_WALL_CLOCK
	/* Seeded fault: a wait takes the restarts before it out of the window. */
	ran = true;
	r->alive = 0;
	r->since = 0;
#endif
	if (ran)
		r->alive += clock - r->since;
	if (how == SMLM_END_KIND_HALT ||
	    !(how == SMLM_END_KIND_FAULT ? r->on_fault : r->on_exit))
		return (SMLM_AFTER_END_NOTHING);

	r->held = within_window(r);
#ifdef SMLM_RESTARTS_SEED_HISTORY_CLEARED
	/* Seeded fault: each process begins with a whole allowance. */
	r->held = 0;
#endif
#ifndef SMLM_RESTARTS_SEED_RETIRED_BEGINS
	/* Seeded fault: without this, a spent slot keeps its app waiting. */
	if (retired)
		return (SMLM_AFTER_END_ESCALATION);
#else
	(void)retired;
#endif
	if (r->held == r->limit)
		return (SMLM_AFTER_END_ESCALATION);
#ifndef SMLM_RESTARTS_SEED_WAIT_CONSTANT
	r->wait = (uint64_t)r->first_wait << r->held;
#else
	/* Seeded fault: a process that fails at once returns at one pace. */
	r->wait = r->first_wait;
#endif
	charge(r);
	r->state = SMLM_RESTART_DECIDED;
	return (SMLM_AFTER_END_RESTART);
}
