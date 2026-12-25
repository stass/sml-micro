/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm's host loop and its signal handling (host_loop.h).
 *
 * The handler runs on the engine's thread, the one thread of the process
 * that does not block every signal (the port's threads block them from
 * their creation).  It touches only what is safe there:
 * the recorded signal, a volatile sig_atomic_t; smlm_request_stop(), one
 * store to a lock-free atomic; smlm_posix_ring(), which the port makes safe
 * in a signal handler; and, at a second signal, sigaction() and raise().
 * The engine and port it reaches are set before the handler is installed
 * and never change.
 */

#define	_XOPEN_SOURCE	700

#include <errno.h>
#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "host_loop.h"
#include "smlm_posix.h"
#include "smlmicro.h"

/*
 * The fuel of one run.  The stop flag, not the grant, bounds how late a run
 * sees a signal, so the grant is the largest a run takes.
 */
#define	HOST_FUEL	UINT32_MAX

static void	on_signal(int signo);

/* The first signal caught, or 0; written by the handler alone. */
static volatile sig_atomic_t	 caught;

/* The signals caught, and which of them were not ignored on entry. */
static const int	 signals[] = { SIGINT, SIGTERM };
#define	SIGNALS		(sizeof(signals) / sizeof(signals[0]))
static bool		 handled[SIGNALS];

/* What the handler reaches, set once before it is installed. */
static smlm_engine_t		*host_engine;
static smlm_posix_t		*host_port;

static void
on_signal(int signo)
{
	struct sigaction dfl = { .sa_handler = SIG_DFL };
	int saved = errno;

	if (caught != 0) {
		/*
		 * The second signal: its default action ends the process
		 * once this handler returns and unblocks it.
		 */
		sigemptyset(&dfl.sa_mask);
		(void)sigaction(signo, &dfl, NULL);
		(void)raise(signo);
	} else {
		caught = signo;
		smlm_request_stop(host_engine);
		smlm_posix_ring(host_port);
	}
	errno = saved;
}

int
host_exit_status(int64_t value)
{
	return ((value >= 0 && value < HOST_EXIT_BAND) ? (int)value :
	    HOST_EXIT_OUT_OF_RANGE);
}

host_step_t
host_loop_next(smlm_result_t result, bool signaled)
{
	if (signaled)
		return (HOST_END_SIGNALED);
	switch (result.reason) {
	case SMLM_RUN_ENDED:
		return (HOST_END_ENDED);
	case SMLM_RUN_IDLE:
#ifdef SMLM_SMLM_SEED_IDLE_WAKE_ENDS
		return (HOST_END_IDLE);
#else
		return (result.wake == SMLM_NEVER ? HOST_END_IDLE : HOST_WAIT);
#endif
	case SMLM_RUN_STOP:
	case SMLM_RUN_DEADLINE:
	case SMLM_RUN_GRANT:
	default:
		return (HOST_RUN);
	}
}

int
host_catch_signals(smlm_engine_t *e, smlm_posix_t *p)
{
	struct sigaction sa = { .sa_handler = on_signal }, old;

	host_engine = e;
	host_port = p;
	/* Neither signal interrupts the handler of the other. */
	sigemptyset(&sa.sa_mask);
	for (size_t i = 0; i < SIGNALS; i++)
		sigaddset(&sa.sa_mask, signals[i]);
	for (size_t i = 0; i < SIGNALS; i++) {
		if (sigaction(signals[i], NULL, &old) != 0)
			return (errno);
		if (old.sa_handler == SIG_IGN)
			continue;
		if (sigaction(signals[i], &sa, NULL) != 0)
			return (errno);
		handled[i] = true;
	}
	return (0);
}

void
host_release_signals(void)
{
	struct sigaction dfl = { .sa_handler = SIG_DFL };

	sigemptyset(&dfl.sa_mask);
	for (size_t i = 0; i < SIGNALS; i++)
		if (handled[i])
			(void)sigaction(signals[i], &dfl, NULL);
}

int
host_signal(void)
{
	/* sig_atomic_t is long on some hosts; it holds a signal number. */
	return ((int)caught);
}

host_step_t
host_loop(smlm_posix_t *p, void (*after)(void *ctx), void *ctx)
{
	smlm_result_t result;
	host_step_t step;
	int error;

	for (;;) {
		/*
		 * A ring after the run's clear, by a signal among others, makes
		 * the wait below return at once, so no signal is slept through.
		 * smlm hands the loop a real-time port with an engine and no
		 * trace, on which a run cannot fail; a failure is smlm's bug,
		 * said and ended on.
		 */
		error = smlm_posix_run(p, HOST_FUEL, SMLM_NEVER, &result);
		if (error != 0) {
			fprintf(stderr, "smlm: a run failed: %s (a bug)\n",
			    strerror(error));
			abort();
		}
		after(ctx);
		step = host_loop_next(result, caught != 0);
		if (step == HOST_WAIT) {
			smlm_posix_idle(p, result.wake);
			continue;
		}
		if (step != HOST_RUN)
			return (step);
	}
}
