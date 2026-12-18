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
#include <stdint.h>

#include "smlm_posix.h"
#include "smlmicro.h"

/*
 * smlm's exit statuses, the one place their numbers are written (design
 * section 21, "Exit statuses"): success is 0, a value the exit route
 * carries below HOST_EXIT_BAND is the program's, and each of smlm's own
 * outcomes has a status in its band, HOST_EXIT_BAND to HOST_EXIT_FAILED.
 * The band ends below 124: GNU timeout reserves 124 to 127 and env 125 to
 * 127, and 128 and up are a shell's report of a signal.
 */
enum {
	/*
	 * Success: the engine idle with nothing outstanding; in logical time,
	 * the schedule followed to its end.
	 */
	HOST_EXIT_SUCCESS = 0,
	/* The first status of smlm's band. */
	HOST_EXIT_BAND = 118,
	/*
	 * Nothing ran: a usage error, an image that cannot be read, that the
	 * verifier refuses or the loader does not load, a schedule the reader
	 * refuses or this build cannot run, or an engine or port that cannot
	 * be set up.  In logical time also a schedule found malformed while it
	 * runs (a ring refused its admission) and a trace that cannot be
	 * written, after the runs before.
	 */
	HOST_EXIT_REFUSED = HOST_EXIT_BAND,
	/* A run found the end of the engine's time (SMLM_RUN_ENDED). */
	HOST_EXIT_ENDED = HOST_EXIT_BAND + 1,
	/*
	 * In logical time, a run departed from its schedule (design section
	 * 17, "Replaying"): it took an intake the schedule does not have
	 * next, or not every intake the schedule gives it.
	 */
	HOST_EXIT_DIVERGED = HOST_EXIT_BAND + 2,
	/*
	 * In logical time, the trace ended with overflow (design section 17)
	 * and the run otherwise followed its schedule: the trace holds only
	 * the records before the overflow.
	 */
	HOST_EXIT_PARTIAL = HOST_EXIT_BAND + 3,
	/* The exit route carried a value outside 0 to HOST_EXIT_BAND - 1. */
	HOST_EXIT_OUT_OF_RANGE = HOST_EXIT_BAND + 4,
	/*
	 * A process last ended by a fault, an app stopped by an escalation, or
	 * a write that failed in the orderly end; this smlm has no health
	 * report to end with it (tracker smlm_idle_end_stands_in).
	 */
	HOST_EXIT_FAILED = HOST_EXIT_BAND + 5,
};

/*
 * The status a value on the exit route gives smlm: the value itself below
 * HOST_EXIT_BAND, and HOST_EXIT_OUT_OF_RANGE for any other, negative, in
 * the band or above it (design section 21, "Exit statuses": the route is
 * a send, so it maps a value it cannot pass rather than refuse it).  Real
 * time only; in a replay the route never sets the status.  This smlm has
 * no exit route (tracker smlm_idle_end_stands_in), so only its tests call
 * this.
 */
int		host_exit_status(int64_t value);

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
