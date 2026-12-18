/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The POSIX port (design section 21): the clock, the alarm, the trace sink
 * and the doorbell that a host program on macOS, Linux or FreeBSD hands the
 * engine through smlm_port_t (design section 14, "Ports").
 *
 * A port runs in one of two times, chosen when it is created:
 *
 *  - Real time.  now() reads the operating system's monotonic clock that
 *    counts through a suspend, in nanoseconds; alarm() hands the armed time
 *    to a port thread, which calls smlm_request_stop() once the clock has
 *    reached it.  The engine thread never waits inside a port function.
 *  - Logical time.  Every intake comes from a schedule: now() returns the
 *    schedule's next clock reading and posts the records the schedule
 *    admits with it; poll() requests the stop that the schedule records at
 *    the fuel spent; the alarm never fires.  A schedule is untrusted input:
 *    where the run departs from it, the port stops the run and reports
 *    where (smlm_posix_schedule_status).
 *
 * The port owns the order of the host's calls: smlm_posix_init() makes
 * the engine and attaches the port to it in one call, and smlm_posix_run()
 * clears the doorbell, runs and writes out the trace in one call, so the
 * host loop of design section 14 on this port is
 *
 *	error = smlm_posix_run(p, fuel, deadline, &result);
 *	smlm_posix_idle(p, result.wake);
 *
 * Calls and their threads.  smlm_posix_ring() may be called from any thread
 * and from a signal handler.  Every other function is called by the host
 * program's engine thread, between calls of the engine.
 *
 * Lifetime.  create, smlm_posix_trace_to() when tracing, smlm_posix_init(),
 * then the host's smlm_load() and smlm_start() calls and its runs; at the
 * end smlm_posix_flush() when tracing, smlm_posix_quiet() before the arenas
 * are reused or released, then smlm_posix_destroy().
 *
 * Residual (tracker posix_port_funnel_residual).  The engine is the host's
 * too, so nothing stops a host calling smlm_run() on it directly.  That
 * skips the doorbell's clear and the trace's write: in real time
 * smlm_posix_idle() then returns at once and the host's loop spins, and the
 * trace fills until it overflows and is partial.  Call smlm_posix_run().
 *
 * This header and the port are plain C11 with POSIX threads, so a host's own
 * toolchain compiles them (design section 14, "Building the runtime").
 */

#ifndef SMLM_POSIX_H
#define SMLM_POSIX_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlmicro.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct smlm_posix smlm_posix_t;

/* The kind of one intake of a schedule (smlm_posix_intake_t). */
#define	SMLM_POSIX_OBSERVE	1u	/* value: the clock reading */
#define	SMLM_POSIX_POST		2u	/* queue, event: one admitted record */
#define	SMLM_POSIX_STOP		3u	/* value: the fuel the run had spent */

/*
 * One intake of a schedule, in the order the recorded run took it: each
 * observation's reading, followed by the records admitted at it, and a stop
 * at the poll that found the flag set (design section 17, "The recorder and
 * the replay trace").  The event of a POST is the host's and stays valid
 * until the port is destroyed.
 */
typedef struct smlm_posix_intake {
	uint64_t		 value;
	const smlm_event_t	*event;
	uint32_t		 kind;
	uint32_t		 queue;
} smlm_posix_intake_t;

/* How far a run has followed its schedule: smlm_posix_schedule_status(). */
#define	SMLM_POSIX_FOLLOWED	0u	/* no departure so far */
#define	SMLM_POSIX_DIVERGED	1u	/* the run took an intake the schedule
					   does not have next */
#define	SMLM_POSIX_REFUSED	2u	/* a ring refused a POST: the schedule
					   is malformed */

/*
 * Create a port in real time, or in logical time over count intakes at the
 * tick_hz that the schedule states.  The intakes are the host's and stay
 * valid until the port is destroyed.  Each returns 0 or an errno value; on
 * failure *out is unchanged.  A real-time port whose clock cannot be read is
 * refused with that clock's error; a schedule with an intake of no known
 * kind, or a POST before the first OBSERVE or without its record, with
 * EINVAL.
 */
int	smlm_posix_create_real(smlm_posix_t **out);
int	smlm_posix_create_logical(smlm_posix_t **out, uint32_t tick_hz,
	    const smlm_posix_intake_t *intakes, size_t count);

/*
 * Write the replay trace to a file at path, which is created new and
 * readable only by its user.  The engine's records collect in a buffer of
 * capacity bytes, which must hold the records of one run; smlm_posix_flush()
 * writes them out.  Returns 0 or an errno value: EEXIST when path exists,
 * EINVAL when capacity holds no more than the sink's reserve
 * (SMLM_TRACE_SINK_RESERVE), or the port already has a sink.  A capacity
 * that cannot hold the init record leaves the trace empty, which a reader
 * refuses.  EINVAL too once smlm_posix_init() has made the engine, which
 * copied the port without the sink.
 */
int	smlm_posix_trace_to(smlm_posix_t *p, const char *path, size_t capacity);

/*
 * Make the engine on this port: smlm_init() with the arenas, cfg and the
 * port, then, in real time, the alarm thread, created while the calling
 * thread blocks every signal for the moment.  Called once per port.
 * Returns 0 with *out the engine, ready for smlm_load() and smlm_start();
 * EINVAL with *refused the code when smlm_init() refuses; EBUSY when the
 * port has made an engine before; or the errno value of a thread that
 * cannot be created, and then no engine may run on the port, the trace
 * file stays empty and the records smlm_init() wrote are dropped.  EINVAL
 * is returned exactly when *refused is not SMLM_OK.
 */
int	smlm_posix_init(smlm_posix_t *p, smlm_engine_t **out,
	    const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
	    smlm_err *refused);

/*
 * One run of the host loop: clear the doorbell (an acquire, so a ring
 * after it ends the idle wait that follows), smlm_run() with fuel and
 * deadline, and write out the trace records collected.  Returns 0 with
 * *result what smlm_run() returned; the errno value of the trace write that
 * failed, *result set as well and the records kept for the next write;
 * EINVAL, running nothing, on a port with no engine (before
 * smlm_posix_init() or once quiet); and in logical time ECANCELED, running
 * nothing, once the run has departed from its schedule
 * (smlm_posix_schedule_status), so a loop that repeats its runs ends.
 */
int	smlm_posix_run(smlm_posix_t *p, uint32_t fuel, uint64_t deadline,
	    smlm_result_t *result);

/*
 * The doorbell.  ring() makes the next or current idle wait return; it is
 * a release, and safe in a signal handler.  idle() waits until the clock
 * reaches wake or the doorbell rings, whichever is first, and returns at
 * once if either has happened since the last run cleared it; in logical
 * time it never waits.  A return is a hint: the loop rechecks.
 */
void	smlm_posix_ring(smlm_posix_t *p);
void	smlm_posix_idle(smlm_posix_t *p, uint64_t wake);

/*
 * Write the trace records collected since the last write to the trace
 * file: each run does, and the host does once at the end, for the records
 * of its calls after the last run.  Returns 0, or the errno value of the
 * write that failed, and then the records stay collected.
 */
int	smlm_posix_flush(smlm_posix_t *p);

/*
 * Whether the trace sink has refused a record.  The trace then ends with
 * overflow (design section 17), or is empty when the record refused was the
 * first, and every record after it is dropped: the trace is partial, which
 * the host reports.  False on a port with no sink.
 */
bool	smlm_posix_trace_partial(const smlm_posix_t *p);

/*
 * In logical time, the schedule's state and the index of the next intake
 * the run would take (the one that departed, unless FOLLOWED).  A run that
 * followed its schedule to the end has FOLLOWED and *next equal to count.
 */
uint32_t	smlm_posix_schedule_status(const smlm_posix_t *p, size_t *next);

/*
 * Make the port quiet (design section 14, "Quiescence"): the alarm thread is
 * stopped and joined and the port drops its engine pointer, so nothing of
 * the port calls the engine again.  Idempotent.
 */
void	smlm_posix_quiet(smlm_posix_t *p);

/* Make the port quiet, close its descriptors and free it. */
void	smlm_posix_destroy(smlm_posix_t *p);

#ifdef __cplusplus
}
#endif

#endif /* SMLM_POSIX_H */
