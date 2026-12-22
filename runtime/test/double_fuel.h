/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuel of one call of a worker double of the scheduler's tests, spent as
 * every worker must spend it: a unit is paid from a window of at most widest
 * fuel; one that does not fit the window and fits what the call has left makes
 * the double poll first, and the window is filled again only if the poll finds
 * no stop.  Written from that rule and not over the runtime's own window, so
 * that a test of the one does not pass with a fault of the other.
 */

#ifndef SMLM_TEST_DOUBLE_FUEL_H
#define SMLM_TEST_DOUBLE_FUEL_H

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

#include "scheduler.h"
#include "units.h"

typedef struct {
	uint32_t	 left;		/* of the call, the window's included */
	uint32_t	 window;
	uint32_t	 widest;
	uint32_t	 spent;
	bool		(*poll)(void *ctx);	/* whether it finds a stop */
	void		*ctx;
} double_fuel_t;

static inline uint32_t
double_window(const double_fuel_t *f)
{
	return (f->left < f->widest ? f->left : f->widest);
}

static inline double_fuel_t
double_fuel(smlm_fuel_t quantum, uint32_t widest, bool (*poll)(void *ctx),
    void *ctx)
{
	double_fuel_t f = { .left = quantum.raw, .widest = widest,
	    .poll = poll, .ctx = ctx };

	f.window = double_window(&f);
	return (f);
}

/* An answer of kind, after what the call has spent. */
static inline smlm_sched_answer_t
double_answer(const double_fuel_t *f, smlm_sched_answer_kind_t kind)
{
	return ((smlm_sched_answer_t){ .kind = kind,
	    .spent = smlm_fuel(f->spent) });
}

/*
 * Pays for a unit of price and returns true, or returns false with the
 * answer that ends the call in *answer.  No unit costs more than a window.
 */
static inline bool
double_pays(double_fuel_t *f, uint32_t price, smlm_sched_answer_t *answer)
{
	if (price > f->widest)
		abort();
	if (price > f->left) {
		*answer = double_answer(f, SMLM_SCHED_OUT_OF_FUEL);
		answer->cost = smlm_fuel(price);
		return (false);
	}
	if (price > f->window) {
		if (f->poll(f->ctx)) {
			*answer = double_answer(f, SMLM_SCHED_STOPPED);
			return (false);
		}
		f->window = double_window(f);
	}
	f->window -= price;
	f->left -= price;
	f->spent += price;
	return (true);
}

#endif /* !SMLM_TEST_DOUBLE_FUEL_H */
