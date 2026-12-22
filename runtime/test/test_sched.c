/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Tests of the app scheduler (src/scheduler.h) over synthetic processes.
 *
 * The oracle is spec/sched.  For each of its examples the generated vectors
 * (smlm_sched_vectors.h) hold the configuration and every state the model
 * reaches, projected on the scheduler's own state and three of the model's
 * ghosts.  The test runs the example's configuration under seeded schedules
 * of the events the example allows (the costs of units, waits, yields,
 * wakeups, period boundaries, host cutoffs), in both modes, and checks that
 * every state the scheduler passes through, at every step of its loop and
 * at every return, is one of those states.  Where the example allows no
 * event the run is the model's only one, and the scheduler must also reach
 * every state of the model at which no turn is in flight.
 *
 * The harness keeps what the events did on its own, the way the model's
 * ghosts do: which slots it made wait or woke, the slot of each app's last
 * unit, and what the units of each period's turns spent.  A projected state
 * takes the ready masks and the ghosts from the harness and the rest from
 * the scheduler, so a scheduler that ignored an event, keeping a slot that
 * waits ready or an allowance across a period, lands on a state the model
 * does not have.
 *
 * A synthetic process is a script drawn from the seed: each unit costs one
 * of its app's costs, drawn when the unit is first asked and held until it
 * commits or its turn ends, except that the first units an app spends in
 * each round are collector steps of one cost where its example collects;
 * after a unit it may wait or yield where its app's example says so; a
 * process that waits is woken between runs where it says so.  A unit may
 * also end its process, whose slot keeps the turn for its cleanup: the
 * worker answers SMLM_SCHED_ENDED, which spec/sched does not tell apart
 * from a unit after which the slot stays ready.  Where the example lets the
 * host end the worker of a saved turn (:kill), the host does so between
 * runs, which changes only its pending unit, to any of the app's costs.
 */

#include <inttypes.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "defs.h"
#include "double_fuel.h"
#include "scheduler.h"
#include "smlm_sched_vectors.h"
#include "unit.h"
#include "units.h"

/*
 * The sanitizers find nothing more in the later seeds of a schedule, and
 * slow every one; the plain build runs them all.
 */
#ifdef SMLM_SANITIZED
#define SEEDS		4
#else
#define SEEDS		32
#endif
#define RUNS_MAX	400
#define UNITS_MAX	3000

/* The ready bits of an app of SMLM_SCHED_CASE_SLOTS slots fit one word. */
static_assert(SMLM_SCHED_CASE_SLOTS <= 32);

/* What the harness knows of one app, independently of the scheduler. */
typedef struct {
	uint32_t	ready;		/* slots it has not made wait */
	uint32_t	last;		/* the slot of its last unit: ghost l */
	uint32_t	q;		/* ghost q: the cap less the period's */
	uint32_t	pending[SMLM_SCHED_CASE_SLOTS];	/* a unit's cost; 0 unasked */
	uint32_t	units[SMLM_SCHED_CASE_SLOTS];
	uint64_t	spent;
	/*
	 * What its units spent since the last round: the model's ghost u,
	 * which decides whether a unit is a collector step.  The model sets u
	 * to 0 for an app a round refills and to -1 for one in no round (not
	 * refilled, or since it gave up its deficit); an app in no round has a
	 * deficit of 0 and runs no unit before a round refills it.  So for every
	 * unit that runs, u is what the app spent since the last round, and
	 * every round starts it again for every app.
	 */
	uint32_t	round_spent;
} harness_app_t;

/* A run of one example under one seed and mode. */
typedef struct {
	const smlm_sched_case_t	*example;
	smlm_sched_t		 sched;
	smlm_sched_app_t	 apps[2];
	smlm_sched_service_t	 service;	/* no source */
	uint32_t		 ready_bits[2];
	harness_app_t		 seen[2];
	uint64_t		 rng;
	uint64_t		 period;	/* the host's period */
	uint64_t		 observed;	/* the last the scheduler read */
	uint64_t		 turn_period;	/* observed at the dispatch */
	uint32_t		 ex;		/* ghost ex of the turn */
	bool			 entry;	/* the next observation is the entry's */
	uint32_t		 units;
	bool			*visited;	/* by state index, or NULL */
	/*
	 * The steps since the last hand-out, by kind, and whether the loop
	 * did more uncharged work than the scheduler's costs allow:
	 * two askings of a cost, one end of a turn, one dispatch, one round,
	 * one pass of a remainder.
	 */
	uint32_t		 since_hand_out[SMLM_SCHED_POLL + 1];
	bool			 overworked;
	/* The step is an ask whose dispatch starts a round. */
	bool			 round_ahead;
	/*
	 * What is left of the run's grant, whether a poll came since the last
	 * hand-out, and whether a hand-out broke its rule: no poll before it, or
	 * another quantum than the smaller of the credit and what is left, in
	 * single steps than the pending unit's cost.
	 */
	uint32_t		 left;
	bool			 polled;
	bool			 bad_hand_out;
	uint32_t		 call_credit;	/* less the call's units */
	/*
	 * What a decision follows, counted since the example began: answers
	 * but those that stopped the run, observations, and ends of a turn
	 * with nothing to observe; and the askings of the mandatory queue,
	 * of which each decision makes one.
	 */
	uint32_t		 occasions;
	uint32_t		 askings;
	bool			 miscounted;
	/*
	 * The first state that is not one of the example's, or that the
	 * scheduler reached by ignoring an event.
	 */
	bool			 missed;
	smlm_sched_state_t	 miss;
} harness_t;

/*
 * Whether the play has something to report: a state outside the example,
 * too much work between two hand-outs, or a hand-out that broke its rule.
 */
static bool
finding(const harness_t *h)
{
	return (h->missed || h->overworked || h->bad_hand_out ||
	    h->miscounted);
}

static uint32_t
draw(harness_t *h, uint32_t bound)
{
	/* xorshift64: the seeds are fixed, so every run is reproducible. */
	h->rng ^= h->rng << 13;
	h->rng ^= h->rng >> 7;
	h->rng ^= h->rng << 17;
	return ((uint32_t)(h->rng % bound));
}

/* The vectors' order: by every column in turn, as numbers. */
static int
compare_states(const void *a, const void *b)
{
	const smlm_sched_state_t *x = a, *y = b;
	const uint32_t fx[] = { x->ph, x->me, x->dx, x->ax, x->mx, x->kx,
	    x->lx, x->qx, x->dy, x->ay, x->my, x->ky, x->ly, x->qy, x->px,
	    x->cr, x->ex };
	const uint32_t fy[] = { y->ph, y->me, y->dx, y->ax, y->mx, y->kx,
	    y->lx, y->qx, y->dy, y->ay, y->my, y->ky, y->ly, y->qy, y->px,
	    y->cr, y->ex };

	for (size_t i = 0; i < sizeof(fx) / sizeof(fx[0]); i++)
		if (fx[i] != fy[i])
			return (fx[i] < fy[i] ? -1 : 1);
	return (0);
}

/* An app's columns of a state: the allowance of an app with no cap is Q. */
typedef struct {
	uint32_t	d, a, m, k, l, q;
} app_columns_t;

static app_columns_t
app_columns(const harness_t *h, uint32_t app)
{
	const smlm_sched_app_t *a = &h->sched.apps[app];
	const harness_app_t *seen = &h->seen[app];

	return ((app_columns_t){ .d = a->deficit,
	    .a = a->cap != 0 ? a->allowance : h->sched.config.quantum,
	    .m = seen->ready, .k = a->slots.cursor, .l = seen->last,
	    .q = seen->q });
}

/* The state as spec/sched writes it, app `me` first. */
static smlm_sched_state_t
project(const harness_t *h, uint32_t ph)
{
	const smlm_sched_t *s = &h->sched;
	uint32_t me = s->phase == SMLM_SCHED_NONE ? s->ring :
	    s->turn.worker.app;
	app_columns_t x = app_columns(h, me), y = app_columns(h, 1 - me);
	smlm_sched_state_t state = { .ph = ph, .me = me,
	    .dx = x.d, .ax = x.a, .mx = x.m, .kx = x.k, .lx = x.l, .qx = x.q,
	    .dy = y.d, .ay = y.a, .my = y.m, .ky = y.k, .ly = y.l, .qy = y.q };

	if (s->phase != SMLM_SCHED_NONE) {
		state.px = s->turn.worker.index;
		state.cr = s->turn.credit;
		state.ex = h->ex;
	}
	return (state);
}

static void
record_miss(harness_t *h, smlm_sched_state_t state)
{
	if (!h->missed) {
		h->missed = true;
		h->miss = state;
	}
}

/*
 * Records the state if the example has no such state, or if the
 * scheduler's ready masks are not the ones the harness's events left.
 */
static void
sample(harness_t *h, uint32_t ph)
{
	const smlm_sched_case_t *c = h->example;
	smlm_sched_state_t state = project(h, ph);
	const smlm_sched_state_t *found;

	if (c->states == NULL)
		return;
	for (uint32_t i = 0; i < 2; i++)
		if (h->ready_bits[i] != h->seen[i].ready)
			record_miss(h, state);
	found = bsearch(&state, c->states, c->state_count, sizeof(state),
	    compare_states);
	if (found == NULL)
		record_miss(h, state);
	else if (h->visited != NULL)
		h->visited[found - c->states] = true;
}

static void
trace(void *ctx, const smlm_sched_t *s, smlm_sched_step_t step)
{
	harness_t *h = ctx;
	uint32_t *n = h->since_hand_out;

	if (step.kind == SMLM_SCHED_HAND_OUT) {
		memset(n, 0, sizeof(h->since_hand_out));
	} else {
		n[step.kind]++;
		if (n[SMLM_SCHED_ASK] > 2 || n[SMLM_SCHED_END] > 1 ||
		    n[SMLM_SCHED_DISPATCH] > 1 || n[SMLM_SCHED_ROUND] > 1 ||
		    n[SMLM_SCHED_PASS] > 1)
			h->overworked = true;
	}
	/* The unit an ask prices runs in the round its dispatch starts. */
	h->round_ahead = step.kind == SMLM_SCHED_ASK && step.round;
	/*
	 * A turn that is over, or whose worker waited and is yet to be
	 * judged, is in the model's phase :end, not sampled.
	 */
	if (s->phase == SMLM_SCHED_NONE)
		sample(h, SMLM_SCHED_PICK);
	else if (s->phase == SMLM_SCHED_RUNNING &&
	    step.kind != SMLM_SCHED_PASS &&
	    ((step.kind != SMLM_SCHED_END && step.kind != SMLM_SCHED_ASK) ||
	    (h->seen[s->turn.worker.app].ready >> s->turn.worker.index &
	    1u) != 0))
		sample(h, SMLM_SCHED_RUN);
	if (step.kind == SMLM_SCHED_DISPATCH) {
		h->turn_period = h->observed;
		h->ex = 0;
	}
	if (step.kind == SMLM_SCHED_ROUND)
		for (uint32_t i = 0; i < 2; i++)
			h->seen[i].round_spent = 0;
	/*
	 * The model asks a new cost for each turn (nc is kept only across a
	 * host cutoff), and a cost held into the next round would skip the
	 * collector steps it starts with.
	 */
	if (step.kind == SMLM_SCHED_END) {
		memset(h->seen[s->turn.worker.app].pending, 0,
		    sizeof(h->seen[s->turn.worker.app].pending));
		if (!s->unobserved)
			h->occasions++;
	}
}

/*
 * The cost of an app's next unit: a collector step while its units have
 * spent less than the collector's share of the round it runs in, else one
 * of its costs.
 */
static uint32_t
draw_cost(harness_t *h, uint32_t app)
{
	const smlm_sched_case_app_t *a = &h->example->apps[app];

	if ((h->round_ahead ? 0 : h->seen[app].round_spent) < a->collect_fuel)
		return (a->collect_cost);
	return (a->costs[draw(h, a->cost_count)]);
}

/*
 * A unit is charged to the period its turn was dispatched in: ghost q
 * counts it for a turn of this period, ex for a turn of an earlier one.
 */
static void
charge_ghosts(harness_t *h, uint32_t app, uint32_t cost)
{
	if (h->example->apps[app].cap == 0)
		return;
	if (h->turn_period == h->observed)
		h->seen[app].q -= cost;
	else
		h->ex += cost;
}

/* Whether the model lets the host cut the turn with credit left. */
static bool
cut_allowed(const harness_t *h, uint32_t credit)
{
	const smlm_sched_case_t *c = h->example;

	return (c->cutoffs && (c->cut_at == 0 || credit == c->cut_at));
}

/*
 * A worker's own poll, where the credit is what the call has left it.  It
 * covers no hand-out, and it stops the call at a finding, as play_poll() does.
 */
static bool
call_poll(void *ctx)
{
	harness_t *h = ctx;

	return (finding(h) ||
	    (cut_allowed(h, h->call_credit) && draw(h, 4) == 0));
}

static smlm_sched_answer_t
call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	harness_t *h = ctx;
	uint32_t app = worker.app, slot = worker.index;
	const smlm_sched_case_app_t *a = &h->example->apps[app];
	harness_app_t *seen = &h->seen[app];
	uint32_t *pending = &seen->pending[slot];
	double_fuel_t fuel = double_fuel(quantum, h->example->poll, call_poll,
	    h);
	smlm_sched_answer_t answer;

	/* A slot the harness made wait has no unit to run. */
	if ((seen->ready >> slot & 1u) == 0)
		record_miss(h, project(h, SMLM_SCHED_RUN));
	h->call_credit = h->sched.turn.credit;
	if (quantum.raw != 0) {
		uint32_t whole = h->call_credit < h->left ? h->call_credit :
		    h->left;

		if (h->sched.config.single_step && *pending <= whole)
			whole = *pending;
		if (!h->polled || quantum.raw != whole)
			h->bad_hand_out = true;
		h->polled = false;
	}
	for (;;) {
		if (*pending == 0)
			*pending = draw_cost(h, app);
		if (!double_pays(&fuel, *pending, &answer))
			return (answer);
		h->call_credit -= *pending;
		h->left -= *pending;
		seen->spent += *pending;
		seen->round_spent += *pending;
		seen->units[slot]++;
		seen->last = slot;
		charge_ghosts(h, app, *pending);
		h->units++;
		*pending = 0;
		/* The unit ended the process; its cleanup keeps the slot. */
		if (draw(h, 8) == 0)
			return (double_answer(&fuel, SMLM_SCHED_ENDED));
		if (a->blocks && draw(h, 3) == 0) {
			seen->ready &= ~(1u << slot);
			return (double_answer(&fuel, SMLM_SCHED_WAITING));
		}
		if (a->yields && draw(h, 3) == 0)
			return (double_answer(&fuel, SMLM_SCHED_YIELDED));
	}
}

/*
 * The entry observation reads the period the host left; a later one may
 * find the next period where the example allows boundaries.  A later
 * period starts every app's ghost q at its cap, and ex at 0.
 */
static bool
observe(void *ctx)
{
	harness_t *h = ctx;
	bool later;

	h->occasions++;
	if (h->entry)
		h->entry = false;
	else if (h->example->periods && draw(h, 3) == 0)
		h->period++;
	later = h->period > h->observed;
	if (later) {
		h->observed = h->period;
		h->ex = 0;
		for (uint32_t i = 0; i < 2; i++)
			h->seen[i].q = h->example->apps[i].cap != 0 ?
			    h->example->apps[i].cap : h->example->quantum;
	}
	return (later);
}

/* A stop request where the example lets the host cut a turn. */
static bool
poll(void *ctx)
{
	harness_t *h = ctx;

	h->polled = true;
	return (cut_allowed(h, h->sched.turn.credit) && draw(h, 4) == 0);
}

/* The poll of a play: it also stops the run once there is a finding. */
static bool
play_poll(void *ctx)
{
	harness_t *h = ctx;

	if (finding(h)) {
		h->polled = true;
		return (true);
	}
	return (poll(ctx));
}

/* These examples make no mandatory work. */
static bool
no_mandatory(void *ctx SMLM_UNUSED)
{
	return (false);
}

/* The worker of an example's play, whose answers are counted. */
static smlm_sched_answer_t
play_call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	smlm_sched_answer_t answer = call(ctx, worker, quantum);

	if (answer.kind != SMLM_SCHED_STOPPED)
		((harness_t *)ctx)->occasions++;
	return (answer);
}

/* The asking of an example's play, counted. */
static bool
play_mandatory(void *ctx)
{
	((harness_t *)ctx)->askings++;
	return (false);
}

/*
 * One decision is made for each occasion, with one asking of the mandatory
 * queue, and in a build whose scheduler counts its work (SMLM_SCHED_COUNTED)
 * the decisions' selections, visits of apps and probes of workers keep within
 * their bounds: one search of an owner's workers a decision.
 */
static bool
well_counted(const harness_t *h)
{
#ifdef SMLM_SCHED_COUNTED
	const smlm_sched_work_t *w = &smlm_sched_work;

	if (w->decisions != h->occasions || w->selections > w->decisions ||
	    w->visits > 2 * w->selections || w->grants > 2 * w->selections ||
	    w->probes > w->decisions * SMLM_SCHED_CASE_SLOTS)
		return (false);
#endif
	return (h->askings == h->occasions);
}

/* One run on grant: the entry observation is the next one. */
static smlm_sched_result_t
run(harness_t *h, const smlm_sched_env_t *env, uint32_t grant)
{
	h->entry = true;
	h->left = grant;
	h->polled = false;
	return (smlm_sched_run(&h->sched, env, smlm_fuel(grant)));
}

static void
setup(harness_t *h, const smlm_sched_case_t *c, bool single_step,
    uint64_t seed, bool *visited)
{
	smlm_sched_config_t cfg = { .quantum = c->quantum,
	    .maxstep = c->maxstep,
	    .single_step = single_step };

	*h = (harness_t){ .example = c, .rng = seed * 0x9e3779b97f4a7c15u + 1,
	    .visited = visited };
	for (uint32_t i = 0; i < 2; i++) {
		uint32_t procs = c->apps[i].procs;

		h->apps[i] = (smlm_sched_app_t){ .weight = c->apps[i].weight,
		    .cap = c->apps[i].cap,
		    .slots = { .count = procs, .ready = &h->ready_bits[i] } };
		h->seen[i] = (harness_app_t){ .ready = (1u << procs) - 1,
		    .last = procs > 0 ? procs - 1 : 0,
		    .q = c->apps[i].cap != 0 ? c->apps[i].cap : c->quantum };
	}
	if (!smlm_sched_init(&h->sched, &cfg, h->apps, 2, &h->service))
		abort();
	for (uint32_t i = 0; i < 2; i++)
		for (uint32_t slot = 0; slot < c->apps[i].procs; slot++)
			if (!smlm_sched_wake(&h->sched, i, slot))
				abort();
}

/*
 * The host ends the worker of the saved turn (the model's :kill): its slot
 * keeps the turn, and its pending unit becomes its cleanup's, of any cost
 * of the app.  Nothing else changes.
 */
static void
end_worker(harness_t *h)
{
	const smlm_sched_turn_t *t = &h->sched.turn;
	const smlm_sched_case_app_t *a = &h->example->apps[t->worker.app];
	harness_app_t *seen = &h->seen[t->worker.app];

	seen->pending[t->worker.index] = a->costs[draw(h, a->cost_count)];
}

/*
 * Runs until the units or runs run out.  A grant runs out at any step
 * boundary; where the model has no state for that cutoff (the example
 * allows none, or cuts only at one credit) the run is resumed at once with
 * nothing between, and by the common prefix its units are those of an
 * uncut run.  At any other return the host's events fall: a period
 * boundary and wakeups.
 *
 * The play stops at the next poll after its first finding (play_poll()),
 * and a passing play never stops early.  Going on would buy nothing: one
 * finding already fails the example; after a state outside the example,
 * later states mean nothing; and a broken scheduler may never go idle, so
 * the play would run to the caps.
 */
static void
play(harness_t *h)
{
	const smlm_sched_case_t *c = h->example;
	smlm_sched_env_t env = { .ctx = h, .call = play_call,
	    .observe = observe, .poll = play_poll,
	    .mandatory = play_mandatory, .step = trace };
	smlm_sched_result_t r;
	uint32_t grant;

#ifdef SMLM_SCHED_COUNTED
	smlm_sched_work = (smlm_sched_work_t){ 0 };
#endif

	for (uint32_t runs = 0; runs < RUNS_MAX && h->units < UNITS_MAX;
	    runs++) {
		grant = c->cutoffs ? 1 + draw(h, 40) : 1u << 16;
		/* The bound between two hand-outs holds within one run. */
		memset(h->since_hand_out, 0, sizeof(h->since_hand_out));
		r = run(h, &env, grant);
		h->miscounted = !well_counted(h);
		/* A stop for a finding is no cut of the model's: sample nothing. */
		if (finding(h))
			return;
		if (r.reason == SMLM_SCHED_RETURN_GRANT &&
		    !cut_allowed(h, h->sched.turn.credit))
			continue;
		sample(h, SMLM_SCHED_HOST);
		if (r.reason == SMLM_SCHED_RETURN_IDLE && !c->periods &&
		    !c->apps[0].wakes && !c->apps[1].wakes)
			return;
		if (c->periods && draw(h, 3) == 0)
			h->period++;
		if (c->kills && h->sched.phase == SMLM_SCHED_RUNNING &&
		    draw(h, 3) == 0)
			end_worker(h);
		for (uint32_t i = 0; i < 2; i++)
			for (uint32_t slot = 0; slot < c->apps[i].procs; slot++)
				if (c->apps[i].wakes && draw(h, 2) == 0) {
					smlm_sched_wake(&h->sched, i, slot);
					h->seen[i].ready |= 1u << slot;
				}
	}
}

static bool
deterministic(const smlm_sched_case_t *c)
{
	if (c->cutoffs || c->periods || c->kills)
		return (false);
	for (uint32_t i = 0; i < 2; i++)
		if (c->apps[i].cost_count > 1 || c->apps[i].blocks ||
		    c->apps[i].yields || c->apps[i].wakes)
			return (false);
	return (true);
}

static void
describe_miss(char *buf, size_t size, const char *name,
    const smlm_sched_state_t *m)
{
	const char *const *phases = smlm_sched_phase_names;

	snprintf(buf, size, "%s: %s state not a state of spec/sched: me %"
	    PRIu32 " d %" PRIu32 "/%" PRIu32 " a %" PRIu32 "/%" PRIu32
	    " m %" PRIu32 "/%" PRIu32 " k %" PRIu32 "/%" PRIu32 " l %"
	    PRIu32 "/%" PRIu32 " q %" PRIu32 "/%" PRIu32 " worker %" PRIu32
	    " credit %" PRIu32 " ex %" PRIu32, name, phases[m->ph], m->me,
	    m->dx, m->dy, m->ax, m->ay, m->mx, m->my, m->kx, m->ky, m->lx,
	    m->ly, m->qx, m->qy, m->px, m->cr, m->ex);
}

/*
 * Every state of every example's runs is a state of spec/sched, the work
 * between two hand-outs keeps within the scheduler's bounds, and a
 * deterministic example reaches all its states with no turn in flight.
 */
static void
test_spec_examples(smlm_unit_t *unit)
{
	const size_t count = sizeof(smlm_sched_cases) /
	    sizeof(smlm_sched_cases[0]);
	char message[384];
	harness_t h;
	bool *visited;
	bool failed = false;
	size_t walked = 0;

	for (size_t i = 0; i < count; i++) {
		const smlm_sched_case_t *c = &smlm_sched_cases[i];
		bool missed = false, overworked = false, bad_hand_out = false;
		bool miscounted = false;
		bool found = false;
		smlm_sched_state_t miss = { 0 };

#ifdef SMLM_SCHED_SEED_EXAMPLE
		/* A seeded build checks only the example that exposes its seed. */
		if (strcmp(c->name, SMLM_SCHED_SEED_EXAMPLE) != 0)
			continue;
#endif
		walked++;
		visited = smlm_unit_alloc(c->state_count);
		/*
		 * The walk of an example stops at its first finding (see
		 * play()), which is the one reported.  An example with a
		 * finding is not checked for the states it reaches: its walk
		 * was cut short, so states it never got to would show as
		 * unreached.
		 */
		for (uint64_t seed = 1; seed <= SEEDS && !found; seed++)
			for (int mode = 0; mode < 2 && !found; mode++) {
				setup(&h, c, mode == 1, seed, visited);
				play(&h);
				missed = h.missed;
				miss = h.miss;
				overworked = h.overworked;
				bad_hand_out = h.bad_hand_out;
				miscounted = h.miscounted;
				found = finding(&h);
			}
		if (missed) {
			describe_miss(message, sizeof(message), c->name, &miss);
			smlm_unit_fail(unit, __FILE__, __LINE__, message);
			failed = true;
		} else if (!found && deterministic(c)) {
			for (size_t j = 0; j < c->state_count; j++)
				if (c->states[j].ph == SMLM_SCHED_PICK &&
				    !visited[j]) {
					snprintf(message, sizeof(message),
					    "%s: pick state %zu of spec/sched "
					    "not reached", c->name, j);
					smlm_unit_fail(unit, __FILE__,
					    __LINE__, message);
					failed = true;
					break;
				}
		}
		if (overworked) {
			snprintf(message, sizeof(message),
			    "%s: between two hand-outs the scheduler did more "
			    "than its bound", c->name);
			smlm_unit_fail(unit, __FILE__, __LINE__, message);
			failed = true;
		}
		if (miscounted) {
			snprintf(message, sizeof(message),
			    "%s: more or fewer decisions than one for each "
			    "answer, observation and end that observes nothing, "
			    "or one that did too much", c->name);
			smlm_unit_fail(unit, __FILE__, __LINE__, message);
			failed = true;
		}
		if (bad_hand_out) {
			snprintf(message, sizeof(message),
			    "%s: a hand-out broke its rule "
			    "or single-step mode", c->name);
			smlm_unit_fail(unit, __FILE__, __LINE__, message);
			failed = true;
		}
		free(visited);
	}
	/* A seeded build that names no example has nothing to bite on. */
	SMLM_CHECK(unit, walked != 0);
	SMLM_CHECK(unit, !failed);
}

static const smlm_sched_case_t *
example(const char *name)
{
	for (size_t i = 0; i < sizeof(smlm_sched_cases) /
	    sizeof(smlm_sched_cases[0]); i++)
		if (strcmp(smlm_sched_cases[i].name, name) == 0)
			return (&smlm_sched_cases[i]);
	abort();
}

/*
 * A busy app of three processes on steps
 * of 1 and an app of one process on steps of 16, weights 1 and 2, in
 * logical time with no cap.  Over many rounds each gets its weighted share
 * within one turn per round, whatever its number of processes or costs,
 * and every slot of the busy app runs.
 */
static void
test_busy_app_cannot_starve(smlm_unit_t *unit)
{
	smlm_sched_case_t c = { .name = "starvation", .quantum = 128,
	    .maxstep = 16, .poll = 32,
	    .apps = { { .weight = 1, .procs = 3, .costs = { 1 },
	    .cost_count = 1 }, { .weight = 2, .procs = 1, .costs = { 16 },
	    .cost_count = 1 } } };
	smlm_sched_env_t env;
	smlm_sched_result_t r;
	harness_t h;
	uint64_t total;

	setup(&h, &c, false, 1, NULL);
	env = (smlm_sched_env_t){ .ctx = &h, .call = call,
	    .observe = observe, .poll = poll, .mandatory = no_mandatory };
	for (int i = 0; i < 300; i++) {
		r = run(&h, &env, 1000);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK(unit, 1000 - r.spent.raw < c.maxstep);
	}
	SMLM_CHECK(unit, !h.bad_hand_out);
	total = h.seen[0].spent + h.seen[1].spent;
	/* A third and two thirds, within one round's turns. */
	SMLM_CHECK(unit, h.seen[0].spent * 3 + 3 * c.quantum >= total);
	SMLM_CHECK(unit, h.seen[1].spent * 3 + 3 * c.quantum >= total * 2);
	for (uint32_t slot = 0; slot < c.apps[0].procs; slot++)
		SMLM_CHECK(unit, h.seen[0].units[slot] > 0);
}

/*
 * A turn cut by
 * the grant at every step boundary resumes with its credit and worker, and
 * commits the units of the uncut run: the books, the turn and the cursors
 * are the same at the same fuel spent.
 */
static void
test_cutoff_resumes_turn(smlm_unit_t *unit)
{
	smlm_sched_case_t copy = *example("cutoff_78");
	smlm_sched_env_t env;
	smlm_sched_result_t r;
	harness_t uncut, cut;
	uint32_t cost = copy.apps[0].costs[0], whole = 200 * cost;
	uint32_t first = copy.quantum - copy.cut_at;
	uint64_t spent;

	/* The grant cuts here; the harness's stops would cut at cut_at too. */
	copy.cutoffs = false;
	setup(&uncut, &copy, false, 7, NULL);
	setup(&cut, &copy, false, 7, NULL);
	env = (smlm_sched_env_t){ .ctx = &uncut, .call = call,
	    .observe = observe, .poll = poll, .mandatory = no_mandatory };
	r = run(&uncut, &env, whole);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
	SMLM_CHECK_EQ(unit, r.spent.raw, whole);

	env.ctx = &cut;
	/* The example's steps leave the first turn cut_at of its Q. */
	r = run(&cut, &env, first);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
	SMLM_CHECK_EQ(unit, r.needed.raw, cost);
	SMLM_CHECK_EQ(unit, cut.sched.phase, SMLM_SCHED_RUNNING);
	SMLM_CHECK_EQ(unit, cut.sched.turn.credit, copy.cut_at);
	for (spent = first; spent < whole; spent += r.spent.raw) {
		r = run(&cut, &env, cost);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK_EQ(unit, r.spent.raw, cost);
	}
	SMLM_CHECK_EQ(unit, cut.units, uncut.units);
	SMLM_CHECK_EQ(unit, cut.sched.phase, uncut.sched.phase);
	SMLM_CHECK_EQ(unit, cut.sched.turn.worker.app,
	    uncut.sched.turn.worker.app);
	SMLM_CHECK_EQ(unit, cut.sched.turn.worker.index,
	    uncut.sched.turn.worker.index);
	SMLM_CHECK_EQ(unit, cut.sched.turn.credit, uncut.sched.turn.credit);
	SMLM_CHECK(unit, !cut.bad_hand_out && !uncut.bad_hand_out);
	for (int i = 0; i < 2; i++) {
		SMLM_CHECK_EQ(unit, cut.apps[i].deficit,
		    uncut.apps[i].deficit);
		SMLM_CHECK_EQ(unit, cut.apps[i].slots.cursor,
		    uncut.apps[i].slots.cursor);
	}
	SMLM_CHECK_EQ(unit, cut.sched.ring, uncut.sched.ring);
}

/*
 * A scripted host for the tests of what a return leaves: every unit costs
 * SCRIPT_COST, and its slot waits after it.  The test sets the period and
 * the stop flag between runs; the calls count the units and record the
 * slot of the first.
 */
#define SCRIPT_COST	4

typedef struct {
	smlm_sched_t		sched;
	smlm_sched_app_t	apps[2];
	smlm_sched_service_t	service;	/* no source */
	uint32_t		ready[2];
	bool			later_period;	/* at the next observation */
	bool			stop;
	uint32_t		units;
	uint32_t		first_slot;	/* of the first unit */
} script_t;

static smlm_sched_answer_t
script_call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	script_t *sc = ctx;
	uint32_t slot = worker.index;

	if (quantum.raw < SCRIPT_COST)
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
		    .cost = smlm_fuel(SCRIPT_COST) });
	if (sc->units++ == 0)
		sc->first_slot = slot;
	return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_WAITING,
	    .spent = smlm_fuel(SCRIPT_COST) });
}

static bool
script_observe(void *ctx)
{
	script_t *sc = ctx;
	bool later = sc->later_period;

	sc->later_period = false;
	return (later);
}

static bool
script_poll(void *ctx)
{
	return (((script_t *)ctx)->stop);
}

/*
 * App 0 has two slots and the given cap; app 1 has one slot and is never
 * ready, so only app 0 joins a round, and a round moves round_first.
 */
static void
script_setup(script_t *sc, bool single_step, uint32_t cap)
{
	smlm_sched_config_t cfg = { .quantum = 32, .maxstep = SCRIPT_COST,
	    .single_step = single_step };

	*sc = (script_t){ 0 };
	sc->apps[0] = (smlm_sched_app_t){ .weight = 1, .cap = cap,
	    .slots = { .count = 2, .ready = &sc->ready[0] } };
	sc->apps[1] = (smlm_sched_app_t){ .weight = 1,
	    .slots = { .count = 1, .ready = &sc->ready[1] } };
	if (!smlm_sched_init(&sc->sched, &cfg, sc->apps, 2, &sc->service))
		abort();
}

static smlm_sched_result_t
script_run(script_t *sc, uint32_t grant)
{
	const smlm_sched_env_t env = { .ctx = sc, .call = script_call,
	    .observe = script_observe, .poll = script_poll,
	    .mandatory = no_mandatory };

	return (smlm_sched_run(&sc->sched, &env, smlm_fuel(grant)));
}

/*
 * The tests below follow the scheduler model's Poll and Select: the run
 * polls, then prices the first unit of the worker a dispatch would select,
 * and returns GRANT before any round starts or turn is lent.  Each runs in
 * both modes.
 */

/* A run that cannot pay the first unit leaves the agenda as it was. */
static void
test_grant_dispatches_nothing(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	script_t sc;

	for (int mode = 0; mode < 2; mode++) {
		script_setup(&sc, mode == 1, 0);
		smlm_sched_wake(&sc.sched, 0, 0);
		r = script_run(&sc, SCRIPT_COST - 1);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK_EQ(unit, r.needed.raw, SCRIPT_COST);
		SMLM_CHECK_EQ(unit, r.spent.raw, 0);
		SMLM_CHECK_EQ(unit, sc.sched.phase, SMLM_SCHED_NONE);
		/* No round: no refill, and the next round starts where it would. */
		SMLM_CHECK_EQ(unit, sc.apps[0].deficit, 0);
		SMLM_CHECK_EQ(unit, sc.sched.round_first, 1);
	}
}

/*
 * A process woken between the runs at the cursor, before the worker the
 * first run priced, takes the turn: the second run selects from the state
 * it finds.
 */
static void
test_grant_then_wakeup(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	script_t sc;

	for (int mode = 0; mode < 2; mode++) {
		script_setup(&sc, mode == 1, 0);
		smlm_sched_wake(&sc.sched, 0, 1);
		r = script_run(&sc, SCRIPT_COST - 1);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		smlm_sched_wake(&sc.sched, 0, 0);
		r = script_run(&sc, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_IDLE);
		SMLM_CHECK_EQ(unit, sc.units, 2);
		SMLM_CHECK_EQ(unit, sc.first_slot, 0);
	}
}

/*
 * A period boundary between the runs: the turn of the second run is lent
 * from the new period's allowance, which its unit is charged to.
 */
static void
test_grant_then_period(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	script_t sc;

	for (int mode = 0; mode < 2; mode++) {
		script_setup(&sc, mode == 1, 16);
		smlm_sched_wake(&sc.sched, 0, 0);
		r = script_run(&sc, SCRIPT_COST - 1);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
		sc.later_period = true;
		r = script_run(&sc, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_IDLE);
		SMLM_CHECK_EQ(unit, sc.units, 1);
		SMLM_CHECK_EQ(unit, sc.apps[0].allowance, 16 - SCRIPT_COST);
	}
}

/* A stop found at the poll before a dispatch lends no turn. */
static void
test_stop_before_dispatch(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	script_t sc;

	for (int mode = 0; mode < 2; mode++) {
		script_setup(&sc, mode == 1, 0);
		smlm_sched_wake(&sc.sched, 0, 0);
		sc.stop = true;
		r = script_run(&sc, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_STOP);
		SMLM_CHECK_EQ(unit, sc.units, 0);
		SMLM_CHECK_EQ(unit, sc.sched.phase, SMLM_SCHED_NONE);
		SMLM_CHECK_EQ(unit, sc.apps[0].deficit, 0);
		SMLM_CHECK_EQ(unit, sc.sched.round_first, 1);
	}
}

/* Counts the calls and the steps a return could follow. */
typedef struct {
	script_t	sc;
	uint32_t	calls;
	uint32_t	returns;	/* GRANT and IDLE steps */
} counted_t;

static smlm_sched_answer_t
counted_call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	counted_t *c = ctx;

	c->calls++;
	return (script_call(&c->sc, worker, quantum));
}

static bool
counted_observe(void *ctx)
{
	return (script_observe(&((counted_t *)ctx)->sc));
}

static bool
counted_poll(void *ctx)
{
	return (script_poll(&((counted_t *)ctx)->sc));
}

static void
counted_trace(void *ctx, const smlm_sched_t *s, smlm_sched_step_t step)
{
	(void)s;
	if (step.kind == SMLM_SCHED_GRANT || step.kind == SMLM_SCHED_IDLE)
		((counted_t *)ctx)->returns++;
}

/*
 * A stop found where a GRANT or an IDLE return is due returns STOP, and the
 * run polls before it prices anything (the scheduler model's Poll before
 * Select): no call and no other return is decided first.
 */
static void
test_stop_before_grant_or_idle(smlm_unit_t *unit)
{
	smlm_sched_result_t r;
	counted_t c;
	const smlm_sched_env_t env = { .ctx = &c, .call = counted_call,
	    .observe = counted_observe, .poll = counted_poll,
	    .mandatory = no_mandatory, .step = counted_trace };

	for (int mode = 0; mode < 4; mode++) {
		c = (counted_t){ 0 };
		script_setup(&c.sc, (mode & 1) != 0, 0);
		if (mode < 2)
			smlm_sched_wake(&c.sc.sched, 0, 0);
		c.sc.stop = true;
		r = smlm_sched_run(&c.sc.sched, &env,
		    smlm_fuel(SCRIPT_COST - 1));
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_STOP);
		SMLM_CHECK_EQ(unit, c.calls, 0);
		SMLM_CHECK_EQ(unit, c.returns, 0);
	}
}

/* The fuel of a unit and of a worker's window in the tests of a call. */
#define UNIT_COST	5
#define WINDOW		32

/*
 * A host whose worker, of the kind given, has a unit of UNIT_COST pending
 * whatever has run, but for the mandatory queue, which has its tranches and
 * lies behind a turn of the slot.  The poll numbered stop_poll of a run, the
 * run's own and its workers' counted together, finds the stop flag set, and so
 * does every later one of the run, since only a return clears the flag.
 */
typedef struct {
	smlm_sched_t		sched;
	smlm_sched_app_t	app;
	smlm_sched_service_t	service;
	uint32_t		ready;
	uint32_t		source_ready;
	uint32_t		tranches;
	uint32_t		stop_poll;	/* 0 for none */
	uint32_t		polls;		/* of the run */
	uint32_t		calls;		/* that handed out fuel */
	uint32_t		dispatches;
	uint32_t		stopped;	/* a bit per kind stopped in a call */
	uint32_t		units;
	uint32_t		observations;
	uint8_t			kinds[128];	/* the worker of each unit */
} stoppable_t;

static bool
stoppable_poll(void *ctx)
{
	stoppable_t *h = ctx;

	h->polls++;
	return (h->stop_poll != 0 && h->polls >= h->stop_poll);
}

static smlm_sched_answer_t
stoppable_call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	stoppable_t *h = ctx;
	double_fuel_t fuel = double_fuel(quantum, WINDOW, stoppable_poll, h);
	smlm_sched_answer_t answer;

	if (quantum.raw != 0)
		h->calls++;
	for (;;) {
		if (worker.kind == SMLM_SCHED_MANDATORY && h->tranches == 0)
			return (double_answer(&fuel, SMLM_SCHED_WAITING));
		if (!double_pays(&fuel, UNIT_COST, &answer)) {
			if (answer.kind == SMLM_SCHED_STOPPED)
				h->stopped |= 1u << worker.kind;
			return (answer);
		}
		if (worker.kind == SMLM_SCHED_MANDATORY)
			h->tranches--;
		if (h->units < sizeof(h->kinds))
			h->kinds[h->units] = (uint8_t)worker.kind;
		h->units++;
	}
}

static bool
stoppable_observe(void *ctx)
{
	((stoppable_t *)ctx)->observations++;
	return (false);
}

static bool
stoppable_mandatory(void *ctx)
{
	return (((stoppable_t *)ctx)->tranches != 0);
}

static void
stoppable_step(void *ctx, const smlm_sched_t *s SMLM_UNUSED,
    smlm_sched_step_t step)
{
	if (step.kind == SMLM_SCHED_DISPATCH)
		((stoppable_t *)ctx)->dispatches++;
}

static smlm_sched_result_t
stoppable_run(stoppable_t *h, uint32_t grant)
{
	const smlm_sched_env_t env = { .ctx = h, .call = stoppable_call,
	    .observe = stoppable_observe, .poll = stoppable_poll,
	    .mandatory = stoppable_mandatory, .step = stoppable_step };

	h->polls = 0;
	return (smlm_sched_run(&h->sched, &env, smlm_fuel(grant)));
}

/* The turn size of these tests: 25 units and a rest, of four windows. */
#define TURN		(4 * WINDOW)

/*
 * With a slot and a source ready, whose turns alternate; for the mandatory
 * queue, tranches arise after a first run that leaves a turn in flight.
 */
static void
stoppable_setup(stoppable_t *h, bool mandatory)
{
	smlm_sched_config_t cfg = { .quantum = TURN, .maxstep = UNIT_COST };

	*h = (stoppable_t){ 0 };
	h->app = (smlm_sched_app_t){ .weight = 1,
	    .slots = { .count = 1, .ready = &h->ready } };
	h->service.sources = (smlm_sched_rotation_t){ .count = 1,
	    .ready = &h->source_ready };
	if (!smlm_sched_init(&h->sched, &cfg, &h->app, 1, &h->service) ||
	    !smlm_sched_wake(&h->sched, 0, 0) ||
	    !smlm_sched_wake_source(&h->sched, 0))
		abort();
	if (mandatory) {
		(void)stoppable_run(h, 2 * UNIT_COST);
		h->tranches = 11;
	}
}

/* The same agenda: the turn, the books, the cursors and what is observed. */
static bool
same_agenda(const stoppable_t *a, const stoppable_t *b)
{
	return (a->sched.phase == b->sched.phase &&
	    (a->sched.phase == SMLM_SCHED_NONE ||
	    (a->sched.turn.worker.kind == b->sched.turn.worker.kind &&
	    a->sched.turn.worker.index == b->sched.turn.worker.index &&
	    a->sched.turn.credit == b->sched.turn.credit)) &&
	    a->sched.last_kind == b->sched.last_kind &&
	    a->sched.unobserved == b->sched.unobserved &&
	    a->sched.ring == b->sched.ring &&
	    a->app.deficit == b->app.deficit &&
	    a->app.slots.cursor == b->app.slots.cursor &&
	    a->app.slots.ready_count == b->app.slots.ready_count &&
	    a->service.sources.cursor == b->service.sources.cursor &&
	    a->tranches == b->tranches && a->units == b->units &&
	    a->observations == b->observations &&
	    memcmp(a->kinds, b->kinds, sizeof(a->kinds)) == 0);
}

/*
 * A stop found at each poll of a run in turn, the run's own polls and those a
 * worker makes in its call: the run returns STOP at that poll, with no poll
 * after it and the units before it, and leaves the agenda as a run whose grant
 * ended at that fuel leaves it, the turn in flight and nothing observed since;
 * the next run brings both to one end.  Over the runs a slot, a source and the
 * mandatory queue are stopped in a call each, the last with the slot's turn
 * saved behind it.
 */
static void
test_stopped_worker(smlm_unit_t *unit)
{
	const uint32_t grant = 60 * UNIT_COST;
	smlm_sched_result_t r;
	stoppable_t cut, bounded;
	uint32_t kinds = 0, begun, spent, n;

	for (int mandatory = 0; mandatory < 2; mandatory++) {
		for (n = 1;; n++) {
			stoppable_setup(&cut, mandatory == 1);
			begun = cut.units;
			cut.stop_poll = n;
			r = stoppable_run(&cut, grant);
			if (r.reason != SMLM_SCHED_RETURN_STOP)
				break;	/* the run has fewer polls */
			spent = r.spent.raw;
			kinds |= cut.stopped;
			SMLM_CHECK_EQ(unit, cut.polls, n);
			SMLM_CHECK_EQ(unit, spent,
			    (cut.units - begun) * UNIT_COST);
			SMLM_CHECK_EQ(unit, r.needed.raw, 0);
			stoppable_setup(&bounded, mandatory == 1);
			r = stoppable_run(&bounded, spent);
			SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
			SMLM_CHECK(unit, same_agenda(&cut, &bounded));
			cut.stop_poll = 0;
			(void)stoppable_run(&cut, grant - spent);
			(void)stoppable_run(&bounded, grant - spent);
			SMLM_CHECK(unit, same_agenda(&cut, &bounded));
			SMLM_CHECK_EQ(unit, cut.units, begun + 60);
		}
		/* A poll at least every window of the grant. */
		SMLM_CHECK(unit, n > grant / WINDOW);
	}
	SMLM_CHECK_EQ(unit, kinds, 1u << SMLM_SCHED_SLOT |
	    1u << SMLM_SCHED_SOURCE | 1u << SMLM_SCHED_MANDATORY);
}

/*
 * A turn is one call of its worker, and a stretch of mandatory work is one
 * call, although each spends several windows: the turns of the slot, the only
 * worker ready, under a grant of several, and then the mandatory queue's
 * tranches ahead of the rest.
 */
static void
test_one_call_a_turn(smlm_unit_t *unit)
{
	const uint32_t units = TURN / UNIT_COST;
	smlm_sched_result_t r;
	stoppable_t h;

	stoppable_setup(&h, false);
	h.source_ready = 0;
	h.service.sources.ready_count = 0;
	r = stoppable_run(&h, 3 * units * UNIT_COST);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_GRANT);
	SMLM_CHECK_EQ(unit, h.units, 3 * units);
	SMLM_CHECK(unit, h.dispatches >= 3);
	SMLM_CHECK_EQ(unit, h.calls, h.dispatches);

	h.calls = 0;
	h.tranches = 2 * units;
	r = stoppable_run(&h, 2 * units * UNIT_COST);
	SMLM_CHECK_EQ(unit, r.spent.raw, 2 * units * UNIT_COST);
	SMLM_CHECK_EQ(unit, h.tranches, 0);
	SMLM_CHECK_EQ(unit, h.calls, 1);
}

/* What smlm_sched_init() and smlm_sched_wake() refuse. */
static void
test_refusals(smlm_unit_t *unit)
{
	uint32_t ready = 0, source_ready = 0;
	smlm_sched_app_t app = { .weight = 1,
	    .slots = { .count = 1, .ready = &ready } };
	smlm_sched_service_t svc = {
	    .sources = { .count = 1, .ready = &source_ready } };
	smlm_sched_config_t good = { .quantum = 128, .maxstep = 16 }, cfg;
	smlm_sched_t s;

	SMLM_CHECK(unit, smlm_sched_init(&s, &good, &app, 1, &svc));
	SMLM_CHECK(unit, !smlm_sched_wake(&s, 1, 0));
	SMLM_CHECK(unit, !smlm_sched_wake(&s, 0, 1));
	SMLM_CHECK(unit, smlm_sched_wake(&s, 0, 0));
	SMLM_CHECK(unit, !smlm_sched_wake_source(&s, 1));
	SMLM_CHECK(unit, smlm_sched_wake_source(&s, 0));
	SMLM_CHECK(unit, !smlm_sched_init(&s, &good, &app, 0, &svc));
	cfg = good;
	cfg.maxstep = 0;
	SMLM_CHECK(unit, !smlm_sched_init(&s, &cfg, &app, 1, &svc));
	cfg = good;
	cfg.quantum = 8;
	SMLM_CHECK(unit, !smlm_sched_init(&s, &cfg, &app, 1, &svc));
	cfg = good;
	cfg.quantum = UINT32_MAX / 4;
	SMLM_CHECK(unit, !smlm_sched_init(&s, &cfg, &app, 1, &svc));
	app.weight = SMLM_SCHED_WEIGHT_MAX + 1;
	SMLM_CHECK(unit, !smlm_sched_init(&s, &good, &app, 1, &svc));
	app.weight = 1;
	app.cap = 15;
	SMLM_CHECK(unit, !smlm_sched_init(&s, &good, &app, 1, &svc));
	/* "Time and overload": a service cap too is 0 or at least MAXSTEP. */
	app.cap = 0;
	svc.cap = 15;
	SMLM_CHECK(unit, !smlm_sched_init(&s, &good, &app, 1, &svc));
	/* A stale bit is cleared, so the count and the bits agree. */
	svc.cap = 0;
	ready = 1;
	source_ready = 1;
	SMLM_CHECK(unit, smlm_sched_init(&s, &good, &app, 1, &svc));
	SMLM_CHECK_EQ(unit, ready, 0);
	SMLM_CHECK_EQ(unit, app.slots.ready_count, 0);
	SMLM_CHECK_EQ(unit, source_ready, 0);
	SMLM_CHECK_EQ(unit, svc.sources.ready_count, 0);
}

/* A worker whose unit costs more than any turn's credit. */
static smlm_sched_answer_t
dear_call(void *ctx, smlm_sched_worker_t worker SMLM_UNUSED,
    smlm_fuel_t quantum)
{
	uint32_t *spent = ctx;

	if (quantum.raw < 10)
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
		    .cost = smlm_fuel(10) });
	*spent += 10;
	return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_WAITING,
	    .spent = smlm_fuel(10) });
}

static bool
dear_observe(void *ctx SMLM_UNUSED)
{
	return (false);
}

static uint32_t dear_polls;

/* The fourth poll stops the run. */
static bool
dear_poll(void *ctx SMLM_UNUSED)
{
	return (++dear_polls == 4);
}

/*
 * A worker that breaks its contract, with a cost above MAXSTEP and above the
 * credit of a whole turn, is handed no more than the credit, in either mode:
 * its turns end with nothing spent and the books as a round leaves them.
 */
static void
test_cost_above_every_credit(smlm_unit_t *unit)
{
	for (int mode = 0; mode < 2; mode++) {
		const smlm_sched_config_t cfg = { .quantum = 8, .maxstep = 4,
		    .single_step = mode == 1 };
		uint32_t ready, spent = 0;
		smlm_sched_app_t app = { .weight = 1,
		    .slots = { .count = 1, .ready = &ready } };
		smlm_sched_service_t service = { 0 };
		const smlm_sched_env_t env = { .ctx = &spent,
		    .call = dear_call, .observe = dear_observe,
		    .poll = dear_poll, .mandatory = no_mandatory };
		smlm_sched_result_t r;
		smlm_sched_t s;

		dear_polls = 0;
		SMLM_CHECK(unit, smlm_sched_init(&s, &cfg, &app, 1, &service));
		smlm_sched_wake(&s, 0, 0);
		r = smlm_sched_run(&s, &env, smlm_fuel(100));
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_STOP);
		SMLM_CHECK_EQ(unit, r.spent.raw, 0);
		SMLM_CHECK_EQ(unit, spent, 0);
		SMLM_CHECK_EQ(unit, app.deficit, 8);
	}
}

/*
 * A turn of 8 whose worker, slot 0, runs units of 4 and 2 and waits, which
 * leaves a remainder of 2; behind it slot 1, whose unit costs next_cost.  A
 * slot woken again has a unit of 2.  Every unit's answer is to wait but the
 * first.
 */
typedef struct {
	smlm_sched_t			sched;
	smlm_sched_app_t		app;
	smlm_sched_service_t		service;
	uint32_t			ready;
	uint32_t			next_cost;
	uint32_t			units;
	uint32_t			slots[4];	/* of the units */
	bool				stop;	/* once slot 0 has waited */
	uint32_t			ends;
	smlm_sched_decision_t		passed;	/* the last, if any */
	smlm_sched_decision_t		ended;
	smlm_sched_decision_t		dispatched;
} remainder_t;

static smlm_sched_answer_t
remainder_call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	remainder_t *m = ctx;
	uint32_t spent = 0, cost;

	for (;;) {
		cost = worker.index == 1 ? m->next_cost : m->units == 0 ? 4 : 2;
		if (cost > quantum.raw - spent)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_OUT_OF_FUEL,
			    .spent = smlm_fuel(spent),
			    .cost = smlm_fuel(cost) });
		spent += cost;
		m->slots[m->units++ % 4] = worker.index;
		if (m->units != 1)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_WAITING,
			    .spent = smlm_fuel(spent) });
	}
}

static bool
remainder_observe(void *ctx SMLM_UNUSED)
{
	return (false);
}

static bool
remainder_poll(void *ctx)
{
	const remainder_t *m = ctx;

	return (m->stop && m->units == 2);
}

static void
remainder_decided(void *ctx, const smlm_sched_decision_t *d)
{
	remainder_t *m = ctx;

	if (d->kind == SMLM_SCHED_DECIDED_PASS)
		m->passed = *d;
	if (d->kind == SMLM_SCHED_DECIDED_DISPATCH)
		m->dispatched = *d;
	if (d->kind == SMLM_SCHED_DECIDED_TURN_END) {
		m->ended = *d;
		m->ends++;
	}
}

static smlm_sched_result_t
remainder_run(remainder_t *m, uint32_t grant)
{
	const smlm_sched_env_t env = { .ctx = m, .call = remainder_call,
	    .observe = remainder_observe, .poll = remainder_poll,
	    .mandatory = no_mandatory, .decided = remainder_decided };

	return (smlm_sched_run(&m->sched, &env, smlm_fuel(grant)));
}

static void
remainder_setup(remainder_t *m, bool single_step, uint32_t next_cost)
{
	smlm_sched_config_t cfg = { .quantum = 8, .maxstep = 4,
	    .single_step = single_step };

	*m = (remainder_t){ .next_cost = next_cost };
	m->app = (smlm_sched_app_t){ .weight = 1,
	    .slots = { .count = 2, .ready = &m->ready } };
	if (!smlm_sched_init(&m->sched, &cfg, &m->app, 1, &m->service))
		abort();
	smlm_sched_wake(&m->sched, 0, 0);
	smlm_sched_wake(&m->sched, 0, 1);
}

/*
 * A remainder passes to the next ready worker only if its unit fits, and
 * else the turn ends with its first holder: before the poll, so it stands
 * whether a stop or a grant too short for the unit follows, and slot 0 woken
 * before the next run changes nothing of it.
 */
static void
test_remainder_fits_or_not(smlm_unit_t *unit)
{
	remainder_t m;
	smlm_sched_result_t r;

	for (int way = 0; way < 16; way++) {
		bool fits = (way & 1) != 0, stop = (way & 2) != 0;
		bool wake = (way & 4) != 0, single_step = (way & 8) != 0;
		uint32_t cost = fits ? 2 : 3;

		remainder_setup(&m, single_step, cost);
		m.stop = stop;
		r = remainder_run(&m, stop ? 100 : 7);
		SMLM_CHECK_EQ(unit, r.spent.raw, 6);
		SMLM_CHECK_EQ(unit, r.reason, stop ? SMLM_SCHED_RETURN_STOP :
		    SMLM_SCHED_RETURN_GRANT);
		SMLM_CHECK_EQ(unit, r.needed.raw, stop ? 0 : cost);
		SMLM_CHECK_EQ(unit, m.app.slots.cursor, 1);
		if (fits) {
			SMLM_CHECK_EQ(unit, m.passed.worker.index, 1);
			SMLM_CHECK_EQ(unit, m.ends, 0);
			SMLM_CHECK_EQ(unit, m.sched.phase, SMLM_SCHED_RUNNING);
			SMLM_CHECK_EQ(unit, m.sched.turn.worker.index, 1);
			SMLM_CHECK_EQ(unit, m.sched.turn.credit, 2);
		} else {
			SMLM_CHECK_EQ(unit, m.passed.kind, 0);
			SMLM_CHECK_EQ(unit, m.ends, 1);
			SMLM_CHECK_EQ(unit, m.ended.worker.index, 0);
			SMLM_CHECK_EQ(unit, m.ended.credit, 2);
			SMLM_CHECK_EQ(unit, m.ended.cause,
			    SMLM_SCHED_CAUSE_CREDIT);
			SMLM_CHECK_EQ(unit, m.sched.phase, SMLM_SCHED_NONE);
			SMLM_CHECK_EQ(unit, m.app.deficit, 2);
		}
		m.stop = false;
		m.dispatched = (smlm_sched_decision_t){ 0 };
		if (wake)
			smlm_sched_wake(&m.sched, 0, 0);
		r = remainder_run(&m, cost);
		SMLM_CHECK_EQ(unit, r.spent.raw, cost);
		SMLM_CHECK_EQ(unit, m.units, 3);
		SMLM_CHECK_EQ(unit, m.slots[2], 1);
		/* The unit that did not fit runs in a turn of its own. */
		SMLM_CHECK_EQ(unit, m.dispatched.credit, fits ? 0 : 8);
		r = remainder_run(&m, 100);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_SCHED_RETURN_IDLE);
		SMLM_CHECK_EQ(unit, r.spent.raw, wake ? 2 : 0);
	}
}

#ifdef SMLM_SCHED_COUNTED
smlm_sched_work_t smlm_sched_work;

/* What a run does at its edges. */
typedef struct {
	uint32_t	calls;
	uint32_t	observations;
	uint32_t	polls;
	uint32_t	askings;	/* of the mandatory queue */
} edges_t;

/* A worker that is never done, with units of 4. */
static smlm_sched_answer_t
busy_call(void *ctx, smlm_sched_worker_t worker SMLM_UNUSED,
    smlm_fuel_t quantum)
{
	((edges_t *)ctx)->calls++;
	return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
	    .spent = smlm_fuel(quantum.raw / 4 * 4), .cost = smlm_fuel(4) });
}

static bool
busy_observe(void *ctx)
{
	((edges_t *)ctx)->observations++;
	return (false);
}

static bool
busy_poll(void *ctx)
{
	((edges_t *)ctx)->polls++;
	return (false);
}

static bool
busy_mandatory(void *ctx)
{
	((edges_t *)ctx)->askings++;
	return (false);
}

/* The work of one run over turns of 32 of one app with one slot. */
static smlm_sched_work_t
busy_run(uint32_t weight, uint32_t turns, edges_t *edges)
{
	const smlm_sched_config_t cfg = { .quantum = 32, .maxstep = 4 };
	const smlm_sched_env_t env = { .ctx = edges, .call = busy_call,
	    .observe = busy_observe, .poll = busy_poll,
	    .mandatory = busy_mandatory };
	uint32_t ready;
	smlm_sched_app_t app = { .weight = weight,
	    .slots = { .count = 1, .ready = &ready } };
	smlm_sched_service_t service = { 0 };
	smlm_sched_t s;

	*edges = (edges_t){ 0 };
	if (!smlm_sched_init(&s, &cfg, &app, 1, &service))
		abort();
	smlm_sched_wake(&s, 0, 0);
	smlm_sched_work = (smlm_sched_work_t){ 0 };
	(void)smlm_sched_run(&s, &env, smlm_fuel(32 * turns));
	return (smlm_sched_work);
}

/*
 * The end of a turn with the next call, as the difference of two runs: in the
 * smallest case two decisions, the end and then all that leads to the call,
 * with one visit of the app to select it and one to give it the round's grant.
 * An app of weight 2 starts a round at every other end.
 */
static void
test_work_of_a_turns_end(smlm_unit_t *unit)
{
	edges_t few_edges, more_edges;
	smlm_sched_work_t few, more;

	for (uint32_t weight = 1; weight <= 2; weight++) {
		few = busy_run(weight, 10, &few_edges);
		more = busy_run(weight, 12, &more_edges);
		SMLM_CHECK_EQ(unit, more.decisions - few.decisions, 2 * 2);
		SMLM_CHECK_EQ(unit, more.selections - few.selections, 2);
		SMLM_CHECK_EQ(unit, more.visits - few.visits, 2);
		SMLM_CHECK_EQ(unit, more.grants - few.grants, 2 / weight);
		SMLM_CHECK_EQ(unit, more.probes - few.probes, 2);
		SMLM_CHECK_EQ(unit, more_edges.calls - few_edges.calls, 2);
		SMLM_CHECK_EQ(unit, more_edges.observations -
		    few_edges.observations, 2);
		SMLM_CHECK_EQ(unit, more_edges.polls - few_edges.polls, 2);
		SMLM_CHECK_EQ(unit, more_edges.askings - few_edges.askings,
		    2 * 2);
	}
}
#endif

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_spec_examples),
	SMLM_UNIT_CASE(test_busy_app_cannot_starve),
	SMLM_UNIT_CASE(test_cutoff_resumes_turn),
	SMLM_UNIT_CASE(test_grant_dispatches_nothing),
	SMLM_UNIT_CASE(test_grant_then_wakeup),
	SMLM_UNIT_CASE(test_grant_then_period),
	SMLM_UNIT_CASE(test_stop_before_dispatch),
	SMLM_UNIT_CASE(test_stop_before_grant_or_idle),
	SMLM_UNIT_CASE(test_stopped_worker),
	SMLM_UNIT_CASE(test_one_call_a_turn),
	SMLM_UNIT_CASE(test_cost_above_every_credit),
	SMLM_UNIT_CASE(test_remainder_fits_or_not),
#ifdef SMLM_SCHED_COUNTED
	SMLM_UNIT_CASE(test_work_of_a_turns_end),
#endif
	SMLM_UNIT_CASE(test_refusals),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
