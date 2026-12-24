/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A poll of the stop flag: the one load of the flag that a poll makes, for
 * the engine's own polls, between calls, and for the polls inside a call of
 * the interpreter, to which the engine lends a reader.
 *
 * The reader is the flag, by a pointer, and an observer, which is told of
 * each poll just before the load, so a stop that it requests is found by that
 * poll.  Few callers have one.  A poll with no observer calls nothing: it is
 * the load and a test, and a dispatch that must make no call can make it in
 * place (smlm_stop_unobserved()).
 *
 * The reader's member flag_only is read here alone: a build check
 * (runtime/test/chokepoint_check.rb, rule stop_load) refuses a read of it
 * elsewhere, so nothing else loads the flag through a reader.
 */

#ifndef SMLM_STOP_POLL_H
#define SMLM_STOP_POLL_H

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "units.h"

/*
 * Told of a poll, with the fuel that the turn under way has spent in its call,
 * every step before the poll included and nothing paid ahead; 0 between turns.  It
 * neither reads nor changes a process: inside a call the saved state is that
 * of the call's start.
 */
typedef void smlm_poll_observer_t(void *ctx, smlm_fuel_t in_call);

/*
 * Who gives a call another turn.  next is asked when the pending step costs
 * cost, more than the call has left, with the fuel spent since the call began or
 * next last gave a turn; it returns the new turn's quantum, or 0, and then the
 * call ends out of fuel.  It reads nothing of the process, whose saved state is
 * that of the call's start.
 */
typedef struct smlm_turns {
	smlm_fuel_t	(*next)(void *ctx, smlm_fuel_t spent, smlm_fuel_t cost);
	void		*ctx;
} smlm_turns_t;

/* What a call is lent: the stop flag to poll and, maybe, further turns. */
typedef struct smlm_stop_reader {
	/* Nonzero: stop.  Set from any context. */
	const _Atomic uint32_t	*flag_only;
	smlm_poll_observer_t	*observer;	/* NULL: none */
	void			*ctx;		/* the observer's */
	const smlm_turns_t	*turns;		/* NULL: one turn a call */
} smlm_stop_reader_t;

/* The reader of flag, whose polls observer is told of unless it is NULL. */
static inline smlm_stop_reader_t
smlm_stop_reader(const _Atomic uint32_t *flag, smlm_poll_observer_t *observer,
    void *ctx)
{
	return ((smlm_stop_reader_t){
		.flag_only = flag,
		.observer = observer,
		.ctx = ctx,
	});
}

/* True if a poll through reader calls nothing. */
[[gnu::always_inline]] static inline bool
smlm_stop_unobserved(const smlm_stop_reader_t *reader)
{
	return (reader->observer == NULL);
}

/*
 * One poll, in_call as the observer is told it: true if the flag was set at
 * its one load.
 */
[[gnu::always_inline]] static inline bool
smlm_stop_poll(const smlm_stop_reader_t *reader, smlm_fuel_t in_call)
{
	if (!smlm_stop_unobserved(reader))
		reader->observer(reader->ctx, in_call);
	return (atomic_load_explicit(reader->flag_only,
	    memory_order_relaxed) != 0);
}

#endif /* !SMLM_STOP_POLL_H */
