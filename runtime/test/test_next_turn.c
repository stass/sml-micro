/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A worker that goes on into its next turn inside its call
 * (smlm_sched_next_turn()) against one whose every turn is a call of its own.
 *
 * A world of up to three apps, their slots, two sources, mandatory work, a
 * period and stops is a function of its seed: what a unit does follows from its
 * slot and its number, and what an observation or a poll finds from how many
 * came before it.  So the two ways meet the same questions with the same
 * answers for as long as they do the same, and the log of all that the
 * scheduler did, every step, decision, unit, observation and poll with the
 * fuel spent before it, must be one.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "scheduler.h"
#include "unit.h"

enum {
	APPS = 3,
	SLOTS = 3,
	SOURCES = 2,
	QUANTUM = 64,
	MAXSTEP = 16,
	TRANCHE = 4,
	PERIOD = 700,
	RUNS = 24,
	WORLDS = 4000,
	LINE_WORDS = 6,
	LOG_MAX = 65536 * LINE_WORDS,
};

/* What a line of the log tells of. */
enum { LOG_STEP = 1, LOG_DECIDED, LOG_UNIT, LOG_OBSERVE, LOG_POLL, LOG_RUN };

typedef struct {
	uint32_t	words[LOG_MAX];
	uint32_t	count;
} journal_t;

typedef struct {
	smlm_sched_t		 sched;
	smlm_sched_app_t	 apps[APPS];
	smlm_sched_service_t	 service;
	uint32_t		 ready[APPS], source_ready;
	uint32_t		 seed, app_count;
	uint32_t		 units[APPS][SLOTS];	/* committed by each slot */
	uint32_t		 records[SOURCES];
	uint32_t		 owed;		/* mandatory tranches */
	uint32_t		 observations, polls, tranches;
	uint64_t		 fuel, period;
	uint32_t		 calls, turns_in_place;
	journal_t		*journal;
} world_t;

/* A number from the world's seed and three others, each bit mixed well. */
static uint32_t
drawn(const world_t *w, uint32_t a, uint32_t b, uint32_t c)
{
	uint32_t x = w->seed * 0x9e3779b1u ^ a * 0x85ebca77u ^
	    b * 0xc2b2ae3du ^ c * 0x27d4eb2fu;

	x = (x ^ x >> 15) * 0x2c1b3c6du;
	x = (x ^ x >> 12) * 0x297a2d39u;
	return (x ^ x >> 15);
}

static void
note(world_t *w, uint32_t kind, uint32_t a, uint32_t b, uint32_t c, uint32_t d)
{
	const uint32_t line[LINE_WORDS] = { kind, (uint32_t)w->fuel, a, b, c, d };
	journal_t *j = w->journal;

	if (j->count + LINE_WORDS > LOG_MAX)
		abort();
	memcpy(&j->words[j->count], line, sizeof(line));
	j->count += LINE_WORDS;
}

static void
commit(world_t *w, uint32_t who, uint32_t cost)
{
	note(w, LOG_UNIT, who, cost, 0, 0);
	w->fuel += cost;
}

/*
 * The units of a slot while they fit, and the slot's next turns if it gets
 * any.  One unit in 64 does more: it wakes another slot, or it ends the call, by
 * waiting, by yielding or by leaving mandatory work.
 */
static smlm_sched_answer_t
call_slot(world_t *w, uint32_t app, uint32_t slot, uint32_t left)
{
	const uint32_t who = app * SLOTS + slot;
	const bool asked = left == 0;
	uint32_t *n = &w->units[app][slot];
	uint32_t spent = 0, cost, what;
	smlm_fuel_t next;

	for (;;) {
		cost = 1 + drawn(w, 1, who, *n) % MAXSTEP;
		if (cost > left && asked)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_OUT_OF_FUEL,
			    .cost = smlm_fuel(cost) });
		if (cost > left) {
			next = smlm_sched_next_turn(&w->sched, smlm_fuel(spent),
			    smlm_fuel(cost));
			/* What a call without a next turn answers is not read. */
			if (next.raw == 0)
				return ((smlm_sched_answer_t){
				    .kind = SMLM_SCHED_WAITING,
				    .spent = smlm_fuel(spent + 1) });
			w->turns_in_place++;
			left = next.raw;
			spent = 0;
			continue;
		}
		commit(w, who, cost);
		(*n)++;
		left -= cost;
		spent += cost;
		what = drawn(w, 2, who, *n) % 256;
		if (what == 0)
			(void)smlm_sched_wake(&w->sched,
			    drawn(w, 3, who, *n) % w->app_count,
			    drawn(w, 4, who, *n) % SLOTS);
		if (what == 1)
			w->owed += 2;
		if (what == 1 || what == 2)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_WAITING,
			    .spent = smlm_fuel(spent) });
		if (what == 3)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_YIELDED,
			    .spent = smlm_fuel(spent) });
	}
}

/* Tranches while there are any and they fit; a record of a source wakes. */
static smlm_sched_answer_t
call_tranches(world_t *w, uint32_t who, uint32_t *work, uint32_t left)
{
	uint32_t spent = 0;

	while (*work != 0) {
		if (left < TRANCHE)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_OUT_OF_FUEL,
			    .spent = smlm_fuel(spent),
			    .cost = smlm_fuel(TRANCHE) });
		commit(w, who, TRANCHE);
		(*work)--;
		w->tranches++;
		left -= TRANCHE;
		spent += TRANCHE;
		if (work != &w->owed)
			(void)smlm_sched_wake(&w->sched,
			    drawn(w, 5, w->tranches, 0) % w->app_count,
			    drawn(w, 5, w->tranches, 1) % SLOTS);
	}
	return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_WAITING,
	    .spent = smlm_fuel(spent) });
}

static smlm_sched_answer_t
call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	world_t *w = ctx;

	w->calls++;
	switch (worker.kind) {
	case SMLM_SCHED_SLOT:
		return (call_slot(w, worker.app, worker.index, quantum.raw));
	case SMLM_SCHED_SOURCE:
		return (call_tranches(w, 100 + worker.index,
		    &w->records[worker.index], quantum.raw));
	case SMLM_SCHED_MANDATORY:
		return (call_tranches(w, 200, &w->owed, quantum.raw));
	}
	abort();
}

/*
 * One observation in eight finds a record, and one in 32 mandatory work.  The
 * clock is the fuel, so periods pass as it is spent.
 */
static bool
observe(void *ctx)
{
	world_t *w = ctx;
	uint32_t found = drawn(w, 6, ++w->observations, 0) % 32;
	uint32_t source = found % SOURCES;
	uint64_t period = w->fuel / PERIOD;
	bool later = period > w->period;

	note(w, LOG_OBSERVE, w->observations, found, later, 0);
	if (found < 4) {
		w->records[source]++;
		(void)smlm_sched_wake_source(&w->sched, source);
	}
	if (found == 4)
		w->owed++;
	w->period = period;
	return (later);
}

static bool
poll(void *ctx)
{
	world_t *w = ctx;
	bool stop = drawn(w, 7, ++w->polls, 0) % 32 == 0;

	note(w, LOG_POLL, w->polls, stop, 0, 0);
	return (stop);
}

static bool
mandatory(void *ctx)
{
	return (((const world_t *)ctx)->owed != 0);
}

#ifdef SMLM_SCHED_COUNTED
/* Units of MAXSTEP, which end with the turn, for as long as there are turns. */
static smlm_sched_answer_t
call_steady(void *ctx, [[maybe_unused]] smlm_sched_worker_t worker,
    smlm_fuel_t quantum)
{
	world_t *w = ctx;
	smlm_fuel_t next = quantum;

	w->calls++;
	while (next.raw != 0) {
		quantum = next;
		next = smlm_sched_next_turn(&w->sched, quantum,
		    smlm_fuel(MAXSTEP));
	}
	return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
	    .cost = smlm_fuel(MAXSTEP) });
}

static bool
observe_nothing(void *ctx)
{
	((world_t *)ctx)->observations++;
	return (false);
}

static bool
poll_clear(void *ctx)
{
	((world_t *)ctx)->polls++;
	return (false);
}
#endif

static uint32_t
number(smlm_sched_worker_t worker)
{
	return ((uint32_t)worker.kind * 256 + worker.app * 16 + worker.index);
}

static void
decided(void *ctx, const smlm_sched_decision_t *d)
{
	note(ctx, LOG_DECIDED, (uint32_t)d->kind, number(d->worker),
	    d->first + d->credit, (uint32_t)d->cause * 16 +
	    (uint32_t)d->verdict);
}

static void
step(void *ctx, [[maybe_unused]] const smlm_sched_t *s, smlm_sched_step_t told)
{
	note(ctx, LOG_STEP, (uint32_t)told.kind, number(told.worker), told.fuel,
	    told.round);
}

/* The world of seed, from its start through all its runs. */
static void
play(smlm_unit_t *unit, world_t *w, uint32_t seed, bool in_place,
    journal_t *journal)
{
	const smlm_sched_config_t config = { .quantum = QUANTUM,
	    .maxstep = MAXSTEP, .turns_in_place = in_place };
	const smlm_sched_env_t env = { .ctx = w, .call = call,
	    .observe = observe, .poll = poll, .mandatory = mandatory,
	    .decided = decided, .step = step };

	*w = (world_t){ .seed = seed, .journal = journal };
	journal->count = 0;
	w->app_count = 1 + drawn(w, 8, 0, 0) % APPS;
	for (uint32_t i = 0; i < w->app_count; i++)
		w->apps[i] = (smlm_sched_app_t){
		    .weight = 1 + drawn(w, 9, i, 0) % 2,
		    .cap = drawn(w, 9, i, 1) % 4 == 0 ? 5 * QUANTUM : 0,
		    .slots = { .count = SLOTS, .ready = &w->ready[i] } };
	w->service = (smlm_sched_service_t){
	    .cap = drawn(w, 9, 0, 2) % 4 == 0 ? 2 * MAXSTEP : 0,
	    .sources = { .count = SOURCES, .ready = &w->source_ready } };
	if (!smlm_sched_init(&w->sched, &config, w->apps, w->app_count,
	    &w->service))
		abort();
	for (uint32_t r = 0; r < RUNS; r++) {
		uint32_t grant = drawn(w, 10, r, 0) % (12 * QUANTUM);
		uint32_t before = (uint32_t)w->fuel;
		smlm_sched_result_t result;

		(void)smlm_sched_wake(&w->sched,
		    drawn(w, 11, r, 0) % w->app_count,
		    drawn(w, 11, r, 1) % SLOTS);
		result = smlm_sched_run(&w->sched, &env, smlm_fuel(grant));
		SMLM_CHECK_EQ(unit, result.spent.raw,
		    (uint32_t)w->fuel - before);
		note(w, LOG_RUN, (uint32_t)result.reason, result.spent.raw,
		    result.needed.raw, 0);
	}
}

/* The books, the cursors and the turn that the worlds leave are one. */
static bool
same_state(const world_t *a, const world_t *b)
{
	for (uint32_t i = 0; i < a->app_count; i++)
		if (a->apps[i].deficit != b->apps[i].deficit ||
		    a->apps[i].allowance != b->apps[i].allowance ||
		    a->apps[i].slots.cursor != b->apps[i].slots.cursor ||
		    a->ready[i] != b->ready[i])
			return (false);
	return (a->service.allowance == b->service.allowance &&
	    a->service.sources.cursor == b->service.sources.cursor &&
	    a->source_ready == b->source_ready &&
	    a->sched.ring == b->sched.ring &&
	    a->sched.round_first == b->sched.round_first &&
	    a->sched.phase == b->sched.phase &&
	    a->sched.last_kind == b->sched.last_kind &&
	    a->sched.unobserved == b->sched.unobserved &&
	    (a->sched.phase == SMLM_SCHED_NONE ||
	    (a->sched.turn.credit == b->sched.turn.credit &&
	    a->sched.turn.old == b->sched.turn.old)));
}

static void
test_same_as_a_call_a_turn(smlm_unit_t *unit)
{
	static world_t apart, in_place;
	static journal_t of_apart, of_in_place;
	uint32_t turns = 0, calls_apart = 0, calls = 0;

	for (uint32_t seed = 1; seed <= WORLDS; seed++) {
		play(unit, &apart, seed, false, &of_apart);
		play(unit, &in_place, seed, true, &of_in_place);
		SMLM_CHECK_EQ(unit, apart.turns_in_place, 0);
		SMLM_CHECK(unit, of_apart.count == of_in_place.count &&
		    memcmp(of_apart.words, of_in_place.words,
		    of_apart.count * sizeof(of_apart.words[0])) == 0);
		SMLM_CHECK(unit, same_state(&apart, &in_place));
		turns += in_place.turns_in_place;
		calls += in_place.calls;
		calls_apart += apart.calls;
	}
	/* Each turn begun in place saves a call. */
	SMLM_CHECK(unit, turns > WORLDS);
	SMLM_CHECK_EQ(unit, calls_apart, calls + turns);
}

#ifdef SMLM_SCHED_COUNTED
smlm_sched_work_t smlm_sched_work;

/* The work of an app of one slot that runs alone for a grant of turns turns. */
static smlm_sched_work_t
work_of(uint32_t turns, world_t *w, journal_t *journal)
{
	const smlm_sched_config_t config = { .quantum = QUANTUM,
	    .maxstep = MAXSTEP, .turns_in_place = true };
	const smlm_sched_env_t env = { .ctx = w, .call = call_steady,
	    .observe = observe_nothing, .poll = poll_clear,
	    .mandatory = mandatory };

	*w = (world_t){ .app_count = 1, .journal = journal };
	w->apps[0] = (smlm_sched_app_t){ .weight = 1,
	    .slots = { .count = 1, .ready = &w->ready[0] } };
	w->service = (smlm_sched_service_t){ .sources = {
	    .count = SOURCES, .ready = &w->source_ready } };
	if (!smlm_sched_init(&w->sched, &config, w->apps, 1, &w->service) ||
	    !smlm_sched_wake(&w->sched, 0, 0))
		abort();
	smlm_sched_work = (smlm_sched_work_t){ 0 };
	if (smlm_sched_run(&w->sched, &env,
	    smlm_fuel(turns * QUANTUM)).spent.raw != turns * QUANTUM)
		abort();
	return (smlm_sched_work);
}

/*
 * Each turn more that begins in place costs one question, one observation, one
 * poll and one visit by a round, and no decision, selection or search.
 */
static void
test_work_of_a_turn_in_place(smlm_unit_t *unit)
{
	static world_t few, many;
	static journal_t journal;
	const smlm_sched_work_t a = work_of(3, &few, &journal);
	const smlm_sched_work_t b = work_of(13, &many, &journal);

	SMLM_CHECK_EQ(unit, b.questions - a.questions, 10);
	SMLM_CHECK_EQ(unit, b.grants - a.grants, 10);
	SMLM_CHECK_EQ(unit, many.observations - few.observations, 10);
	SMLM_CHECK_EQ(unit, many.polls - few.polls, 10);
	SMLM_CHECK_EQ(unit, many.calls, few.calls);
	SMLM_CHECK_EQ(unit, b.decisions, a.decisions);
	SMLM_CHECK_EQ(unit, b.selections, a.selections);
	SMLM_CHECK_EQ(unit, b.visits, a.visits);
	SMLM_CHECK_EQ(unit, b.probes, a.probes);
}
#endif

static const smlm_unit_case_t cases[] = {
#ifdef SMLM_SCHED_COUNTED
	SMLM_UNIT_CASE(test_work_of_a_turn_in_place),
#endif
	SMLM_UNIT_CASE(test_same_as_a_call_a_turn),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
