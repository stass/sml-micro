/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The POSIX port (smlm_posix.h; design section 21): the clock, the alarm on
 * its thread, the doorbell from a thread and from a signal handler, the trace
 * sink, and logical time from a schedule.  Each case runs an engine on the
 * port where the engine's part shows the port's: a stop the alarm or the
 * schedule requested is the reason the next smlm_run() returns.
 *
 * The suite runs in the plain, sanitizer and ThreadSanitizer builds.  The
 * seeded ports of CMakeLists.txt, an alarm that never fires and one that
 * fires at once, must fail alarm_past_fires and alarm_never_early.
 * No case claims a time bound: a wait for the alarm gives up after
 * GIVE_UP_NS of real time, which only a broken alarm reaches.
 */

/* glibc declares sigaction, nanosleep, mkdtemp, pthread_kill only for POSIX. */
#define	_POSIX_C_SOURCE	200809L
#if defined(__APPLE__)
#define	_DARWIN_C_SOURCE	/* mkdtemp */
#endif

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "port_test.h"
#include "smlm_posix.h"
#include "unit.h"

#define	MS		UINT64_C(1000000)	/* ticks of the real-time port */
#define	GIVE_UP_NS	(5000u * MS)

typedef struct rig {
	smlm_posix_t	*port;
	smlm_engine_t	*engine;
	void		*arena;
} rig_t;

/* An engine of one app slot and no queues, on port p, attached. */
static bool
rig_open(rig_t *r, smlm_posix_t *p)
{
	smlm_config_t cfg = { .apps = 1 };
	smlm_arena_t arena;
	smlm_err refused;
	size_t bytes;

	r->port = p;
	bytes = smlm_required(&cfg, SMLM_MEMORY_NORMAL);
	r->arena = aligned_alloc(SMLM_ARENA_ALIGN, bytes);
	if (r->arena == NULL)
		return (false);
	arena = (smlm_arena_t){ r->arena, bytes, SMLM_MEMORY_NORMAL };
	return (smlm_posix_init(p, &r->engine, &arena, 1, &cfg, &refused) == 0);
}

static void
rig_close(rig_t *r)
{
	smlm_posix_quiet(r->port);
	smlm_posix_destroy(r->port);
	free(r->arena);
}

static uint64_t
port_now(const smlm_posix_t *p)
{
	const smlm_port_t *port = smlm_posix_port(p);

	return (port->now(port->ctx));
}

static void
port_alarm(const smlm_posix_t *p, uint64_t at)
{
	const smlm_port_t *port = smlm_posix_port(p);

	port->alarm(port->ctx, at);
}

static void
sleep_ms(unsigned ms)
{
	struct timespec ts = { 0, (long)ms * 1000000L };

	while (nanosleep(&ts, &ts) != 0 && errno == EINTR)
		continue;
}

/*
 * Arm the alarm for at and run the engine until a run returns STOP, or until
 * GIVE_UP_NS have passed.  Returns whether a run stopped.
 *
 * These runs hand out nothing, so the engine never arms; the case arms before
 * each run in its place.  Every return consumes the stop flag, STOP or not
 * (design section 11, "The stop flag"), and a firing is one request: one the
 * alarm thread stores after a run's last poll and before its exchange is
 * consumed by a run that returns IDLE.  Arming again makes the port fire
 * again, at once if at has passed.
 */
static bool
run_until_stop(rig_t *r, uint64_t at)
{
	uint64_t give_up = port_now(r->port) + GIVE_UP_NS;
	smlm_result_t result;

	while (port_now(r->port) < give_up) {
		port_alarm(r->port, at);
		result = smlm_run(r->engine, 0, SMLM_NEVER);
		if (result.reason == SMLM_RUN_STOP)
			return (true);
		sleep_ms(1);
	}
	return (false);
}

/* The clock counts nanoseconds and never decreases. */
static void
real_clock_counts_nanoseconds(smlm_unit_t *unit)
{
	smlm_posix_t *p;
	uint64_t a, b;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK_EQ(unit, smlm_posix_port(p)->tick_hz, 1000000000);
	a = port_now(p);
	sleep_ms(2);
	b = port_now(p);
	smlm_posix_destroy(p);
	SMLM_CHECK(unit, b >= a + 2 * MS);
}

/* An alarm armed for a time that has passed fires at once. */
static void
alarm_past_fires(smlm_unit_t *unit)
{
	smlm_posix_t *p;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK(unit, rig_open(&r, p));
	SMLM_CHECK(unit, run_until_stop(&r, 1));
	rig_close(&r);
}

/*
 * An alarm fires no earlier than its time: the reading after the run it
 * stopped has reached it.  The alarm thread read the clock at or past the
 * time before it requested the stop, and the clock is one for every thread.
 */
static void
alarm_waits_for_its_time(smlm_unit_t *unit)
{
	smlm_posix_t *p;
	uint64_t at;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK(unit, rig_open(&r, p));
	at = port_now(p) + 50 * MS;
	SMLM_CHECK(unit, run_until_stop(&r, at));
	SMLM_CHECK(unit, port_now(p) >= at);
	rig_close(&r);
}

/*
 * An alarm an hour away has not fired after a pause: a seed that fires at
 * once fails here whatever the host's load.
 */
static void
alarm_never_early(smlm_unit_t *unit)
{
	smlm_posix_t *p;
	smlm_result_t result;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK(unit, rig_open(&r, p));
	port_alarm(p, port_now(p) + 3600000u * MS);
	sleep_ms(100);
	result = smlm_run(r.engine, 0, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, result.reason, SMLM_RUN_IDLE);
	rig_close(&r);
}

/*
 * Arming replaces the armed time, and SMLM_NEVER disarms.  A disarm that
 * comes after the first time has passed, on a loaded host, may find the
 * alarm already fired; the case then only consumes that stop.
 */
static void
alarm_rearm_replaces(smlm_unit_t *unit)
{
	smlm_posix_t *p;
	smlm_result_t result;
	uint64_t first;
	bool late;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK(unit, rig_open(&r, p));
	first = port_now(p) + 20 * MS;
	port_alarm(p, first);
	port_alarm(p, SMLM_NEVER);
	late = port_now(p) >= first;
	sleep_ms(60);
	result = smlm_run(r.engine, 0, SMLM_NEVER);
	if (!late)
		SMLM_CHECK_EQ(unit, result.reason, SMLM_RUN_IDLE);
	port_alarm(p, port_now(p) + 3600000u * MS);
	SMLM_CHECK(unit, run_until_stop(&r, port_now(p) + 10 * MS));
	rig_close(&r);
}

/* Quiet joins a thread that waits for a far alarm, and fires nothing. */
static void
alarm_quiet_while_armed(smlm_unit_t *unit)
{
	smlm_posix_t *p;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK(unit, rig_open(&r, p));
	port_alarm(p, port_now(p) + 3600000u * MS);
	smlm_posix_quiet(p);
	SMLM_CHECK_EQ(unit, smlm_run(r.engine, 0, SMLM_NEVER).reason,
	    SMLM_RUN_IDLE);
	rig_close(&r);
}

/*
 * An idle wait returns at once after a ring, and at its wake time once a
 * run has cleared the ring.
 */
static void
doorbell_ring_before_wait(smlm_unit_t *unit)
{
	smlm_result_t result;
	smlm_posix_t *p;
	uint64_t wake;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK(unit, rig_open(&r, p));
	smlm_posix_ring(p);
	wake = port_now(p) + GIVE_UP_NS;
	smlm_posix_idle(p, wake);
	SMLM_CHECK(unit, port_now(p) < wake);
	SMLM_CHECK_EQ(unit, smlm_posix_run(p, 0, SMLM_NEVER, &result), 0);
	wake = port_now(p) + 30 * MS;
	smlm_posix_idle(p, wake);
	SMLM_CHECK(unit, port_now(p) >= wake);
	rig_close(&r);
}

static void *
ring_later(void *arg)
{
	sleep_ms(20);
	smlm_posix_ring(arg);
	return (NULL);
}

/* A ring from another thread ends a wait with no wake time. */
static void
doorbell_ring_from_thread(smlm_unit_t *unit)
{
	uint64_t give_up;
	smlm_posix_t *p;
	pthread_t t;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK_EQ(unit, pthread_create(&t, NULL, ring_later, p), 0);
	give_up = port_now(p) + GIVE_UP_NS;
	smlm_posix_idle(p, give_up);
	SMLM_CHECK(unit, port_now(p) < give_up);
	SMLM_CHECK_EQ(unit, pthread_join(t, NULL), 0);
	smlm_posix_destroy(p);
}

static smlm_posix_t *signal_port;

static void
ring_on_signal(int sig)
{
	(void)sig;
	smlm_posix_ring(signal_port);
}

static void *
signal_later(void *arg)
{
	sleep_ms(20);
	(void)pthread_kill(*(pthread_t *)arg, SIGUSR1);
	return (NULL);
}

/* A ring from a signal handler on the waiting thread ends its wait. */
static void
doorbell_ring_from_signal(smlm_unit_t *unit)
{
	struct sigaction sa, old;
	pthread_t self, t;
	uint64_t give_up;
	smlm_posix_t *p;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	signal_port = p;
	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = ring_on_signal;
	SMLM_CHECK_EQ(unit, sigaction(SIGUSR1, &sa, &old), 0);
	self = pthread_self();
	SMLM_CHECK_EQ(unit, pthread_create(&t, NULL, signal_later, &self), 0);
	give_up = port_now(p) + GIVE_UP_NS;
	smlm_posix_idle(p, give_up);
	SMLM_CHECK(unit, port_now(p) < give_up);
	SMLM_CHECK_EQ(unit, pthread_join(t, NULL), 0);
	SMLM_CHECK_EQ(unit, sigaction(SIGUSR1, &old, NULL), 0);
	smlm_posix_destroy(p);
}

/* A directory of its own under the system's temporary directory. */
static bool
scratch_path(char dir[], size_t dir_bytes, char path[], size_t path_bytes)
{
	const char *tmp = getenv("TMPDIR");

	if (tmp == NULL || tmp[0] == '\0')
		tmp = "/tmp";
	if ((size_t)snprintf(dir, dir_bytes, "%s/smlm-posix-XXXXXX", tmp) >=
	    dir_bytes || mkdtemp(dir) == NULL)
		return (false);
	return ((size_t)snprintf(path, path_bytes, "%s/trace", dir) <
	    path_bytes);
}

/*
 * The sink takes records until one would leave less than its reserve,
 * refuses that one, takes the next into the reserve, which holds exactly an
 * overflow record (SMLM_TRACE_SINK_RESERVE), and refuses everything after;
 * the port reports the trace partial from the first refusal, and through
 * every flush.  A flush writes exactly what it took, to a file readable
 * only by its user, which the port created new.
 */
static void
trace_sink_to_file(smlm_unit_t *unit)
{
	enum { RESERVE = SMLM_TRACE_SINK_RESERVE };
	unsigned char rec[40], back[256];
	char dir[512], path[600];
	const smlm_port_t *port;
	smlm_posix_t *p, *q;
	struct stat st;
	int fd;

	for (size_t i = 0; i < sizeof(rec); i++)
		rec[i] = (unsigned char)i;
	SMLM_CHECK(unit, scratch_path(dir, sizeof(dir), path, sizeof(path)));
	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK_EQ(unit, smlm_posix_trace_to(p, path, RESERVE), EINVAL);
	/* Beside the reserve, room for two records of 40 and no more. */
	SMLM_CHECK_EQ(unit, smlm_posix_trace_to(p, path, RESERVE + 80), 0);
	port = smlm_posix_port(p);
	SMLM_CHECK(unit, port->trace(port->ctx, rec, 40));
	SMLM_CHECK(unit, port->trace(port->ctx, rec, 40));
	SMLM_CHECK(unit, !smlm_posix_trace_partial(p));
	SMLM_CHECK(unit, !port->trace(port->ctx, rec, 1));
	SMLM_CHECK(unit, smlm_posix_trace_partial(p));
	SMLM_CHECK(unit, port->trace(port->ctx, rec, RESERVE));
	SMLM_CHECK(unit, !port->trace(port->ctx, rec, 1));
	SMLM_CHECK_EQ(unit, smlm_posix_flush(p), 0);
	SMLM_CHECK_EQ(unit, smlm_posix_flush(p), 0);
	SMLM_CHECK(unit, smlm_posix_trace_partial(p));

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&q), 0);
	SMLM_CHECK(unit, !smlm_posix_trace_partial(q));
	SMLM_CHECK_EQ(unit, smlm_posix_trace_to(q, path, 4096), EEXIST);
	smlm_posix_destroy(q);
	smlm_posix_destroy(p);

	SMLM_CHECK_EQ(unit, stat(path, &st), 0);
	SMLM_CHECK_EQ(unit, st.st_mode & 0777, 0600);
	fd = open(path, O_RDONLY);
	SMLM_CHECK(unit, fd >= 0);
	SMLM_CHECK_EQ(unit, read(fd, back, sizeof(back)), 80 + RESERVE);
	(void)close(fd);
	SMLM_CHECK(unit, memcmp(back, rec, 40) == 0);
	SMLM_CHECK(unit, memcmp(back + 40, rec, 40) == 0);
	SMLM_CHECK(unit, memcmp(back + 80, rec, RESERVE) == 0);
	SMLM_CHECK_EQ(unit, unlink(path), 0);
	SMLM_CHECK_EQ(unit, rmdir(dir), 0);
}

/*
 * The port keeps the order of the host's calls: it makes one engine, takes
 * no sink once the engine has copied the port, runs nothing without an
 * engine, before its init or once quiet, and writes out a run's trace
 * records when the run returns.
 */
static void
host_sequence_wrappers(smlm_unit_t *unit)
{
	enum { RESERVE = SMLM_TRACE_SINK_RESERVE };
	static const unsigned char rec[24];
	char dir[512], path[600], other[640];
	const smlm_port_t *port;
	smlm_result_t result;
	smlm_engine_t *e;
	smlm_arena_t arena;
	smlm_err refused;
	struct stat st;
	smlm_posix_t *p;
	rig_t r;

	SMLM_CHECK(unit, scratch_path(dir, sizeof(dir), path, sizeof(path)));
	SMLM_CHECK(unit, (size_t)snprintf(other, sizeof(other), "%s.late", path) <
	    sizeof(other));
	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK_EQ(unit, smlm_posix_run(p, 0, SMLM_NEVER, &result), EINVAL);
	SMLM_CHECK_EQ(unit, smlm_posix_trace_to(p, path, RESERVE + 64), 0);
	SMLM_CHECK(unit, rig_open(&r, p));
	SMLM_CHECK_EQ(unit, smlm_posix_trace_to(p, other, RESERVE + 64),
	    EINVAL);
	arena = (smlm_arena_t){ r.arena, 1, SMLM_MEMORY_NORMAL };
	SMLM_CHECK_EQ(unit, smlm_posix_init(p, &e, &arena, 1,
	    &(smlm_config_t){ .apps = 1 }, &refused), EBUSY);
	SMLM_CHECK_EQ(unit, refused, SMLM_OK);

	port = smlm_posix_port(p);
	SMLM_CHECK(unit, port->trace(port->ctx, rec, sizeof(rec)));
	SMLM_CHECK_EQ(unit, smlm_posix_run(p, 0, SMLM_NEVER, &result), 0);
	SMLM_CHECK_EQ(unit, result.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, stat(path, &st), 0);
	SMLM_CHECK_EQ(unit, st.st_size, sizeof(rec));
	smlm_posix_quiet(p);
	SMLM_CHECK_EQ(unit, smlm_posix_run(p, 0, SMLM_NEVER, &result), EINVAL);
	rig_close(&r);
	SMLM_CHECK(unit, stat(other, &st) != 0);
	SMLM_CHECK_EQ(unit, unlink(path), 0);
	SMLM_CHECK_EQ(unit, rmdir(dir), 0);
}

/*
 * smlm_init()'s refusal is the engine's code, and the port makes no other
 * engine and takes no sink after it: the path is never opened, so a port
 * that took it would answer ENOENT.
 */
static void
host_sequence_init_refused(smlm_unit_t *unit)
{
	smlm_engine_t *e = NULL;
	smlm_arena_t arena = { NULL, 0, SMLM_MEMORY_NORMAL };
	smlm_result_t result;
	smlm_err refused;
	smlm_posix_t *p;

	SMLM_CHECK_EQ(unit, smlm_posix_create_real(&p), 0);
	SMLM_CHECK_EQ(unit, smlm_posix_init(p, &e, &arena, 1,
	    &(smlm_config_t){ .apps = 0 }, &refused), EINVAL);
	SMLM_CHECK(unit, refused != SMLM_OK);
	SMLM_CHECK(unit, e == NULL);
	SMLM_CHECK_EQ(unit, smlm_posix_init(p, &e, &arena, 1,
	    &(smlm_config_t){ .apps = 1 }, &refused), EBUSY);
	SMLM_CHECK_EQ(unit, smlm_posix_trace_to(p, "/nonexistent/smlm-trace",
	    SMLM_TRACE_SINK_RESERVE + 64), EINVAL);
	SMLM_CHECK_EQ(unit, smlm_posix_run(p, 0, SMLM_NEVER, &result), EINVAL);
	smlm_posix_destroy(p);
}

#define	OBSERVE(t)	{ .kind = SMLM_POSIX_OBSERVE, .value = (t) }
#define	STOP(s)		{ .kind = SMLM_POSIX_STOP, .value = (s) }

/*
 * The run takes its readings from the schedule, and its stop at the poll
 * whose spent fuel the schedule records; the alarm and the idle wait do
 * nothing.
 */
static void
logical_follows_schedule(smlm_unit_t *unit)
{
	static const smlm_posix_intake_t schedule[] = {
		OBSERVE(100), STOP(7), OBSERVE(250),
	};
	const smlm_port_t *port;
	smlm_posix_t *p;
	size_t next;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, schedule, 3),
	    0);
	SMLM_CHECK(unit, rig_open(&r, p));
	port = smlm_posix_port(p);
	SMLM_CHECK_EQ(unit, port->tick_hz, 1000);
	port->alarm(port->ctx, 0);
	SMLM_CHECK(unit, port->now(port->ctx) == 100);
	port->poll(port->ctx, 3);
	port->poll(port->ctx, 7);
	smlm_posix_idle(p, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, smlm_run(r.engine, 0, SMLM_NEVER).reason,
	    SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, smlm_posix_schedule_status(p, &next),
	    SMLM_POSIX_FOLLOWED);
	SMLM_CHECK(unit, next == 3);
	rig_close(&r);
}

/*
 * A stop the run passes, and an observation past the schedule's end, are
 * departures: the port stops the run, keeps the clock and names the intake.
 */
static void
logical_departures(smlm_unit_t *unit)
{
	static const smlm_posix_intake_t schedule[] = {
		OBSERVE(100), STOP(7), OBSERVE(250),
	};
	const smlm_port_t *port;
	smlm_result_t result;
	smlm_posix_t *p;
	size_t next;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, schedule, 3),
	    0);
	SMLM_CHECK(unit, rig_open(&r, p));
	port = smlm_posix_port(p);
	SMLM_CHECK(unit, port->now(port->ctx) == 100);
	port->poll(port->ctx, 5);
	SMLM_CHECK_EQ(unit, smlm_run(r.engine, 0, SMLM_NEVER).reason,
	    SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, smlm_posix_schedule_status(p, &next),
	    SMLM_POSIX_DIVERGED);
	SMLM_CHECK(unit, next == 1);
	SMLM_CHECK(unit, port->now(port->ctx) == 100);
	/* A loop that repeats its runs ends: nothing runs after a departure. */
	SMLM_CHECK_EQ(unit, smlm_posix_run(p, 0, SMLM_NEVER, &result),
	    ECANCELED);
	rig_close(&r);

	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, schedule, 1),
	    0);
	SMLM_CHECK(unit, rig_open(&r, p));
	port = smlm_posix_port(p);
	SMLM_CHECK(unit, port->now(port->ctx) == 100);
	SMLM_CHECK_EQ(unit, smlm_run(r.engine, 0, SMLM_NEVER).reason,
	    SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, smlm_posix_schedule_status(p, &next),
	    SMLM_POSIX_DIVERGED);
	SMLM_CHECK(unit, next == 1);
	rig_close(&r);
}

/*
 * A record the schedule admits is posted at its observation; one that its
 * ring refuses, here for a queue the configuration lacks, makes the
 * schedule malformed at that intake.
 */
static void
logical_post_refused(smlm_unit_t *unit)
{
	static const unsigned char record[64];
	const smlm_posix_intake_t schedule[] = {
		OBSERVE(100),
		{ .kind = SMLM_POSIX_POST, .queue = 0,
		    .event = (const smlm_event_t *)(const void *)record },
		OBSERVE(250),
	};
	const smlm_port_t *port;
	smlm_posix_t *p;
	size_t next;
	rig_t r;

	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, schedule, 3),
	    0);
	SMLM_CHECK(unit, rig_open(&r, p));
	port = smlm_posix_port(p);
	SMLM_CHECK(unit, port->now(port->ctx) == 100);
	SMLM_CHECK_EQ(unit, smlm_posix_schedule_status(p, &next),
	    SMLM_POSIX_REFUSED);
	SMLM_CHECK(unit, next == 1);
	SMLM_CHECK(unit, port->now(port->ctx) == 100);
	rig_close(&r);
}

/* A schedule with a malformed intake is refused before the port exists. */
static void
logical_schedule_refused(smlm_unit_t *unit)
{
	static const smlm_posix_intake_t unknown[] = { { .kind = 9 } };
	static const smlm_posix_intake_t early[] = {
		{ .kind = SMLM_POSIX_POST, .event = (const void *)unknown },
	};
	static const smlm_posix_intake_t bare[] = {
		OBSERVE(1), { .kind = SMLM_POSIX_POST },
	};
	smlm_posix_t *p = NULL;

	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, unknown, 1),
	    EINVAL);
	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, early, 1),
	    EINVAL);
	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, bare, 2),
	    EINVAL);
	SMLM_CHECK_EQ(unit, smlm_posix_create_logical(&p, 1000, NULL, 1),
	    EINVAL);
	SMLM_CHECK(unit, p == NULL);
}

static const smlm_unit_case_t cases[] = {

	SMLM_UNIT_CASE(real_clock_counts_nanoseconds),
	SMLM_UNIT_CASE(alarm_past_fires),
	SMLM_UNIT_CASE(alarm_waits_for_its_time),
	SMLM_UNIT_CASE(alarm_never_early),
	SMLM_UNIT_CASE(alarm_rearm_replaces),
	SMLM_UNIT_CASE(alarm_quiet_while_armed),
	SMLM_UNIT_CASE(doorbell_ring_before_wait),
	SMLM_UNIT_CASE(doorbell_ring_from_thread),
	SMLM_UNIT_CASE(doorbell_ring_from_signal),
	SMLM_UNIT_CASE(trace_sink_to_file),
	SMLM_UNIT_CASE(host_sequence_wrappers),
	SMLM_UNIT_CASE(host_sequence_init_refused),
	SMLM_UNIT_CASE(logical_follows_schedule),
	SMLM_UNIT_CASE(logical_departures),
	SMLM_UNIT_CASE(logical_post_refused),
	SMLM_UNIT_CASE(logical_schedule_refused),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
