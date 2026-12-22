/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scheduler model's exported traces replayed against the scheduler.
 * The trace's environment actions drive the scheduler: the
 * grant of each Enter, the clock's ticks, a stop request or the alarm, and
 * the units each worker commits, read from the trace's Step, Release and
 * mandatory lines and its pend lists.  Every step the scheduler takes is
 * paired with the trace's next engine action, in order:
 *
 *   END        TurnEnd, YieldEnd (Obs exactly where the scheduler observes)
 *   PASS       Pass
 *   POLL       NoSettle or Settle if the pass starts with one, then Poll,
 *              or ReturnSTOP where the poll finds the stop flag
 *   ROUND      with the DISPATCH and HAND_OUT after it, RoundDispatch
 *   DISPATCH   with the HAND_OUT after it, Dispatch
 *   HAND_OUT   HandOut, then the units and the Draws of its call up to
 *              EndCall or a yield, or up to Stopped and the ReturnSTOP that
 *              must follow it
 *   IDLE       ReturnIDLE
 *   GRANT      ReturnGRANT
 *   ASK        no action: the model reads the cost it prices
 *
 * Anything else is a departure, which the test names by the trace line and
 * the step taken instead.  The mandatory queue's work is the engine's
 * (scopes, halts): the replay wakes it where the trace's next selection
 * hands out to it, at the observation or unit before.
 */

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include "scheduler.h"
#include "smlm_sched_traces.h"
#include "unit.h"

/* Laps of a loop trace's loop a replay takes before it stops. */
#define LAPS		3u
/* Runs a replay takes at most: no trace here has more. */
#define RUNS_MAX	64u

typedef struct {
	const smlm_trace_t	*t;
	smlm_sched_t		 sched;
	smlm_sched_app_t	 apps[SMLM_TRACE_WORKERS];
	smlm_sched_service_t	 service;
	uint32_t		 ready[SMLM_TRACE_WORKERS + 1];
	size_t			 at;		/* the next line */
	uint32_t		 laps;		/* loops taken */
	bool			 ended;		/* the trace has no more lines */
	uint32_t		 pend[SMLM_TRACE_WORKERS];
	uint32_t		 lag;		/* ticks since the observation */
	uint32_t		 phase;		/* ticks to the boundary */
	uint64_t		 period;
	bool			 stop;
	bool			 poll_answer;
	bool			 call_stopped;	/* the run must return */
	const smlm_trace_line_t	*obs;		/* the observation due */
	const smlm_trace_line_t	*dispatch;	/* awaiting its HAND_OUT */
	bool			 round;		/* a ROUND awaiting DISPATCH */
	const smlm_trace_line_t	*ret;		/* the return matched */
	uint32_t		 spent;		/* in this run */
	bool			 departed;
	uint32_t		 depart_line;
	uint32_t		 depart_w;	/* the step's worker, or 0 */
	char			 why[160];
} replay_t;

static const char *const step_names[] = {
	[SMLM_SCHED_DISPATCH] = "DISPATCH", [SMLM_SCHED_ROUND] = "ROUND",
	[SMLM_SCHED_IDLE] = "IDLE", [SMLM_SCHED_ASK] = "ASK",
	[SMLM_SCHED_HAND_OUT] = "HAND_OUT", [SMLM_SCHED_GRANT] = "GRANT",
	[SMLM_SCHED_END] = "END", [SMLM_SCHED_PASS] = "PASS",
	[SMLM_SCHED_POLL] = "POLL",
};

/* The model's worker of a scheduler's worker (smlm_trace_line_t). */
static uint32_t
model_worker(const replay_t *r, smlm_sched_worker_t w)
{
	uint32_t n = 0;

	switch (w.kind) {
	case SMLM_SCHED_MANDATORY:
		return (0);
	case SMLM_SCHED_SOURCE:
		return (r->t->procs + w.index + 1);
	case SMLM_SCHED_SLOT:
		break;
	}
	for (uint32_t p = 1; p <= r->t->procs; p++)
		if (r->t->owner[p - 1] == w.app + 1 && n++ == w.index)
			return (p);
	return (UINT32_MAX);
}

/* Wakes the model's worker w (1 to procs + sources). */
static void
wake(replay_t *r, uint32_t w)
{
	uint32_t slot = 0, app;

	if (w > r->t->procs) {
		smlm_sched_wake_source(&r->sched, w - r->t->procs - 1);
		return;
	}
	app = r->t->owner[w - 1] - 1;
	for (uint32_t p = 1; p < w; p++)
		if (r->t->owner[p - 1] == app + 1)
			slot++;
	smlm_sched_wake(&r->sched, app, slot);
}

[[gnu::format(printf, 3, 4)]] static void
depart(replay_t *r, uint32_t w, const char *fmt, ...)
{
	va_list ap;
	const smlm_trace_line_t *l;

	if (r->departed)
		return;
	r->departed = true;
	l = r->ended || r->at >= r->t->line_count ? NULL : &r->t->lines[r->at];
	r->depart_line = l == NULL ? 0 : l->number;
	r->depart_w = w;
	va_start(ap, fmt);
	vsnprintf(r->why, sizeof(r->why), fmt, ap);
	va_end(ap);
}

/* The next line, NULL once the trace has none; a loop goes round. */
static const smlm_trace_line_t *
peek(replay_t *r)
{
	if (r->ended)
		return (NULL);
	if (r->at == r->t->line_count) {
		if (r->t->loop_to < 0) {
			r->ended = true;
			return (NULL);
		}
		r->at = (size_t)r->t->loop_to;
		r->laps++;
	}
	return (&r->t->lines[r->at]);
}

/*
 * The pending units after a line: a worker that becomes ready is woken, as
 * the engine or the host would; only the called worker stops being ready,
 * by its own answer.
 */
static void
take_pend(replay_t *r, const smlm_trace_line_t *l, uint32_t called)
{
	uint32_t workers = r->t->procs + r->t->sources;

	if (!l->has_pend)
		return;
	for (uint32_t i = 0; i < workers; i++) {
		if (r->pend[i] == 0 && l->pend[i] != 0)
			wake(r, i + 1);
		else if (r->pend[i] != 0 && l->pend[i] == 0 && i + 1 != called)
			depart(r, 0, "worker %u stops being ready unasked",
			    i + 1);
		r->pend[i] = l->pend[i];
	}
}

/* What an action is to the replay. */
typedef enum {
	ACT_ENV = 1,		/* the environment's, applied as it comes */
	ACT_UNIT,		/* a unit of a slot or a source */
	ACT_MANDATORY,		/* a tranche of the mandatory queue */
	ACT_SELECT,		/* a selection's outcome */
	ACT_ENGINE,		/* another engine action */
	ACT_UNSUPPORTED,	/* the engine's, outside the scheduler */
} act_class_t;

static act_class_t
classify(smlm_trace_act_t act)
{
	switch (act) {
	case SMLM_TRACE_ENTER:
	case SMLM_TRACE_TICK:
	case SMLM_TRACE_PUBLISH:
	case SMLM_TRACE_REQUEST_STOP:
	case SMLM_TRACE_ALARM_FIRE:
	case SMLM_TRACE_CHANGE:
		return (ACT_ENV);
	case SMLM_TRACE_STEP:
	case SMLM_TRACE_CLEANUP:
	case SMLM_TRACE_CLEAR:
	case SMLM_TRACE_TRANCHE:
	case SMLM_TRACE_RELEASE:
		return (ACT_UNIT);
	case SMLM_TRACE_EXPIRE:
	case SMLM_TRACE_END_HALTED:
	case SMLM_TRACE_REMOVE_MARK:
		return (ACT_MANDATORY);
	case SMLM_TRACE_DISPATCH:
	case SMLM_TRACE_ROUND_DISPATCH:
	case SMLM_TRACE_HAND_OUT:
	case SMLM_TRACE_RETURN_STOP:
	case SMLM_TRACE_RETURN_IDLE:
	case SMLM_TRACE_RETURN_GRANT:
		return (ACT_SELECT);
	case SMLM_TRACE_NO_SETTLE:
	case SMLM_TRACE_SETTLE:
	case SMLM_TRACE_PASS:
	case SMLM_TRACE_TURN_END:
	case SMLM_TRACE_TURN_END_OBS:
	case SMLM_TRACE_YIELD_END:
	case SMLM_TRACE_YIELD_END_OBS:
	case SMLM_TRACE_POLL:
	case SMLM_TRACE_DRAW:
	case SMLM_TRACE_STOPPED:
	case SMLM_TRACE_END_CALL:
		return (ACT_ENGINE);
	case SMLM_TRACE_INIT:			/* only the first line */
	case SMLM_TRACE_RETURN_DEADLINE:	/* run deadlines */
	case SMLM_TRACE_STOP_APP:		/* halts */
		break;
	}
	return (ACT_UNSUPPORTED);
}

/*
 * Whether the trace's next selection hands out to the mandatory queue: its
 * work is the engine's, so the replay reads it from there.
 */
static bool
mandatory_ahead(const replay_t *r)
{
	for (size_t i = r->at; i < r->t->line_count; i++) {
		const smlm_trace_line_t *l = &r->t->lines[i];

		if (classify(l->act) == ACT_SELECT)
			return (l->act == SMLM_TRACE_HAND_OUT && l->w == 0);
	}
	return (false);
}

static bool
mandatory(void *ctx)
{
	return (mandatory_ahead(ctx));
}

/* The cost of the mandatory queue's next tranche in the trace. */
static uint32_t
mandatory_cost(const replay_t *r)
{
	for (size_t i = r->at; i < r->t->line_count; i++)
		if (classify(r->t->lines[i].act) == ACT_MANDATORY)
			return (r->t->lines[i].cost);
	return (r->t->maxstep);
}

/*
 * Applies the environment's actions up to the next engine action and
 * returns it, NULL at the end.  Enter is the driver's; an action the
 * scheduler has no part in is unsupported, never skipped.
 */
static const smlm_trace_line_t *
engine_line(replay_t *r)
{
	const smlm_trace_line_t *l;
	act_class_t c;

	while ((l = peek(r)) != NULL) {
		c = classify(l->act);
		if (c == ACT_UNSUPPORTED) {
			depart(r, 0, "%s is unsupported",
			    smlm_trace_act_names[l->act]);
			return (NULL);
		}
		if (c != ACT_ENV || l->act == SMLM_TRACE_ENTER)
			return (l);
		/* A publication is admitted, if at all, by an observation. */
		if (l->act == SMLM_TRACE_TICK)
			r->lag++;
		else if (l->act == SMLM_TRACE_REQUEST_STOP ||
		    l->act == SMLM_TRACE_ALARM_FIRE)
			r->stop = true;
		else if (l->act == SMLM_TRACE_CHANGE)
			take_pend(r, l, 0);
		r->at++;
	}
	return (NULL);
}

/*
 * A worker's own poll where the trace has one, l a Draw or a Stopped, in a call
 * of worker w with left fuel left and window of it before a poll is due: made
 * for a unit that the call can pay and the window cannot, at the run's fuel,
 * and finding the flag as the trace has it.
 */
static bool
draw_matches(const replay_t *r, const smlm_trace_line_t *l, uint32_t w,
    uint32_t left, uint32_t window)
{
	uint32_t cost = w == 0 ? mandatory_cost(r) : r->pend[w - 1];

	return (l->w == w && l->spent == r->spent && cost > window &&
	    cost <= left && r->stop == (l->act == SMLM_TRACE_STOPPED));
}

/*
 * The end of a call that its worker's own poll stopped: the run returns STOP
 * with nothing between.  Whatever else the scheduler does first departs, the
 * return having been taken here.
 */
static smlm_sched_answer_t
stopped(replay_t *r, uint32_t w, uint32_t spent)
{
	const smlm_trace_line_t *l;

	r->at++;
	l = engine_line(r);
	if (l != NULL && l->act == SMLM_TRACE_RETURN_STOP) {
		r->ret = l;
		r->at++;
	} else {
		depart(r, w, "was stopped in a call and does not return");
	}
	r->call_stopped = true;
	return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_STOPPED,
	    .spent = smlm_fuel(spent) });
}

/* What a call of left fuel may spend before a poll of its own. */
static uint32_t
window_of(const replay_t *r, uint32_t left)
{
	return (left < r->t->poll ? left : r->t->poll);
}

/*
 * A worker's call: the trace's units of that worker while they come, each
 * within the quantum and the window, with the worker's own polls where the
 * trace has them, then the answer the call's end gives.  Once the replay has
 * ended or departed a call commits nothing.
 */
static smlm_sched_answer_t
call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	replay_t *r = ctx;
	uint32_t w = model_worker(r, worker), q = quantum.raw, spent = 0;
	uint32_t window = window_of(r, q);
	bool mand = worker.kind == SMLM_SCHED_MANDATORY;
	smlm_trace_effect_t last = SMLM_TRACE_NONE;
	const smlm_trace_line_t *l;

	if (q == 0 || r->departed || r->ended) {
		uint32_t cost = mand ? mandatory_cost(r) : r->pend[w - 1];

		if (q != 0)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_WAITING });
		if (cost == 0) {
			depart(r, w, "asked worker %u, which is not ready", w);
			cost = r->t->maxstep;
		}
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
		    .cost = smlm_fuel(cost) });
	}
	while ((l = engine_line(r)) != NULL && (classify(l->act) == ACT_UNIT ||
	    classify(l->act) == ACT_MANDATORY ||
	    l->act == SMLM_TRACE_DRAW || l->act == SMLM_TRACE_STOPPED)) {
		if (l->act == SMLM_TRACE_DRAW || l->act == SMLM_TRACE_STOPPED) {
			if (!draw_matches(r, l, w, q - spent, window)) {
				depart(r, w, "worker %u polls at another place",
				    w);
				break;
			}
			if (l->act == SMLM_TRACE_STOPPED)
				return (stopped(r, w, spent));
			window = window_of(r, q - spent);
			r->at++;
			continue;
		}
		if ((classify(l->act) == ACT_MANDATORY) != mand || (!mand && l->w != w)) {
			depart(r, w, "called worker %u", w);
			break;
		}
		if (l->cost > q - spent) {
			depart(r, w, "handed worker %u %u fuel", w, q);
			break;
		}
		if (l->cost > window) {
			depart(r, w, "worker %u spends past its window", w);
			break;
		}
		window -= l->cost;
		spent += l->cost;
		r->spent += l->cost;
		last = l->effect;
		r->at++;
		take_pend(r, l, w);
		if (last == SMLM_TRACE_YIELD)
			return ((smlm_sched_answer_t){
			    .kind = SMLM_SCHED_YIELDED,
			    .spent = smlm_fuel(spent) });
	}
	if (l != NULL && l->act == SMLM_TRACE_END_CALL)
		r->at++;
	else if (l != NULL && !r->departed)
		depart(r, w, "the call of worker %u goes on", w);
	if (mand ? !mandatory_ahead(r) :
	    r->pend[w - 1] == 0)
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_WAITING,
		    .spent = smlm_fuel(spent) });
	if (!mand && last == SMLM_TRACE_END)
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_ENDED,
		    .spent = smlm_fuel(spent) });
	return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
	    .spent = smlm_fuel(spent),
	    .cost = smlm_fuel(mand ? mandatory_cost(r) : r->pend[w - 1]) });
}

/*
 * An observation: due exactly at an Enter and at a turn end the trace
 * marks Obs.  A boundary is crossed once the ticks since the last one
 * reach its phase.
 */
static uint64_t
observe(void *ctx)
{
	replay_t *r = ctx;

	if (r->obs == NULL) {
		/* Past the trace's end the scheduler is not checked. */
		if (!r->ended)
			depart(r, 0, "observes where the trace does not");
		return (r->period);
	}
	if (r->lag >= r->phase)
		r->period++;
	r->lag = 0;
	r->phase = r->obs->phase;
	take_pend(r, r->obs, 0);
	r->obs = NULL;
	return (r->period);
}

static bool
poll(void *ctx)
{
	replay_t *r = ctx;

	return (r->poll_answer || r->departed || r->ended);
}

static bool
is_turn_end(smlm_trace_act_t act)
{
	return (act == SMLM_TRACE_TURN_END || act == SMLM_TRACE_TURN_END_OBS ||
	    act == SMLM_TRACE_YIELD_END || act == SMLM_TRACE_YIELD_END_OBS);
}

/* The turn's kind, owner and remainder against an end's or a dispatch's. */
static bool
turn_matches(const replay_t *r, const smlm_trace_line_t *l)
{
	const smlm_sched_turn_t *t = &r->sched.turn;
	bool svc = t->worker.kind == SMLM_SCHED_SOURCE;

	return (l->svc == svc && l->own == (svc ? 0 : t->worker.app + 1));
}

static void
poll_step(replay_t *r, const smlm_trace_line_t *l)
{
	const smlm_sched_t *s = &r->sched;
	bool none = s->phase == SMLM_SCHED_NONE || mandatory_ahead(r);

	if (l != NULL && (l->act == SMLM_TRACE_NO_SETTLE ||
	    l->act == SMLM_TRACE_SETTLE)) {
		if ((l->act == SMLM_TRACE_NO_SETTLE) != none) {
			depart(r, 0, "settles the turn as the trace does not");
			return;
		}
		r->at++;
		l = engine_line(r);
	}
	if (l != NULL && l->act == SMLM_TRACE_POLL && !r->stop &&
	    l->spent == r->spent) {
		r->at++;
		return;
	}
	if (l != NULL && l->act == SMLM_TRACE_RETURN_STOP && r->stop) {
		r->poll_answer = true;
		r->ret = l;
		r->at++;
		return;
	}
	depart(r, 0, "took POLL");
}

/*
 * The trace callback: each step against the trace's next engine action,
 * before the loop applies it.
 */
static void
trace(void *ctx, const smlm_sched_t *s, smlm_sched_step_t step)
{
	replay_t *r = ctx;
	const smlm_trace_line_t *l;
	uint32_t w = step.kind == SMLM_SCHED_DISPATCH ||
	    step.kind == SMLM_SCHED_HAND_OUT || step.kind == SMLM_SCHED_PASS ?
	    model_worker(r, step.worker) : 0;
	bool ok = false;

	if (r->call_stopped && !r->departed)
		depart(r, w, "took %s after a stop in a call",
		    step_names[step.kind]);
	if (r->departed || r->ended || step.kind == SMLM_SCHED_ASK)
		return;
	l = engine_line(r);
	if (r->departed || l == NULL)
		return;
	if ((r->round && step.kind != SMLM_SCHED_DISPATCH) ||
	    (r->dispatch != NULL && step.kind != SMLM_SCHED_HAND_OUT)) {
		depart(r, w, "took %s", step_names[step.kind]);
		return;
	}
	switch (step.kind) {
	case SMLM_SCHED_POLL:
		poll_step(r, l);
		return;
	case SMLM_SCHED_END:
		ok = is_turn_end(l->act) && turn_matches(r, l) &&
		    l->back == s->turn.credit &&
		    (s->phase == SMLM_SCHED_OVER) ==
		    (l->act == SMLM_TRACE_YIELD_END ||
		    l->act == SMLM_TRACE_YIELD_END_OBS) &&
		    s->unobserved == (l->act == SMLM_TRACE_TURN_END_OBS ||
		    l->act == SMLM_TRACE_YIELD_END_OBS);
		if (ok && s->unobserved)
			r->obs = l;
		else if (ok)
			take_pend(r, l, 0);
		break;
	case SMLM_SCHED_PASS:
		ok = l->act == SMLM_TRACE_PASS && l->w == w;
		break;
	case SMLM_SCHED_ROUND:
		ok = l->act == SMLM_TRACE_ROUND_DISPATCH;
		r->round = ok;
		if (ok)
			return;
		break;
	case SMLM_SCHED_DISPATCH:
		ok = l->act == (r->round ? SMLM_TRACE_ROUND_DISPATCH :
		    SMLM_TRACE_DISPATCH) && l->w == w &&
		    l->svc == (step.worker.kind == SMLM_SCHED_SOURCE) &&
		    l->own == (l->svc ? 0 : step.worker.app + 1);
		r->round = false;
		if (!ok)
			break;
		/* The line is taken with the hand-out that follows. */
		r->dispatch = l;
		return;
	case SMLM_SCHED_HAND_OUT:
		if (r->dispatch != NULL) {
			r->dispatch = NULL;
			ok = l->quantum == step.fuel &&
			    l->credit == s->turn.credit && turn_matches(r, l);
			break;
		}
		ok = l->act == SMLM_TRACE_HAND_OUT && l->w == w &&
		    l->quantum == step.fuel;
		break;
	case SMLM_SCHED_IDLE:
		ok = l->act == SMLM_TRACE_RETURN_IDLE;
		r->ret = l;
		break;
	case SMLM_SCHED_GRANT:
		ok = l->act == SMLM_TRACE_RETURN_GRANT && l->need == step.fuel;
		r->ret = l;
		break;
	case SMLM_SCHED_ASK:
		return;
	}
	if (!ok) {
		depart(r, w, "took %s", step_names[step.kind]);
		return;
	}
	r->at++;
}

static void
setup(replay_t *r, const smlm_trace_t *t)
{
	const smlm_trace_line_t *init = &t->lines[0];
	smlm_sched_config_t cfg = { .quantum = t->q, .maxstep = t->maxstep,
	    .single_step = t->single_step };

	memset(r, 0, sizeof(*r));
	r->t = t;
	for (uint32_t a = 0; a < t->apps; a++) {
		uint32_t slots = 0;

		for (uint32_t p = 0; p < t->procs; p++)
			if (t->owner[p] == a + 1)
				slots++;
		r->apps[a] = (smlm_sched_app_t){ .weight = t->weight[a],
		    .cap = t->cap[a],
		    .slots = { .count = slots, .ready = &r->ready[a] } };
	}
	r->service = (smlm_sched_service_t){ .cap = t->svccap,
	    .sources = { .count = t->sources,
	    .ready = &r->ready[SMLM_TRACE_WORKERS] } };
	if (!smlm_sched_init(&r->sched, &cfg, r->apps, t->apps, &r->service))
		depart(r, 0, "a configuration the scheduler refuses");
	r->phase = t->period;
	take_pend(r, init, 0);
	r->at = 1;
}

/*
 * Replays t until its end, a departure, LAPS laps of its loop or
 * RUNS_MAX runs, whichever comes first.
 */
static void
replay(replay_t *r, const smlm_trace_t *t)
{
	const smlm_sched_env_t env = { .ctx = r, .call = call,
	    .observe = observe, .poll = poll, .mandatory = mandatory,
	    .step = trace };
	const smlm_trace_line_t *l;
	smlm_sched_result_t res;
	static const smlm_trace_act_t reasons[] = {
		[SMLM_SCHED_RETURN_STOP] = SMLM_TRACE_RETURN_STOP,
		[SMLM_SCHED_RETURN_IDLE] = SMLM_TRACE_RETURN_IDLE,
		[SMLM_SCHED_RETURN_GRANT] = SMLM_TRACE_RETURN_GRANT,
	};

	setup(r, t);
	for (uint32_t run = 0; run < RUNS_MAX && !r->departed; run++) {
		l = engine_line(r);
		if (l == NULL || r->laps >= LAPS)
			return;
		if (l->act != SMLM_TRACE_ENTER) {
			depart(r, 0, "the trace goes on after a return");
			return;
		}
		r->at++;
		r->obs = l;
		r->spent = 0;
		r->ret = NULL;
		r->poll_answer = false;
		r->call_stopped = false;
		res = smlm_sched_run(&r->sched, &env, smlm_fuel(l->grant));
		if (r->departed || r->ended)
			return;
		if (r->ret == NULL || reasons[res.reason] != r->ret->act ||
		    res.spent.raw != r->ret->spent ||
		    res.needed.raw != r->ret->need) {
			depart(r, 0, "returned %d having spent %u",
			    (int)res.reason, (unsigned)res.spent.raw);
			return;
		}
		/* Every return consumes the request. */
		r->stop = false;
	}
}

static void
fail(smlm_unit_t *unit, const replay_t *r, const char *what)
{
	char msg[256];

	snprintf(msg, sizeof(msg), "%s: line %u: %s, %s", r->t->name,
	    r->depart_line, what, r->why);
	smlm_unit_fail(unit, __FILE__, __LINE__, msg);
}

/* The last Poll or Draw of t: a fault trace fails after it. */
static uint32_t
last_poll(const smlm_trace_t *t)
{
	uint32_t n = 0;

	for (size_t i = 0; i < t->line_count; i++)
		if (t->lines[i].act == SMLM_TRACE_POLL ||
		    t->lines[i].act == SMLM_TRACE_DRAW)
			n = t->lines[i].number;
	return (n);
}

/* Whether a unit of the model's worker w is in t. */
static bool
stepped(const smlm_trace_t *t, uint32_t w)
{
	for (size_t i = 0; i < t->line_count; i++)
		if (classify(t->lines[i].act) == ACT_UNIT &&
		    t->lines[i].w == w)
			return (true);
	return (false);
}

/*
 * Each trace by its kind: a scenario is followed to its end and an owes
 * trace round its loop; a fault trace departs in the pass its invariant
 * fails in; a loop trace departs, by a dispatch or hand-out to a worker the
 * trace never steps, before LAPS laps.
 */
static void
test_replay(smlm_unit_t *unit)
{
	replay_t *r = smlm_unit_alloc(sizeof(*r));

	for (size_t i = 0; i < sizeof(smlm_traces) / sizeof(smlm_traces[0]);
	    i++) {
		const smlm_trace_t *t = &smlm_traces[i];

		replay(r, t);
		switch (t->kind) {
		case SMLM_TRACE_KIND_SCENARIO:
		case SMLM_TRACE_KIND_OWES:
			if (r->departed)
				fail(unit, r, "departs");
			else if (!r->ended && r->laps < LAPS)
				fail(unit, r, "stops short");
			break;
		case SMLM_TRACE_KIND_FAULT:
			if (!r->departed || r->depart_line < last_poll(t))
				fail(unit, r, "does not depart at the fault");
			break;
		case SMLM_TRACE_KIND_LOOP:
			if (!r->departed || r->depart_w == 0 ||
			    stepped(t, r->depart_w))
				fail(unit, r, "follows the loop");
			break;
		}
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_replay),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
