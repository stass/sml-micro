/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scheduler (design section 11, "Engine loop", "Scheduling across
 * apps" and "Service work"): weighted deficit round robin over apps with
 * optional period caps, one turn at a time handed to one process slot of
 * the app; service turns, lent from the service allowance, that alternate
 * with app turns; and the mandatory queue ahead of everything.
 *
 * The decisions are pure: smlm_sched_next() reads the state and returns the
 * next step, and smlm_sched_run() is the thin loop that applies each step,
 * calling the workers, the observation and the poll through the
 * environment it is given.  spec/sched states the app rules as a model; the
 * scheduler test checks that every state the loop passes through is a state
 * of that model.  The G2 model (spec/tla/Sched.tla) states the service
 * rules as well.
 *
 * Fuel exists only in the grant of a run.  A turn's credit, an app's
 * deficit and allowance and the service allowance are limits on spending:
 * the credit is lent at dispatch, before any unit runs, and what the turn
 * leaves unspent returns when it ends.  A worker is handed at most the
 * credit, POLL and what is left of the grant, and commits a unit only if
 * its whole cost fits what it was handed, so no book is ever overdrawn.
 * The mandatory queue holds no turn: it is handed at most POLL and what is
 * left, and its tranches touch no book.
 *
 * Three kinds of worker (design section 11, "Units and workers"): a process
 * slot, a service source and the mandatory queue.  What a unit does, which
 * account it names, the scopes, deadlines and the engine's clock are the
 * engine's; the scheduler sees only whether a worker is ready and what its
 * calls answer.  A slot or a source becomes ready by a wake function, which
 * the host calls between runs and the engine calls from a unit or an
 * observation that makes work pending; it stops being ready only by its own
 * answer.  The mandatory queue is the engine's, and the scheduler keeps no
 * copy of whether it has work: each pass asks the environment, so no path
 * that makes mandatory work can leave it unseen.
 */

#ifndef SMLM_SCHED_H
#define SMLM_SCHED_H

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
	uint32_t	poll;		/* the largest hand-out */
	bool		single_step;	/* each hand-out is one unit's cost */
};

/*
 * A rotation: a cursor over a fixed order of workers, with a bit for each
 * worker that has a pending unit (design section 11, "Every rotation is a
 * cursor over a fixed order").  The host passes count and ready,
 * (count + 31) / 32 words; smlm_sched_init() clears them and sets the
 * rest.  ready_count is the number of bits set: a wake function and the
 * worker's waiting answer are its only writers.
 */
struct smlm_sched_rotation {
	uint32_t	 count;		/* workers */
	uint32_t	 cursor;	/* next worker at or after */
	uint32_t	 ready_count;	/* workers with a pending unit */
	uint32_t	*ready;		/* a bit per worker */
};

/*
 * An app's books and the rotation over its process slots.  The host passes
 * weight, cap and the rotation's count and ready.
 */
struct smlm_sched_app {
	uint32_t		weight;		/* 1 to SMLM_SCHED_WEIGHT_MAX */
	uint32_t		cap;		/* fuel per period; 0 is no cap */
	uint32_t		deficit;	/* from rounds; lent to turns */
	uint32_t		allowance;	/* from periods; if capped */
	smlm_sched_rotation_t	slots;		/* over the process slots */
};

/*
 * The service sources and their allowance (design section 11, "Service
 * turns"): a closed set fixed at initialization, one per port queue in
 * queue order, then the engine's own.  The host passes cap and the
 * rotation's count, 0 for none, and ready.
 */
struct smlm_sched_service {
	uint32_t		cap;		/* fuel per period; 0 is no cap */
	uint32_t		allowance;	/* from periods; if capped */
	smlm_sched_rotation_t	sources;	/* over the sources */
};

/*
 * A worker (design section 11, "Units and workers"): a process slot of an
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
	uint64_t		 period;	/* the period last observed */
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
};

/*
 * A worker's answer to a call (design section 11, "Units and workers").  A
 * slot answers any of the four; a source never ends, and the mandatory
 * queue answers SMLM_SCHED_OUT_OF_FUEL while it has work and
 * SMLM_SCHED_WAITING once it has none.
 */
typedef enum smlm_sched_answer_kind {
	SMLM_SCHED_OUT_OF_FUEL = 1,	/* the pending unit costs cost */
	SMLM_SCHED_YIELDED,		/* the turn ends */
	SMLM_SCHED_WAITING,		/* the worker is no longer ready */
	SMLM_SCHED_ENDED,		/* the slot keeps the turn */
} smlm_sched_answer_kind_t;

struct smlm_sched_answer {
	smlm_sched_answer_kind_t kind;
	smlm_fuel_t		 spent;	/* the costs of the units committed */
	smlm_fuel_t		 cost;	/* for SMLM_SCHED_OUT_OF_FUEL */
};

/*
 * What the loop applies next.  A step's kind says what the state is when it
 * is decided:
 *
 * - DISPATCH, ROUND and IDLE: no turn in flight.
 * - PASS: a turn in flight whose worker is no longer ready.
 * - END: a turn in flight or over.
 * - POLL, ASK, HAND_OUT and GRANT: either; ASK, HAND_OUT and GRANT price
 *   or run the next unit, which is the mandatory queue's next tranche if
 *   it has work, else the pending unit of the turn's worker, else the
 *   first unit of the worker the dispatch would select, before any round
 *   starts or credit is lent.
 *
 * A pass of the loop has the G2 model's three parts (spec/tla/Sched.tla:
 * Settle, Poll, Select).  It ends the turn if it is over, or judges it
 * once the mandatory queue has no work: END, PASS, or ASK of the turn's
 * worker.  Then POLL, once.  Then it prices the unit it would run (ASK)
 * and returns, or starts a round, dispatches and hands out.  The
 * hand-out's call, or the end of a turn, ends the pass.
 */
typedef enum smlm_sched_step_kind {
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
	smlm_sched_step_kind_t	kind;
	smlm_sched_worker_t	worker;	/* DISPATCH, ASK, HAND_OUT, PASS */
	bool			round;	/* ASK with no turn: the priced unit
					   runs in the round the dispatch
					   starts (for the trace) */
	uint32_t		fuel;	/* the quantum; GRANT: needed */
};

/*
 * A decision of the scheduler that a replay trace records (design section
 * 17, the output kinds; section 11 for what each means), reported once it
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
 * asks smlm_sched_enters_period().  The mandatory queue's tranches and
 * service work are not reported yet (tracker trace_tranche_records).
 */
typedef enum smlm_sched_decision_kind {
	SMLM_SCHED_DECIDED_ROUND = 1,
	SMLM_SCHED_DECIDED_DISPATCH,
	SMLM_SCHED_DECIDED_PASS,
	SMLM_SCHED_DECIDED_TURN_END,
	SMLM_SCHED_DECIDED_VERDICT,
} smlm_sched_decision_kind_t;

/* Why a turn ended (design section 11, "The turn is judged when it is next"). */
typedef enum smlm_sched_cause {
	SMLM_SCHED_CAUSE_CREDIT = 1,	/* the next unit costs more than the credit */
	SMLM_SCHED_CAUSE_YIELD,		/* its worker yielded */
	SMLM_SCHED_CAUSE_NO_WORKER,	/* its owner has no ready worker left */
} smlm_sched_cause_t;

/* Why an app is no longer eligible (design section 11, rule 3). */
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
 * The edge.  call runs a worker on a quantum under the contract of design
 * section 9: it commits units while each fits and spends at most the
 * quantum; a quantum of 0, which the scheduler passes only to a ready
 * worker, commits nothing and answers SMLM_SCHED_OUT_OF_FUEL with the
 * cost; a cost it answers is 1 to MAXSTEP; its answer is one its kind
 * gives (smlm_sched_answer_kind_t), and SMLM_SCHED_YIELDED and
 * SMLM_SCHED_ENDED follow a committed unit; a call ends after a unit that
 * gives the mandatory queue work.  mandatory says whether the mandatory
 * queue has work, and the queue's call commits a tranche whenever it does,
 * answering SMLM_SCHED_WAITING once it has none.  The scheduler relies
 * on these and does not check them: a worker that spends more breaks the
 * books, and one that answers a cost above the credit of every turn is
 * dispatched again and again, a poll before each.  observe reads the clock and
 * returns its period, which never goes back; it wakes the workers the
 * reading makes ready.  poll reads the stop flag.  decided, if not NULL,
 * is told each decision once it is applied; it reads nothing back, so what
 * it does changes no decision.  step, if not NULL, is told every step
 * before it is applied, for a test to follow the loop.
 */
struct smlm_sched_env {
	void		*ctx;
	smlm_sched_answer_t (*call)(void *ctx, smlm_sched_worker_t worker,
	    smlm_fuel_t quantum);
	uint64_t	(*observe)(void *ctx);
	bool		(*poll)(void *ctx);
	bool		(*mandatory)(void *ctx);
	void		(*decided)(void *ctx, const smlm_sched_decision_t *d);
	void		(*step)(void *ctx, const smlm_sched_t *s,
	    smlm_sched_step_t step);
};

/* Why a run returned, in the order design section 11 tests them. */
typedef enum smlm_sched_reason {
	SMLM_SCHED_RETURN_STOP = 1,	/* a poll found the stop flag */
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
 * ready.  False, writing nothing, when the
 * configuration breaks a rule of design section 11: 1 <= MAXSTEP <= Q and
 * MAXSTEP <= POLL, a weight of 1 to SMLM_SCHED_WEIGHT_MAX, a cap of 0 or at
 * least MAXSTEP, no app.
 */
bool		smlm_sched_init(smlm_sched_t *s, const smlm_sched_config_t *cfg,
    smlm_sched_app_t *apps, uint32_t app_count,
    smlm_sched_service_t *service);

/*
 * The wake functions: the process in slot of app, or the source, has a
 * pending unit.  Nothing is replenished (rule 4),
 * no cursor moves, and a turn in flight is not taken over.  False,
 * changing nothing, when app, slot or source is out of range.
 */
bool		smlm_sched_wake(smlm_sched_t *s, uint32_t app, uint32_t slot);
bool		smlm_sched_wake_source(smlm_sched_t *s, uint32_t source);

/*
 * The next step, from the state, what is left of the grant, whether the
 * pass has polled and whether the mandatory queue has work.
 */
smlm_sched_step_t smlm_sched_next(const smlm_sched_t *s, uint32_t left,
    bool polled, bool mandatory);

/*
 * Whether an observation whose clock value lies in period enters a later
 * period than the last one observed, which restores every allowance.
 */
bool		smlm_sched_enters_period(const smlm_sched_t *s,
    uint64_t period);

/*
 * Runs on a grant until a step returns.  The entry observation comes
 * first; a saved turn resumes with its credit and worker, whatever the
 * grant, once the mandatory queue has no work.  spent + left = grant at
 * the return.
 */
smlm_sched_result_t smlm_sched_run(smlm_sched_t *s,
    const smlm_sched_env_t *env, smlm_fuel_t grant);

#endif
