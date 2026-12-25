/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The restarts of a process slot: whether another process begins after an end,
 * how long the slot waits before that, and when the slot has had its share.
 *
 * A slot's allowance is limit restarts in any window of its time alive, which is
 * the time that its processes have run, from the first instruction of each to its
 * end, one after another.  Time between an end and the next first instruction
 * is not alive, so a process that fails at once spends its allowance however
 * long it waits and however late the scheduler comes to it.  The first restart
 * in a window waits a millisecond, and each one after it twice as long as the
 * one before.
 *
 * Nothing here reads a clock or knows of a timer: the caller hands in clock
 * values and arms the wait that a decision gives.
 *
 * SMLM_RESTARTS_SEED_WAIT_CONSTANT, SMLM_RESTARTS_SEED_HISTORY_CLEARED,
 * SMLM_RESTARTS_SEED_WALL_CLOCK and
 * SMLM_RESTARTS_SEED_RETIRED_BEGINS plant a fault that the tests must catch.
 */

#ifndef SMLM_RESTARTS_H
#define SMLM_RESTARTS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "smlm_image.h"

/* Where a slot is between an end and the process that the end asked for. */
typedef enum smlm_restart_state : uint8_t {
	/* No process is to begin: one lives, or none follows. */
	SMLM_RESTART_NONE = 0,
	/* One is to begin; the cleanup of the last one is not done. */
	SMLM_RESTART_DECIDED,
	/* One begins once the slot's due time has come. */
	SMLM_RESTART_WAITING,
} smlm_restart_state_t;

/*
 * The restarts of one slot of a class that restarts, for the life of its app.
 * times holds the time alive at each of the last held restarts, the latest
 * first; alive is the time alive of the processes that have ended, and since the
 * clock value at the first instruction of the one that lives.  All of these are
 * ticks.  begun counts the processes that followed another, saturating.
 */
typedef struct smlm_restarts smlm_restarts_t;

struct smlm_restarts {
	uint64_t		window;
	uint64_t		alive;
	uint64_t		since;
	uint64_t		wait;		/* once decided */
	uint32_t		first_wait;
	uint32_t		limit;
	uint32_t		held;		/* at most limit */
	uint32_t		begun;
	bool			on_fault;
	bool			on_exit;
	smlm_restart_state_t	state;
	uint64_t		times[];	/* limit of them */
};

/* The bytes of a record with a history of limit restarts, aligned for the next. */
static inline size_t
smlm_restarts_bytes(uint32_t limit)
{
	return (sizeof(smlm_restarts_t) + limit * sizeof(uint64_t));
}

/*
 * Makes a record without history at r, in smlm_restarts_bytes(stated->limit)
 * bytes, for a slot of the class that stated is of, by a clock of tick_hz ticks a
 * second, 1,000 to 1,000,000,000.
 */
void	smlm_restarts_init(smlm_restarts_t *r, const smlm_restart_t *stated,
    uint32_t tick_hz);

/* What follows an end. */
typedef enum smlm_after_end {
	/* Nothing: the class stops after such an end. */
	SMLM_AFTER_END_NOTHING = 1,
	/* A restart, decided and charged to the history. */
	SMLM_AFTER_END_RESTART,
	/*
	 * No restart though the class asks for one, since the slot has had its
	 * allowance or can hold no further process: its app is to be stopped.
	 */
	SMLM_AFTER_END_ESCALATION,
} smlm_after_end_t;

/* How a process ended, as far as what follows it goes. */
typedef enum smlm_end_kind {
	SMLM_END_KIND_EXIT = 1,
	SMLM_END_KIND_FAULT,
	/* Its app halted, which decides what follows. */
	SMLM_END_KIND_HALT,
} smlm_end_kind_t;

/*
 * Records the end, at the clock value clock, of the slot's process, which had
 * run an instruction if ran, and decides what follows.  retired says that no
 * process can begin in the slot any more.
 */
smlm_after_end_t	smlm_restarts_end(smlm_restarts_t *r,
    smlm_end_kind_t how, bool ran, uint64_t clock, bool retired);

/* Whether a process is to begin in the slot, whose app has not halted. */
static inline bool
smlm_restarts_pending(const smlm_restarts_t *r)
{
	return (r != NULL && r->state != SMLM_RESTART_NONE);
}

#endif /* !SMLM_RESTARTS_H */
