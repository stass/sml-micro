/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The due times played off (timers.h).
 *
 * SMLM_TIMERS_SEED_TIE_LAST and SMLM_TIMERS_SEED_REMOVED_STAYS plant a fault
 * that the tests must catch.
 */

#include <stdbool.h>
#include <stdint.h>

#include "timers.h"

/* The winner of node, a due time itself or a match. */
static uint32_t
winner_of(const smlm_due_times_t *t, uint32_t node)
{
	return (node >= t->count ? node - t->count : t->winner[node]);
}

smlm_due_times_t
smlm_due_times(void *at, uint32_t count)
{
	smlm_due_times_t t = { .due = at, .count = count };
	uint32_t left, right;

	t.winner = (void *)(t.due + count);
	/* SMLM_DUE_NEVER in each. */
	__builtin_memset(t.due, 0xFF, count * sizeof(t.due[0]));
	/* At one due time the lower number wins, here every match. */
	for (uint32_t match = count; match-- > 1;) {
		left = winner_of(&t, 2 * match);
		right = winner_of(&t, 2 * match + 1);
		t.winner[match] = left < right ? left : right;
	}
	if (count != 0)
		t.winner[0] = 0;
	return (t);
}

/*
 * Writes due time number, and plays the matches between it and the top, each
 * against the winner of the other side, which this leaves alone.
 */
static void
play(smlm_due_times_t *t, uint32_t number, uint64_t due)
{
	uint32_t node = t->count + number, winner = number, other;

	t->due[number] = due;
	while (node > 1) {
		other = winner_of(t, node ^ 1);
		if (t->due[other] < due ||
#ifndef SMLM_TIMERS_SEED_TIE_LAST
		    (t->due[other] == due && other < winner)) {
#else
		    /* Seeded fault: at one instant the higher number wins. */
		    (t->due[other] == due && other > winner)) {
#endif
			winner = other;
			due = t->due[other];
		}
		node /= 2;
		t->winner[node] = winner;
#ifdef SMLM_TIMERS_COUNTED
		smlm_timers_work.matches++;
#endif
	}
	t->winner[0] = winner;
}

bool
smlm_timers_set(smlm_timers_t *t, uint32_t app, uint32_t number, uint64_t due)
{
	smlm_due_times_t *entries;
	uint64_t first;

	/* Only the engine numbers entries, and a wrong number writes nothing. */
	if (app >= t->firsts.count || number >= t->entries[app].count)
		__builtin_trap();
	entries = &t->entries[app];
	if (entries->due[number] == due)
		return (false);
#ifdef SMLM_TIMERS_SEED_REMOVED_STAYS
	/* Seeded fault: a removed entry leaves its app's order alone. */
	if (due == SMLM_DUE_NEVER && entries->winner[0] != number)
		return (true);
#endif
	play(entries, number, due);
	first = entries->due[entries->winner[0]];
	if (first != t->firsts.due[app])
		play(&t->firsts, app, first);
	return (true);
}
