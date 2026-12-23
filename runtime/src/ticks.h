/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A program's durations in the engine's time.  A program counts microseconds,
 * in any 64 bits; the engine counts the ticks of its port's clock.  A count of
 * ticks is exact and rounded up, so nothing timed by it comes early, and it
 * ends at SMLM_CLOCK_END, as every clock value does.
 *
 * SMLM_TICKS_SEED_ROUNDED_DOWN and SMLM_TICKS_SEED_FROM_SERVICE plant a fault
 * that the tests must catch.
 */

#ifndef SMLM_TICKS_H
#define SMLM_TICKS_H

#include <stdckdint.h>
#include <stdint.h>

#include "period.h"

#define	SMLM_US_PER_SECOND	1000000u

/*
 * The ticks of us microseconds at hz ticks a second, 1,000 to 1,000,000,000.
 * The whole seconds and the rest are converted apart: the rest's product is
 * below 2^50, and the sum of the two below 2^63.
 */
static inline uint64_t
smlm_ticks(uint64_t us, uint32_t hz)
{
	const uint64_t seconds = us / SMLM_US_PER_SECOND;
	const uint64_t rest = us - seconds * SMLM_US_PER_SECOND;
	uint64_t ticks;

	if (ckd_mul(&ticks, seconds, hz) || ticks > SMLM_CLOCK_END)
		return (SMLM_CLOCK_END);
#ifndef SMLM_TICKS_SEED_ROUNDED_DOWN
	ticks += (rest * hz + SMLM_US_PER_SECOND - 1) / SMLM_US_PER_SECOND;
#else
	/* Seeded fault: a part of a tick is dropped. */
	ticks += rest * hz / SMLM_US_PER_SECOND;
#endif
	return (ticks < SMLM_CLOCK_END ? ticks : SMLM_CLOCK_END);
}

/* The instant ticks after clock, both at most SMLM_CLOCK_END. */
static inline uint64_t
smlm_instant(uint64_t clock, uint64_t ticks)
{
	const uint64_t at = clock + ticks;

	return (at < SMLM_CLOCK_END ? at : SMLM_CLOCK_END);
}

/* The due times of a repeating timer that one service answers. */
typedef struct smlm_late smlm_late_t;

struct smlm_late {
	uint64_t	count;		/* those that the clock has reached */
	uint64_t	next;		/* the first later one */
};

/*
 * What is due at clock, below SMLM_CLOCK_END, of a timer that repeats every
 * period ticks, at least one, and was due at due, at or before clock.  Each due
 * time is a period after the one before it, whenever a service comes.  It
 * divides only where a whole period or more has passed since due.
 */
static inline smlm_late_t
smlm_late(uint64_t clock, uint64_t due, uint64_t period)
{
	const uint64_t behind = clock - due;
	const uint64_t more = behind < period ? 0 : behind / period;

#ifndef SMLM_TICKS_SEED_FROM_SERVICE
	/* At most behind and a period past due, so below 2^63. */
	return ((smlm_late_t){ .count = 1 + more,
	    .next = smlm_instant(due, (1 + more) * period) });
#else
	/* Seeded fault: the next period starts where this one was served. */
	return ((smlm_late_t){ .count = 1 + more,
	    .next = smlm_instant(clock, period) });
#endif
}

#endif /* !SMLM_TICKS_H */
