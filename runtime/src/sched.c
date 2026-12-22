/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scheduler (scheduler.h).
 *
 * smlm_sched_next() is the rule: the next
 * unit is the mandatory queue's next tranche if it has work; else the
 * pending unit of the turn in flight, once the turn is judged; else the
 * first unit of the worker a dispatch selects; else none.  The apply
 * functions below change the state as one step says, and smlm_sched_run()
 * strings them together with the calls to the edge.
 *
 * A hand-out is everything its worker may spend at that moment, so a turn is
 * one call of its worker unless the grant, a stop or the worker's own answer
 * cuts it.  The worker polls for a stop inside the call, after each POLL of
 * fuel or less; the scheduler knows nothing of where.
 *
 * The mandatory queue holds no turn and no credit: its tranches are handed
 * what is left of the grant and move no book and no cursor, so they are paid
 * from the grant alone and never wait for an app's fuel or the service
 * allowance.  While it has work the turn in
 * flight is left as it is and judged once on the state the tranches leave
 * ("The turn is judged when it is next"): a worker that waited passes the
 * turn's remainder (PASS) or the turn ends (END) only then.
 *
 * With no turn in flight the next unit is the first unit of the worker a
 * dispatch selects, and it is priced like any other before anything is
 * lent: a run that cannot pay it returns GRANT with no round started and no
 * turn dispatched.  A service turn is dispatched when a source is ready and
 * the service offer is at least MAXSTEP, and either the last turn to commit
 * a unit was an app's or no app's turn can be dispatched ("Dispatch",
 * "Alternation"); it starts no round.  Each pass polls once, after judging
 * the turn and before applying what the selection decides (the scheduler
 * model's Settle, Poll, Select), so a stop leaves the same.  The next run
 * selects again from the state it finds.  A worker whose own poll found the
 * stop flag answers STOPPED: its units are applied to the books and the run
 * returns STOP at once, with the turn in flight and nothing judged, observed
 * or selected, as after a grant that ended at the same fuel.
 *
 * Only a unit moves a cursor: a call that committed a unit puts its owner's
 * cursor just past the worker, and for an app's turn the ring cursor just
 * past the app, and nothing else does but the start of a round.  A worker
 * chosen for a remainder whose unit does not fit therefore keeps no place.
 *
 * A cost is used only for the worker it was asked of (cost_of) and only
 * from the call just before: every answer forgets the cost it does not
 * report, so a unit of another worker in between, a mandatory tranche
 * included, makes the loop ask again.
 *
 * Every book stays bounded with no checked arithmetic: a deficit only
 * grows by a round, which only an app whose deficit is below MAXSTEP
 * joins, so it stays below MAXSTEP + Q x SMLM_SCHED_WEIGHT_MAX, which
 * smlm_sched_init() checks fits; an allowance never passes its cap; a
 * credit and what it returns never pass the offer it was lent.
 *
 * Seeded faults, compiled only into test builds, show that the tests
 * catch a scheduler that breaks a rule: SMLM_SCHED_SEED_FIRST_IN_LINE
 * puts the cursor at a worker that was chosen and did not run,
 * SMLM_SCHED_SEED_CHARGE_AFTER charges the books after each call instead
 * of lending the credit at dispatch, SMLM_SCHED_SEED_NO_PERIOD ignores a
 * later period, SMLM_SCHED_SEED_IGNORE_WAITING keeps a slot that waits
 * ready and in the turn, SMLM_SCHED_SEED_SHORT_HAND_OUT hands out at most 32
 * fuel, so that a turn takes several calls, SMLM_SCHED_SEED_BEYOND_CREDIT
 * hands a turn's worker what is left whatever its credit,
 * SMLM_SCHED_SEED_STOP_SETTLES observes and ends the turn of a worker that
 * was stopped, SMLM_SCHED_SEED_STOP_POLLS_AGAIN goes on to the run's own poll
 * after one, SMLM_SCHED_SEED_RING_FROM_ZERO breaks the tie between eligible
 * apps by the app's index instead of the ring cursor,
 * SMLM_SCHED_SEED_NO_CARRY drops the deficit a round adds to,
 * SMLM_SCHED_SEED_ENDED_WAITS takes a worker that ended for one that
 * waits, so its slot loses the turn kept for its cleanup,
 * SMLM_SCHED_SEED_DISPATCH_FIRST dispatches a turn before pricing its first
 * unit, asking the cost only once the credit is lent.  For service work:
 * SMLM_SCHED_SEED_TURN_FIRST runs the turn in flight ahead of the mandatory
 * queue, SMLM_SCHED_SEED_MAND_CREDIT charges a mandatory tranche to the
 * turn in flight, SMLM_SCHED_SEED_JUDGE_EVERY_CALL judges the turn after
 * every call instead of once the mandatory queue is empty,
 * SMLM_SCHED_SEED_SERVICE_UNCAPPED offers a service turn Q whatever the
 * service allowance, SMLM_SCHED_SEED_SOURCE_CURSOR_STUCK leaves the source
 * cursor where it is after a tranche, SMLM_SCHED_SEED_NO_ALTERNATION
 * dispatches a service turn whenever one can be,
 * SMLM_SCHED_SEED_STOP_AFTER_GRANT decides a GRANT or IDLE return before
 * the poll, SMLM_SCHED_SEED_SERVICE_ROUND starts a round as it dispatches a
 * service turn, and SMLM_SCHED_SEED_SLOT_CURSOR_STUCK leaves a slot cursor where
 * it is after a unit (the scheduler model's pcur_stuck).  For the books'
 * bounded check (runtime/test/cbmc/sched_books.c): SMLM_SCHED_SEED_NO_BOUND
 * accepts a configuration whose largest deficit does not fit.
 */

#include <stdbool.h>
#include <stdckdint.h>
#include <stdint.h>

#include "scheduler.h"
#include "units.h"

/* What a dispatch with no turn in flight selects. */
typedef struct {
	smlm_sched_worker_t	worker;
	bool			round;		/* after starting a round */
} dispatch_t;

static uint32_t		 after(uint32_t i, uint32_t count);
static uint32_t		 allowance_of(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static uint32_t		 at_ring(const smlm_sched_t *s, uint32_t from,
    uint32_t i);
static bool		 eligible(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static bool		 first_ready(const smlm_sched_rotation_t *r,
    uint32_t *at);
static uint32_t		 hand_out(uint32_t credit, uint32_t left);
static bool		 is_ready(const smlm_sched_rotation_t *r, uint32_t i);
static bool		 joins_round(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static bool		 known(const smlm_sched_t *s, smlm_sched_worker_t w);
static smlm_sched_step_t mandatory_step(const smlm_sched_t *s,
    uint32_t left);
static uint32_t		 min2(uint32_t a, uint32_t b);
static uint32_t		 min3(uint32_t a, uint32_t b, uint32_t c);
static uint32_t		 offer_of(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static smlm_sched_rotation_t *owner_of(const smlm_sched_t *s,
    smlm_sched_worker_t w);
static uint32_t		 refilled(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static smlm_sched_step_t running_step(const smlm_sched_t *s,
    uint32_t left, bool mandatory);
static bool		 select_app(const smlm_sched_t *s, dispatch_t *d);
static bool		 select_dispatch(const smlm_sched_t *s,
    dispatch_t *d);
static uint32_t		 service_offer(const smlm_sched_t *s);
static void		 set_ready(smlm_sched_rotation_t *r, uint32_t i);
static smlm_sched_step_t turn_step(const smlm_sched_t *s, uint32_t left);
static void		 apply_answer(smlm_sched_t *s,
    smlm_sched_answer_t answer);
static void		 apply_dispatch(smlm_sched_t *s,
    smlm_sched_step_t step);
static void		 apply_end(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_cause_t cause);
static smlm_sched_cause_t end_cause(const smlm_sched_t *s);
static void		 apply_mandatory(smlm_sched_t *s,
    smlm_sched_answer_t answer);
static void		 apply_period(smlm_sched_t *s, uint64_t period);
static void		 apply_round(smlm_sched_t *s);
static void		 ask(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_worker_t w);
static bool		 call_worker(smlm_sched_t *s,
    const smlm_sched_env_t *env, smlm_sched_step_t step, uint32_t *left);
static void		 observe(smlm_sched_t *s, const smlm_sched_env_t *env);
static void		 report_end(const smlm_sched_t *s,
    const smlm_sched_env_t *env, const smlm_sched_turn_t *ended,
    smlm_sched_cause_t cause);
static bool		 apply_step(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_step_t step, uint32_t *left, bool *polled,
    smlm_sched_result_t *result);

/*
 * Tells env a decision just applied, whose members follow, if it asked to be
 * told; else they are not evaluated and no decision is built.
 */
#define REPORT(env, ...) do {						\
	if ((env)->decided != NULL)					\
		(env)->decided((env)->ctx,				\
		    &(smlm_sched_decision_t){ __VA_ARGS__ });		\
} while (0)

static const smlm_sched_worker_t mandatory_queue = {
	.kind = SMLM_SCHED_MANDATORY,
};

static uint32_t
min2(uint32_t a, uint32_t b)
{
	return (a < b ? a : b);
}

static uint32_t
min3(uint32_t a, uint32_t b, uint32_t c)
{
	return (min2(min2(a, b), c));
			}

/* The member after i in a cyclic order of count members. */
static uint32_t
after(uint32_t i, uint32_t count)
{
	return (i + 1 == count ? 0 : i + 1);
			}

static bool
is_ready(const smlm_sched_rotation_t *r, uint32_t i)
{
	return ((r->ready[i / 32] >> (i % 32) & 1u) != 0);
			}

static void
set_ready(smlm_sched_rotation_t *r, uint32_t i)
{
	if (!is_ready(r, i)) {
		r->ready[i / 32] |= 1u << (i % 32);
		r->ready_count++;
	}
			}

/*
 * The first ready worker at or after the cursor, in the rotation's order
 * and around.
 */
static bool
first_ready(const smlm_sched_rotation_t *r, uint32_t *at)
{
	for (uint32_t i = 0; i < r->count; i++) {
		uint32_t w = r->cursor + i;

		if (w >= r->count)
			w -= r->count;
		if (is_ready(r, w)) {
			*at = w;
			return (true);
		}
	}
	return (false);
			}

/*
 * The rotation a slot or a source belongs to: its owner's, the app's or
 * the service's.  The rotations are the host's memory, not s's.
 */
static smlm_sched_rotation_t *
owner_of(const smlm_sched_t *s, smlm_sched_worker_t w)
{
	if (w.kind == SMLM_SCHED_SOURCE)
		return (&s->service->sources);
	return (&s->apps[w.app].slots);
			}

/* A cost is known only for the worker it was asked of. */
static bool
known(const smlm_sched_t *s, smlm_sched_worker_t w)
{
	return (s->cost_known && s->cost_of.kind == w.kind &&
	    s->cost_of.app == w.app && s->cost_of.index == w.index);
			}

/* An app without a cap is never limited by its allowance: Q stands in. */
static uint32_t
allowance_of(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
	return (a->cap != 0 ? a->allowance : s->config.quantum);
			}

/* Rule 1: the smallest of Q, the deficit and the allowance. */
static uint32_t
offer_of(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
	return (min3(s->config.quantum, a->deficit, allowance_of(s, a)));
			}

/*
 * A service turn's offer: the smaller of Q and the service allowance, Q
 * with no service cap ("Dispatch", "Service turns").
 */
static uint32_t
service_offer(const smlm_sched_t *s)
{
	const smlm_sched_service_t *svc = s->service;

#ifdef SMLM_SCHED_SEED_SERVICE_UNCAPPED
	return (s->config.quantum);
#endif
	if (svc->cap == 0 || svc->allowance > s->config.quantum)
		return (s->config.quantum);
	return (svc->allowance);
			}

/*
 * The ordinary mode's hand-out, everything that may be spent: the smaller of
 * the credit and what is left of the grant.  The mandatory queue, which no
 * credit limits, passes left for both.
 */
static uint32_t
hand_out(uint32_t credit, uint32_t left)
{
#if defined(SMLM_SCHED_SEED_SHORT_HAND_OUT)
	return (min3(credit, left, 32));
#elif defined(SMLM_SCHED_SEED_BEYOND_CREDIT)
	(void)credit;
	return (left);
#else
	return (min2(credit, left));
#endif
}

/* Rule 1: a ready process and an offer of at least MAXSTEP. */
static bool
eligible(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
	return (a->slots.ready_count != 0 &&
	    offer_of(s, a) >= s->config.maxstep);
			}

/* Rule 4: who joins a round, and the deficit a round leaves it. */
static bool
joins_round(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
	return (a->slots.ready_count != 0 &&
	    allowance_of(s, a) >= s->config.maxstep);
			}

static uint32_t
refilled(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
#ifdef SMLM_SCHED_SEED_NO_CARRY
	return (s->config.quantum * a->weight);
#else
	return (a->deficit + s->config.quantum * a->weight);
#endif
			}

/* The ith app of the ring from the app from (rule 2's tie-break). */
static uint32_t
at_ring(const smlm_sched_t *s, uint32_t from, uint32_t i)
{
#ifdef SMLM_SCHED_SEED_RING_FROM_ZERO
	(void)s;
	(void)from;
	return (i);
#else
	return (from + i < s->app_count ? from + i : from + i - s->app_count);
#endif
			}

/*
 * Rule 2: the first eligible app at or after the ring cursor.  With none,
 * rule 4 starts a round one position further along the ring than the last;
 * an app that joins it has a ready process, an allowance of at least
 * MAXSTEP and a deficit of at least Q, so it is eligible, and one that does
 * not is not, so the dispatch goes to the first app that joins at or after
 * the round's start.  With no app to join either, no app's turn can be
 * dispatched.  The worker is the app's first ready slot at or after its
 * cursor: an eligible app has one, as its ready_count, which is not 0,
 * counts the bits set.
 */
static bool
select_app(const smlm_sched_t *s, dispatch_t *d)
{
	uint32_t start = after(s->round_first, s->app_count);
	const smlm_sched_app_t *a;
	uint32_t app;

	*d = (dispatch_t){ .worker = { .kind = SMLM_SCHED_SLOT } };
	for (uint32_t i = 0; i < s->app_count; i++) {
		app = at_ring(s, s->ring, i);
		a = &s->apps[app];
		if (eligible(s, a)) {
			d->worker.app = app;
			first_ready(&a->slots, &d->worker.index);
			return (true);
		}
	}
	for (uint32_t i = 0; i < s->app_count; i++) {
		app = at_ring(s, start, i);
		a = &s->apps[app];
		if (joins_round(s, a)) {
			d->worker.app = app;
			d->round = true;
			first_ready(&a->slots, &d->worker.index);
			return (true);
		}
	}
	return (false);
			}

/*
 * "Dispatch": a service turn if a source is ready, the service offer is at
 * least MAXSTEP, and either the last turn that committed a unit was an
 * app's or no app's turn can be dispatched; otherwise an app's turn.  The
 * source is the first ready one at or after the source cursor.  A round
 * keeps the selection: it is started only for an app's turn and changes
 * neither the sources nor the kind of the last turn.
 */
static bool
select_dispatch(const smlm_sched_t *s, dispatch_t *d)
{
	const smlm_sched_rotation_t *src = &s->service->sources;
	bool app_can, service_can;

	app_can = select_app(s, d);
	service_can = src->ready_count != 0 &&
	    service_offer(s) >= s->config.maxstep;
#ifdef SMLM_SCHED_SEED_NO_ALTERNATION
	app_can = false;
#endif
	if (service_can && (s->last_kind == SMLM_SCHED_SLOT || !app_can)) {
		*d = (dispatch_t){ .worker = { .kind = SMLM_SCHED_SOURCE } };
		first_ready(src, &d->worker.index);
		return (true);
	}
	return (app_can);
			}

bool
smlm_sched_init(smlm_sched_t *s, const smlm_sched_config_t *cfg,
    smlm_sched_app_t *apps, uint32_t app_count,
    smlm_sched_service_t *service)
{
	smlm_sched_rotation_t *r;
	uint32_t grant, bound;

	if (cfg->maxstep == 0 || cfg->maxstep > cfg->quantum || app_count == 0)
		return (false);
	/* The largest deficit a round can leave must fit (file comment). */
#ifndef SMLM_SCHED_SEED_NO_BOUND
	if (ckd_mul(&grant, cfg->quantum, SMLM_SCHED_WEIGHT_MAX) ||
	    ckd_add(&bound, grant, cfg->maxstep))
		return (false);
#endif
	if (service->cap != 0 && service->cap < cfg->maxstep)
		return (false);
	for (uint32_t i = 0; i < app_count; i++)
		if (apps[i].weight == 0 ||
		    apps[i].weight > SMLM_SCHED_WEIGHT_MAX ||
		    (apps[i].cap != 0 && apps[i].cap < cfg->maxstep))
			return (false);
	for (uint32_t i = 0; i <= app_count; i++) {
		r = i < app_count ? &apps[i].slots : &service->sources;
		for (uint32_t w = 0; w < (r->count + 31) / 32; w++)
			r->ready[w] = 0;
		r->cursor = 0;
		r->ready_count = 0;
	}
	for (uint32_t i = 0; i < app_count; i++) {
		apps[i].deficit = 0;
		apps[i].allowance = apps[i].cap;
	}
	service->allowance = service->cap;
	*s = (smlm_sched_t){
		.config = *cfg,
		.apps = apps,
		.app_count = app_count,
		.service = service,
		/* The first round starts at app 0, one past this. */
		.round_first = app_count - 1,
		.last_kind = SMLM_SCHED_SLOT,
	};
	return (true);
			}

bool
smlm_sched_wake(smlm_sched_t *s, uint32_t app, uint32_t slot)
{
	if (app >= s->app_count || slot >= s->apps[app].slots.count)
		return (false);
	set_ready(&s->apps[app].slots, slot);
	return (true);
			}

bool
smlm_sched_wake_source(smlm_sched_t *s, uint32_t source)
{
	if (source >= s->service->sources.count)
		return (false);
	set_ready(&s->service->sources, source);
	return (true);
			}

/*
 * The mandatory queue's next tranche, paid from what is left of the grant
 * alone: no credit limits its hand-out, which is all of it.  In the ordinary
 * mode a hand-out of at least MAXSTEP fits any tranche, so the cost need not
 * be asked.
 */
static smlm_sched_step_t
mandatory_step(const smlm_sched_t *s, uint32_t left)
{
	bool single = s->config.single_step;

	if (!known(s, mandatory_queue)) {
		if (single || left < s->config.maxstep)
			return ((smlm_sched_step_t){ .kind = SMLM_SCHED_ASK,
			    .worker = mandatory_queue });
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_HAND_OUT,
		    .worker = mandatory_queue,
		    .fuel = hand_out(left, left) });
	}
	if (s->cost > left)
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_GRANT,
		    .fuel = s->cost });
	return ((smlm_sched_step_t){ .kind = SMLM_SCHED_HAND_OUT,
	    .worker = mandatory_queue,
	    .fuel = single ? s->cost : hand_out(left, left) });
			}

/*
 * The turn in flight, judged on the state it is found in: a worker that is
 * no longer ready passes the remainder to its owner's first ready worker
 * at or after the cursor, or with none the turn ends; a unit above the
 * credit ends it; a unit above what is left returns GRANT; else the worker
 * is handed all that it may spend, the smaller of the credit and what is left.
 */
static smlm_sched_step_t
turn_step(const smlm_sched_t *s, uint32_t left)
{
	const smlm_sched_turn_t *t = &s->turn;
	const smlm_sched_rotation_t *r = owner_of(s, t->worker);
	uint32_t maxstep = s->config.maxstep;
	bool single = s->config.single_step;
	smlm_sched_worker_t next = t->worker;

	if (!is_ready(r, t->worker.index)) {
		if (!first_ready(r, &next.index))
			return ((smlm_sched_step_t){ .kind = SMLM_SCHED_END });
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_PASS,
		    .worker = next });
	}
	if (!known(s, t->worker)) {
		/*
		 * Every unit fits a hand-out of at least MAXSTEP, so the
		 * ordinary mode need not ask.
		 */
		if (!single && t->credit >= maxstep && left >= maxstep)
			return ((smlm_sched_step_t){
			    .kind = SMLM_SCHED_HAND_OUT, .worker = t->worker,
			    .fuel = hand_out(t->credit, left) });
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_ASK,
		    .worker = t->worker });
	}
	if (s->cost > t->credit)
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_END });
	if (s->cost > left)
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_GRANT,
		    .fuel = s->cost });
	return ((smlm_sched_step_t){ .kind = SMLM_SCHED_HAND_OUT,
	    .worker = t->worker,
	    .fuel = single ? s->cost : hand_out(t->credit, left) });
			}

/*
 * With a turn in flight: the mandatory queue's tranches first, while it has
 * work, leaving the turn as it is; then the turn, judged once on the state
 * the tranches leave.
 */
static smlm_sched_step_t
running_step(const smlm_sched_t *s, uint32_t left, bool mandatory)
{
#ifdef SMLM_SCHED_SEED_TURN_FIRST
	if (is_ready(owner_of(s, s->turn.worker), s->turn.worker.index))
		return (turn_step(s, left));
#endif
	if (mandatory)
		return (mandatory_step(s, left));
	return (turn_step(s, left));
			}

/*
 * What the pass does next, its poll aside: the turn judged, the mandatory
 * queue's tranche, or the selection.
 */
static smlm_sched_step_t
decide(const smlm_sched_t *s, uint32_t left, bool mandatory)
{
	dispatch_t d;

	switch (s->phase) {
	case SMLM_SCHED_OVER:
		/* A yield ends the turn with the call ("Polls"). */
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_END });
	case SMLM_SCHED_RUNNING:
		return (running_step(s, left, mandatory));
	case SMLM_SCHED_NONE:
		break;
	}
	if (mandatory)
		return (mandatory_step(s, left));
	if (!select_dispatch(s, &d))
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_IDLE });
	/*
	 * The first unit of the selected worker is priced before the round
	 * and the dispatch, as a turn's would be with the offer as the
	 * credit: an offer is at least MAXSTEP, so every unit fits it.  The
	 * round leaves the selection and the cost as they are.
	 */
#ifndef SMLM_SCHED_SEED_DISPATCH_FIRST
	if (!known(s, d.worker) &&
	    (s->config.single_step || left < s->config.maxstep))
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_ASK,
		    .worker = d.worker, .round = d.round });
	if (known(s, d.worker) && s->cost > left)
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_GRANT,
		    .fuel = s->cost });
#endif
	if (d.round)
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_ROUND });
	return ((smlm_sched_step_t){ .kind = SMLM_SCHED_DISPATCH,
	    .worker = d.worker });
			}

/*
 * Whether step judges the turn, which a pass does before its poll (the
 * scheduler model's Settle): it ends the turn, passes its remainder, or asks
 * the cost of its worker's pending unit.  Every other step follows the poll.
 */
static bool
judges_turn(const smlm_sched_t *s, smlm_sched_step_t step)
{
	switch (step.kind) {
	case SMLM_SCHED_END:
	case SMLM_SCHED_PASS:
		return (true);
	case SMLM_SCHED_ASK:
		return (s->phase != SMLM_SCHED_NONE &&
		    step.worker.kind != SMLM_SCHED_MANDATORY);
	case SMLM_SCHED_IDLE:
	case SMLM_SCHED_GRANT:
#ifdef SMLM_SCHED_SEED_STOP_AFTER_GRANT
		return (true);
#endif
	case SMLM_SCHED_DISPATCH:
	case SMLM_SCHED_ROUND:
	case SMLM_SCHED_HAND_OUT:
	case SMLM_SCHED_POLL:
		break;
	}
	return (false);
			}

smlm_sched_step_t
smlm_sched_next(const smlm_sched_t *s, uint32_t left, bool polled,
    bool mandatory)
{
	smlm_sched_step_t step = decide(s, left, mandatory);

	if (!polled && !judges_turn(s, step))
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_POLL });
	return (step);
			}

/*
 * Rule 2 and "Service turns": the offer is lent to a turn of the step's
 * worker, an app's from its deficit and allowance, a service turn's from
 * the service allowance.  A cost asked for the worker stays known: it is
 * the turn's.
 */
static void
apply_dispatch(smlm_sched_t *s, smlm_sched_step_t step)
{
	smlm_sched_service_t *svc = s->service;
	smlm_sched_app_t *a;
	uint32_t offer;

	if (step.worker.kind == SMLM_SCHED_SOURCE) {
		offer = service_offer(s);
		if (svc->cap != 0)
			svc->allowance -= offer;
	} else {
		a = &s->apps[step.worker.app];
		offer = offer_of(s, a);
#ifndef SMLM_SCHED_SEED_CHARGE_AFTER
		a->deficit -= offer;
		if (a->cap != 0)
			a->allowance -= offer;
#endif
	}
	s->turn = (smlm_sched_turn_t){ .worker = step.worker,
	    .credit = offer };
	s->phase = SMLM_SCHED_RUNNING;
			}

/*
 * Rule 4: every app that joins the round adds Q x w to its deficit, and the
 * round starts one position further along the ring.  No app is eligible, so
 * each such app has a deficit below MAXSTEP (the file comment's bound).
 */
static void
apply_round(smlm_sched_t *s)
{
	for (uint32_t i = 0; i < s->app_count; i++) {
		smlm_sched_app_t *a = &s->apps[i];

		if (joins_round(s, a))
			a->deficit = refilled(s, a);
	}
	s->round_first = after(s->round_first, s->app_count);
	s->ring = s->round_first;
			}

/*
 * Asks the cost of w's next unit: a call with a quantum of 0 commits
 * nothing and answers the cost (scheduler.h).
 */
static void
ask(smlm_sched_t *s, const smlm_sched_env_t *env, smlm_sched_worker_t w)
{
	s->cost = env->call(env->ctx, w, smlm_fuel(0)).cost.raw;
	s->cost_of = w;
	s->cost_known = true;
			}

/*
 * Calls the step's worker on its quantum and applies its answer; the
 * worker spends at most the quantum (scheduler.h).  Returns whether the worker
 * was stopped, which ends the run.
 */
static bool
call_worker(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_step_t step, uint32_t *left)
{
	smlm_sched_answer_t answer;

	answer = env->call(env->ctx, step.worker, smlm_fuel(step.fuel));
	*left -= answer.spent.raw;
	if (step.worker.kind == SMLM_SCHED_MANDATORY)
		apply_mandatory(s, answer);
	else
		apply_answer(s, answer);
	if (answer.kind == SMLM_SCHED_STOPPED) {
#ifdef SMLM_SCHED_SEED_STOP_SETTLES
		observe(s, env);
		if (s->phase != SMLM_SCHED_NONE)
			apply_end(s, env, SMLM_SCHED_CAUSE_CREDIT);
#endif
#ifndef SMLM_SCHED_SEED_STOP_POLLS_AGAIN
		return (true);
#endif
	}
#ifdef SMLM_SCHED_SEED_JUDGE_EVERY_CALL
	if (step.worker.kind == SMLM_SCHED_MANDATORY &&
	    s->phase == SMLM_SCHED_RUNNING &&
	    is_ready(owner_of(s, s->turn.worker), s->turn.worker.index)) {
		ask(s, env, s->turn.worker);
		if (s->cost > s->turn.credit) {
			if (s->unobserved)
				observe(s, env);
			apply_end(s, env, SMLM_SCHED_CAUSE_CREDIT);
		}
	}
#endif
	return (false);
			}

/*
 * The mandatory queue's answer.  Its tranches were paid from the grant
 * alone; they move no book, no credit and no cursor.  Whether it still has
 * work is the environment's to say, at the next pass (scheduler.h).
 */
static void
apply_mandatory(smlm_sched_t *s, smlm_sched_answer_t answer)
{
	s->cost_known = false;
	if (answer.spent.raw != 0) {
		s->unobserved = true;
#ifdef SMLM_SCHED_SEED_MAND_CREDIT
		if (s->phase != SMLM_SCHED_NONE)
			s->turn.credit -= answer.spent.raw < s->turn.credit ?
			    answer.spent.raw : s->turn.credit;
#endif
	}
	switch (answer.kind) {
	case SMLM_SCHED_OUT_OF_FUEL:
		s->cost = answer.cost.raw;
		s->cost_of = mandatory_queue;
		s->cost_known = true;
		break;
	case SMLM_SCHED_WAITING:
	case SMLM_SCHED_YIELDED:
	case SMLM_SCHED_ENDED:
	case SMLM_SCHED_STOPPED:
		break;
	}
			}

/*
 * The answer of the turn's worker.  A call that spent fuel committed a
 * unit, which moves the cursors and makes the turn's kind the last that
 * ran; the answer then says whether the worker is still ready and whether
 * the turn is over.  Which worker takes a remainder is judged when the
 * turn is next (smlm_sched_next()).
 */
static void
apply_answer(smlm_sched_t *s, smlm_sched_answer_t answer)
{
	smlm_sched_turn_t *t = &s->turn;
	smlm_sched_rotation_t *r = owner_of(s, t->worker);
	uint32_t w = t->worker.index;

	s->cost_known = false;
	if (answer.spent.raw != 0) {
		t->credit -= answer.spent.raw;
#ifdef SMLM_SCHED_SEED_CHARGE_AFTER
		if (t->worker.kind == SMLM_SCHED_SLOT) {
			smlm_sched_app_t *a = &s->apps[t->worker.app];

			a->deficit -= answer.spent.raw;
			if (a->cap != 0 && !t->old)
				a->allowance -= answer.spent.raw;
		}
#endif
		s->unobserved = true;
		s->last_kind = t->worker.kind;
#if defined(SMLM_SCHED_SEED_SOURCE_CURSOR_STUCK)
		if (t->worker.kind != SMLM_SCHED_SOURCE)
#elif defined(SMLM_SCHED_SEED_SLOT_CURSOR_STUCK)
		if (t->worker.kind != SMLM_SCHED_SLOT)
#endif
			r->cursor = after(w, r->count);
		if (t->worker.kind == SMLM_SCHED_SLOT)
			s->ring = after(t->worker.app, s->app_count);
	}
	switch (answer.kind) {
	case SMLM_SCHED_OUT_OF_FUEL:
		s->cost = answer.cost.raw;
		s->cost_of = t->worker;
		s->cost_known = true;
		break;
	case SMLM_SCHED_YIELDED:
		s->phase = SMLM_SCHED_OVER;
		break;
#ifdef SMLM_SCHED_SEED_ENDED_WAITS
	case SMLM_SCHED_ENDED:
#endif
	case SMLM_SCHED_WAITING:
#ifndef SMLM_SCHED_SEED_IGNORE_WAITING
		r->ready[w / 32] &= ~(1u << (w % 32));
		r->ready_count--;
#endif
		break;
#ifndef SMLM_SCHED_SEED_ENDED_WAITS
	case SMLM_SCHED_ENDED:
#endif
	case SMLM_SCHED_STOPPED:
		break;
	}
			}

/*
 * The end of a turn, after the observation that follows its units: the
 * credit returns to what it was lent from, to an allowance only if the
 * turn was dispatched in this period; then for an app's turn rule 3
 * settles the books, and an app with no ready process or an allowance below
 * MAXSTEP gives up its deficit.  The end is reported with cause, which the
 * caller read when it decided the end, before the observation.
 */
static void
apply_end(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_cause_t cause)
{
	smlm_sched_turn_t *t = &s->turn;
	smlm_sched_service_t *svc = s->service;
	const smlm_sched_turn_t ended = *t;
	smlm_sched_app_t *a;

	if (t->worker.kind == SMLM_SCHED_SOURCE) {
		if (svc->cap != 0 && !t->old)
			svc->allowance += t->credit;
	} else {
		a = &s->apps[t->worker.app];
#ifdef SMLM_SCHED_SEED_FIRST_IN_LINE
		if (s->phase == SMLM_SCHED_RUNNING &&
		    a->slots.cursor != after(t->worker.index, a->slots.count))
			a->slots.cursor = t->worker.index;
#endif
#ifndef SMLM_SCHED_SEED_CHARGE_AFTER
		a->deficit += t->credit;
		if (a->cap != 0 && !t->old)
			a->allowance += t->credit;
#endif
		if (a->slots.ready_count == 0 ||
		    allowance_of(s, a) < s->config.maxstep)
			a->deficit = 0;
	}
	s->phase = SMLM_SCHED_NONE;
	s->turn = (smlm_sched_turn_t){ 0 };
	/* A cost asked was the turn's; the next unit is another worker's. */
	s->cost_known = false;
	report_end(s, env, &ended, cause);
			}

/*
 * The reports of a turn that ended for cause and was settled: its end, with
 * the credit it returned, and for an app's turn whose settled books leave the
 * app no longer eligible, the verdict.
 */
static void
report_end(const smlm_sched_t *s, const smlm_sched_env_t *env,
    const smlm_sched_turn_t *ended, smlm_sched_cause_t cause)
{
	const smlm_sched_app_t *a;
	smlm_sched_verdict_t verdict = SMLM_SCHED_VERDICT_RETIRED;

	if (env->decided == NULL)
		return;
	REPORT(env, .kind = SMLM_SCHED_DECIDED_TURN_END,
	    .worker = ended->worker, .credit = ended->credit, .cause = cause);
	if (ended->worker.kind == SMLM_SCHED_SOURCE)
		return;
	a = &s->apps[ended->worker.app];
	if (eligible(s, a))
		return;
	if (a->slots.ready_count == 0)
		verdict = SMLM_SCHED_VERDICT_NO_READY;
	else if (allowance_of(s, a) < s->config.maxstep)
		verdict = SMLM_SCHED_VERDICT_ASLEEP;
	REPORT(env, .kind = SMLM_SCHED_DECIDED_VERDICT, .worker = ended->worker,
	    .verdict = verdict);
}

/*
 * Why the END step decided on the state it was decided in ends the turn
 * (turn_step and decide): a yield, no ready worker of its owner, or else a
 * unit above the credit.  The observation that precedes the end may wake a
 * worker, so this is read before it.
 */
static smlm_sched_cause_t
end_cause(const smlm_sched_t *s)
{
	if (s->phase == SMLM_SCHED_OVER)
		return (SMLM_SCHED_CAUSE_YIELD);
	if (!is_ready(owner_of(s, s->turn.worker), s->turn.worker.index))
		return (SMLM_SCHED_CAUSE_NO_WORKER);
	return (SMLM_SCHED_CAUSE_CREDIT);
}

/*
 * A later period restores every allowance, the service allowance
 * included, to its cap, once however many periods passed, and a turn in
 * flight or saved is from then on a turn of an earlier period: nothing it
 * leaves returns to the new allowance.
 */
static void
apply_period(smlm_sched_t *s, uint64_t period)
{
	const smlm_sched_turn_t *t = &s->turn;
	uint32_t cap;

#ifdef SMLM_SCHED_SEED_NO_PERIOD
	period = s->period;
#endif
	if (period <= s->period)
		return;
	s->period = period;
	for (uint32_t i = 0; i < s->app_count; i++)
		s->apps[i].allowance = s->apps[i].cap;
	s->service->allowance = s->service->cap;
	if (s->phase != SMLM_SCHED_NONE) {
		cap = t->worker.kind == SMLM_SCHED_SOURCE ? s->service->cap :
		    s->apps[t->worker.app].cap;
		if (cap != 0)
			s->turn.old = true;
	}
			}

static void
observe(smlm_sched_t *s, const smlm_sched_env_t *env)
{
	apply_period(s, env->observe(env->ctx));
	s->unobserved = false;
			}

/*
 * Applies one step of a run, with *left what is left of the grant and
 * *polled whether the pass has polled.  Returns true when the step ends
 * the run; result->reason, and for GRANT result->needed, are then set.
 */
static bool
apply_step(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_step_t step, uint32_t *left, bool *polled,
    smlm_sched_result_t *result)
{
	smlm_sched_cause_t cause;

	switch (step.kind) {
	case SMLM_SCHED_POLL:
		*polled = true;
		if (!env->poll(env->ctx))
			return (false);
		result->reason = SMLM_SCHED_RETURN_STOP;
		return (true);
	case SMLM_SCHED_IDLE:
		result->reason = SMLM_SCHED_RETURN_IDLE;
		return (true);
	case SMLM_SCHED_ASK:
		ask(s, env, step.worker);
		return (false);
	case SMLM_SCHED_ROUND:
		apply_round(s);
		REPORT(env, .kind = SMLM_SCHED_DECIDED_ROUND,
		    .first = s->round_first);
		return (false);
	case SMLM_SCHED_DISPATCH:
#ifdef SMLM_SCHED_SEED_SERVICE_ROUND
		if (step.worker.kind == SMLM_SCHED_SOURCE) {
			if (env->step != NULL)
				env->step(env->ctx, s, (smlm_sched_step_t){
				    .kind = SMLM_SCHED_ROUND });
			apply_round(s);
		}
#endif
		apply_dispatch(s, step);
		REPORT(env, .kind = SMLM_SCHED_DECIDED_DISPATCH,
		    .worker = step.worker, .credit = s->turn.credit);
		return (false);
	case SMLM_SCHED_PASS:
		s->turn.worker = step.worker;
		REPORT(env, .kind = SMLM_SCHED_DECIDED_PASS,
		    .worker = step.worker);
		return (false);
	case SMLM_SCHED_HAND_OUT:
		*polled = false;
		if (!call_worker(s, env, step, left))
			return (false);
		result->reason = SMLM_SCHED_RETURN_STOP;
		return (true);
	case SMLM_SCHED_GRANT:
		result->reason = SMLM_SCHED_RETURN_GRANT;
		result->needed = smlm_fuel(step.fuel);
		return (true);
	case SMLM_SCHED_END:
		cause = end_cause(s);
		if (s->unobserved)
			observe(s, env);
		apply_end(s, env, cause);
		*polled = false;
		return (false);
	}
	unreachable();
			}

smlm_sched_result_t
smlm_sched_run(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_fuel_t grant)
{
	uint32_t left = grant.raw;
	smlm_sched_step_t step;
	smlm_sched_result_t result = { 0 };
	bool polled = false;

	observe(s, env);
	/* A cost holds for the state it was asked in: a host call came. */
	s->cost_known = false;
	do {
		step = smlm_sched_next(s, left, polled, env->mandatory(env->ctx));
		if (env->step != NULL)
			env->step(env->ctx, s, step);
	} while (!apply_step(s, env, step, &left, &polled, &result));
	result.spent = smlm_fuel(grant.raw - left);
	return (result);
			}
