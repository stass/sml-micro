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
 * The host loop of design section 14 on this port:
 *
 *	smlm_posix_clear(p);
 *	result = smlm_run(e, fuel, deadline);
 *	smlm_posix_flush(p);			(when tracing)
 *	smlm_posix_idle(p, result.wake);
 *
 * Calls and their threads.  smlm_posix_ring() may be called from any thread
 * and from a signal handler.  Every other function is called by the host
 * program's engine thread, between calls of the engine.
 *
 * Lifetime.  create, then smlm_init() with smlm_posix_port(), then
 * smlm_posix_attach() with the engine before smlm_start(); at the end
 * smlm_posix_quiet() before the arenas are reused or released, then
 * smlm_posix_destroy().
 *
 * This header and the port are plain C11 with POSIX threads, so a host's own
 * toolchain compiles them (design section 14, "Building the runtime").
 */

#ifndef SMLM_POSIX_H
#define SMLM_POSIX_H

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
 * refuses.  Called before smlm_init(), which copies the port.
 */
int	smlm_posix_trace_to(smlm_posix_t *p, const char *path, size_t capacity);

/* The port structure for smlm_init(), which copies it. */
const smlm_port_t	*smlm_posix_port(const smlm_posix_t *p);

/*
 * Hand the port the engine that smlm_init() made, and in real time start the
 * alarm thread.  Called once, after smlm_init() and before smlm_start().
 * Returns 0, EINVAL for a second call, or the errno value of a thread that
 * cannot be created, and then no engine may run on the port.  The thread is
 * created while the calling thread blocks every signal for the moment.
 */
int	smlm_posix_attach(smlm_posix_t *p, smlm_engine_t *e);

/*
 * The doorbell.  ring() makes the next or current idle wait return; it is
 * a release, and safe in a signal handler.  clear(), before each run, is an
 * acquire.  idle() waits until the clock reaches wake or the doorbell rings,
 * whichever is first, and returns at once if either has happened; in
 * logical time it never waits.  A return is a hint: the loop rechecks.
 */
void	smlm_posix_ring(smlm_posix_t *p);
void	smlm_posix_clear(smlm_posix_t *p);
void	smlm_posix_idle(smlm_posix_t *p, uint64_t wake);

/*
 * Write the trace records collected since the last flush to the trace file.
 * Returns 0, or the errno value of the write that failed, and then the
 * records stay collected.
 */
int	smlm_posix_flush(smlm_posix_t *p);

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
