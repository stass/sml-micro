/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The periods of the engine's clock: the intervals between two multiples of
 * the configured length, numbered from 0, and the one the clock value lies
 * in.
 *
 * The number is the clock value divided by the length, and the value never
 * goes back, so it changes only once the value reaches the end of the
 * current period.  The engine keeps that end, compares it at every
 * observation and divides only past it: a 64-bit division is a long helper
 * routine on a 32-bit core, and an observation follows every turn.
 *
 * Nothing wraps.  A length and a clock value are at most SMLM_CLOCK_END, and
 * a period that holds a value ends at most a length past it, so an end is
 * below 2^63.
 */

#ifndef SMLM_PERIOD_H
#define SMLM_PERIOD_H

#include <stdbool.h>
#include <stdint.h>

/* The last clock value; a reading at or above it ends the engine's time. */
#define SMLM_CLOCK_END	(((uint64_t)1 << 62) - 1)

typedef struct smlm_period smlm_period_t;

/* The current period; with no length it is period 0, which never ends. */
struct smlm_period {
	uint64_t	length;		/* in ticks; 0 is none */
	uint64_t	index;
	uint64_t	end;		/* the first clock value past it */
};

/* The period of clock value 0, with periods of length ticks or none. */
static inline smlm_period_t
smlm_period_first(uint64_t length)
{
	return ((smlm_period_t){ .length = length,
	    .end = length != 0 ? length : UINT64_MAX });
}

/*
 * Takes p to the period of clock, which is at most SMLM_CLOCK_END and no less
 * than any value p was taken to before.  True when that is a later period, however many passed.
 */
static inline bool
smlm_period_advance(smlm_period_t *p, uint64_t clock)
{
#ifdef SMLM_PERIOD_SEED_END_LATE
	/* Seeded fault: the first value past the period counts as in it. */
	if (clock <= p->end)
		return (false);
#else
	if (clock < p->end)
		return (false);
#endif
#ifdef SMLM_PERIOD_SEED_ONE_STEP
	/* Seeded fault: one period passes at a time. */
	p->index++;
#else
	p->index = clock / p->length;
#endif
	p->end = clock - clock % p->length + p->length;
	return (true);
}

#endif
