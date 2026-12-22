/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Tests of service work in the scheduler (src/scheduler.h): the mandatory queue
 * ahead of everything and paid from the grant alone, service turns lent from
 * the service allowance and alternating with app turns, and the rotation over
 * the sources.
 *
 * The workers are a synthetic engine, the rig, which keeps what the engine
 * provides: process slots that run, wait and end, scopes with
 * deadlines that each give their holder one mark, the mandatory queue
 * (the expiry of the due scope with
 * the earliest deadline, else the removal of the mark of the first process
 * in the queue), and sources whose records take a number of tranches.  Its
 * clock is the fuel committed, so a schedule is the same in every mode and
 * every division of the grant.  The rig wakes a worker exactly where the
 * design makes it ready: a process by a unit, a source and the mandatory
 * queue at an observation that finds work, and the mandatory queue when a
 * process ends with a mark.
 *
 * Every test also holds the rig's own checks: no unit of a slot or a
 * source commits while the mandatory queue has work ("Mandatory work is
 * never skipped, never overtaken"), a mandatory tranche moves no book, no
 * credit and no cursor ("paid from the grant alone"), a hand-out follows a
 * poll and is all that its worker may spend, what is left and in a turn no
 * more than the credit, and a
 * run does no more uncharged work between two hand-outs than its bounds allow
 * (the counting test): two askings of a cost, one end of a turn, one
 * dispatch, one round, one pass of a remainder.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "double_fuel.h"
#include "scheduler.h"
#include "unit.h"
#include "units.h"

#define MAXSTEP		16
#define QUANTUM		64
#define WINDOW		32
#define SLOTS		3
#define SOURCES		3
#define QUEUE_MAX	(2 * SLOTS)
#define LOG_MAX		4096
#define DISPATCH_MAX	64
#define PERIODS_MAX	16

typedef enum {
	PROC_FREE = 0,
	PROC_LIVE,
	PROC_WAIT,
	PROC_ENDED,		/* its cleanup pending */
} proc_state_t;

typedef struct {
	proc_state_t	st;
	uint32_t	cost;		/* a live unit's */
	uint32_t	end_after;	/* live units before it ends; 0 never */
	uint32_t	units;		/* live units so far */
	uint32_t	clean_left;	/* cleanup units left */
	bool		marked;		/* holds one mark */
	bool		in_set;		/* its scope's deadline is held */
	uint64_t	deadline;
} proc_t;

typedef struct {
	uint32_t	records;	/* not yet released */
	uint32_t	tranches;	/* a record's tranches */
	uint32_t	done;		/* of the head record */
} source_t;

/* A committed unit: a slot's, a source's, an expiry or a mark removal. */
typedef enum { UNIT_SLOT = 1, UNIT_SOURCE, UNIT_EXPIRE, UNIT_REMOVE } unit_t;

typedef struct {
	unit_t		kind;
	uint32_t	index;		/* the slot or the source */
} entry_t;

typedef struct {
	smlm_sched_t		sched;
	smlm_sched_app_t	app;
	smlm_sched_service_t	service;
	uint32_t		ready;
	uint32_t		source_ready;
	proc_t			procs[SLOTS];
	source_t		sources[SOURCES];
	uint32_t		tranche_cost;
	uint32_t		clean_cost;
	uint32_t		clean_units;
	uint32_t		expire_cost;
	uint32_t		remove_cost;
	uint32_t		mq[QUEUE_MAX];	/* slots whose marks remain */
	uint32_t		mq_len;
	uint64_t		clock;		/* fuel committed */
	uint64_t		observed;	/* the engine's clock value */
	uint64_t		period;		/* the last it entered */
	uint64_t		period_len;	/* 0: one period */
	uint32_t		window;		/* a worker polls after each */
	uint32_t		stop_draw;	/* a worker's poll to stop; 0 none */
	uint32_t		draws;		/* the workers' polls */
	entry_t			log[LOG_MAX];
	uint32_t		log_len;
	smlm_sched_worker_t	dispatched[DISPATCH_MAX];
	uint32_t		dispatch_count;
	uint64_t		service_spent[PERIODS_MAX];	/* by period */
	/* The checks every test holds (file comment). */
	uint32_t		left;
	bool			polled;
	uint32_t		since[SMLM_SCHED_POLL + 1];
	bool			overworked;
	bool			bad_hand_out;
	bool			overtaken;
	bool			mandatory_call;	/* books saved before it */
	smlm_sched_t		books_sched;
	smlm_sched_app_t	books_app;
	smlm_sched_service_t	books_service;
	bool			books_moved;
} rig_t;

static bool
due(const rig_t *g, uint32_t slot)
{
	return (g->procs[slot].in_set && g->procs[slot].deadline <= g->observed);
}

static bool
mandatory_work(const rig_t *g)
{
	for (uint32_t i = 0; i < SLOTS; i++)
		if (due(g, i))
			return (true);
	return (g->mq_len != 0);
}

/*
 * The next tranche: the expiry of the due scope with the earliest deadline,
 * ties in slot order, else the removal of the first queued process's mark.
 */
static entry_t
mandatory_next(const rig_t *g, uint32_t *cost)
{
	entry_t e = { .kind = UNIT_REMOVE, .index = g->mq[0] };

	for (uint32_t i = 0; i < SLOTS; i++)
		if (due(g, i) && (e.kind != UNIT_EXPIRE ||
		    g->procs[i].deadline < g->procs[e.index].deadline))
			e = (entry_t){ .kind = UNIT_EXPIRE, .index = i };
	*cost = e.kind == UNIT_EXPIRE ? g->expire_cost : g->remove_cost;
	return (e);
}

static void
commit(rig_t *g, unit_t kind, uint32_t index, uint32_t cost)
{
	if (kind != UNIT_EXPIRE && kind != UNIT_REMOVE && mandatory_work(g))
		g->overtaken = true;
	if (kind == UNIT_SOURCE) {
		uint64_t p = g->period_len != 0 ? g->clock / g->period_len : 0;

		if (p < PERIODS_MAX)
			g->service_spent[p] += cost;
	}
	g->clock += cost;
	g->left -= cost;
	if (g->log_len < LOG_MAX)
		g->log[g->log_len++] = (entry_t){ .kind = kind,
		    .index = index };
}

/* A process ends: detached, its cleanup pending, queued once if marked. */
static void
end_process(rig_t *g, uint32_t slot)
{
	proc_t *p = &g->procs[slot];

	p->st = PROC_ENDED;
	p->clean_left = g->clean_units;
	if (p->marked)
		g->mq[g->mq_len++] = slot;
}

/* A worker's own poll, which covers no hand-out. */
static bool
draw_poll(void *ctx)
{
	rig_t *g = ctx;

	return (++g->draws == g->stop_draw);
}

static smlm_sched_answer_t
call_slot(rig_t *g, uint32_t slot, double_fuel_t *fuel)
{
	proc_t *p = &g->procs[slot];
	smlm_sched_answer_t answer;
	uint32_t cost;

	for (;;) {
		cost = p->st == PROC_ENDED ? g->clean_cost : p->cost;
		if (!double_pays(fuel, cost, &answer))
			return (answer);
		commit(g, UNIT_SLOT, slot, cost);
		if (p->st == PROC_ENDED) {
			if (--p->clean_left == 0) {
				p->st = PROC_FREE;
				return (double_answer(fuel,
				    SMLM_SCHED_WAITING));
			}
			continue;
		}
		if (++p->units == p->end_after) {
			end_process(g, slot);
			return (double_answer(fuel, SMLM_SCHED_ENDED));
		}
	}
}

static smlm_sched_answer_t
call_source(rig_t *g, uint32_t index, double_fuel_t *fuel)
{
	source_t *src = &g->sources[index];
	smlm_sched_answer_t answer;

	for (;;) {
		if (src->records == 0)
			return (double_answer(fuel, SMLM_SCHED_WAITING));
		if (!double_pays(fuel, g->tranche_cost, &answer))
			return (answer);
		commit(g, UNIT_SOURCE, index, g->tranche_cost);
		if (++src->done == src->tranches) {
			src->done = 0;
			src->records--;
		}
	}
}

static smlm_sched_answer_t
call_mandatory(rig_t *g, double_fuel_t *fuel)
{
	smlm_sched_answer_t answer;
	uint32_t cost;
	entry_t e;
	proc_t *p;

	for (;;) {
		if (!mandatory_work(g))
			return (double_answer(fuel, SMLM_SCHED_WAITING));
		e = mandatory_next(g, &cost);
		if (!double_pays(fuel, cost, &answer))
			return (answer);
		commit(g, e.kind, e.index, cost);
		p = &g->procs[e.index];
		if (e.kind == UNIT_EXPIRE) {
			p->in_set = false;
			if (p->st == PROC_LIVE || p->st == PROC_WAIT) {
				end_process(g, e.index);
				smlm_sched_wake(&g->sched, 0, e.index);
			}
		} else {
			p->marked = false;
			memmove(&g->mq[0], &g->mq[1],
			    (--g->mq_len) * sizeof(g->mq[0]));
		}
	}
}

static smlm_sched_answer_t
call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	rig_t *g = ctx;
	const smlm_sched_t *s = &g->sched;
	double_fuel_t fuel = double_fuel(quantum, g->window, draw_poll, g);
	uint32_t q = quantum.raw;

	if (q != 0) {
		uint32_t whole = worker.kind != SMLM_SCHED_MANDATORY &&
		    s->turn.credit < g->left ? s->turn.credit : g->left;

		if (!g->polled || (s->config.single_step ? q > whole :
		    q != whole))
			g->bad_hand_out = true;
		g->polled = false;
	}
	if (worker.kind == SMLM_SCHED_MANDATORY && q != 0) {
		g->mandatory_call = true;
		g->books_sched = *s;
		g->books_app = g->app;
		g->books_service = g->service;
	}
	switch (worker.kind) {
	case SMLM_SCHED_SLOT:
		return (call_slot(g, worker.index, &fuel));
	case SMLM_SCHED_SOURCE:
		return (call_source(g, worker.index, &fuel));
	case SMLM_SCHED_MANDATORY:
		return (call_mandatory(g, &fuel));
	}
	abort();
}

/* The clock is the fuel committed; a due scope and a record wake. */
static bool
observe(void *ctx)
{
	rig_t *g = ctx;
	uint64_t last = g->period;

	g->observed = g->clock;
	for (uint32_t i = 0; i < SOURCES; i++)
		if (g->sources[i].records != 0)
			smlm_sched_wake_source(&g->sched, i);
	if (g->period_len != 0)
		g->period = g->clock / g->period_len;
	return (g->period > last);
}

static bool
poll(void *ctx)
{
	((rig_t *)ctx)->polled = true;
	return (false);
}

/* The rig makes mandatory work without telling the scheduler. */
static bool
mandatory(void *ctx)
{
	return (mandatory_work(ctx));
}

/*
 * Counts the uncharged work since the last hand-out, records dispatches, and
 * compares the books with those before a mandatory call, which it has just
 * applied.
 */
static void
trace(void *ctx, const smlm_sched_t *s, smlm_sched_step_t step)
{
	rig_t *g = ctx;
	const smlm_sched_t *b = &g->books_sched;

	if (g->mandatory_call) {
		g->mandatory_call = false;
		if (s->phase != b->phase || s->turn.credit != b->turn.credit ||
		    s->ring != b->ring || s->last_kind != b->last_kind ||
		    g->app.deficit != g->books_app.deficit ||
		    g->app.allowance != g->books_app.allowance ||
		    g->app.slots.cursor != g->books_app.slots.cursor ||
		    g->service.allowance != g->books_service.allowance ||
		    g->service.sources.cursor !=
		    g->books_service.sources.cursor)
			g->books_moved = true;
	}
	if (step.kind == SMLM_SCHED_HAND_OUT) {
		memset(g->since, 0, sizeof(g->since));
	} else {
		g->since[step.kind]++;
		if (g->since[SMLM_SCHED_ASK] > 2 ||
		    g->since[SMLM_SCHED_END] > 1 ||
		    g->since[SMLM_SCHED_DISPATCH] > 1 ||
		    g->since[SMLM_SCHED_ROUND] > 1 ||
		    g->since[SMLM_SCHED_PASS] > 1)
			g->overworked = true;
	}
	if (step.kind == SMLM_SCHED_DISPATCH &&
	    g->dispatch_count < DISPATCH_MAX)
		g->dispatched[g->dispatch_count++] = step.worker;
}

/*
 * One app of SLOTS slots, none ready, each live at cost 4; the sources
 * empty; every mandatory tranche and cleanup unit 4.
 */
static void
setup(rig_t *g, bool single_step, uint32_t app_cap, uint32_t service_cap)
{
	smlm_sched_config_t cfg = { .quantum = QUANTUM, .maxstep = MAXSTEP,
	    .single_step = single_step };

	memset(g, 0, sizeof(*g));
	g->window = WINDOW;
	g->app = (smlm_sched_app_t){ .weight = 1, .cap = app_cap,
	    .slots = { .count = SLOTS, .ready = &g->ready } };
	g->service = (smlm_sched_service_t){ .cap = service_cap,
	    .sources = { .count = SOURCES, .ready = &g->source_ready } };
	if (!smlm_sched_init(&g->sched, &cfg, &g->app, 1, &g->service))
		abort();
	for (uint32_t i = 0; i < SLOTS; i++)
		g->procs[i] = (proc_t){ .cost = 4 };
	for (uint32_t i = 0; i < SOURCES; i++)
		g->sources[i].tranches = 1;
	g->tranche_cost = 4;
	g->clean_cost = 4;
	g->clean_units = 1;
	g->expire_cost = 4;
	g->remove_cost = 4;
}

static void
live(rig_t *g, uint32_t slot)
{
	g->procs[slot].st = PROC_LIVE;
	smlm_sched_wake(&g->sched, 0, slot);
}

static smlm_sched_result_t
run(rig_t *g, uint32_t grant)
{
	const smlm_sched_env_t env = { .ctx = g, .call = call,
	    .observe = observe, .poll = poll, .mandatory = mandatory,
	    .step = trace };

	g->left = grant;
	g->polled = false;
	/* The count ends at a return too. */
	memset(g->since, 0, sizeof(g->since));
	return (smlm_sched_run(&g->sched, &env, smlm_fuel(grant)));
}

static bool
logged(const rig_t *g, uint32_t at, unit_t kind, uint32_t index)
{
	return (at < g->log_len && g->log[at].kind == kind &&
	    g->log[at].index == index);
}

static void
check_rig(smlm_unit_t *unit, const rig_t *g)
{
	SMLM_CHECK(unit, !g->overtaken);
	SMLM_CHECK(unit, !g->books_moved);
	SMLM_CHECK(unit, !g->bad_hand_out);
	SMLM_CHECK(unit, !g->overworked);
}

/*
 * "The rule": a process that ends with a mark makes the mandatory queue
 * ready, and its tranche runs before the next unit of the turn in flight,
 * paid from the grant alone; the slot keeps the turn for its cleanup ("A
 * process slot stops being ready only by a unit of its own"), and once the
 * cleanup is done the turn's remainder passes to the next ready slot.
 */
static void
test_mandatory_goes_first(smlm_unit_t *unit)
{
	rig_t g;

	for (int mode = 0; mode < 2; mode++) {
		setup(&g, mode == 1, 0, 0);
		g.procs[0].end_after = 3;
		g.procs[0].marked = true;
		g.remove_cost = 6;
		live(&g, 0);
		live(&g, 1);
		run(&g, 40);
		SMLM_CHECK(unit, logged(&g, 0, UNIT_SLOT, 0));
		SMLM_CHECK(unit, logged(&g, 2, UNIT_SLOT, 0));
		SMLM_CHECK(unit, logged(&g, 3, UNIT_REMOVE, 0));
		SMLM_CHECK(unit, logged(&g, 4, UNIT_SLOT, 0));	/* cleanup */
		SMLM_CHECK(unit, logged(&g, 5, UNIT_SLOT, 1));
		SMLM_CHECK_EQ(unit, g.dispatch_count, 1);
		check_rig(unit, &g);
	}
}

/*
 * "Mandatory work is never skipped, never overtaken and never waits for an
 * app's fuel; it can wait for the host's": a due scope's expiry that the
 * grant cannot pay returns GRANT with its cost although a step would fit,
 * and an app asleep on its cap does not hold the tranches back.
 */
static void
test_mandatory_waits_for_grant_only(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	rig_t g;

	for (int mode = 0; mode < 2; mode++) {
		setup(&g, mode == 1, MAXSTEP, 0);
		g.expire_cost = 9;
		g.remove_cost = 6;
		live(&g, 0);
		g.procs[1] = (proc_t){ .st = PROC_WAIT, .cost = 4,
		    .marked = true, .in_set = true, .deadline = 0 };
		r = run(&g, 8);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK_EQ(unit, r.needed.raw, 9);
		SMLM_CHECK_EQ(unit, r.spent.raw, 0);
		SMLM_CHECK_EQ(unit, g.log_len, 0);
		r = run(&g, 9);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK_EQ(unit, r.needed.raw, 6);
		SMLM_CHECK(unit, logged(&g, 0, UNIT_EXPIRE, 1));
		/* The app spends its cap and sleeps with work left. */
		r = run(&g, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_IDLE);
		SMLM_CHECK(unit, logged(&g, 1, UNIT_REMOVE, 1));
		SMLM_CHECK_EQ(unit, g.app.allowance, 0);
		/* A scope its process opened falls due while it sleeps. */
		g.procs[0].marked = true;
		g.procs[0].in_set = true;
		g.procs[0].deadline = g.clock;
		r = run(&g, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_IDLE);
		SMLM_CHECK(unit, logged(&g, g.log_len - 2, UNIT_EXPIRE, 0));
		SMLM_CHECK(unit, logged(&g, g.log_len - 1, UNIT_REMOVE, 0));
		SMLM_CHECK_EQ(unit, g.app.allowance, 0);
		check_rig(unit, &g);
	}
}

/*
 * "Alternation": when both kinds of turn can be dispatched, the one
 * dispatched is of the other kind than the last that ran, an app's before
 * the first ("Dispatch").
 */
static void
test_service_alternates(smlm_unit_t *unit)
{
	rig_t g;

	for (int mode = 0; mode < 2; mode++) {
		setup(&g, mode == 1, 0, 0);
		live(&g, 0);
		g.sources[0].records = 1000;
		for (int i = 0; i < 4; i++)
			run(&g, 200);
		SMLM_CHECK(unit, g.dispatch_count >= 10);
		for (uint32_t i = 0; i < 10; i++)
			SMLM_CHECK_EQ(unit, g.dispatched[i].kind,
			    i % 2 == 0 ? SMLM_SCHED_SOURCE : SMLM_SCHED_SLOT);
		check_rig(unit, &g);
	}
}

/*
 * "Service turns": a service turn's credit is lent from the service
 * allowance, which a period restores to the service cap ("Observation"), so
 * a period's tranches spend at most the cap plus the rest of one turn
 * dispatched before it ("A host interrupt is not a new turn"); work beyond
 * it waits for the next period while app turns go on.
 */
static void
test_service_cap(smlm_unit_t *unit)
{
	rig_t g;
	uint32_t served = 0;

	for (int mode = 0; mode < 2; mode++) {
		setup(&g, mode == 1, 0, MAXSTEP);
		g.period_len = 200;
		live(&g, 0);
		g.sources[0].records = 1000;
		for (int i = 0; i < 20; i++)
			run(&g, 100);
		served = 0;
		for (uint32_t p = 0; p < 10; p++) {
			SMLM_CHECK(unit, g.service_spent[p] <= 2 * MAXSTEP);
			served += g.service_spent[p] != 0;
		}
		SMLM_CHECK(unit, served >= 9);
		check_rig(unit, &g);
	}
}

/*
 * "Service turns": a service turn's unspent credit returns to the service
 * allowance, but only if the turn was dispatched in the current period
 * ("A turn is charged to the period in which it was dispatched"), so the
 * allowance never passes its cap.
 */
static void
test_service_returns_unspent(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	rig_t g;

	for (int mode = 0; mode < 2; mode++) {
		/* Within a period: 32 lent, 4 spent, 28 back. */
		setup(&g, mode == 1, 0, 2 * MAXSTEP);
		g.period_len = 100;
		g.sources[0].records = 1;
		r = run(&g, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_IDLE);
		SMLM_CHECK_EQ(unit, g.service.allowance, 2 * MAXSTEP - 4);
		/* Saved across a boundary: nothing returns to the new cap. */
		setup(&g, mode == 1, 0, 2 * MAXSTEP);
		g.period_len = 100;
		g.sources[0].records = 2;
		r = run(&g, 4);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK_EQ(unit, g.sched.phase, SMLM_SCHED_RUNNING);
		SMLM_CHECK_EQ(unit, g.service.allowance, 0);
		g.clock = g.period_len;
		r = run(&g, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_IDLE);
		SMLM_CHECK_EQ(unit, g.log_len, 2);
		SMLM_CHECK_EQ(unit, g.service.allowance, 2 * MAXSTEP);
		check_rig(unit, &g);
	}
}

/*
 * "Every rotation is a cursor over a fixed order": three sources that stay
 * ready take the service turns in number order, so each commits a tranche
 * within as many service turns as there are sources ("Alternation").
 */
static void
test_sources_rotate(smlm_unit_t *unit)
{
	rig_t g;

	for (int mode = 0; mode < 2; mode++) {
		setup(&g, mode == 1, 0, 0);
		for (uint32_t i = 0; i < SOURCES; i++)
			g.sources[i].records = 1000;
		for (int i = 0; i < 4; i++)
			run(&g, 200);
		SMLM_CHECK(unit, g.dispatch_count >= 9);
		for (uint32_t i = 0; i < 9; i++) {
			SMLM_CHECK_EQ(unit, g.dispatched[i].kind,
			    SMLM_SCHED_SOURCE);
			SMLM_CHECK_EQ(unit, g.dispatched[i].index, i % SOURCES);
		}
		check_rig(unit, &g);
	}
}

/*
 * "Service turns": when the source of a service turn has no work left, the
 * next ready source takes the remainder, with no new dispatch.
 */
static void
test_service_remainder(smlm_unit_t *unit)
{
	rig_t g;

	for (int mode = 0; mode < 2; mode++) {
		setup(&g, mode == 1, 0, 0);
		g.sources[0].records = 1;
		g.sources[1].records = 1000;
		run(&g, QUANTUM);
		SMLM_CHECK(unit, logged(&g, 0, UNIT_SOURCE, 0));
		SMLM_CHECK(unit, logged(&g, 1, UNIT_SOURCE, 1));
		SMLM_CHECK_EQ(unit, g.log_len, QUANTUM / 4);
		SMLM_CHECK_EQ(unit, g.dispatch_count, 1);
		check_rig(unit, &g);
	}
}

/*
 * A turn of slot 0 that a run of 62 saves with a credit of 4, and behind it
 * the slot's scope, due at the next entry, and that of waiting slot 1, due a
 * tranche later.  A cleanup unit costs 12.
 */
static void
saved_turn_setup(rig_t *g, bool single_step)
{
	setup(g, single_step, 0, 0);
	g->clean_cost = 12;
	live(g, 0);
	g->procs[0].marked = true;
	g->procs[0].in_set = true;
	g->procs[0].deadline = 60;
	g->procs[1] = (proc_t){ .st = PROC_WAIT, .cost = 4, .marked = true,
	    .in_set = true, .deadline = 64 };
}

/*
 * A stop that the mandatory queue's own poll finds just after a tranche has
 * ended the worker of the saved turn: the run returns with the turn as it was,
 * and that run and the next make the units, and leave the books, of runs whose
 * first grant ends at the same fuel.
 */
static void
test_mandatory_call_stopped(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	rig_t cut, bounded;

	saved_turn_setup(&cut, false);
	saved_turn_setup(&bounded, false);
	run(&cut, 62);
	run(&bounded, 62);
	/* A window of one tranche, so that the queue polls before the next. */
	cut.window = cut.expire_cost;
	cut.stop_draw = cut.draws + 1;
	r = run(&cut, 32);
	cut.window = WINDOW;
	SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_STOP);
	SMLM_CHECK_EQ(unit, r.spent.raw, cut.expire_cost);
	SMLM_CHECK(unit, logged(&cut, 15, UNIT_EXPIRE, 0));
	SMLM_CHECK_EQ(unit, cut.sched.phase, SMLM_SCHED_RUNNING);
	SMLM_CHECK_EQ(unit, cut.sched.turn.credit, 4);
	r = run(&bounded, bounded.expire_cost);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
	for (int i = 0; i < 2; i++) {
		SMLM_CHECK_EQ(unit, cut.log_len, bounded.log_len);
		SMLM_CHECK(unit, memcmp(cut.log, bounded.log,
		    sizeof(cut.log)) == 0);
		SMLM_CHECK_EQ(unit, cut.sched.phase, bounded.sched.phase);
		SMLM_CHECK_EQ(unit, cut.app.deficit, bounded.app.deficit);
		SMLM_CHECK_EQ(unit, cut.app.slots.cursor,
		    bounded.app.slots.cursor);
		run(&cut, 64);
		run(&bounded, 64);
	}
	check_rig(unit, &cut);
	check_rig(unit, &bounded);
}

/*
 * The turn is judged only when it is
 * next, which shows only when mandatory work ends a turn's worker.  A turn
 * of slot 0 is saved with a credit of 4; at the next entry its scope is
 * due, and the expiry ends it, so its cleanup (12) no longer fits the
 * credit.  The turn is judged after the mark's removal, and the end of the
 * turn observes the clock only then, so the scope of waiting slot 1, due a
 * tranche later, expires after that removal.  A turn judged after every
 * call ends between the two tranches, and the expiry goes first.  The
 * second run's grant is one of 32, two of 16 or single steps.
 */
static void
test_turn_judged_when_next(smlm_unit_t *unit)
{
	static const struct {
		bool		single;
		uint32_t	grants[2];
	} divisions[] = { { false, { 32, 0 } }, { false, { 16, 16 } },
	    { true, { 32, 0 } } };
	smlm_sched_result_t r;
	rig_t g;

	for (size_t d = 0; d < sizeof(divisions) / sizeof(divisions[0]);
	    d++) {
		saved_turn_setup(&g, divisions[d].single);
		r = run(&g, 62);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK_EQ(unit, g.sched.turn.credit, 4);
		SMLM_CHECK_EQ(unit, g.log_len, 15);
		for (int i = 0; i < 2 && divisions[d].grants[i] != 0; i++)
			run(&g, divisions[d].grants[i]);
		SMLM_CHECK(unit, logged(&g, 15, UNIT_EXPIRE, 0));
		SMLM_CHECK(unit, logged(&g, 16, UNIT_REMOVE, 0));
		SMLM_CHECK(unit, logged(&g, 17, UNIT_EXPIRE, 1));
		SMLM_CHECK(unit, logged(&g, 18, UNIT_REMOVE, 1));
		check_rig(unit, &g);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_mandatory_goes_first),
	SMLM_UNIT_CASE(test_mandatory_waits_for_grant_only),
	SMLM_UNIT_CASE(test_service_alternates),
	SMLM_UNIT_CASE(test_service_cap),
	SMLM_UNIT_CASE(test_service_returns_unspent),
	SMLM_UNIT_CASE(test_sources_rotate),
	SMLM_UNIT_CASE(test_service_remainder),
	SMLM_UNIT_CASE(test_turn_judged_when_next),
	SMLM_UNIT_CASE(test_mandatory_call_stopped),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
