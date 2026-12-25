/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * CBMC harness: the scheduler's books never wrap (runtime/src/sched.c, file
 * comment).
 *
 * The failure it prevents: a deficit, an allowance, a turn's credit or
 * what is left of a grant that wraps around 2^32, which would hand a
 * worker nearly 2^32 units of fuel or starve an app forever.  The
 * scheduler uses no checked arithmetic for them; it rests on a bound
 * smlm_sched_init() checks once and on every hand-out staying within the
 * credit and what is left.  Unit tests and the scheduler model's traces
 * use small numbers; this proves the bound for every configuration init
 * accepts, values near 2^32 included.
 *
 * The proof is by induction over the steps of a run.  The base: init
 * leaves every deficit 0 and every allowance its cap.  The step: from any
 * state that is well formed and whose books are bounded, with any grant
 * left, the observation a run starts with, and the plan that decide() names,
 * applied whole by apply() (the run loop's own, included below), each
 * leave a state that is again both; a worker, a clock and a stop
 * flag do anything their contract in scheduler.h allows.  CBMC's overflow
 * checks cover every operation of the step.  A step that returns ends the
 * run, and the next run starts from the state it left, so every state a
 * run reaches is one the step starts from.
 *
 * The books are bounded when, with c the credit of the turn in flight if
 * it is a's:
 *   deficit(a) + c <= Q x weight(a) + MAXSTEP - 1;
 *   a capped app's allowance(a) + c, c only if the turn is of this
 *   period, <= cap(a); the same for the service and a service turn.
 *
 * A plan with a dispatch is taken in two parts, which keeps the proof small:
 * the round and the dispatch, and then its call, which is the plan that the
 * state they leave would get and so is covered as such.
 *
 * Two apps of up to two slots each and up to two sources, none among
 * them: no book depends on the counts, and the cursors' wrap is exercised
 * at two.  Counts past 32, which need more than one word of ready bits,
 * and past 2^31, where a distance along the ring would wrap and which no
 * memory holds, are left out.
 */

#include <stdbool.h>
#include <stdint.h>

#include "../../src/sched.c"

#define APPS		2u
#define WORKERS_MAX	2u	/* slots of an app; sources */

/* CBMC's nondeterministic values: any value of the type. */
uint32_t	nondet_u32(void);
bool		nondet_bool(void);

/* Q x weight(a) + MAXSTEP - 1 of each app, from the configuration. */
static uint64_t	deficit_bound[APPS];

typedef struct {
	smlm_sched_t	*s;
	uint32_t	 left;		/* what is left of the grant */
} world_t;

static bool
rotation_well_formed(const smlm_sched_rotation_t *r)
{
	/* No worker, no ready bits: ready[0] is not the rotation's. */
	if (r->count == 0)
		return (r->cursor == 0 && r->ready_count == 0);
	return (r->count <= WORKERS_MAX && r->cursor < r->count &&
	    (r->ready[0] >> r->count) == 0 &&
	    r->ready_count == (uint32_t)__builtin_popcount(r->ready[0]));
}

static bool
worker_valid(const smlm_sched_t *s, smlm_sched_worker_t w)
{
	switch (w.kind) {
	case SMLM_SCHED_SLOT:
		return (w.app < s->app_count &&
		    w.index < s->apps[w.app].slots.count);
	case SMLM_SCHED_SOURCE:
		return (w.index < s->service->sources.count);
	case SMLM_SCHED_MANDATORY:
		return (true);
	}
	return (false);
}

/* The credit of the turn in flight that a's books lent, if any. */
static uint64_t
lent_by_app(const smlm_sched_t *s, uint32_t a)
{
	const smlm_sched_turn_t *t = &s->turn;

	if (s->phase == SMLM_SCHED_NONE || t->worker.kind != SMLM_SCHED_SLOT ||
	    t->worker.app != a)
		return (0);
	return (t->credit);
}

static uint64_t
lent_by_service(const smlm_sched_t *s)
{
	if (s->phase == SMLM_SCHED_NONE ||
	    s->turn.worker.kind != SMLM_SCHED_SOURCE)
		return (0);
	return (s->turn.credit);
}

/* The invariant of the file comment. */
static bool
books_bounded(const smlm_sched_t *s)
{
	const smlm_sched_service_t *svc = s->service;
	bool old = s->turn.old;

	for (uint32_t i = 0; i < s->app_count; i++) {
		const smlm_sched_app_t *a = &s->apps[i];
		uint64_t lent = lent_by_app(s, i);

		if ((uint64_t)a->deficit + lent > deficit_bound[i])
			return (false);
		if (a->cap != 0 &&
		    (uint64_t)a->allowance + (old ? 0 : lent) > a->cap)
			return (false);
	}
	return (svc->cap == 0 || (uint64_t)svc->allowance +
	    (old ? 0 : lent_by_service(s)) <= svc->cap);
}

/*
 * What the rest of the scheduler keeps true: indexes in range, for memory
 * safety, ready counts that count the ready bits, the scheduler's own over all
 * the rotations among them, and costs as the contract answers them.
 */
static bool
well_formed(const smlm_sched_t *s)
{
	uint32_t ready;

	if (!rotation_well_formed(&s->service->sources))
		return (false);
	ready = s->service->sources.ready_count;
	for (uint32_t i = 0; i < s->app_count; i++) {
		if (!rotation_well_formed(&s->apps[i].slots))
			return (false);
		ready += s->apps[i].slots.ready_count;
	}
	if (s->ready_count != ready)
		return (false);
	if (s->ring >= s->app_count || s->round_first >= s->app_count)
		return (false);
	if (s->last_kind != SMLM_SCHED_SLOT &&
	    s->last_kind != SMLM_SCHED_SOURCE)
		return (false);
	if (s->cost_known && (!worker_valid(s, s->cost_of) || s->cost < 1 ||
	    s->cost > s->config.maxstep))
		return (false);
	switch (s->phase) {
	case SMLM_SCHED_NONE:
		return (true);
	case SMLM_SCHED_RUNNING:
	case SMLM_SCHED_OVER:
		return (s->turn.worker.kind != SMLM_SCHED_MANDATORY &&
		    worker_valid(s, s->turn.worker));
	}
	return (false);
}

/*
 * Any wakes of slots and sources, as a unit or the clock's reading makes
 * them; work for the mandatory queue is any_bool()'s, read at each decision.
 */
static void
wake_any(smlm_sched_t *s)
{
	if (nondet_bool())
		smlm_sched_wake(s, nondet_u32() % APPS,
		    nondet_u32() % WORKERS_MAX);
	if (nondet_bool())
		smlm_sched_wake_source(s, nondet_u32() % WORKERS_MAX);
}

/*
 * The worker under scheduler.h's contract: an ask commits nothing and answers
 * a cost of 1 to MAXSTEP; a hand-out spends at most its quantum, answers
 * YIELDED, ENDED or STOPPED only after a unit and OUT_OF_FUEL with a unit
 * that does not fit what is left of it, unless a unit woke a worker, which
 * ends the call whatever is left; the mandatory queue answers anything.
 */
static smlm_sched_answer_t
call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	world_t *w = ctx;
	smlm_sched_answer_t answer;
	uint32_t spent = nondet_u32(), cost = nondet_u32();

	__CPROVER_assert(quantum.raw <= w->left,
	    "a call is handed no more than is left of the grant");
	if (worker.kind != SMLM_SCHED_MANDATORY && quantum.raw != 0)
		__CPROVER_assert(w->s->phase != SMLM_SCHED_NONE &&
		    quantum.raw <= w->s->turn.credit,
		    "a turn's worker is handed no more than its credit");
	answer.kind = nondet_u32();
	__CPROVER_assume(answer.kind >= SMLM_SCHED_OUT_OF_FUEL &&
	    answer.kind <= SMLM_SCHED_STOPPED);
	__CPROVER_assume(spent <= quantum.raw);
	__CPROVER_assume(cost >= 1 && cost <= w->s->config.maxstep);
	if (quantum.raw == 0)
		__CPROVER_assume(answer.kind == SMLM_SCHED_OUT_OF_FUEL);
	if (answer.kind == SMLM_SCHED_YIELDED ||
	    answer.kind == SMLM_SCHED_ENDED ||
	    answer.kind == SMLM_SCHED_STOPPED)
		__CPROVER_assume(spent != 0);
	if (spent != 0 && nondet_bool())
		wake_any(w->s);
	else if (answer.kind == SMLM_SCHED_OUT_OF_FUEL)
		__CPROVER_assume(cost > quantum.raw - spent);
	answer.spent = smlm_fuel(spent);
	answer.cost = smlm_fuel(cost);
	return (answer);
}

/* The clock: a later period or not, and its reading wakes any workers. */
static bool
observe_clock(void *ctx)
{
	wake_any(((world_t *)ctx)->s);
	return (nondet_bool());
}

/* The stop flag and whether the mandatory queue has work: either. */
static bool
any_bool(void *ctx)
{
	(void)ctx;
	return (nondet_bool());
}

static void
havoc_rotation(smlm_sched_rotation_t *r)
{
	r->cursor = nondet_u32();
	r->ready_count = nondet_u32();
	r->ready[0] = nondet_u32();
}

static smlm_sched_worker_t
any_worker(void)
{
	return ((smlm_sched_worker_t){ .kind = nondet_u32(),
	    .app = nondet_u32(), .index = nondet_u32() });
}

/* Whether q does nothing but the hand-out that p ends with. */
static bool
same_call(const plan_t *p, plan_t q)
{
	return (!q.pass && !q.poll && !q.dispatch &&
	    q.last.kind == SMLM_SCHED_HAND_OUT &&
	    q.last.fuel == p->last.fuel &&
	    q.last.worker.kind == p->last.worker.kind &&
	    q.last.worker.app == p->last.worker.app &&
	    q.last.worker.index == p->last.worker.index);
}

int
main(void)
{
	uint32_t ready[APPS + 1][1];
	smlm_sched_app_t apps[APPS];
	smlm_sched_service_t service;
	smlm_sched_config_t cfg;
	smlm_sched_env_t env;
	smlm_sched_t s;
	plan_t p;
	run_t run;
	world_t w;

	/* The base: any configuration init accepts. */
	cfg = (smlm_sched_config_t){ .quantum = nondet_u32(),
	    .maxstep = nondet_u32(),
	    .single_step = nondet_bool() };
	for (uint32_t i = 0; i < APPS; i++)
		apps[i] = (smlm_sched_app_t){ .weight = nondet_u32(),
		    .cap = nondet_u32(), .slots = { .count = nondet_u32(),
		    .ready = ready[i] } };
	service = (smlm_sched_service_t){ .cap = nondet_u32(),
	    .sources = { .count = nondet_u32(), .ready = ready[APPS] } };
	for (uint32_t i = 0; i < APPS; i++)
		__CPROVER_assume(apps[i].slots.count <= WORKERS_MAX);
	__CPROVER_assume(service.sources.count <= WORKERS_MAX);
	__CPROVER_assume(smlm_sched_init(&s, &cfg, apps, APPS, &service));
	for (uint32_t i = 0; i < APPS; i++)
		deficit_bound[i] = (uint64_t)cfg.quantum * apps[i].weight +
		    cfg.maxstep - 1;
	__CPROVER_assert(well_formed(&s) && books_bounded(&s),
	    "init leaves a well-formed state with bounded books");

	/* The step: from any state the invariant admits. */
	for (uint32_t i = 0; i < APPS; i++) {
		apps[i].deficit = nondet_u32();
		apps[i].allowance = nondet_u32();
		havoc_rotation(&apps[i].slots);
	}
	service.allowance = nondet_u32();
	havoc_rotation(&service.sources);
	s.ready_count = nondet_u32();
	s.ring = nondet_u32();
	s.round_first = nondet_u32();
	s.unobserved = nondet_bool();
	s.last_kind = nondet_u32();
	s.phase = nondet_u32();
	s.turn = (smlm_sched_turn_t){ .worker = any_worker(),
	    .credit = nondet_u32(), .old = nondet_bool() };
	s.cost_of = any_worker();
	s.cost = nondet_u32();
	s.cost_known = nondet_bool();
	__CPROVER_assume(well_formed(&s) && books_bounded(&s));

	w = (world_t){ .s = &s, .left = nondet_u32() };
	env = (smlm_sched_env_t){ .ctx = &w, .call = call,
	    .observe = observe_clock, .poll = any_bool, .mandatory = any_bool };

	if (nondet_bool()) {
		/* A run's start: the observation, and no cost known. */
		observe(&s, &env);
		s.cost_known = false;
	} else {
		run = (run_t){ .left = w.left, .polled = nondet_bool() };
		p = decide(&s, run.left, run.polled, any_bool(&w));
		if (p.last.kind == SMLM_SCHED_HAND_OUT)
			__CPROVER_assert(p.last.fuel >= 1 &&
			    p.last.fuel <= run.left &&
			    p.last.fuel <= p.credit,
			    "a hand-out is 1 or more, within what is left and "
			    "a turn's credit");
		if (p.dispatch) {
			start_turn(&s, &env, &p);
			__CPROVER_assert(same_call(&p, decide(&s, run.left,
			    true, false)), "behind a dispatch the state is "
			    "one whose plan is the same call");
		} else {
			/* The constant leaves start_turn() out of the proof. */
			p.dispatch = false;
			apply(&s, &env, &p, &run);
		}
	}
	__CPROVER_assert(well_formed(&s) && books_bounded(&s),
	    "an observation and a plan keep the state well formed and the "
	    "books bounded");
	return (0);
}
