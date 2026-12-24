/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scheduler (scheduler.h).
 *
 * decide() is the rule, a function of the state: the next unit is the
 * mandatory queue's next tranche if it has work; else the pending unit of the
 * turn in flight; else the first unit of the worker that a dispatch selects;
 * else none.  It is asked once after each answer of a worker and each
 * observation, and its plan names everything up to the next one, in order: a
 * turn's remainder passed on, the poll, and then a return or a call, with the
 * round and the dispatch that give the called worker its turn.  apply()
 * carries out a plan whole, and smlm_sched_run() only alternates the two.
 *
 * The end of a turn is a plan of its own, with the observation that follows
 * it and the settling of the books, because the next dispatch is selected
 * from the books that the settling leaves.  An end with nothing to observe is
 * the one place where a decision follows neither an answer nor an observation.
 *
 * A slot that is the one worker with a pending unit can have its next turn
 * inside its call (smlm_sched_next_turn()): the end, the poll and the dispatch
 * are applied by the functions that apply a plan's, and in place of the two
 * decisions stands the question alone().
 *
 * A hand-out is everything its worker may spend at that moment, so a turn is in
 * one call of its worker unless the grant, a stop or the worker's own answer
 * cuts it.  The worker polls for a stop inside the call, after each POLL of
 * fuel or less; the scheduler knows nothing of where.
 *
 * The mandatory queue holds no turn and no credit: its tranches are handed
 * what is left of the grant and move no book and no cursor, so they are paid
 * from the grant alone and never wait for an app's fuel or the service
 * allowance.  While it has work the turn in flight is left as it is and
 * judged once, on the state that the tranches leave: a worker that waited
 * passes the turn's remainder on, or the turn ends, only then.
 *
 * A remainder goes to the owner's next ready worker only if that worker's
 * unit fits it.  Else the turn ends with the holder it had, and the worker
 * that was chosen keeps no place.
 *
 * With no turn in flight the next unit is the first unit of the worker a
 * dispatch selects, and it is priced like any other before anything is
 * lent: a run that cannot pay it returns GRANT with no round started and no
 * turn dispatched, because these happen only with the call they lead to.  A
 * service turn is dispatched when a source is ready and the service offer is
 * at least MAXSTEP, and either the last turn to commit a unit was an app's or
 * no app's turn can be dispatched; it starts no round.
 *
 * The run polls once before each hand-out or return, after the turn is judged
 * and before anything is priced against the grant, so a stop leaves the same
 * state whatever is left of the grant.  The next run selects again from the
 * state it finds.  A worker whose own poll found the stop flag answers
 * STOPPED: its units are applied to the books and the run returns STOP at
 * once, with the turn in flight and nothing judged, observed or selected, as
 * after a grant that ended at the same fuel.
 *
 * Only a unit moves a cursor: a call that committed a unit puts its owner's
 * cursor just past the worker, and for an app's turn the ring cursor just
 * past the app, and nothing else does but the start of a round.
 *
 * A cost is used only for the worker it was asked of (cost_of) and only
 * from the call just before: every answer forgets the cost it does not
 * report, so a unit of another worker in between, a mandatory tranche
 * included, makes the next decision ask again.
 *
 * Every book stays bounded with no checked arithmetic: a deficit only
 * grows by a round, which only an app whose deficit is below MAXSTEP
 * joins, so it stays below MAXSTEP + Q x SMLM_SCHED_WEIGHT_MAX, which
 * smlm_sched_init() checks fits; an allowance never passes its cap; a
 * credit and what it returns never pass the offer it was lent.
 *
 * The end of a turn is the path whose cycles count.  Four branches on it are
 * marked unlikely, because clang otherwise lays their code between the steps
 * that every end takes: the two reports to an environment that asked for
 * them, mandatory work, and a later period.  The functions that the loop shares
 * with smlm_sched_next_turn() are inlined in both by attribute: shared by two
 * callers clang calls them, and an app that computes beside another, whose every
 * turn ends in the loop, pays for the calls.
 *
 * Seeded faults, compiled only into test builds, show that the tests catch a
 * scheduler that breaks a rule: SMLM_SCHED_SEED_FIRST_IN_LINE puts the cursor
 * at a worker that was chosen and did not run, SMLM_SCHED_SEED_PASS_UNFIT
 * passes a remainder on before its next holder's unit is priced,
 * SMLM_SCHED_SEED_DECIDE_EACH_STEP decides before each step of a plan,
 * SMLM_SCHED_SEED_CHARGE_AFTER charges the books after each call instead of
 * lending the credit at dispatch, SMLM_SCHED_SEED_NO_PERIOD ignores a later
 * period, SMLM_SCHED_SEED_IGNORE_WAITING keeps a slot that waits ready and in
 * the turn, SMLM_SCHED_SEED_SHORT_HAND_OUT hands out at most 32 fuel, so that a
 * turn takes several calls, SMLM_SCHED_SEED_BEYOND_CREDIT hands a turn's worker
 * what is left whatever its credit, SMLM_SCHED_SEED_STOP_SETTLES observes and
 * ends the turn of a worker that was stopped, SMLM_SCHED_SEED_STOP_POLLS_AGAIN
 * goes on to the run's own poll after one, SMLM_SCHED_SEED_RING_FROM_ZERO
 * breaks the tie between eligible apps by the app's index instead of the ring
 * cursor, SMLM_SCHED_SEED_NO_CARRY drops the deficit a round adds to,
 * SMLM_SCHED_SEED_ENDED_WAITS takes a worker that ended for one that waits, so
 * its slot loses the turn kept for its cleanup, SMLM_SCHED_SEED_DISPATCH_FIRST
 * dispatches a turn before pricing its first unit, asking the cost only once
 * the credit is lent.  For service work: SMLM_SCHED_SEED_TURN_FIRST runs the
 * turn in flight ahead of the mandatory queue, SMLM_SCHED_SEED_MAND_CREDIT
 * charges a mandatory tranche to the turn in flight,
 * SMLM_SCHED_SEED_JUDGE_EVERY_CALL judges the turn after every call instead of
 * once the mandatory queue is empty, SMLM_SCHED_SEED_SERVICE_UNCAPPED offers a
 * service turn Q whatever the service allowance,
 * SMLM_SCHED_SEED_SOURCE_CURSOR_STUCK leaves the source cursor where it is
 * after a tranche, SMLM_SCHED_SEED_NO_ALTERNATION dispatches a service turn
 * whenever one can be, SMLM_SCHED_SEED_STOP_AFTER_GRANT decides a GRANT or IDLE
 * return before the poll, SMLM_SCHED_SEED_SERVICE_ROUND starts a round as it
 * dispatches a service turn, and SMLM_SCHED_SEED_SLOT_CURSOR_STUCK leaves a
 * slot cursor where it is after a unit (the scheduler model's pcur_stuck).  For
 * a turn begun inside a call: SMLM_SCHED_SEED_SOURCE_MISSED,
 * SMLM_SCHED_SEED_APP_MISSED and SMLM_SCHED_SEED_MANDATORY_MISSED go on past a
 * ready source, a ready slot of another app and mandatory work,
 * SMLM_SCHED_SEED_SIBLING_MISSED, SMLM_SCHED_SEED_ALLOWANCE_MISSED and
 * SMLM_SCHED_SEED_GRANT_MISSED go on past another ready slot of the app, the end
 * of its allowance and that of the grant, SMLM_SCHED_SEED_WAKE_UNCOUNTED leaves a
 * worker that becomes ready out of the count of all, SMLM_SCHED_SEED_STOP_MISSED
 * goes on past a stop, SMLM_SCHED_SEED_SPENT_TWICE takes the ended turn's fuel
 * from the grant twice, and
 * SMLM_SCHED_SEED_TURN_UNCOUNTED starts no round for the turn begun.  For
 * the books' bounded check (runtime/test/cbmc/sched_books.c):
 * SMLM_SCHED_SEED_NO_BOUND accepts a configuration whose largest deficit does
 * not fit.
 */

#include <stdbool.h>
#include <stdckdint.h>
#include <stdint.h>

#include "scheduler.h"
#include "units.h"

/*
 * What one decision names, in the order in which it is applied: the turn's
 * remainder goes to last.worker (pass); the stop flag is read (poll), and if
 * it is set nothing more happens; last.worker gets a turn (dispatch), in a
 * round that starts with it if last.round, which only a HAND_OUT follows; and
 * then last, which is END, ASK, HAND_OUT, GRANT or IDLE.
 */
typedef struct {
	smlm_sched_step_t	last;
	uint32_t		credit;		/* what last.worker may spend,
						   the grant aside: its turn's
						   or what a dispatch lends */
	smlm_sched_cause_t	cause;		/* for END */
	bool			pass;
	bool			poll;
	bool			dispatch;
} plan_t;

/*
 * Each decision clears a plan, twice at the end of a turn.  At -O2 clang does
 * so with stores up to eight words, and calls the library for more.
 */
static_assert(sizeof(plan_t) <= 8 * sizeof(uint32_t),
    "a plan is small enough to be cleared with stores");

/* A run in progress. */
struct smlm_sched_run {
	const smlm_sched_env_t	*env;
	uint32_t		 left;		/* of the grant */
	bool			 polled;	/* since the last hand-out */
	bool			 answered;	/* the call's units are in the
						   books: smlm_sched_next_turn() */
	smlm_sched_result_t	 result;	/* spent: at the return; a
						   reason ends the run */
};
typedef struct smlm_sched_run run_t;

static uint32_t		 after(uint32_t i, uint32_t count);
static bool		 alone(const smlm_sched_t *s, smlm_sched_worker_t w);
static uint32_t		 allowance_of(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static void		 clear(smlm_sched_rotation_t *r);
static bool		 first_ready(const smlm_sched_rotation_t *r,
    uint32_t *at);
static uint32_t		 hand_out(uint32_t credit, uint32_t left);
static bool		 is_ready(const smlm_sched_rotation_t *r, uint32_t i);
static bool		 joins_round(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static bool		 judge_turn(const smlm_sched_t *s, plan_t *p);
static bool		 known(const smlm_sched_t *s, smlm_sched_worker_t w);
static uint32_t		 min2(uint32_t a, uint32_t b);
static uint32_t		 min3(uint32_t a, uint32_t b, uint32_t c);
static smlm_sched_rotation_t *owner_of(const smlm_sched_t *s,
    smlm_sched_worker_t w);
static void		 price(const smlm_sched_t *s, uint32_t left, plan_t *p);
static uint32_t		 refilled(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static uint32_t		 ring_distance(const smlm_sched_t *s, uint32_t from,
    uint32_t app);
static bool		 select_app(const smlm_sched_t *s, plan_t *p);
static bool		 select_dispatch(const smlm_sched_t *s, plan_t *p);
static uint32_t		 service_offer(const smlm_sched_t *s);
static void		 set_ready(smlm_sched_t *s, smlm_sched_rotation_t *r,
    uint32_t i);
static smlm_sched_verdict_t verdict_of(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static bool		 apply(smlm_sched_t *s, const smlm_sched_env_t *env,
    const plan_t *p, run_t *run);
static inline void	 apply_answer(smlm_sched_t *s,
    smlm_sched_answer_t answer);
static void		 apply_dispatch(smlm_sched_t *s, smlm_sched_worker_t w,
    uint32_t credit);
static void		 apply_end(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_cause_t cause);
static void		 apply_mandatory(smlm_sched_t *s,
    smlm_sched_answer_t answer);
static void		 apply_period(smlm_sched_t *s);
static void		 apply_round(smlm_sched_t *s);
static void		 ask(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_worker_t w);
static bool		 call_worker(smlm_sched_t *s,
    const smlm_sched_env_t *env, smlm_sched_step_t step, run_t *run);
static inline void	 end_turn(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_cause_t cause);
static void		 observe(smlm_sched_t *s, const smlm_sched_env_t *env);
static inline bool	 poll_stops(smlm_sched_t *s,
    const smlm_sched_env_t *env, run_t *run);
static inline void	 start_turn(smlm_sched_t *s,
    const smlm_sched_env_t *env, const plan_t *p);
static void		 take_offer(const smlm_sched_t *s, uint32_t app,
    bool round, plan_t *p);
static void		 tell(const smlm_sched_t *s,
    const smlm_sched_env_t *env, smlm_sched_step_t step);

/*
 * Counts one of what the decisions do, in a build that a counting test reads;
 * elsewhere it is nothing.
 */
#ifdef SMLM_SCHED_COUNTED
#define COUNT(what)	((void)smlm_sched_work.what++)
#else
#define COUNT(what)	((void)0)
#endif

/*
 * Tells env a decision just applied, whose members follow, if it asked to be
 * told; else they are not evaluated and no decision is built.
 */
#define REPORT(env, ...) do {						\
	if ((env)->decided != NULL) [[clang::unlikely]]			\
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
set_ready(smlm_sched_t *s, smlm_sched_rotation_t *r, uint32_t i)
{
	if (!is_ready(r, i)) {
		r->ready[i / 32] |= 1u << (i % 32);
		r->ready_count++;
#ifndef SMLM_SCHED_SEED_WAKE_UNCOUNTED
		s->ready_count++;
#else
		(void)s;
#endif
	}
}

static void
clear_ready(smlm_sched_t *s, smlm_sched_rotation_t *r, uint32_t i)
{
	if (is_ready(r, i)) {
		r->ready[i / 32] &= ~(1u << (i % 32));
		r->ready_count--;
		s->ready_count--;
	}
}

/* The rotation with no worker ready, at its first worker. */
static void
clear(smlm_sched_rotation_t *r)
{
	for (uint32_t w = 0; w < smlm_sched_ready_words(r->count); w++)
		r->ready[w] = 0;
	r->cursor = 0;
	r->ready_count = 0;
}

/*
 * The first ready worker at or after the cursor, in the rotation's order
 * and around.
 */
static bool
first_ready(const smlm_sched_rotation_t *r, uint32_t *at)
{
	uint32_t w = r->cursor;

	for (uint32_t i = 0; i < r->count; i++) {
		COUNT(probes);
		if (is_ready(r, w)) {
			*at = w;
			return (true);
		}
		w = after(w, r->count);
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

/*
 * A service turn's offer: the smaller of Q and the service allowance, Q
 * with no service cap.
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

/*
 * Who joins a round: an app with a ready process and an allowance of at least
 * MAXSTEP.  It is eligible for a turn once its deficit is at least MAXSTEP
 * too, as Q always is.
 */
static bool
joins_round(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
	return (a->slots.ready_count != 0 &&
	    allowance_of(s, a) >= s->config.maxstep);
}

/* Why a is not eligible, or 0 if it is. */
static smlm_sched_verdict_t
verdict_of(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
	if (a->slots.ready_count == 0)
		return (SMLM_SCHED_VERDICT_NO_READY);
	if (allowance_of(s, a) < s->config.maxstep)
		return (SMLM_SCHED_VERDICT_ASLEEP);
	if (a->deficit < s->config.maxstep)
		return (SMLM_SCHED_VERDICT_RETIRED);
	return (0);
}

/* The deficit that a round leaves an app that joins it. */
static uint32_t
refilled(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
#ifdef SMLM_SCHED_SEED_NO_CARRY
	return (s->config.quantum * a->weight);
#else
	return (a->deficit + s->config.quantum * a->weight);
#endif
}

/* How many places along the ring app lies after the app from. */
static uint32_t
ring_distance(const smlm_sched_t *s, uint32_t from, uint32_t app)
{
#ifdef SMLM_SCHED_SEED_RING_FROM_ZERO
	(void)s;
	(void)from;
	return (app);
#else
	return (app >= from ? app - from : app + s->app_count - from);
#endif
}

/*
 * A turn of app, whose allowance and ready slots let it join a round, on what
 * its deficit offers, which the round refills if the turn starts one.
 */
static void
take_offer(const smlm_sched_t *s, uint32_t app, bool round, plan_t *p)
{
	const smlm_sched_app_t *a = &s->apps[app];

	p->credit = min3(s->config.quantum,
	    round ? refilled(s, a) : a->deficit, allowance_of(s, a));
	p->last.round = round;
	p->last.worker.kind = SMLM_SCHED_SLOT;
	p->last.worker.app = app;
}

/*
 * An app's turn: that of the first eligible app at or after the ring cursor.
 * With none, a round starts one position further along the ring than the
 * last; an app that joins it has then a deficit of at least Q and is eligible,
 * and one that does not is not, so the turn is that of the first that joins at
 * or after the round's start, on the deficit that the round leaves it.  With
 * no app to join either, no app's turn can be dispatched.  The worker is the
 * app's first ready slot at or after its cursor: an app that joins has one, as
 * its ready_count, which is not 0, counts the bits set.
 */
static bool
select_app(const smlm_sched_t *s, plan_t *p)
{
	uint32_t start = after(s->round_first, s->app_count);
	uint32_t chosen = s->app_count, nearest = s->app_count;
	uint32_t app = s->ring, distance;
	const smlm_sched_app_t *a;
	bool round = true;

#ifdef SMLM_SCHED_SEED_RING_FROM_ZERO
	app = 0;
#endif
	for (uint32_t i = 0; i < s->app_count && round;
	    i++, app = after(app, s->app_count)) {
		a = &s->apps[app];
		COUNT(visits);
		if (!joins_round(s, a))
			continue;
		distance = ring_distance(s, start, app);
		round = a->deficit < s->config.maxstep;
		if (!round || distance < nearest) {
			chosen = app;
			nearest = distance;
		}
	}
	if (chosen == s->app_count)
		return (false);
	take_offer(s, chosen, round, p);
	return (first_ready(&s->apps[chosen].slots, &p->last.worker.index));
}

/*
 * Whether the slot w is the one worker of any kind with a pending unit, and its
 * app can take a turn.  With no turn in flight and no mandatory work the next
 * unit is then w's, wherever the cursors stand.
 */
static bool
alone(const smlm_sched_t *s, smlm_sched_worker_t w)
{
	const smlm_sched_app_t *a = &s->apps[w.app];
	uint32_t ready = s->ready_count;

	COUNT(questions);
#if defined(SMLM_SCHED_SEED_SOURCE_MISSED)
	ready -= s->service->sources.ready_count;
#elif defined(SMLM_SCHED_SEED_APP_MISSED)
	ready = s->service->sources.ready_count + a->slots.ready_count;
#elif defined(SMLM_SCHED_SEED_SIBLING_MISSED)
	ready -= a->slots.ready_count - 1;
#endif
#ifdef SMLM_SCHED_SEED_ALLOWANCE_MISSED
	return (ready == 1 && is_ready(&a->slots, w.index));
#endif
	return (ready == 1 && is_ready(&a->slots, w.index) &&
	    joins_round(s, a));
}

/*
 * The turn that a dispatch would start, if any: a service turn if a source is
 * ready, the service offer is at least MAXSTEP, and either the last turn that
 * committed a unit was an app's or no app's turn can be dispatched; otherwise
 * an app's.  The source is the first ready one at or after the source cursor.
 */
static bool
select_dispatch(const smlm_sched_t *s, plan_t *p)
{
	const smlm_sched_rotation_t *src = &s->service->sources;
	bool service_can = src->ready_count != 0 &&
	    service_offer(s) >= s->config.maxstep;
	bool service_first = service_can && s->last_kind == SMLM_SCHED_SLOT;

	COUNT(selections);
#ifdef SMLM_SCHED_SEED_NO_ALTERNATION
	service_first = service_can;
#endif
	p->dispatch = true;
	if (!service_first && select_app(s, p))
		return (true);
	if (!service_can)
		return (false);
	p->credit = service_offer(s);
	p->last = (smlm_sched_step_t){
	    .worker = { .kind = SMLM_SCHED_SOURCE } };
#ifdef SMLM_SCHED_SEED_SERVICE_ROUND
	p->last.round = true;
#endif
	return (first_ready(src, &p->last.worker.index));
}

bool
smlm_sched_init(smlm_sched_t *s, const smlm_sched_config_t *cfg,
    smlm_sched_app_t *apps, uint32_t app_count,
    smlm_sched_service_t *service)
{
	uint32_t grant, bound;

	if (cfg->maxstep == 0 || cfg->maxstep > cfg->quantum ||
	    app_count == 0 || (cfg->single_step && cfg->turns_in_place))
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
	clear(&service->sources);
	for (uint32_t i = 0; i < app_count; i++) {
		clear(&apps[i].slots);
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
smlm_sched_give_slots(smlm_sched_t *s, uint32_t app, uint32_t count,
    uint32_t *ready)
{
	smlm_sched_rotation_t *r;

	if (app >= s->app_count || s->apps[app].slots.count != 0)
		return (false);
	r = &s->apps[app].slots;
	r->count = count;
	r->ready = ready;
	clear(r);
	return (true);
}

bool
smlm_sched_wake(smlm_sched_t *s, uint32_t app, uint32_t slot)
{
	if (app >= s->app_count || slot >= s->apps[app].slots.count)
		return (false);
	set_ready(s, &s->apps[app].slots, slot);
	return (true);
}

bool
smlm_sched_wake_source(smlm_sched_t *s, uint32_t source)
{
	if (source >= s->service->sources.count)
		return (false);
	set_ready(s, &s->service->sources, source);
	return (true);
}

bool
smlm_sched_rest_source(smlm_sched_t *s, uint32_t source)
{
	if (source >= s->service->sources.count)
		return (false);
	clear_ready(s, &s->service->sources, source);
	return (true);
}

/*
 * Judges the turn in flight on the state it is found in.  Its holder, or if
 * that waited its owner's first ready worker at or after the cursor, goes on
 * with the turn if its unit fits the credit; the result is then true.  With no
 * ready worker, or a unit above the credit, the turn ends.  Every unit fits a
 * credit of at least MAXSTEP, so only a smaller one, and single-step mode, need
 * the cost asked.  What is left of the grant is not read.
 */
static bool
judge_turn(const smlm_sched_t *s, plan_t *p)
{
	const smlm_sched_rotation_t *r = owner_of(s, s->turn.worker);
	smlm_sched_worker_t w = s->turn.worker;
	uint32_t credit = s->turn.credit;
	bool waited = !is_ready(r, w.index);
	bool fits = !s->config.single_step && credit >= s->config.maxstep;

	if (waited && !first_ready(r, &w.index)) {
		*p = (plan_t){ .last = { .kind = SMLM_SCHED_END },
		    .cause = SMLM_SCHED_CAUSE_NO_WORKER };
		return (false);
	}
	if (known(s, w))
		fits = s->cost <= credit;
	if (fits) {
		p->last.worker = w;
		p->credit = credit;
		p->pass = waited;
		return (true);
	}
	*p = (plan_t){ .last = { .worker = w,
	    .kind = known(s, w) ? SMLM_SCHED_END : SMLM_SCHED_ASK },
	    .cause = SMLM_SCHED_CAUSE_CREDIT };
#ifdef SMLM_SCHED_SEED_PASS_UNFIT
	p->pass = waited;
#endif
	return (false);
}

/*
 * Prices the next unit, last.worker's, against what is left of the grant: a
 * hand-out of all that its worker may spend, or in single-step mode of its
 * cost, but no more than the credit whatever cost the worker answered; GRANT,
 * with the cost, if it does not fit; an ask, if the cost is not known and
 * matters, as it does not for a hand-out of at least MAXSTEP, which every unit
 * fits.  A dispatch stays in the plan only with its hand-out.
 */
static void
price(const smlm_sched_t *s, uint32_t left, plan_t *p)
{
	bool single = s->config.single_step;

	p->last.kind = SMLM_SCHED_HAND_OUT;
	p->last.fuel = hand_out(p->credit, left);
	if (!known(s, p->last.worker)) {
		if (single || left < s->config.maxstep)
			p->last.kind = SMLM_SCHED_ASK;
	} else if (s->cost > left) {
		p->last.kind = SMLM_SCHED_GRANT;
		p->last.fuel = s->cost;
	} else if (single) {
		p->last.fuel = min2(s->cost, p->credit);
	}
#ifndef SMLM_SCHED_SEED_DISPATCH_FIRST
	if (p->last.kind != SMLM_SCHED_HAND_OUT)
		p->dispatch = false;
#endif
}

/*
 * The one decision: from the state, what is left of the grant, whether the
 * run has polled since its last hand-out and whether the mandatory queue has
 * work, what happens up to the next answer or observation or the end of a
 * turn.  What limits the mandatory queue is what is left alone.
 */
static plan_t
decide(const smlm_sched_t *s, uint32_t left, bool polled, bool mandatory)
{
	plan_t p = { .poll = !polled };

	COUNT(decisions);
#ifdef SMLM_SCHED_SEED_TURN_FIRST
	if (s->phase == SMLM_SCHED_RUNNING &&
	    is_ready(owner_of(s, s->turn.worker), s->turn.worker.index))
		mandatory = false;
#endif
	if (s->phase == SMLM_SCHED_OVER)
		return ((plan_t){ .last = { .kind = SMLM_SCHED_END },
		    .cause = SMLM_SCHED_CAUSE_YIELD });
	if (mandatory) [[clang::unlikely]] {
		p.last.worker = mandatory_queue;
		p.credit = left;
	} else if (s->phase == SMLM_SCHED_RUNNING) {
		if (!judge_turn(s, &p))
			return (p);
	} else if (!select_dispatch(s, &p)) {
		p = (plan_t){ .poll = !polled,
		    .last = { .kind = SMLM_SCHED_IDLE } };
#ifdef SMLM_SCHED_SEED_STOP_AFTER_GRANT
		p.poll = false;
#endif
		return (p);
	}
	price(s, left, &p);
#ifdef SMLM_SCHED_SEED_STOP_AFTER_GRANT
	if (p.last.kind == SMLM_SCHED_GRANT)
		p.poll = false;
#endif
	return (p);
}

bool
smlm_sched_runnable(const smlm_sched_t *s, bool mandatory)
{
	plan_t p = { 0 };

	return (mandatory || s->phase != SMLM_SCHED_NONE ||
	    select_dispatch(s, &p));
}

/*
 * The credit is lent to a turn of w, an app's from its deficit and allowance,
 * a service turn's from the service allowance.  A cost asked for w stays
 * known: it is the turn's.
 */
static void
apply_dispatch(smlm_sched_t *s, smlm_sched_worker_t w, uint32_t credit)
{
	smlm_sched_service_t *svc = s->service;
	smlm_sched_app_t *a;

	if (w.kind == SMLM_SCHED_SOURCE) {
		if (svc->cap != 0)
			svc->allowance -= credit;
	} else {
		a = &s->apps[w.app];
#ifndef SMLM_SCHED_SEED_CHARGE_AFTER
		a->deficit -= credit;
		if (a->cap != 0)
			a->allowance -= credit;
#else
		(void)a;
#endif
	}
	s->turn = (smlm_sched_turn_t){ .worker = w, .credit = credit };
	s->phase = SMLM_SCHED_RUNNING;
}

/*
 * Every app that joins the round adds Q x w to its deficit, and the
 * round starts one position further along the ring.  No app is eligible, so
 * each such app has a deficit below MAXSTEP (the file comment's bound).
 */
static void
apply_round(smlm_sched_t *s)
{
	for (uint32_t i = 0; i < s->app_count; i++) {
		smlm_sched_app_t *a = &s->apps[i];

		COUNT(grants);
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
 * Calls the step's worker on its quantum and applies its answer, unless the
 * call's last units are in the books already; the worker spends at most the
 * quantum (scheduler.h).  Returns whether a stop was found, by the worker or
 * between two turns of its call, which ends the run.
 */
static bool
call_worker(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_step_t step, run_t *run)
{
	smlm_sched_answer_t answer;

	answer = env->call(env->ctx, step.worker, smlm_fuel(step.fuel));
	if (run->answered) {
		run->answered = false;
#ifndef SMLM_SCHED_SEED_STOP_MISSED
		return (run->result.reason != 0);
#else
		return (false);
#endif
	}
	run->left -= answer.spent.raw;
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
		run->result.reason = SMLM_SCHED_RETURN_STOP;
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
 * work is the environment's to say, at the next decision (scheduler.h).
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
 * the turn is over.  Which worker takes a remainder is left to
 * the decision that judges the turn.
 */
[[gnu::always_inline]] static inline void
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
		clear_ready(s, r, w);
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
 * turn was dispatched in this period; and an app with no ready process or an
 * allowance below MAXSTEP gives up its deficit.  The end is reported with its
 * cause, and then the verdict on an app that is no longer eligible.
 */
static void
apply_end(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_cause_t cause)
{
	const smlm_sched_turn_t t = s->turn;
	smlm_sched_service_t *svc = s->service;
	smlm_sched_verdict_t verdict = 0;
	smlm_sched_app_t *a;

	if (t.worker.kind == SMLM_SCHED_SOURCE) {
		if (svc->cap != 0 && !t.old)
			svc->allowance += t.credit;
	} else {
		a = &s->apps[t.worker.app];
#ifndef SMLM_SCHED_SEED_CHARGE_AFTER
		a->deficit += t.credit;
		if (a->cap != 0 && !t.old)
			a->allowance += t.credit;
#endif
		verdict = verdict_of(s, a);
		if (verdict == SMLM_SCHED_VERDICT_NO_READY ||
		    verdict == SMLM_SCHED_VERDICT_ASLEEP)
			a->deficit = 0;
	}
	s->phase = SMLM_SCHED_NONE;
	s->turn = (smlm_sched_turn_t){ 0 };
	/* A cost asked was the turn's; the next unit is another worker's. */
	s->cost_known = false;
	REPORT(env, .kind = SMLM_SCHED_DECIDED_TURN_END, .worker = t.worker,
	    .credit = t.credit, .cause = cause);
	if (verdict != 0)
		REPORT(env, .kind = SMLM_SCHED_DECIDED_VERDICT,
		    .worker = t.worker, .verdict = verdict);
}

/*
 * A later period restores every allowance, the service allowance
 * included, to its cap, once however many periods passed, and a turn in
 * flight or saved is from then on a turn of an earlier period: nothing it
 * leaves returns to the new allowance.
 */
static void
apply_period(smlm_sched_t *s)
{
	const smlm_sched_turn_t *t = &s->turn;
	uint32_t cap;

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
	bool later = env->observe(env->ctx);

#ifdef SMLM_SCHED_SEED_NO_PERIOD
	later = false;
#endif
	if (later) [[clang::unlikely]]
		apply_period(s);
	s->unobserved = false;
}

/* Tells env a step about to be applied, if it asked to be told. */
static void
tell(const smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_sched_step_t step)
{
#ifdef SMLM_SCHED_SEED_DECIDE_EACH_STEP
	(void)decide(s, UINT32_MAX, true, env->mandatory(env->ctx));
#endif
	if (env->step != NULL) [[clang::unlikely]]
		env->step(env->ctx, s, step);
}

/* The round, if p starts one, and the dispatch of p's turn. */
[[gnu::always_inline]] static inline void
start_turn(smlm_sched_t *s, const smlm_sched_env_t *env, const plan_t *p)
{
	smlm_sched_worker_t w = p->last.worker;

	if (p->last.round) {
		tell(s, env, (smlm_sched_step_t){
		    .kind = SMLM_SCHED_ROUND });
		apply_round(s);
		REPORT(env, .kind = SMLM_SCHED_DECIDED_ROUND,
		    .first = s->round_first);
	}
	tell(s, env, (smlm_sched_step_t){
	    .kind = SMLM_SCHED_DISPATCH, .worker = w });
	apply_dispatch(s, w, p->credit);
	REPORT(env, .kind = SMLM_SCHED_DECIDED_DISPATCH, .worker = w,
	    .credit = p->credit);
}

/* The turn in flight ends for cause, behind the observation of its units. */
[[gnu::always_inline]] static inline void
end_turn(smlm_sched_t *s, const smlm_sched_env_t *env, smlm_sched_cause_t cause)
{
	if (s->unobserved)
		observe(s, env);
	apply_end(s, env, cause);
}

/* The run's poll before a hand-out or a return: true if it ends the run. */
[[gnu::always_inline]] static inline bool
poll_stops(smlm_sched_t *s, const smlm_sched_env_t *env, run_t *run)
{
	tell(s, env, (smlm_sched_step_t){ .kind = SMLM_SCHED_POLL });
	run->polled = true;
	if (!env->poll(env->ctx))
		return (false);
	run->result.reason = SMLM_SCHED_RETURN_STOP;
	return (true);
}

/*
 * Applies a plan whole, up to the answer, the observation or the end of a
 * turn that calls for the next.  Returns true when it ends the run;
 * run->result has then its reason, and for GRANT what is needed.
 */
static bool
apply(smlm_sched_t *s, const smlm_sched_env_t *env, const plan_t *p,
    run_t *run)
{
	smlm_sched_worker_t w = p->last.worker;

	if (p->pass) {
		tell(s, env, (smlm_sched_step_t){
		    .kind = SMLM_SCHED_PASS, .worker = w });
		s->turn.worker = w;
		REPORT(env, .kind = SMLM_SCHED_DECIDED_PASS, .worker = w);
	}
	if (p->poll && poll_stops(s, env, run))
		return (true);
	if (p->dispatch)
		start_turn(s, env, p);
	tell(s, env, p->last);
	switch (p->last.kind) {
	case SMLM_SCHED_END:
#ifdef SMLM_SCHED_SEED_FIRST_IN_LINE
		if (w.kind == SMLM_SCHED_SLOT && s->apps[w.app].slots.cursor !=
		    after(w.index, s->apps[w.app].slots.count))
			s->apps[w.app].slots.cursor = w.index;
#endif
		end_turn(s, env, p->cause);
		return (false);
	case SMLM_SCHED_ASK:
		ask(s, env, w);
		return (false);
	case SMLM_SCHED_HAND_OUT:
		run->polled = false;
		return (call_worker(s, env, p->last, run));
	case SMLM_SCHED_GRANT:
		run->result.reason = SMLM_SCHED_RETURN_GRANT;
		run->result.needed = smlm_fuel(p->last.fuel);
		return (true);
	case SMLM_SCHED_IDLE:
		run->result.reason = SMLM_SCHED_RETURN_IDLE;
		return (true);
	case SMLM_SCHED_DISPATCH:
	case SMLM_SCHED_PASS:
	case SMLM_SCHED_POLL:
	case SMLM_SCHED_ROUND:
		break;
	}
	unreachable();
}

smlm_sched_result_t
smlm_sched_run(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_fuel_t grant)
{
	run_t run = { .env = env, .left = grant.raw };
	plan_t p;

	s->run = &run;
	observe(s, env);
	/* A cost holds for the state it was asked in: a host call came. */
	s->cost_known = false;
	do {
		p = decide(s, run.left, run.polled, env->mandatory(env->ctx));
	} while (!apply(s, env, &p, &run));
	s->run = NULL;
	run.result.spent = smlm_fuel(grant.raw - run.left);
	return (run.result);
}

/*
 * The answer, the end of the turn with its observation, the poll and the
 * dispatch, in the order of the decisions that they stand for: decide() would
 * name the end, because the unit does not fit the credit, and a call that had
 * left mandatory work would have ended with it; and then, with the slot
 * alone(), this dispatch.  At each point where it might name anything else the
 * run goes on from the state reached.  With MAXSTEP left of the grant no cost
 * need be asked.
 */
smlm_fuel_t
smlm_sched_next_turn(smlm_sched_t *s, smlm_fuel_t spent, smlm_fuel_t cost)
{
	run_t *run = s->run;
	const smlm_sched_env_t *env = run->env;
	const smlm_sched_worker_t w = s->turn.worker;
	plan_t p = { 0 };

	run->left -= spent.raw;
#ifdef SMLM_SCHED_SEED_SPENT_TWICE
	run->left -= spent.raw < run->left ? spent.raw : run->left;
#endif
	run->answered = true;
	apply_answer(s, (smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
	    .spent = spent, .cost = cost });
	if (!s->config.turns_in_place || cost.raw <= s->turn.credit)
		return (smlm_fuel(0));

	tell(s, env, (smlm_sched_step_t){ .kind = SMLM_SCHED_END, .worker = w });
	end_turn(s, env, SMLM_SCHED_CAUSE_CREDIT);
	if (
#ifndef SMLM_SCHED_SEED_GRANT_MISSED
	    run->left < s->config.maxstep ||
#endif
#ifndef SMLM_SCHED_SEED_MANDATORY_MISSED
	    env->mandatory(env->ctx) ||
#endif
	    !alone(s, w) || poll_stops(s, env, run))
		return (smlm_fuel(0));

	take_offer(s, w.app, s->apps[w.app].deficit < s->config.maxstep, &p);
#ifdef SMLM_SCHED_SEED_TURN_UNCOUNTED
	p.last.round = false;
#endif
	p.last.worker.index = w.index;
	p.last.kind = SMLM_SCHED_HAND_OUT;
	p.last.fuel = hand_out(p.credit, run->left);
	start_turn(s, env, &p);
	tell(s, env, p.last);
	run->polled = false;
	run->answered = false;
	return (smlm_fuel(p.last.fuel));
}
