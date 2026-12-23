/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The due times of the engine: the entries of every app in one order, by due
 * time, then app slot, then the entry's number in its app, which goes process
 * slot by process slot.  Each entry has a place that its app's load reserved,
 * armed or not, so arming one takes no memory and cannot fail.
 *
 * The places of an app are played off in pairs, as in a tournament: a match
 * keeps the number of its winner, the entry that comes first, and the winners
 * of the apps are played off alike.  Arming an entry, arming it again and
 * removing it are one operation, which writes its due time and plays again the
 * matches between its place and the top.  They are at most the logarithms to
 * base two, rounded up, of its app's places and of the app slots, whatever is
 * armed and whatever other apps reserved.  The first entry is read in constant
 * work.
 *
 * Nothing here reads a clock or knows what an entry is for.
 */

#ifndef SMLM_TIMERS_H
#define SMLM_TIMERS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The due time of an entry that is not armed, after every other. */
#define SMLM_DUE_NEVER	UINT64_MAX

typedef struct smlm_due_times smlm_due_times_t;
typedef struct smlm_timer_entry smlm_timer_entry_t;
typedef struct smlm_timers smlm_timers_t;

/*
 * Due times played off.  Match m, from 1 to count - 1, is between the winners
 * of nodes 2m and 2m + 1, where node count + i is due time i itself; so match 1
 * is the last one, and its winner stands in winner[0] as well, where a single
 * due time, which has no match, has its own.
 */
struct smlm_due_times {
	uint64_t	*due;		/* count of them */
	uint32_t	*winner;	/* count of them */
	uint32_t	 count;		/* 0 to SMLM_DUE_TIMES_MAX */
};

/* The numbers of the nodes, below twice the count, fit a word. */
#define SMLM_DUE_TIMES_MAX	(UINT32_MAX / 2)

/* The bytes that each due time takes, in memory aligned for one. */
#define SMLM_DUE_TIME_BYTES	(sizeof(uint64_t) + sizeof(uint32_t))

/* count due times in the count * SMLM_DUE_TIME_BYTES bytes at, none armed. */
smlm_due_times_t	smlm_due_times(void *at, uint32_t count);

/*
 * The entries of the engine: app slot a's own, a cleared record before its
 * load, and the first due time of each app slot, of which there is at least
 * one.
 */
struct smlm_timers {
	smlm_due_times_t	*entries;	/* by app slot */
	smlm_due_times_t	 firsts;	/* by app slot */
};

/*
 * Arms entry number of app at due, in place of what it had, or removes it with
 * SMLM_DUE_NEVER, and returns true; false, after one comparison, when the entry
 * has that due time already.
 */
bool	smlm_timers_set(smlm_timers_t *t, uint32_t app, uint32_t number,
    uint64_t due);

#ifdef SMLM_TIMERS_COUNTED
/* The work done, in a counting build; the test defines and clears it. */
typedef struct smlm_timers_work smlm_timers_work_t;
struct smlm_timers_work {
	uint32_t	matches;	/* played */
	uint32_t	reads;		/* of the first due time */
	uint32_t	probes;		/* of a process slot by a search */
};
extern smlm_timers_work_t smlm_timers_work;
#endif

/* The due time of entry number of app, SMLM_DUE_NEVER where it has none. */
static inline uint64_t
smlm_timers_due(const smlm_timers_t *t, uint32_t app, uint32_t number)
{
	return (t->entries[app].due[number]);
}

/* An entry, by its app slot and its number there. */
struct smlm_timer_entry {
	uint32_t	app;
	uint32_t	number;
};

/* The first due time, SMLM_DUE_NEVER with nothing armed. */
static inline uint64_t
smlm_timers_earliest(const smlm_timers_t *t)
{
#ifdef SMLM_TIMERS_COUNTED
	smlm_timers_work.reads++;
#endif
	return (t->firsts.due[t->firsts.winner[0]]);
}

/* The entry of the first due time, while that is not SMLM_DUE_NEVER. */
static inline smlm_timer_entry_t
smlm_timers_first(const smlm_timers_t *t)
{
	const uint32_t app = t->firsts.winner[0];

	return ((smlm_timer_entry_t){ .app = app,
	    .number = t->entries[app].winner[0] });
}

#endif /* !SMLM_TIMERS_H */
