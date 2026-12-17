/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The app scheduler (sched.h; design section 11).
 *
 * smlm_sched_next() is the rule: from the state alone it decides whether
 * the turn in flight goes on, ends or waits for a larger grant, and with no
 * turn whether an app is dispatched, a round starts or nothing is
 * runnable.  The apply functions below change the state as one step says,
 * and smlm_sched_run() strings them together with the calls to the edge.
 *
 * Only a unit moves a cursor: a call that committed a unit puts its app's
 * cursor just past the worker and the ring cursor just past the app, and
 * nothing else does but the start of a round.  A worker chosen for a
 * remainder whose unit does not fit therefore keeps no place.
 *
 * Every book stays bounded with no checked arithmetic: a deficit only
 * grows by a round, which only an app whose deficit is below MAXSTEP
 * joins, so it stays below MAXSTEP + Q x SMLM_SCHED_WEIGHT_MAX, which
 * smlm_sched_init() checks fits; an allowance never passes its cap; a
 * credit and what it returns never pass the offer it was lent.
 *
 * Seeded faults, compiled only into test builds, show that the test
 * catches a scheduler that breaks a rule: SMLM_SCHED_SEED_FIRST_IN_LINE
 * puts the cursor at a worker that was chosen and did not run,
 * SMLM_SCHED_SEED_CHARGE_AFTER charges the books after each call instead
 * of lending the credit at dispatch, SMLM_SCHED_SEED_NO_PERIOD ignores a
 * later period, SMLM_SCHED_SEED_IGNORE_WAITING keeps a slot that waits
 * ready and in the turn, SMLM_SCHED_SEED_NO_POLL hands out more than
 * POLL, SMLM_SCHED_SEED_RING_FROM_ZERO breaks the tie between eligible
 * apps by the app's index instead of the ring cursor,
 * SMLM_SCHED_SEED_NO_CARRY drops the deficit a round adds to, and
 * SMLM_SCHED_SEED_ENDED_WAITS takes a worker that ended for one that
 * waits, so its slot loses the turn kept for its cleanup.
 */

#include <stdbool.h>
#include <stdckdint.h>
#include <stdint.h>

#include "sched.h"
#include "units.h"

static uint32_t		 allowance_of(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static bool		 eligible(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static bool		 first_ready(const smlm_sched_app_t *a,
    uint32_t *slot);
static uint32_t		 hand_out(const smlm_sched_t *s, uint32_t left);
static uint32_t		 min3(uint32_t a, uint32_t b, uint32_t c);
static uint32_t		 offer_of(const smlm_sched_t *s,
    const smlm_sched_app_t *a);
static void		 apply_answer(smlm_sched_t *s,
    smlm_sched_answer_t answer);
static void		 call_worker(smlm_sched_t *s,
    const smlm_sched_env_t *env, uint32_t quantum, uint32_t *left);
static void		 apply_dispatch(smlm_sched_t *s, uint32_t app);
static void		 apply_end(smlm_sched_t *s);
static void		 apply_period(smlm_sched_t *s, uint64_t period);
static void		 apply_round(smlm_sched_t *s);
static bool		 is_ready(const smlm_sched_app_t *a, uint32_t slot);
static void		 observe(smlm_sched_t *s, const smlm_sched_env_t *env);

static uint32_t
min3(uint32_t a, uint32_t b, uint32_t c)
{
	uint32_t m;

	m = a < b ? a : b;
	return (m < c ? m : c);
}

static bool
is_ready(const smlm_sched_app_t *a, uint32_t slot)
{
	return ((a->ready[slot / 32] >> (slot % 32) & 1u) != 0);
}

/*
 * The first ready slot at or after the cursor, in slot order and around:
 * the next worker of the app (design section 11, "Every rotation is a
 * cursor over a fixed order").
 */
static bool
first_ready(const smlm_sched_app_t *a, uint32_t *slot)
{
	for (uint32_t i = 0; i < a->slots; i++) {
		uint32_t at = a->cursor + i;

		if (at >= a->slots)
			at -= a->slots;
		if (is_ready(a, at)) {
			*slot = at;
			return (true);
		}
	}
	return (false);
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
 * The ordinary mode's hand-out: the turn's credit, but never more than POLL
 * or what is left of the grant ("Polls": at most POLL between two polls).
 */
static uint32_t
hand_out(const smlm_sched_t *s, uint32_t left)
{
#ifdef SMLM_SCHED_SEED_NO_POLL
	return (min3(s->turn.credit, left, left));
#else
	return (min3(s->turn.credit, s->config.poll, left));
#endif
}

/* Rule 1: a ready process and an offer of at least MAXSTEP. */
static bool
eligible(const smlm_sched_t *s, const smlm_sched_app_t *a)
{
	return (a->ready_count != 0 && offer_of(s, a) >= s->config.maxstep);
}

bool
smlm_sched_init(smlm_sched_t *s, const smlm_sched_config_t *cfg,
    smlm_sched_app_t *apps, uint32_t app_count)
{
	uint32_t grant, bound;

	if (cfg->maxstep == 0 || cfg->maxstep > cfg->quantum ||
	    cfg->maxstep > cfg->poll || app_count == 0)
		return (false);
	/* The largest deficit a round can leave must fit (file comment). */
	if (ckd_mul(&grant, cfg->quantum, SMLM_SCHED_WEIGHT_MAX) ||
	    ckd_add(&bound, grant, cfg->maxstep))
		return (false);
	for (uint32_t i = 0; i < app_count; i++)
		if (apps[i].weight == 0 ||
		    apps[i].weight > SMLM_SCHED_WEIGHT_MAX ||
		    (apps[i].cap != 0 && apps[i].cap < cfg->maxstep))
			return (false);
	for (uint32_t i = 0; i < app_count; i++) {
		for (uint32_t w = 0; w < (apps[i].slots + 31) / 32; w++)
			apps[i].ready[w] = 0;
		apps[i].deficit = 0;
		apps[i].allowance = apps[i].cap;
		apps[i].cursor = 0;
		apps[i].ready_count = 0;
	}
	*s = (smlm_sched_t){
		.config = *cfg,
		.apps = apps,
		.app_count = app_count,
		/* The first round starts at app 0, one past this. */
		.round_first = app_count - 1,
	};
	return (true);
}

bool
smlm_sched_wake(smlm_sched_t *s, uint32_t app, uint32_t slot)
{
	smlm_sched_app_t *a;

	if (app >= s->app_count || slot >= s->apps[app].slots)
		return (false);
	a = &s->apps[app];
	if (!is_ready(a, slot)) {
		a->ready[slot / 32] |= 1u << (slot % 32);
		a->ready_count++;
	}
	return (true);
}

smlm_sched_step_t
smlm_sched_next(const smlm_sched_t *s, uint32_t left)
{
	const smlm_sched_turn_t *t = &s->turn;
	uint32_t maxstep = s->config.maxstep;

	switch (s->phase) {
	case SMLM_SCHED_OVER:
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_END });
	case SMLM_SCHED_RUNNING:
		if (!t->cost_known) {
			/*
			 * Every unit fits a hand-out of at least MAXSTEP, so
			 * the ordinary mode need not ask.
			 */
			if (!s->config.single_step && t->credit >= maxstep &&
			    left >= maxstep)
				return ((smlm_sched_step_t){
				    .kind = SMLM_SCHED_HAND_OUT,
				    .fuel = hand_out(s, left) });
			return ((smlm_sched_step_t){ .kind = SMLM_SCHED_ASK });
		}
		if (t->cost > t->credit)
			return ((smlm_sched_step_t){ .kind = SMLM_SCHED_END });
		if (t->cost > left)
			return ((smlm_sched_step_t){ .kind = SMLM_SCHED_GRANT,
			    .fuel = t->cost });
		return ((smlm_sched_step_t){ .kind = SMLM_SCHED_HAND_OUT,
		    .fuel = s->config.single_step ? t->cost :
		    hand_out(s, left) });
	case SMLM_SCHED_NONE:
		break;
	}
	/* Rule 2: the first eligible app at or after the ring cursor. */
	for (uint32_t i = 0; i < s->app_count; i++) {
#ifdef SMLM_SCHED_SEED_RING_FROM_ZERO
		uint32_t app = i;
#else
		uint32_t app = s->ring + i;
#endif

		if (app >= s->app_count)
			app -= s->app_count;
		if (eligible(s, &s->apps[app]))
			return ((smlm_sched_step_t){
			    .kind = SMLM_SCHED_DISPATCH, .app = app });
	}
	/*
	 * Rule 4: with no app eligible, a round starts if an app has a ready
	 * process and an allowance of at least MAXSTEP.
	 */
	for (uint32_t i = 0; i < s->app_count; i++) {
		const smlm_sched_app_t *a = &s->apps[i];

		if (a->ready_count != 0 && allowance_of(s, a) >= maxstep)
			return ((smlm_sched_step_t){
			    .kind = SMLM_SCHED_ROUND });
	}
	return ((smlm_sched_step_t){ .kind = SMLM_SCHED_IDLE });
}

/*
 * Rule 2: the offer is lent from the deficit and the allowance, and the
 * worker is the app's first ready slot at or after its cursor.  An
 * eligible app has one: its ready_count, which is not 0, counts the bits
 * set.
 */
static void
apply_dispatch(smlm_sched_t *s, uint32_t app)
{
	smlm_sched_app_t *a = &s->apps[app];
	uint32_t offer, worker = 0;

	offer = offer_of(s, a);
	first_ready(a, &worker);
#ifndef SMLM_SCHED_SEED_CHARGE_AFTER
	a->deficit -= offer;
	if (a->cap != 0)
		a->allowance -= offer;
#endif
	s->turn = (smlm_sched_turn_t){ .app = app, .worker = worker,
	    .credit = offer };
	s->phase = SMLM_SCHED_RUNNING;
}

/*
 * Rule 4: every app that has a ready process and an allowance of at least
 * MAXSTEP adds Q x w to its deficit, and the round starts one position
 * further along the ring.  No app is eligible, so each such app has a
 * deficit below MAXSTEP (the file comment's bound).
 */
static void
apply_round(smlm_sched_t *s)
{
	for (uint32_t i = 0; i < s->app_count; i++) {
		smlm_sched_app_t *a = &s->apps[i];

		if (a->ready_count != 0 &&
		    allowance_of(s, a) >= s->config.maxstep)
#ifdef SMLM_SCHED_SEED_NO_CARRY
			a->deficit = s->config.quantum * a->weight;
#else
			a->deficit += s->config.quantum * a->weight;
#endif
	}
	s->round_first = s->round_first + 1 == s->app_count ? 0 :
	    s->round_first + 1;
	s->ring = s->round_first;
}

/*
 * Calls the turn's worker on quantum, which is 0 to ask the cost, and
 * applies its answer; the worker spends at most quantum (sched.h).
 */
static void
call_worker(smlm_sched_t *s, const smlm_sched_env_t *env, uint32_t quantum,
    uint32_t *left)
{
	smlm_sched_answer_t answer;

	answer = env->call(env->ctx, s->turn.app, s->turn.worker,
	    smlm_fuel(quantum));
	*left -= answer.spent.raw;
	apply_answer(s, answer);
}

/*
 * A worker's answer.  A call that spent fuel committed a unit, which moves
 * the cursors; the answer then says whether the turn goes on with the same
 * worker, passes its remainder to the app's next ready worker, or is over.
 */
static void
apply_answer(smlm_sched_t *s, smlm_sched_answer_t answer)
{
	smlm_sched_turn_t *t = &s->turn;
	smlm_sched_app_t *a = &s->apps[t->app];

	t->cost_known = false;
	if (answer.spent.raw != 0) {
		t->credit -= answer.spent.raw;
#ifdef SMLM_SCHED_SEED_CHARGE_AFTER
		a->deficit -= answer.spent.raw;
		if (a->cap != 0 && !t->old)
			a->allowance -= answer.spent.raw;
#endif
		s->unobserved = true;
		a->cursor = t->worker + 1 == a->slots ? 0 : t->worker + 1;
		s->ring = t->app + 1 == s->app_count ? 0 : t->app + 1;
	}
	switch (answer.kind) {
	case SMLM_SCHED_OUT_OF_FUEL:
		t->cost = answer.cost.raw;
		t->cost_known = true;
		break;
	case SMLM_SCHED_YIELDED:
		s->phase = SMLM_SCHED_OVER;
		break;
#ifdef SMLM_SCHED_SEED_ENDED_WAITS
	case SMLM_SCHED_ENDED:
#endif
	case SMLM_SCHED_WAITING:
#ifndef SMLM_SCHED_SEED_IGNORE_WAITING
		a->ready[t->worker / 32] &= ~(1u << (t->worker % 32));
		a->ready_count--;
		if (!first_ready(a, &t->worker))
			s->phase = SMLM_SCHED_OVER;
#endif
		break;
#ifndef SMLM_SCHED_SEED_ENDED_WAITS
	case SMLM_SCHED_ENDED:
		break;
#endif
	}
}

/*
 * The end of a turn, after the observation that follows its units: the
 * credit returns to the deficit, and to the allowance only if the turn was
 * dispatched in this period; then rule 3 settles the books, and an app with
 * no ready process or an allowance below MAXSTEP gives up its deficit.
 */
static void
apply_end(smlm_sched_t *s)
{
	smlm_sched_turn_t *t = &s->turn;
	smlm_sched_app_t *a = &s->apps[t->app];

#ifdef SMLM_SCHED_SEED_FIRST_IN_LINE
	if (s->phase == SMLM_SCHED_RUNNING &&
	    a->cursor != (t->worker + 1 == a->slots ? 0 : t->worker + 1))
		a->cursor = t->worker;
#endif
#ifndef SMLM_SCHED_SEED_CHARGE_AFTER
	a->deficit += t->credit;
	if (a->cap != 0 && !t->old)
		a->allowance += t->credit;
#endif
	if (a->ready_count == 0 || allowance_of(s, a) < s->config.maxstep)
		a->deficit = 0;
	s->phase = SMLM_SCHED_NONE;
	s->turn = (smlm_sched_turn_t){ 0 };
}

/*
 * A later period restores every allowance to its cap, once however many
 * periods passed, and a turn in flight or saved is from then on a turn of
 * an earlier period: nothing it leaves returns to the new allowance.
 */
static void
apply_period(smlm_sched_t *s, uint64_t period)
{
#ifdef SMLM_SCHED_SEED_NO_PERIOD
	period = s->period;
#endif
	if (period <= s->period)
		return;
	s->period = period;
	for (uint32_t i = 0; i < s->app_count; i++)
		s->apps[i].allowance = s->apps[i].cap;
	if (s->phase != SMLM_SCHED_NONE && s->apps[s->turn.app].cap != 0)
		s->turn.old = true;
}

static void
observe(smlm_sched_t *s, const smlm_sched_env_t *env)
{
	apply_period(s, env->observe(env->ctx));
	s->unobserved = false;
}

smlm_sched_result_t
smlm_sched_run(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_fuel_t grant)
{
	uint32_t left = grant.raw;
	smlm_sched_step_t step;
	smlm_sched_result_t result = { 0 };

	observe(s, env);
	/* A cost holds for the state it was asked in: a host call came. */
	s->turn.cost_known = false;
	for (;;) {
		step = smlm_sched_next(s, left);
		if (env->trace != NULL)
			env->trace(env->ctx, s, step);
		switch (step.kind) {
		case SMLM_SCHED_DISPATCH:
			apply_dispatch(s, step.app);
			continue;
		case SMLM_SCHED_ROUND:
			apply_round(s);
			continue;
		case SMLM_SCHED_IDLE:
			result.reason = SMLM_SCHED_RETURN_IDLE;
			break;
		case SMLM_SCHED_ASK:
			call_worker(s, env, 0, &left);
			continue;
		case SMLM_SCHED_HAND_OUT:
			if (env->poll(env->ctx)) {
				result.reason = SMLM_SCHED_RETURN_STOP;
				break;
			}
			call_worker(s, env, step.fuel, &left);
			continue;
		case SMLM_SCHED_GRANT:
			result.reason = SMLM_SCHED_RETURN_GRANT;
			result.needed = smlm_fuel(step.fuel);
			break;
		case SMLM_SCHED_END:
			if (s->unobserved)
				observe(s, env);
			apply_end(s);
			continue;
		}
		break;
	}
	result.spent = smlm_fuel(grant.raw - left);
	return (result);
}
