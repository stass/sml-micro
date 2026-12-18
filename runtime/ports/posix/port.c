/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The POSIX port (smlm_posix.h; design sections 14 and 21).
 *
 * The port's one waiting primitive is the bell: an atomic flag and a pipe of
 * the port's own.  Ringing sets the flag and, when it was clear, writes one
 * byte; waiting polls the pipe until the flag is set or a time is reached.
 * Ringing makes no call that can wait (the write end is non-blocking, and a
 * full pipe already wakes the waiter) and is safe in a signal handler.  A
 * bell has one waiter, which clears it; a ring that lands between the clear
 * and the wait leaves the flag set or a byte in the pipe, so no ring is lost.
 * A byte without the flag, from a ring that a clear overtook, only wakes the
 * waiter early, which drains it and rechecks.
 *
 * Two bells: the doorbell, which the host loop waits on in smlm_posix_idle(),
 * and in real time the alarm bell, which wakes the alarm thread when the
 * engine arms.  The alarm thread is the port's only thread: arming stores the
 * time and rings, and the thread requests the stop once the clock has reached
 * the time it reads.  The armed time is an atomic word that both sides change
 * only by store and compare-exchange, so a firing that races a new arming is
 * either the old one, which design section 14 allows as stale, or none.
 *
 * Waits are sliced at WAIT_SLICE_MS: poll() measures its timeout on a clock
 * that may stop during a system suspend, so each slice rereads the clock that
 * counts through it, and an alarm whose time passed during a suspend fires
 * within one slice of the resume.
 */

#if defined(__linux__)
#define	_GNU_SOURCE		/* pipe2, CLOCK_BOOTTIME */
#endif

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "port_test.h"
#include "smlm_posix.h"

/*
 * The clock that counts through a system suspend: macOS's CLOCK_MONOTONIC
 * ("will continue to increment while the system is asleep", clock_gettime(3)
 * of macOS 26.6.2), FreeBSD's CLOCK_BOOTTIME ("Increments in SI seconds,
 * even while the system is suspended", clock_gettime(2) of FreeBSD
 * 16-CURRENT) and Linux's CLOCK_BOOTTIME, whose property is unverified
 * (tracker host_os_facts_unverified).
 */
#if defined(__APPLE__)
#define	PORT_CLOCK	CLOCK_MONOTONIC
#else
#define	PORT_CLOCK	CLOCK_BOOTTIME
#endif

#define	NS_PER_S	1000000000u
#define	NS_PER_MS	1000000u
#define	WAIT_SLICE_MS	1000

/* A ring must be one lock-free exchange, to be safe in a signal handler. */
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "the bell's flag is lock-free");

typedef struct bell {
	atomic_uint	rung;
	int		fds[2];		/* read end, write end */
} bell_t;

struct smlm_posix {
	smlm_port_t	 port;
	smlm_engine_t	*engine;	/* null until init and once quiet */
	bool		 made;		/* smlm_posix_init() made the engine */
	bool		 logical;
	bell_t		 doorbell;

	/* Real time: the alarm thread. */
	bell_t		 alarm_bell;
	_Atomic uint64_t armed;		/* SMLM_NEVER: disarmed */
	atomic_bool	 quitting;
	pthread_t	 alarm_thread;
	bool		 alarm_running;

	/* Logical time: the schedule and the next intake. */
	const smlm_posix_intake_t *intakes;
	size_t		 count;
	size_t		 next;
	uint32_t	 status;
	uint64_t	 reading;	/* the last reading now() returned */

	/* The trace sink. */
	int		 trace_fd;	/* -1: none */
	unsigned char	*trace_buf;
	size_t		 trace_cap;
	size_t		 trace_used;
	bool		 trace_refused;	/* the reserve is all that is left */
	bool		 trace_ended;	/* the reserve is taken */
};

/*
 * The clock's reading in nanoseconds.  create() refuses a port whose clock
 * cannot be read, so a later failure is the system's; it reads as zero,
 * which the engine's rule of keeping the larger reading ignores.
 */
static uint64_t
clock_reading(void)
{
	struct timespec ts;

	if (clock_gettime(PORT_CLOCK, &ts) != 0)
		return (0);
	return ((uint64_t)ts.tv_sec * NS_PER_S + (uint64_t)ts.tv_nsec);
}

/* Bells. */

static int
bell_open(bell_t *b)
{
	atomic_init(&b->rung, 0);
#if defined(__APPLE__)
	/*
	 * macOS has no pipe2(): between pipe() and fcntl() an exec in another
	 * thread inherits the pipe (tracker posix_port_pipe_cloexec_window).
	 */
	if (pipe(b->fds) != 0)
		return (errno);
	for (int i = 0; i < 2; i++) {
		if (fcntl(b->fds[i], F_SETFD, FD_CLOEXEC) != 0 ||
		    fcntl(b->fds[i], F_SETFL, O_NONBLOCK) != 0) {
			int error = errno;

			(void)close(b->fds[0]);
			(void)close(b->fds[1]);
			return (error);
		}
	}
#else
	if (pipe2(b->fds, O_CLOEXEC | O_NONBLOCK) != 0)
		return (errno);
#endif
	return (0);
}

static void
bell_close(bell_t *b)
{
	(void)close(b->fds[1]);
	(void)close(b->fds[0]);
}

/* Any thread, or a signal handler: no call here can wait or change errno. */
static void
bell_ring(bell_t *b)
{
	int saved = errno;

	if (atomic_exchange_explicit(&b->rung, 1, memory_order_acq_rel) == 0)
		(void)write(b->fds[1], "", 1);
	errno = saved;
}

/* Empty the pipe; its write end is non-blocking, so this never waits. */
static void
bell_drain(bell_t *b)
{
	unsigned char sink[64];

	while (read(b->fds[0], sink, sizeof(sink)) > 0)
		continue;
}

/* The waiter, before it looks at the state the rings announce. */
static void
bell_clear(bell_t *b)
{
	atomic_exchange_explicit(&b->rung, 0, memory_order_acq_rel);
	bell_drain(b);
}

/* The waiter: until the bell rings or the clock reaches until. */
static void
bell_wait(bell_t *b, uint64_t until)
{
	struct pollfd pfd = { .fd = b->fds[0], .events = POLLIN };
	uint64_t now, left;
	int ms;

	while (atomic_load_explicit(&b->rung, memory_order_acquire) == 0) {
		now = clock_reading();
		if (until != SMLM_NEVER && now >= until)
			return;
		ms = WAIT_SLICE_MS;
		if (until != SMLM_NEVER) {
			left = until - now;
			if (left / NS_PER_MS < (uint64_t)WAIT_SLICE_MS)
				ms = (int)((left + NS_PER_MS - 1) / NS_PER_MS);
		}
		if (poll(&pfd, 1, ms) > 0)
			bell_drain(b);
	}
}

/* The port functions in real time. */

static uint64_t
real_now(void *ctx)
{
	(void)ctx;
	return (clock_reading());
}

static void
real_alarm(void *ctx, uint64_t at)
{
	smlm_posix_t *p = ctx;

	atomic_store_explicit(&p->armed, at, memory_order_release);
	bell_ring(&p->alarm_bell);
}

/*
 * Whether the clock has reached an armed time.  The seeds, which a test
 * build alone defines, make the alarm never fire or fire at once.
 */
static bool
due(uint64_t at)
{
#if defined(SMLM_POSIX_SEED_ALARM_NEVER)
	(void)at;
	return (false);
#elif defined(SMLM_POSIX_SEED_ALARM_EARLY)
	(void)at;
	return (true);
#else
	return (clock_reading() >= at);
#endif
}

/*
 * The alarm thread.  It clears its bell before it reads the armed time, so an
 * arming after the read rings a bell the wait sees.  The compare-exchange
 * fires only the arming it read: a new arming in between makes it fail and
 * the loop reads again.
 */
static void *
alarm_main(void *arg)
{
	smlm_posix_t *p = arg;
	uint64_t at;

	for (;;) {
		bell_clear(&p->alarm_bell);
		if (atomic_load_explicit(&p->quitting, memory_order_acquire))
			break;
		at = atomic_load_explicit(&p->armed, memory_order_acquire);
		if (at != SMLM_NEVER && due(at)) {
			if (atomic_compare_exchange_strong_explicit(&p->armed,
			    &at, SMLM_NEVER, memory_order_acq_rel,
			    memory_order_acquire))
				smlm_request_stop(p->engine);
			continue;
		}
		bell_wait(&p->alarm_bell, at);
	}
	return (NULL);
}

/* The port functions in logical time. */

/*
 * The run departed from its schedule at the next intake: stop it, keep the
 * clock where it was, and take nothing more from the schedule.
 */
static void
depart(smlm_posix_t *p, uint32_t status)
{
	p->status = status;
	if (p->engine != NULL)
		smlm_request_stop(p->engine);
}

/*
 * An observation takes the next intake, which must be a reading, and posts
 * the records the schedule admits with it, in order.
 */
static uint64_t
logical_now(void *ctx)
{
	smlm_posix_t *p = ctx;
	const smlm_posix_intake_t *in;

	if (p->status != SMLM_POSIX_FOLLOWED)
		return (p->reading);
	if (p->next == p->count || p->intakes[p->next].kind != SMLM_POSIX_OBSERVE) {
		depart(p, SMLM_POSIX_DIVERGED);
		return (p->reading);
	}
	p->reading = p->intakes[p->next++].value;
	while (p->engine != NULL && p->next < p->count &&
	    p->intakes[p->next].kind == SMLM_POSIX_POST) {
		in = &p->intakes[p->next];
		if (!smlm_post_isr(p->engine, in->queue, in->event)) {
			depart(p, SMLM_POSIX_REFUSED);
			break;
		}
		p->next++;
	}
	return (p->reading);
}

/* The alarm never fires by itself; a stop comes from the schedule. */
static void
logical_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	(void)at;
}

/*
 * A stop is the schedule's when the run has spent exactly the fuel it
 * records.  A stop the run passes is left for the next observation, which
 * finds it in the way.
 */
static void
logical_poll(void *ctx, uint32_t spent)
{
	smlm_posix_t *p = ctx;
	const smlm_posix_intake_t *in;

	if (p->status != SMLM_POSIX_FOLLOWED || p->next == p->count)
		return;
	in = &p->intakes[p->next];
	if (in->kind == SMLM_POSIX_STOP && in->value == spent) {
		p->next++;
		smlm_request_stop(p->engine);
	}
}

/*
 * The trace sink.  It refuses a record that would leave less than the
 * reserve (SMLM_TRACE_SINK_RESERVE), then takes the one record that
 * follows into the reserve, and refuses everything after it.
 */
static bool
sink_trace(void *ctx, const void *bytes, size_t count)
{
	smlm_posix_t *p = ctx;
	size_t room = p->trace_cap - p->trace_used;

	if (p->trace_ended)
		return (false);
	if (p->trace_refused) {
		p->trace_ended = true;
		if (count > room)
			return (false);
	} else if (room < SMLM_TRACE_SINK_RESERVE ||
	    count > room - SMLM_TRACE_SINK_RESERVE) {
		p->trace_refused = true;
		return (false);
	}
	memcpy(p->trace_buf + p->trace_used, bytes, count);
	p->trace_used += count;
	return (true);
}

/* Creation and the host's calls. */

static int
create(smlm_posix_t **out, bool logical)
{
	struct timespec ts;
	smlm_posix_t *p;
	int error;


	if (clock_gettime(PORT_CLOCK, &ts) != 0)
		return (errno);
	p = calloc(1, sizeof(*p));
	if (p == NULL)
		return (ENOMEM);
	p->logical = logical;
	p->trace_fd = -1;
	atomic_init(&p->armed, SMLM_NEVER);
	atomic_init(&p->quitting, false);
	error = bell_open(&p->doorbell);
	if (error == 0 && !logical) {
		error = bell_open(&p->alarm_bell);
		if (error != 0)
			bell_close(&p->doorbell);
	}
	if (error != 0) {
		free(p);
		return (error);
	}
	p->port.ctx = p;
	*out = p;
	return (0);
}

int
smlm_posix_create_real(smlm_posix_t **out)
{
	int error;

	error = create(out, false);
	if (error != 0)
		return (error);
	(*out)->port.now = real_now;
	(*out)->port.alarm = real_alarm;
	(*out)->port.tick_hz = NS_PER_S;
	return (0);
}

/*
 * A schedule is checked whole before the port takes it: every intake of a
 * known kind, every record after an observation and with its bytes.
 */
static bool
schedule_valid(const smlm_posix_intake_t *intakes, size_t count)
{
	bool observed = false;

	if (intakes == NULL)
		return (count == 0);
	for (size_t i = 0; i < count; i++) {
		switch (intakes[i].kind) {
		case SMLM_POSIX_OBSERVE:
			observed = true;
			break;
		case SMLM_POSIX_POST:
			if (!observed || intakes[i].event == NULL)
				return (false);
			break;
		case SMLM_POSIX_STOP:
			break;
		default:
			return (false);
		}
	}
	return (true);
}

int
smlm_posix_create_logical(smlm_posix_t **out, uint32_t tick_hz,
    const smlm_posix_intake_t *intakes, size_t count)
{
	int error;

	if (!schedule_valid(intakes, count))
		return (EINVAL);
	error = create(out, true);
	if (error != 0)
		return (error);
	(*out)->port.now = logical_now;
	(*out)->port.alarm = logical_alarm;
	(*out)->port.poll = logical_poll;
	(*out)->port.tick_hz = tick_hz;
	(*out)->intakes = intakes;
	(*out)->count = count;
	return (0);
}

int
smlm_posix_trace_to(smlm_posix_t *p, const char *path, size_t capacity)
{
	if (p->made || p->trace_fd != -1 ||
	    capacity <= SMLM_TRACE_SINK_RESERVE)
		return (EINVAL);
	p->trace_buf = malloc(capacity);
	if (p->trace_buf == NULL)
		return (ENOMEM);
	p->trace_fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW |
	    O_CLOEXEC, S_IRUSR | S_IWUSR);
	if (p->trace_fd == -1) {
		int error = errno;

		free(p->trace_buf);
		p->trace_buf = NULL;
		return (error);
	}
	p->trace_cap = capacity;
	p->port.trace = sink_trace;
	return (0);
}

#ifdef SMLM_POSIX_TESTING
/* Only the port's test build has it (port_test.h). */
const smlm_port_t *
smlm_posix_port(const smlm_posix_t *p)
{
	return (&p->port);
}
#endif

/*
 * The thread is created with every signal blocked, so it inherits a full
 * mask and handles no signal meant for the program (design section 21).
 * The port is marked as having made its engine before smlm_init(), so
 * neither a refusal nor a thread that cannot be created lets it make a
 * second: a refused smlm_init() may already have used the port, taken a
 * reading from its schedule or put a record in its sink, so a second
 * engine would start from a port that is no longer new.
 */
int
smlm_posix_init(smlm_posix_t *p, smlm_engine_t **out,
    const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
    smlm_err *refused)
{
	sigset_t all, old;
	smlm_engine_t *e;
	int error;

	*refused = SMLM_OK;
	if (p->made)
		return (EBUSY);
	p->made = true;
	*refused = smlm_init(&e, arenas, count, cfg, &p->port);
	if (*refused != SMLM_OK)
		return (EINVAL);
	/* Stored before the thread starts, which orders it for the thread. */
	p->engine = e;
	if (!p->logical) {
		(void)sigfillset(&all);
		(void)pthread_sigmask(SIG_SETMASK, &all, &old);
		error = pthread_create(&p->alarm_thread, NULL, alarm_main, p);
		(void)pthread_sigmask(SIG_SETMASK, &old, NULL);
		if (error != 0) {
			p->engine = NULL;
			return (error);
		}
		p->alarm_running = true;
	}
	*out = e;
	return (0);
}

int
smlm_posix_run(smlm_posix_t *p, uint32_t fuel, uint64_t deadline,
    smlm_result_t *result)
{
	if (p->engine == NULL)
		return (EINVAL);
	if (p->status != SMLM_POSIX_FOLLOWED)
		return (ECANCELED);
	bell_clear(&p->doorbell);
	*result = smlm_run(p->engine, fuel, deadline);
	return (p->trace_fd != -1 ? smlm_posix_flush(p) : 0);
}

void
smlm_posix_ring(smlm_posix_t *p)
{
	bell_ring(&p->doorbell);
}

void
smlm_posix_idle(smlm_posix_t *p, uint64_t wake)
{
	if (p->logical)
		return;
	bell_wait(&p->doorbell, wake);
}

int
smlm_posix_flush(smlm_posix_t *p)
{
	size_t done = 0;
	ssize_t n;

	while (done < p->trace_used) {
		n = write(p->trace_fd, p->trace_buf + done,
		    p->trace_used - done);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0) {
			int error = n < 0 ? errno : EIO;

			memmove(p->trace_buf, p->trace_buf + done,
			    p->trace_used - done);
			p->trace_used -= done;
			return (error);
		}
		done += (size_t)n;
	}
	p->trace_used = 0;
	return (0);
}

bool
smlm_posix_trace_partial(const smlm_posix_t *p)
{
	return (p->trace_refused);
}

uint32_t
smlm_posix_schedule_status(const smlm_posix_t *p, size_t *next)
{
	*next = p->next;
	return (p->status);
}

void
smlm_posix_quiet(smlm_posix_t *p)
{
	if (p->alarm_running) {
		atomic_store_explicit(&p->quitting, true, memory_order_release);
		bell_ring(&p->alarm_bell);
		(void)pthread_join(p->alarm_thread, NULL);
		p->alarm_running = false;
	}
	p->engine = NULL;
}

void
smlm_posix_destroy(smlm_posix_t *p)
{
	smlm_posix_quiet(p);
	if (p->trace_fd != -1)
		(void)close(p->trace_fd);
	free(p->trace_buf);
	if (!p->logical)
		bell_close(&p->alarm_bell);
	bell_close(&p->doorbell);
	free(p);
}
