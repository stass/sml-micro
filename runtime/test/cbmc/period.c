/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * CBMC harness: the arithmetic of the engine's periods (runtime/src/period.h,
 * file comment).
 *
 * The failure it prevents: an end that wraps, or that lies at or before the
 * clock value, near the end of the clock's range, so an allowance is
 * restored at every observation or never again.  The unit test reaches the
 * boundaries it names and random readings; this covers every length
 * but 0, which is no period, and every pair of readings.
 *
 * One step of an induction: from any period that holds a clock value, any
 * reading no less than it leaves a period that holds the reading, and the
 * number changes only as one is entered.  The first period holds value 0 and
 * starts at 0.  A period entered starts at a multiple of the length, because
 * its start is the reading less its remainder, and its number is the quotient
 * by assignment; every later value it holds has the same quotient.  That the
 * number equals the quotient at each reading is the unit test's to check: a
 * proof here multiplies two unknown 64-bit words, which the solver does not
 * finish.
 */

#include <stdbool.h>
#include <stdint.h>

#include "period.h"

/* CBMC's nondeterministic values: any value of the type. */
uint64_t	nondet_u64(void);

int
main(void)
{
	smlm_period_t p = { .length = nondet_u64(), .index = nondet_u64(),
	    .end = nondet_u64() };
	uint64_t before = nondet_u64(), reading = nondet_u64();
	uint64_t end = p.end, index = p.index;
	bool entered;

	__CPROVER_assume(p.length > 0 && p.length <= SMLM_CLOCK_END);
	__CPROVER_assume(before <= reading && reading <= SMLM_CLOCK_END);
	__CPROVER_assume(p.end >= p.length && p.end - p.length <= before &&
	    before < p.end);

	entered = smlm_period_advance(&p, reading);
	__CPROVER_assert(entered == (reading >= end),
	    "a period is entered exactly when the reading reaches the end");
	__CPROVER_assert(reading < p.end && p.end - p.length <= reading,
	    "the current period holds the reading");
	__CPROVER_assert(entered || (p.end == end && p.index == index),
	    "a reading inside the period changes nothing");
	return (0);
}
