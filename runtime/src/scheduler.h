/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scheduler: weighted deficit round robin over apps with
 * optional period caps, one turn at a time handed to one process slot of
 * the app; service turns, lent from the service allowance, that alternate
 * with app turns; and the mandatory queue ahead of everything.
 *
 * The decisions are pure: after each answer of a worker and each observation
 * one function reads the state and names everything up to the next, and
 * smlm_sched_run() is the thin loop that applies it, calling the workers, the
 * observation and the poll through the environment it is given.  spec/sched
 * states the app rules as a model; the scheduler test checks that every state
 * the loop passes through is a state of that model.  The scheduler model
 * (spec/tla/Sched.tla) states the service rules as well.
 *
 * Fuel exists only in the grant of a run.  A turn's credit, an app's
 * deficit and allowance and the service allowance are limits on spending:
 * the credit is lent at dispatch, before any unit runs, and what the turn
 * leaves unspent returns when it ends.  A worker is handed all that it may
 * spend, the smaller of the credit and what is left of the grant, and commits
 * a unit only if its whole cost fits what it was handed, so no book is ever
 * overdrawn.  The mandatory queue holds no turn: it is handed what is left of
 * the grant, and its tranches touch no book.
 *
 * The run polls for a stop before each call that hands out fuel, and a worker
 * polls inside its call before it spends more than POLL past the last poll,
 * so a request is found within POLL of fuel however much a call is handed.
 *
 * Three kinds of worker: a process slot, a service source and the mandatory
 * queue.  What a unit does, which account it names, the scopes, deadlines and
 * the engine's clock are the engine's; the scheduler sees only whether a
 * worker is ready and what its calls answer.  A slot or a source becomes ready
 * by a wake function, which the host calls between runs and the engine calls
 * from a unit or an observation that makes work pending; it stops being ready
 * by its own answer, and a source also when another worker's unit takes the
 * last of its work.  The mandatory queue is the engine's, and the scheduler
 * keeps no copy of whether it has work: each decision asks the environment, so
 * no path that makes mandatory work can leave it unseen.
 */

#ifndef SMLM_SCHEDULER_H
#define SMLM_SCHEDULER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "units.h"

typedef struct smlm_sched smlm_sched_t;
typedef struct smlm_sched_answer smlm_sched_answer_t;
typedef struct smlm_sched_app smlm_sched_app_t;
typedef struct smlm_sched_config smlm_sched_config_t;
typedef struct smlm_sched_env smlm_sched_env_t;
typedef struct smlm_sched_result smlm_sched_result_t;
typedef struct smlm_sched_rotation smlm_sched_rotation_t;
typedef struct smlm_sched_run smlm_sched_run_t;
typedef struct smlm_sched_service smlm_sched_service_t;
typedef struct smlm_sched_step smlm_sched_step_t;
typedef struct smlm_sched_turn smlm_sched_turn_t;
typedef struct smlm_sched_worker smlm_sched_worker_t;

/* The largest weight of an app. */
#define SMLM_SCHED_WEIGHT_MAX	8u

/* The constants of a cost profile and the mode. */
struct smlm_sched_config {
	uint32_t	quantum;	/* Q, a turn's base quantum */
	uint32_t	maxstep;	/* the largest cost of a unit */
	bool		single_step;	/* each hand-out is one unit's cost */
	bool		turns_in_place;	/* a call goes on into its worker's
					    next turn (smlm_sched_next_turn) */
};

/*
 * A rotation: a cursor over a fixed order of workers, with a bit for each
 * worker that has a pending unit, in smlm_sched_ready_words(count) words at
 * ready.  smlm_sched_init() takes the count and ready that the host passes,
 * and smlm_sched_give_slots() sets those of an app that began with none; both
 * clear the rest.  ready_count is the number of bits set: after that the wake
 * functions, smlm_sched_rest_source() and the worker's waiting answer are its
 * only writers.
 */
struct smlm_sched_rotation {
	uint32_t	 count;		/* workers */
	uint32_t	 cursor;	/* next worker at or after; below
					   count unless that is 0 */
	uint32_t	 ready_count;	/* workers with a pending unit */
	uint32_t	*ready;		/* a bit per worker */
};

/* The words that hold a ready bit for each of count workers. */
static inline uint32_t
smlm_sched_ready_words(uint32_t count)
{
	return (count / 32 + (count % 32 != 0));
}

/*
 * An app's books and the rotation over its process slots.  The host passes
 * weight, cap and the rotation's count and ready, a count of 0 for an app
 * whose slots come later (smlm_sched_give_slots).
 */
struct smlm_sched_app {
	uint32_t		weight;		/* 1 to SMLM_SCHED_WEIGHT_MAX */
	uint32_t		cap;		/* fuel per period; 0 is no cap */
	uint32_t		deficit;	/* from rounds; lent to turns */
	uint32_t		allowance;	/* from periods; if capped */
	smlm_sched_rotation_t	slots;		/* over the process slots */
};

/*
 * The service sources and their allowance: a closed set fixed at
 * initialization, one per port queue in
 * queue order, then the engine's own.  The host passes cap and the
 * rotation's count, 0 for none, and ready.
 */
struct smlm_sched_service {
	uint32_t		cap;		/* fuel per period; 0 is no cap */
	uint32_t		allowance;	/* from periods; if capped */
	smlm_sched_rotation_t	sources;	/* over the sources */
};

/*
 * A worker: a process slot of an
 * app, a service source, or the mandatory queue.  app is a slot's only;
 * index is the slot or the source, 0 for the mandatory queue.
 */
typedef enum smlm_sched_worker_kind {
	SMLM_SCHED_SLOT = 1,
	SMLM_SCHED_SOURCE,
	SMLM_SCHED_MANDATORY,
} smlm_sched_worker_kind_t;

struct smlm_sched_worker {
	smlm_sched_worker_kind_t kind;
	uint32_t		 app;
	uint32_t		 index;
};

/* Where the turn is. */
typedef enum smlm_sched_phase {
	SMLM_SCHED_NONE = 0,	/* no turn: the next step prices or
				   dispatches one */
	SMLM_SCHED_RUNNING,	/* a turn in flight, or saved across a return */
	SMLM_SCHED_OVER,	/* its worker yielded: the next step ends it */
} smlm_sched_phase_t;

/*
 * A turn goes to a process slot (an app's turn) or to a source (a service
 * turn); its worker says which.
 */
struct smlm_sched_turn {
	smlm_sched_worker_t	worker;
	uint32_t		credit;		/* what the turn may still spend */
	bool			old;		/* of an earlier period */
};

struct smlm_sched {
	smlm_sched_config_t	 config;
	smlm_sched_app_t	*apps;
	uint32_t		 app_count;
	smlm_sched_service_t	*service;
	uint32_t		 ring;		/* cursor over the apps */
	uint32_t		 round_first;	/* where the last round began */
	uint32_t		 ready_count;	/* of all the rotations */
	bool			 unobserved;	/* a unit since observing */
	/*
	 * The kind of the last turn that committed a unit, SMLM_SCHED_SLOT
	 * for an app's turn or SMLM_SCHED_SOURCE for a service turn; an
	 * app's before the first.
	 */
	smlm_sched_worker_kind_t last_kind;
	smlm_sched_phase_t	 phase;
	smlm_sched_turn_t	 turn;		/* unless phase is NONE */
	/*
	 * The cost of cost_of's next unit, if cost_known, as the call just
	 * before answered it; it holds for that worker only.
	 */
	smlm_sched_worker_t	 cost_of;
	uint32_t		 cost;
	bool			 cost_known;
	smlm_sched_run_t	*run;		/* in progress; NULL between */
};

/*
 * A worker's answer to a call.  A
 * slot answers any of the five; a source never ends, and the mandatory
 * queue answers SMLM_SCHED_OUT_OF_FUEL while it has work and
 * SMLM_SCHED_WAITING once it has none.  Any worker answers
 * SMLM_SCHED_STOPPED when a poll inside its call found the stop flag set,
 * at the boundary after its last committed unit.
 */
typedef enum smlm_sched_answer_kind {
	SMLM_SCHED_OUT_OF_FUEL = 1,	/* the pending unit costs cost */
	SMLM_SCHED_YIELDED,		/* the turn ends */
	SMLM_SCHED_WAITING,		/* the worker is no longer ready */
	SMLM_SCHED_ENDED,		/* the slot keeps the turn */
	SMLM_SCHED_STOPPED,		/* the run returns; the turn is saved */
} smlm_sched_answer_kind_t;

struct smlm_sched_answer {
	smlm_sched_answer_kind_t kind;
	smlm_fuel_t		 spent;	/* the costs of the units committed */
	smlm_fuel_t		 cost;	/* for SMLM_SCHED_OUT_OF_FUEL */
};

/*
 * A step of the loop, of which env's step is told before it is applied.  A
 * decision names one or more, in this order:
 *
 * - PASS: the turn's worker is no longer ready, and the unit of another fits.
 * - POLL: once before each hand-out and each return.
 * - ROUND, then DISPATCH: no turn in flight, and a HAND_OUT follows.
 * - One of END, the end of a turn in flight or over; ASK, HAND_OUT or GRANT,
 *   which price or run the next unit; and IDLE.  The next unit is the mandatory
 *   queue's next tranche if it has work, else the pending unit of the turn's
 *   worker, else the first unit of the worker that a dispatch would select,
 *   before any round starts or credit is lent.
 *
 * Between two hand-outs these are the scheduler model's three parts
 * (spec/tla/Sched.tla: Settle, Poll, Select): END, PASS and an ASK whose cost
 * is compared with the credit come before the poll, and an ASK whose cost is
 * compared with what is left of the grant after it.
 */
typedef enum smlm_sched_step_kind : uint8_t {
	SMLM_SCHED_DISPATCH = 1,	/* lend an offer to a turn of worker */
	SMLM_SCHED_ROUND,		/* start a round */
	SMLM_SCHED_IDLE,		/* return: nothing is runnable */
	SMLM_SCHED_ASK,			/* call worker with a quantum of 0 */
	SMLM_SCHED_HAND_OUT,		/* call worker with fuel */
	SMLM_SCHED_GRANT,		/* return: fuel is the unit's cost */
	SMLM_SCHED_END,			/* end the turn and settle the books */
	SMLM_SCHED_PASS,		/* the turn's remainder to worker */
	SMLM_SCHED_POLL,		/* read the stop flag: set, return */
} smlm_sched_step_kind_t;

struct smlm_sched_step {
	smlm_sched_worker_t	worker;	/* whose unit or turn it is, where it
					   has one; for an END, the worker
					   whose unit does not fit, if any */
	uint32_t		fuel;	/* the quantum; GRANT: needed */
	smlm_sched_step_kind_t	kind;
	bool			round;	/* ASK, HAND_OUT, GRANT: the unit is
					   the first of a round its dispatch
					   starts */
};

/*
 * A decision of the scheduler that a replay trace records, reported once it
 * is applied:
 *
 * - ROUND: a round started at position first of the ring.
 * - DISPATCH: credit was lent to a turn of worker.
 * - PASS: the turn's remainder went to worker.
 * - TURN_END: the turn of worker ended for cause, returning credit.
 * - VERDICT: the settling of worker.app's books, just after its turn ended,
 *   left the app no longer eligible, for verdict.
 *
 * The entry of a period is not reported here: an observation records it
 * between its clock reading and its admissions, inside env's observe, which
 * decides it.  Nor are tranches: the engine records its own.
 */
typedef enum smlm_sched_decision_kind {
	SMLM_SCHED_DECIDED_ROUND = 1,
	SMLM_SCHED_DECIDED_DISPATCH,
	SMLM_SCHED_DECIDED_PASS,
	SMLM_SCHED_DECIDED_TURN_END,
	SMLM_SCHED_DECIDED_VERDICT,
} smlm_sched_decision_kind_t;

/* Why a turn ended. */
typedef enum smlm_sched_cause : uint8_t {
	SMLM_SCHED_CAUSE_CREDIT = 1,	/* the next unit costs more than the credit */
	SMLM_SCHED_CAUSE_YIELD,		/* its worker yielded */
	SMLM_SCHED_CAUSE_NO_WORKER,	/* its owner has no ready worker left */
} smlm_sched_cause_t;

/* Why an app is no longer eligible. */
typedef enum smlm_sched_verdict {
	SMLM_SCHED_VERDICT_RETIRED = 1,	/* a deficit below MAXSTEP */
	SMLM_SCHED_VERDICT_ASLEEP,	/* an allowance below MAXSTEP */
	SMLM_SCHED_VERDICT_NO_READY,	/* no ready process */
} smlm_sched_verdict_t;

typedef struct smlm_sched_decision smlm_sched_decision_t;
struct smlm_sched_decision {
	smlm_sched_decision_kind_t kind;
	smlm_sched_worker_t	 worker;	/* all but ROUND */
	uint32_t		 first;		/* ROUND */
	uint32_t		 credit;	/* DISPATCH, TURN_END */
	smlm_sched_cause_t	 cause;		/* TURN_END */
	smlm_sched_verdict_t	 verdict;	/* VERDICT */
};

/*
 * The edge.
 *
 * call runs a worker on a quantum: it commits units while each fits and
 * spends at most the quantum.  It polls for a stop as it goes, and answers
 * SMLM_SCHED_STOPPED as soon as a poll of its own finds one.  A call ends after
 * a unit that gives the mandatory queue work.
 *
 * The scheduler passes a quantum of 0 only to a ready worker, which commits
 * nothing and answers SMLM_SCHED_OUT_OF_FUEL with the cost of its unit, 1 to
 * MAXSTEP as every cost is.  A slot whose pending unit its quantum does not hold
 * may ask smlm_sched_next_turn() for its next turn before it answers, and goes
 * on in the same call if it gets one.  Any answer is one that the worker's kind gives
 * (smlm_sched_answer_kind_t), and SMLM_SCHED_YIELDED, SMLM_SCHED_ENDED and
 * SMLM_SCHED_STOPPED follow a committed unit.
 *
 * mandatory says whether the mandatory queue has work; the queue's call commits
 * a tranche whenever it does and answers SMLM_SCHED_WAITING once it has none.
 *
 * The scheduler relies on these and does not check them: a worker that spends
 * more breaks the books, and one that answers a cost above the credit of every
 * turn is dispatched again and again, a poll before each.
 *
 * observe reads the clock and says whether it is in a later period than at the
 * observation before, or than at the clock's start for the first; it wakes the
 * workers the reading makes ready.  poll reads the stop flag.
 * decided, if not NULL, is told each decision once it is applied; it reads
 * nothing back, so what it does changes no decision.  step, if not NULL, is
 * told every step before it is applied, for a test to follow the loop.
 */
struct smlm_sched_env {
	void		*ctx;
	smlm_sched_answer_t (*call)(void *ctx, smlm_sched_worker_t worker,
	    smlm_fuel_t quantum);
	bool		(*observe)(void *ctx);
	bool		(*poll)(void *ctx);
	bool		(*mandatory)(void *ctx);
	void		(*decided)(void *ctx, const smlm_sched_decision_t *d);
	void		(*step)(void *ctx, const smlm_sched_t *s,
	    smlm_sched_step_t step);
};

/* Why a run returned, in the order the scheduler tests them. */
typedef enum smlm_sched_reason {
	SMLM_SCHED_RETURN_STOP = 1,	/* a poll, the run's or a worker's,
					   found the stop flag */
	SMLM_SCHED_RETURN_IDLE,		/* nothing is runnable */
	SMLM_SCHED_RETURN_GRANT,	/* the next unit does not fit */
} smlm_sched_reason_t;

struct smlm_sched_result {
	smlm_sched_reason_t	reason;
	smlm_fuel_t		spent;
	smlm_fuel_t		needed;	/* zero unless the reason is GRANT */
};

/*
 * Sets up s over apps[0, app_count), the ring in that order, and service,
 * with empty books, every allowance its cap, every cursor at 0, no worker
 * ready.  False, writing nothing, when the configuration breaks a rule of the
 * scheduler: 1 <= MAXSTEP <= Q, a weight of 1 to SMLM_SCHED_WEIGHT_MAX, a cap
 * of 0 or at least MAXSTEP, at least one app, and no turns in place in
 * single-step mode, where each hand-out is a call.
 */
bool		smlm_sched_init(smlm_sched_t *s, const smlm_sched_config_t *cfg,
    smlm_sched_app_t *apps, uint32_t app_count,
    smlm_sched_service_t *service);

/*
 * Gives an app that has none its count process slots, none of them ready:
 * ready is smlm_sched_ready_words(count) words, which this clears.  Called
 * between runs.  False, changing nothing, when app is out of range or has
 * slots.
 */
bool		smlm_sched_give_slots(smlm_sched_t *s, uint32_t app,
    uint32_t count, uint32_t *ready);

/*
 * The wake functions: the process in slot of app, or the source, has a
 * pending unit.  Nothing is replenished (rule 4),
 * no cursor moves, and a turn in flight is not taken over.  False,
 * changing nothing, when app, slot or source is out of range.
 */
bool		smlm_sched_wake(smlm_sched_t *s, uint32_t app, uint32_t slot);
bool		smlm_sched_wake_source(smlm_sched_t *s, uint32_t source);

/*
 * The source has no pending unit left, whether a unit of another worker or its
 * own took the last of its work; one that is not ready stays so.  False,
 * changing nothing, when source is out of range.
 */
bool		smlm_sched_rest_source(smlm_sched_t *s, uint32_t source);

/*
 * Whether anything is runnable between two runs: the mandatory queue's work,
 * as mandatory says, a turn in flight, or one that can be dispatched.
 */
bool		smlm_sched_runnable(const smlm_sched_t *s, bool mandatory);

/*
 * Runs on a grant until a decision returns.  The entry observation comes
 * first; a saved turn resumes with its credit and worker, whatever the
 * grant, once the mandatory queue has no work.  spent + left = grant at
 * the return.
 */
smlm_sched_result_t smlm_sched_run(smlm_sched_t *s,
    const smlm_sched_env_t *env, smlm_fuel_t grant);

/*
 * Whether the worker called is worth asking for a next turn: no other is ready.
 * A call begun beside another is lent no turns, so it does not find that out at
 * the end of each.  A process that withdraws the one timer that was due is alone
 * from then on and still ends its call with its turn, which costs a call only.
 * Called from inside env's call of a slot.
 */
static inline bool
smlm_sched_may_go_on(const smlm_sched_t *s)
{
	return (s->config.turns_in_place && s->ready_count == 1);
}

/*
 * The next turn of the slot whose call is under way, in place of the answer
 * SMLM_SCHED_OUT_OF_FUEL with these members: ends its turn, observes, polls and
 * begins the next, as the run would after that answer, and returns the quantum
 * of the turn begun, at least MAXSTEP.  0 when something other than another turn
 * of this slot may be next, a stop included, or when turns_in_place is not set:
 * the worker then ends its call, and what the call answers is not read, since
 * its units are in the books already.
 *
 * It decides nothing that the run would decide otherwise: it goes on only when
 * the slot is the one worker with a pending unit, and leaves every choice to
 * the run.  Called only from inside env's call of a slot, with a quantum above 0.
 */
smlm_fuel_t	smlm_sched_next_turn(smlm_sched_t *s, smlm_fuel_t spent,
    smlm_fuel_t cost);

#ifdef SMLM_SCHED_COUNTED
/*
 * What the decisions of a counting build did.  The test that is built so
 * defines the object, clears it and reads it.
 */
typedef struct smlm_sched_work smlm_sched_work_t;
struct smlm_sched_work {
	uint32_t	decisions;
	uint32_t	selections;	/* of a worker to dispatch */
	uint32_t	visits;		/* of an app by a selection */
	uint32_t	grants;		/* visits of an app by a round */
	uint32_t	probes;		/* of a ready bit by a search */
	uint32_t	questions;	/* whether a slot is alone */
};
extern smlm_sched_work_t smlm_sched_work;
#endif

#endif
