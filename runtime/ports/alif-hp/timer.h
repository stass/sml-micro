/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The timer behind the engine's clock: a 64-bit time and one deadline, kept
 * on a 32-bit counter that counts up over its whole range and one compare
 * that raises an event only when the counter equals it.
 *
 * Forming the time advances it by the distance to the counter's reading,
 * which is right while less than one period of the counter passes between
 * two formings.  A settling is all that touches the compare.  It clears the
 * compare's event, forms the time, takes the deadline if the time has
 * reached it, writes the next compare, and leaves only with that compare
 * still ahead of the counter.  So the event it leaves always comes, at most
 * half a period later, and the settling that event brings keeps the time
 * from missing a period and takes the deadline when it is due.
 *
 * The caller keeps settlings and formings from interleaving: the port runs
 * each with interrupts masked or in the compare's handler.
 */

#ifndef SMLM_ALIF_HP_TIMER_H
#define SMLM_ALIF_HP_TIMER_H

#include <stdbool.h>
#include <stdint.h>

/*
 * The compare's three figures in ticks, of this board and part.  The first
 * two hold as far as measurements on the board qualify them.
 *
 * DELTA is the nearest a compare is written ahead of the counter.  It must
 * exceed POST and the ticks a settling takes from the reading before the
 * write to the reading after it, so that one which nothing stalls writes
 * the compare once; the register accesses alone take 72.  A deadline nearer
 * than it is taken up to that much late.
 *
 * POST bounds how long after a reading, issued behind the compare's write,
 * that write can still take effect.  At zero the write has landed by the
 * time the reading samples the counter, as in every measured trial.  A
 * figure too small would let a compare the counter has passed stand for a
 * period.
 *
 * HORIZON is the furthest a compare is written ahead: half a period, which
 * leaves the handler the other half to run in.
 *
 * Only a build that seeds a fault in one of them defines it.
 */
#ifndef SMLM_ALIF_HP_DELTA_TICKS
#define	SMLM_ALIF_HP_DELTA_TICKS	256u
#endif
#ifndef SMLM_ALIF_HP_POST_TICKS
#define	SMLM_ALIF_HP_POST_TICKS		0u
#endif
#ifndef SMLM_ALIF_HP_HORIZON_TICKS
#define	SMLM_ALIF_HP_HORIZON_TICKS	(UINT64_C(1) << 31)
#endif

/* The time must stay below 2^63, some centuries of ticks from zero. */
typedef struct smlm_alif_hp_timer {
	uint64_t	time;		/* the time last formed */
	uint64_t	deadline;	/* UINT64_MAX for none */
} smlm_alif_hp_timer_t;

/* The time at the counter's reading count, given the time last formed. */
uint64_t	smlm_alif_hp_timer_form(uint64_t last, uint32_t count);

/* Reads the counter once and forms the time from it. */
uint64_t	smlm_alif_hp_timer_now(smlm_alif_hp_timer_t *timer);

/*
 * One settling.  Returns whether the deadline was reached; it is then
 * taken, so no later settling reports it.
 */
bool		smlm_alif_hp_timer_settle(smlm_alif_hp_timer_t *timer);

/*
 * The counter and its compare: the device's channel on the board, a model
 * of it on the host.  A compare takes effect as the POST figure says, and
 * buffering never delays it.  The event's clear takes effect before a
 * reading issued after it, so it never erases an event of a later compare.
 */
uint32_t	smlm_alif_hp_counter(void);
void		smlm_alif_hp_compare_set(uint32_t count);
void		smlm_alif_hp_compare_event_clear(void);

#endif /* SMLM_ALIF_HP_TIMER_H */
