/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the interpreter's tests and the fuzz target share (hosted): the
 * modes a process runs in, each dispatch strategy of the host test build
 * with block fuel charging off and on; the comparison of two answers and of
 * two saved states; and the one way they call the interpreter, under a
 * watchdog that names a call that never returns.
 *
 * The watchdog is a timer of the program's CPU time that ticks every
 * second.  A call that is still running at a tick, when no call has begun
 * since the tick before, has run for at least a second: no call of a test
 * comes near that, so the watchdog writes what the call was for to stderr
 * and aborts.  A run that escapes its fuel (a call commits only steps it has
 * paid for) thus aborts within two seconds of CPU time, naming the call,
 * instead of at the test runner's timeout.  The timer starts at the first call.
 */

#ifndef SMLM_SUPPORT_H
#define SMLM_SUPPORT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "interp.h"

/* The dispatch strategies of the host test build. */
extern const smlm_dispatch_t	smlm_strategies[3];

#define	SMLM_STRATEGIES \
	(sizeof(smlm_strategies) / sizeof(smlm_strategies[0]))

/*
 * A mode: a dispatch strategy, and whether the code is admitted with
 * advances, which turns block charging on.
 */
typedef struct smlm_mode smlm_mode_t;

struct smlm_mode {
	smlm_dispatch_t	strategy;
	bool		block_charging;
};

/* The count of modes: each strategy with block charging off and on. */
#define	SMLM_MODES	(2 * SMLM_STRATEGIES)

/*
 * Mode n, from 0 to SMLM_MODES - 1: strategy n / 2, with block charging
 * off for an even n and on for an odd one.
 */
smlm_mode_t	smlm_mode_number(size_t n);

/*
 * The mode of every reference run: the switch strategy, which every
 * platform offers, with block charging off, so that each step pays for
 * itself.
 */
extern const smlm_mode_t	smlm_reference_mode;

const char	*smlm_strategy_name(smlm_dispatch_t strategy);

/* Whether a result ends the process: halted or faulted. */
bool	smlm_is_end(smlm_isa_result_t result);

/* Both calls ended the process the same way, with the same payload. */
bool	smlm_same_end(const smlm_call_t *a, const smlm_call_t *b);

/* The same answer: the result, its payload and the fuel left. */
bool	smlm_same_answer(const smlm_call_t *a, const smlm_call_t *b);

/*
 * The same fuel work: the charges of runs, the checks of single steps and
 * the count of polls.
 */
bool	smlm_same_work(const smlm_call_work_t *a, const smlm_call_work_t *b);

/* The saved state of a process as the readers of interp.h give it. */
typedef struct smlm_saved smlm_saved_t;

struct smlm_saved {
	smlm_region_state_t	marks[SMLM_ISA_REGION_MARKS];
	smlm_region_state_t	region;
	uint32_t		pc;
	uint32_t		base;
	uint32_t		depth;
	smlm_isa_status_t	status;
};

/*
 * Reads the saved state into *saved, every mark in use and the rest zero.
 * Returns false if the readers of the marks disagree with the depth: more
 * marks in use than there are, one in use that reads as none, or one past
 * the depth that reads.
 */
bool	smlm_read_saved(const smlm_process_t *process, smlm_saved_t *saved);

/*
 * Whether two saved states are the same: the status, the PC, the frame
 * base, the region state and every mark in use.
 */
bool	smlm_same_saved(const smlm_saved_t *a, const smlm_saved_t *b);

/*
 * Whether two processes of one program are in the same saved state, each
 * read without disagreement (smlm_same_saved), and their stacks hold the
 * same words slots.
 */
bool	smlm_same_state(const smlm_process_t *a, const uint32_t *slots_a,
    const smlm_process_t *b, const uint32_t *slots_b, uint32_t words);

/*
 * The polls of one call, which its reader of the stop flag records: how
 * many, and what the call had spent at each, the first SMLM_POLLS_MAX of
 * them.  When stops is set, the first poll at stop_from or more fuel finds
 * the flag set.  at_poll, unless NULL, is told each poll while the process
 * stands at it.
 */
typedef struct smlm_polls smlm_polls_t;

#define	SMLM_POLLS_MAX	128

struct smlm_polls {
	uint32_t	  count;
	uint32_t	  at[SMLM_POLLS_MAX];
	bool		  stops;
	uint32_t	  stop_from;
	void		(*at_poll)(void *ctx);
	void		 *ctx;
	_Atomic uint32_t  flag;		/* the reader's, set at each poll */
};

/* The reader of the stop flag that records in *polls. */
smlm_stop_reader_t smlm_polls_reader(smlm_polls_t *polls);

/* The same polls: as many, at the same fuel. */
bool	smlm_same_polls(const smlm_polls_t *a, const smlm_polls_t *b);

/*
 * Whether the polls divide spent, the fuel of their call, into stretches of
 * 1 to SMLM_ISA_POLL fuel, but for the last, which a call that a poll
 * stopped leaves empty: no poll is missing, and none falls at the fuel of
 * the one before or of the call's start.
 */
bool	smlm_polls_apart(const smlm_polls_t *polls, uint32_t spent);

/*
 * The fuel work one call must do in one mode, worked out from the steps that
 * a reference runs over the fuel the call spent, each told to
 * smlm_work_step() before it runs.  Code without
 * advances (advances NULL) checks the fuel of every step by itself.  Code
 * with them has a check point where a window begins and after each step of
 * a paid run that is not plain: there the run is paid if its advance is
 * kept, no collection is under way and the window holds it, and otherwise the
 * rest of the window is on the per-step path, which checks every step by
 * itself.  A step that the window does not hold and the call can pay is
 * checked, draws, and is then paid like the first step of a call.  A call
 * that ends out of fuel also checks the pending step, which does not fit, and
 * one that is stopped ends at the poll of its draw.
 */
typedef struct smlm_work_model smlm_work_model_t;

struct smlm_work_model {
	const smlm_advance_t	*advances;
	smlm_call_work_t	 work;
	smlm_polls_t		 polls;
	uint32_t		 quantum;
	uint32_t		 window;	/* under per-step charging */
	bool			 per_step;
	bool			 at_check_point;
};

/*
 * A step pending when a call has spent spent of its quantum, or the one
 * at which the call ended: stopped by the poll of its draw when stopped is
 * set, else out of fuel.  resumes is set for a step of a collection under way.
 */
typedef struct smlm_work_pending smlm_work_pending_t;

struct smlm_work_pending {
	uint32_t	pc;
	uint32_t	op;
	uint32_t	price;
	uint32_t	spent;
	bool		resumes;
	bool		stopped;
};

/* The model of a call of quantum on code with the advances given. */
smlm_work_model_t smlm_work_begin(const smlm_advance_t *advances,
    uint32_t quantum);
void	smlm_work_step(smlm_work_model_t *m, const smlm_work_pending_t *s);

/*
 * What a call of the interpreter is for, which the watchdog names: the
 * test or input (NULL when the caller names none), the seed of a random
 * test (0 when none), the number of the call in its run, from 0, and the
 * mode of the process.  polls records the call's polls and may stop it, or
 * is NULL for a call whose polls nothing observes: they find no stop, or
 * with stopped set the first one does.
 */
typedef struct smlm_watch smlm_watch_t;

struct smlm_watch {
	const char	*what;
	uint64_t	 seed;
	uint32_t	 call;
	smlm_mode_t	 mode;
	smlm_polls_t	*polls;
	bool		 stopped;
};

/*
 * smlm_interpret_by under the strategy of watch->mode, watched as above,
 * which writes the call's fuel work to *work and, unless pc_counts is
 * NULL, adds the instructions the call starts to it.  Every call of the
 * interpreter that a test or the fuzz target makes goes through this.
 */
smlm_call_t	smlm_watched_interpret(const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_call_work_t *work,
    smlm_pc_counts_t *pc_counts);

#endif /* !SMLM_SUPPORT_H */
