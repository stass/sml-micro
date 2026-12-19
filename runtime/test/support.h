/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the interpreter's tests and the fuzz target share (hosted): the
 * modes a process runs in, each dispatch strategy of the host test build
 * with block fuel charging off and on (design section 9, "Block fuel
 * charging", "Dispatch strategies"); the comparison of two answers and of
 * two saved states; and the one way they call the interpreter, under a
 * watchdog that names a call that never returns.
 *
 * The watchdog is a timer of the program's CPU time that ticks every
 * second.  A call that is still running at a tick, when no call has begun
 * since the tick before, has run for at least a second: no call of a test
 * comes near that, so the watchdog writes what the call was for to stderr
 * and aborts.  A run that escapes its fuel (design section 9, "Execution
 * contract": a call commits only steps it has paid for) thus aborts within
 * two seconds of CPU time, naming the call, instead of at the test
 * runner's timeout.  The timer starts at the first call.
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

/* The same fuel work: the charges of runs and the checks of single steps. */
bool	smlm_same_work(const smlm_fuel_work_t *a, const smlm_fuel_work_t *b);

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
 * What a call of the interpreter is for, which the watchdog names: the
 * test or input (NULL when the caller names none), the seed of a random
 * test (0 when none), the number of the call in its run, from 0, and the
 * mode of the process.
 */
typedef struct smlm_watch smlm_watch_t;

struct smlm_watch {
	const char	*what;
	uint64_t	 seed;
	uint32_t	 call;
	smlm_mode_t	 mode;
};

/*
 * smlm_interpret_by under the strategy of watch->mode, watched as above,
 * which writes the call's fuel work to *work and, unless pc_counts is
 * NULL, adds the instructions the call starts to it.  Every call of the
 * interpreter that a test or the fuzz target makes goes through this.
 */
smlm_call_t	smlm_watched_interpret(const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_fuel_work_t *work,
    smlm_pc_counts_t *pc_counts);

#endif /* !SMLM_SUPPORT_H */
