/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What wakes an idle engine under Zephyr: a post from a handler, one from a
 * thread, and the wake time, each before the idle, while it is entered and
 * while it lasts (port_test.h gives the frame).
 *
 * The source posts a numbered record to queue 0, and the port rings.  The
 * engine thread takes each record from the engine's ring behind a run that
 * admitted it.  A wake that is lost leaves the idle, which has no wake time
 * then, waiting for good, and the runner's deadline ends the run.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "engine.h"
#include "port_test.h"
#include "ring.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "test_source.h"

enum {
	RECORDS = 4,
	KIND = 0x5e,
	/* The steps of a sweep over a tick's edge, and their loops. */
	STEPS = 256,
	STEP_LOOPS = 4,
	ROUNDS = 64,
	ENOUGH = 4,
	/* The most that an idle may end behind its wake time. */
	LATE_US = 64 + SMLM_ZEPHYR_TEST_LATER_US,
	POSTS = 200,
};

static smlm_engine_t *engine;

/* The posts made and those refused; only the source writes them. */
static _Atomic uint32_t posts;
static _Atomic uint32_t refusals;

/* The records taken, which are every one posted before. */
static uint32_t taken;

static uint32_t
posted(void)
{
	return (atomic_load_explicit(&posts, memory_order_relaxed));
}

/* Nothing turns the shared tests' device on. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}

/* The source's work, in its own context. */
static void
post(void)
{
	const smlm_event_t event = { .kind = KIND, .value = posted() };

	if (!smlm_zephyr_post(0, &event))
		atomic_store_explicit(&refusals, 1, memory_order_relaxed);
	atomic_store_explicit(&posts, event.value + 1, memory_order_relaxed);
}

/* One turn of the host loop: clear, run, and the records it admitted. */
static bool
turn(const char *name)
{
	smlm_event_t event;
	smlm_result_t result;

	smlm_zephyr_doorbell_clear();
	result = smlm_run(engine, 1000, SMLM_NEVER);
	if (result.reason != SMLM_RUN_IDLE)
		return (smlm_port_test_fail(name, "run's reason",
		    result.reason));
	while (smlm_ring_take(smlm_engine_ring(engine, 0), RECORDS, &event)) {
		if (event.kind != KIND || event.value != taken)
			return (smlm_port_test_fail(name, "record",
			    event.value));
		taken++;
	}
	return (true);
}

/* Whether the last idle returned for a post, which the next run then has. */
static bool
served(const char *name, uint32_t before)
{
	if (posted() != before + 1)
		return (smlm_port_test_fail(name, "woke without the post", 0));
	if (!turn(name))
		return (false);
	return (taken == before + 1 ||
	    smlm_port_test_fail(name, "not admitted", taken));
}

/* The post comes while the thread waits. */
static bool
test_asleep(const char *name, bool by_thread)
{
	uint32_t before = posted();

	if (!turn(name))
		return (false);
	smlm_zephyr_source_at(smlm_zephyr_now() +
	    smlm_zephyr_ticks_of(320), by_thread, post);
	smlm_zephyr_idle_until(SMLM_NEVER);
	return (served(name, before));
}

/* The post comes behind the run and before the idle. */
static bool
test_before_idle(const char *name, bool by_thread)
{
	uint32_t before = posted();

	if (!turn(name))
		return (false);
	smlm_zephyr_source_at(smlm_zephyr_now(), by_thread, post);
	while (posted() == before)
		;
	smlm_zephyr_idle_until(SMLM_NEVER);
	return (served(name, before));
}

/*
 * The post is due before the idle is entered and held back by the mask, which
 * the kernel opens only once the thread waits.
 */
static bool
test_in_the_window(const char *name, bool by_thread)
{
	uint32_t before = posted(), masked, key;
	uint64_t at;

	if (!turn(name))
		return (false);
	key = smlm_zephyr_mask();
	at = smlm_zephyr_now();
	smlm_zephyr_source_at(at, by_thread, post);
	while (smlm_zephyr_now() < at + smlm_zephyr_ticks_of(96))
		;
	masked = posted();
	smlm_zephyr_idle_until(SMLM_NEVER);
	smlm_zephyr_unmask(key);
	if (masked != before)
		return (smlm_port_test_fail(name, "posted through the mask",
		    0));
	return (served(name, before));
}

/* Waits for the clock's next edge, which it returns. */
static uint64_t
next_edge(void)
{
	uint64_t now = smlm_zephyr_now(), edge;

	do
		edge = smlm_zephyr_now();
	while (edge == now);
	return (edge);
}

/* Until the clock reaches a time, and then loops of a few cycles. */
static void
wait_past(uint64_t at, uint32_t loops)
{
	while (smlm_zephyr_now() < at)
		;
	for (volatile uint32_t i = 0; i < loops; i++)
		;
}

/* Where the posts of a sweep fell. */
typedef struct fallen {
	uint32_t	before_run;	/* admitted by the run */
	uint32_t	before_idle;	/* behind that, and before the idle */
	uint32_t	behind;		/* once in the idle, or later */
} fallen_t;

/* One post, due while the engine thread spins, runs or enters its idle. */
static bool
sweep_step(const char *name, bool by_thread, uint32_t loops, fallen_t *fallen)
{
	uint32_t before = posted(), late;
	uint64_t edge;

	if (!turn(name))
		return (false);
	edge = next_edge();
	smlm_zephyr_source_at(edge + smlm_zephyr_ticks_of(64), by_thread,
	    post);
	wait_past(edge + smlm_zephyr_ticks_of(32), loops);
	if (!turn(name))
		return (false);
	late = posted();
	if (taken != before) {
		fallen->before_run++;
		return (true);
	}
	if (late != before)
		fallen->before_idle++;
	else
		fallen->behind++;
	smlm_zephyr_idle_until(SMLM_NEVER);
	return (served(name, before));
}

/*
 * The post moves in small steps over the run, the idle's own test and its
 * wait, round after round until enough of them fell on each side of both: few
 * of a round do, since the kernel fires a timer within a tick of its time.
 */
static bool
test_sweep(const char *name, bool by_thread)
{
	fallen_t fallen = { 0 };

	for (uint32_t round = 0; round < ROUNDS; round++) {
		for (uint32_t step = 0; step < STEPS; step++)
			if (!sweep_step(name, by_thread,
			    step * STEP_LOOPS + round % STEP_LOOPS, &fallen))
				return (false);
		if (fallen.before_run >= ENOUGH &&
		    fallen.before_idle >= ENOUGH && fallen.behind >= ENOUGH)
			break;
	}
	smlm_port_test_value(name, "posts before the run", fallen.before_run);
	smlm_port_test_value(name, "posts before the idle",
	    fallen.before_idle);
	smlm_port_test_value(name, "posts behind it", fallen.behind);
	return ((fallen.before_run >= ENOUGH &&
	    fallen.before_idle >= ENOUGH && fallen.behind >= ENOUGH) ||
	    smlm_port_test_fail(name, "too few on a side", 0));
}

/* The earlier of the wake time and the post ends the idle, in either order. */
static bool
test_first_of_two(const char *name, bool by_thread)
{
	uint32_t before = posted();
	uint64_t at;

	if (!turn(name))
		return (false);
	at = smlm_zephyr_now() + smlm_zephyr_ticks_of(640);
	smlm_zephyr_source_at(at + 32 * smlm_port_test_ms, by_thread, post);
	smlm_zephyr_idle_until(at);
	if (smlm_zephyr_now() < at || posted() != before)
		return (smlm_port_test_fail(name, "not the wake time's", 0));
	at = smlm_zephyr_now() + smlm_zephyr_ticks_of(640);
	smlm_zephyr_source_at(at, by_thread, post);
	smlm_zephyr_idle_until(at + 320 * smlm_port_test_ms);
	if (smlm_zephyr_now() >= at + 320 * smlm_port_test_ms)
		return (smlm_port_test_fail(name, "not the post's", 0));
	return (served(name, before));
}

/*
 * A time that has passed, or passes while the idle is entered, does not hold
 * it for longer than LATE_US from there, and no idle ends before its time.
 */
static bool
test_wake_time(void)
{
	const char *name = "wake_time";
	const uint64_t most = smlm_zephyr_ticks_of(LATE_US);
	uint64_t latest, began;

	smlm_zephyr_doorbell_clear();
	began = smlm_zephyr_now();
	smlm_zephyr_idle_until(0);
	smlm_zephyr_idle_until(began);
	latest = smlm_zephyr_now() - began;
	for (uint32_t step = 0; step < STEPS; step++) {
		uint64_t edge = next_edge(), wake, ended;

		wake = edge + smlm_zephyr_ticks_of(32);
		wait_past(edge, step * STEP_LOOPS);
		began = smlm_zephyr_now();
		smlm_zephyr_idle_until(wake);
		ended = smlm_zephyr_now();
		if (ended < wake)
			return (smlm_port_test_fail(name, "early", step));
		if (wake > began)
			began = wake;
		if (ended - began > latest)
			latest = ended - began;
	}
	smlm_port_test_value(name, "ticks late at most", (uint32_t)latest);
	return (latest <= most || smlm_port_test_fail(name, "late", 0));
}

/* A host loop that serves posts from both contexts, and waits between them. */
static bool
test_host_loop(void)
{
	const char *name = "host_loop";
	uint32_t first = posted(), asked = 0, idles = 0;

	while (taken - first < POSTS) {
		if (posted() - first == asked && asked < POSTS) {
			smlm_zephyr_source_at(smlm_zephyr_now() +
			    asked % 8 * smlm_zephyr_ticks_of(32), asked % 2 != 0, post);
			asked++;
		}
		if (!turn(name))
			return (false);
		if (taken - first == asked)
			continue;
		smlm_zephyr_idle_until(SMLM_NEVER);
		idles++;
	}
	smlm_port_test_value(name, "idles", idles);
	return ((idles != 0 && idles <= 2 * POSTS) ||
	    smlm_port_test_fail(name, "idles", idles));
}

/* Each case by a handler and by a thread. */
static bool
test_each(const char *handler, const char *thread,
    bool (*test)(const char *name, bool by_thread))
{
	return (smlm_port_test_report(handler, test(handler, false)) &&
	    smlm_port_test_report(thread, test(thread, true)));
}

bool
smlm_port_test_run(void)
{
	bool ok;

	engine = smlm_port_test_engine(&(const smlm_config_t){ .apps = 1,
	    .queues = 1, .queue_records = RECORDS });
	if (engine == NULL)
		return (false);
	ok = test_each("handler_asleep", "thread_asleep", test_asleep) &&
	    test_each("handler_before_idle", "thread_before_idle",
	    test_before_idle) &&
	    test_each("handler_in_the_window", "thread_in_the_window",
	    test_in_the_window) &&
	    test_each("handler_sweep", "thread_sweep", test_sweep) &&
	    test_each("handler_first_of_two", "thread_first_of_two",
	    test_first_of_two) &&
	    smlm_port_test_report("wake_time", test_wake_time()) &&
	    smlm_port_test_report("host_loop", test_host_loop());
	if (atomic_load_explicit(&refusals, memory_order_relaxed) != 0)
		ok = smlm_port_test_fail("posts", "refused", 0);
	smlm_zephyr_source_off();
	smlm_zephyr_quiesce();
	return (ok);
}
