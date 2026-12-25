/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The watches of devices: which device has signaled, and whose turn it is to
 * be told of it.
 *
 * A driver sets the ready flag of its device from any context, once what its
 * functions will read is published.  An observation clears each flag that it
 * finds set, in one exchange, and only then owes the device's watch a
 * delivery, if there is one: so a signal is either found by this observation
 * or left for the next, and those that come before one is found are one.  A
 * delivery owed is a bit, which a second signal finds set.
 *
 * The deliveries are served in the order of the record of what is bound, round
 * and round from behind the device served last, so a device that signals
 * without end waits behind each other device before its next turn.
 *
 * Nothing here calls a driver, reads a clock or knows a process.
 *
 * SMLM_WATCHES_SEED_CLEARED_UNSEEN, SMLM_WATCHES_SEED_FIRST_ALWAYS and
 * SMLM_WATCHES_SEED_FLAG_COUNTS plant a fault that the tests must catch.
 */

#ifndef SMLM_WATCHES_H
#define SMLM_WATCHES_H

#include <stdbool.h>
#include <stdint.h>

#include "bound.h"

/*
 * The deliveries owed to the watches of the devices of bound: a bit for each
 * row that counts, in smlm_watches_words() words at owed, which begin at zero,
 * and how many of them are set.  after is the row behind the one served last,
 * and source the number of the scheduler's source that serves them.  An owed
 * device has a watch.
 */
typedef struct smlm_watches {
	const smlm_bound_t	*bound;
	uint32_t		*owed;
	uint32_t		 count;
	uint32_t		 after;
	uint32_t		 source;
} smlm_watches_t;

/* The words that hold a bit for each of rows rows. */
static inline uint32_t
smlm_watches_words(uint32_t rows)
{
	return (rows / 32 + (rows % 32 != 0));
}

/*
 * Clears the ready flag of each device that is bound, and owes a delivery to
 * the watch of each whose flag was set.  Returns whether any is owed.
 */
[[nodiscard]] bool	smlm_watches_observe(smlm_watches_t *w);

/* Takes the next delivery, of which one is owed: the row of its device. */
[[nodiscard]] const smlm_held_t	*smlm_watches_take(smlm_watches_t *w);

/*
 * Gives the device of row held the watch in registration slot registration of
 * its process, in place of the one that it had, if any, to which nothing is
 * owed any more.
 */
void	smlm_watches_set(smlm_watches_t *w, const smlm_held_t *held,
	    uint32_t registration);

/*
 * Ends the watch of the device of row held, if that is the one in registration
 * slot registration, with what is owed to it.
 */
void	smlm_watches_end(smlm_watches_t *w, const smlm_held_t *held,
	    uint32_t registration);

#endif /* !SMLM_WATCHES_H */
