/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm's host loop on the POSIX port in real time (design section 14, "The
 * host loop"; section 21, "smlm"): a run on a grant of fuel, then, when
 * nothing is runnable, a wait until the wake time or the doorbell.  It ends
 * on an idle engine with nothing outstanding, on a run that finds the end
 * of the engine's time, and on an interrupt or termination signal, whose
 * handler records the signal, requests a stop and rings the doorbell, so a
 * loop asleep in the wait wakes.  A second signal ends the process at once,
 * by that signal, without the orderly end.
 *
 * The decision after each run is host_loop_next(), a pure function of the
 * run's result and whether a signal was caught; host_loop() applies it.
 * The caller makes the port quiet after the loop returns.  Hosted C over
 * include/smlmicro.h and the POSIX port; nothing here is part of the
 * runtime, and the signal state is this program's, which owns its process.
 */

#ifndef SMLM_HOST_LOOP_H
#define SMLM_HOST_LOOP_H

#include <stdbool.h>

#include "smlm_posix.h"
#include "smlmicro.h"

/* smlm's exit statuses (design section 21, "Ending"). */
enum {
	/* The engine is idle and nothing is outstanding. */
	HOST_EXIT_IDLE = 0,
	/* A run found the end of the engine's time (SMLM_RUN_ENDED). */
	HOST_EXIT_ENDED = 1,
	/*
	 * Nothing ran: a usage error, an image that cannot be read, that the
	 * verifier refuses or the loader does not load, a schedule the reader
	 * refuses or this build cannot run, or an engine or port that cannot
	 * be set up.  In logical time also a schedule found malformed while it
	 * runs (a ring refused its admission) and a trace that cannot be
	 * written, after the runs before.
	 */
	HOST_EXIT_REFUSED = 2,
	/*
	 * In logical time, a run departed from its schedule (design section
	 * 17, "Replaying"): it took an intake the schedule does not have
	 * next, or not every intake the schedule gives it.
	 */
	HOST_EXIT_DIVERGED = 3,
	/*
	 * In logical time, the trace ended with overflow (design section 17)
	 * and the run otherwise followed its schedule: the trace holds only
	 * the records before the overflow.
	 */
	HOST_EXIT_PARTIAL = 4,
};

/* What the loop does after a run. */
typedef enum host_step {
	HOST_RUN,		/* run again */
	HOST_WAIT,		/* wait until the wake time or the doorbell */
	HOST_END_IDLE,		/* end: idle, nothing outstanding */
	HOST_END_ENDED,		/* end: the engine's time has ended */
	HOST_END_SIGNALED,	/* end: a signal was caught */
} host_step_t;

/*
 * The decision after a run that returned result, signaled saying whether a
 * signal has been caught.  A caught signal ends the loop whatever the run
 * returned.  An idle run with no wake time ends it.  That stands in for
 * design 21's end, no app with a live process or a pending restart, which
 * the health report gives and this build does not have: it is the same
 * while the loader starts no process and the port has no transfers, and it
 * is not once a process can wait in receive with no timer (tracker
 * smlm_idle_end_stands_in).
 */
host_step_t	host_loop_next(smlm_result_t result, bool signaled);

/*
 * Catches SIGINT and SIGTERM for engine e on port p, which must stay valid
 * until the process ends; a signal ignored on entry stays ignored, as the
 * shell that started a background job asked.  Called once, after
 * smlm_posix_init().  Returns 0 or the errno value of sigaction().
 */
int		host_catch_signals(smlm_engine_t *e, smlm_posix_t *p);

/* Gives each signal caught back its default action. */
void		host_release_signals(void);

/* The first signal caught, or 0. */
int		host_signal(void);

/* Runs p's engine until host_loop_next() ends it; returns that end. */
host_step_t	host_loop(smlm_posix_t *p);

#endif /* !SMLM_HOST_LOOP_H */
