/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Zephyr port's test firmware, one case each by definition:
 *
 *   SMLM_ZEPHYR_CASE_APP    the firmware's threads and their priorities are
 *                           those of the list below, and a compiled program
 *                           runs on the engine thread and returns what it
 *                           did on the host
 *   SMLM_ZEPHYR_CASE_FAULT  an undefined instruction on the engine thread
 *   SMLM_ZEPHYR_CASE_STACK  a recursion past the engine thread's stack
 *
 * The program's case is the ports' shared one, whose functions of the port
 * are here.  The engine has no alarm yet, so no program of this firmware waits
 * for a time: one that asked for it would fail its run.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_zephyr.h"
#include "smlm_zephyr_run.h"
#include "smlmicro.h"

#ifdef SMLM_ZEPHYR_CASE_APP
#include "port_test.h"

/* The threads of a firmware without a radio, main having ended. */
static const struct {
	const char	*name;
	int32_t		 priority;
} threads[] = {
	{ "idle", 15 },
	{ SMLM_ZEPHYR_THREAD, 14 },
};

enum { THREADS = sizeof(threads) / sizeof(threads[0]) };

static bool
same(const char *a, const char *b)
{
	while (*a != '\0' && *a == *b) {
		a++;
		b++;
	}
	return (*a == *b);
}

/* How many threads were seen, and how many of them the list has. */
struct count {
	uint32_t	seen;
	uint32_t	listed;
};

static void
see(const char *name, int32_t priority, void *context)
{
	struct count *count = context;
	uint32_t before = count->listed;

	count->seen++;
	for (size_t i = 0; i < THREADS; i++)
		if (same(name, threads[i].name) &&
		    priority == threads[i].priority)
			count->listed++;
	smlm_port_test_value("thread", name, (uint32_t)priority);
	if (count->listed == before)
		smlm_port_test_fail("thread not in the list", name,
		    (uint32_t)priority);
}

static bool
test_threads(void)
{
	struct count count = { 0 };

	smlm_zephyr_threads(see, &count);
	if (count.seen != THREADS || count.listed != THREADS)
		return (smlm_port_test_fail("threads", "seen", count.seen));
	return (true);
}

static smlm_engine_t *engine;

uint64_t
smlm_port_test_now(void)
{
	return (smlm_zephyr_now());
}

void
smlm_port_test_pass(void)
{
}

void
smlm_port_test_quiesce(void)
{
	engine = NULL;
}

bool
smlm_port_test_device_fired(void)
{
	return (false);
}

void
smlm_port_test_say(const char *line)
{
	smlm_zephyr_run_say(line);
}

static uint64_t
port_now(void *ctx)
{
	(void)ctx;
	return (smlm_zephyr_now());
}

static bool asked_for_alarm;

static void
port_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	asked_for_alarm |= at != SMLM_NEVER;
}

/* Splits the port's range between the two classes the configuration sizes. */
smlm_err
smlm_port_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	const smlm_port_t port = {
		.now = port_now,
		.alarm = port_alarm,
		.tick_hz = smlm_zephyr_tick_hz,
	};
	smlm_zephyr_range_t range = smlm_zephyr_arena();
	size_t fast = smlm_required(config, SMLM_MEMORY_FAST);
	size_t normal = smlm_required(config, SMLM_MEMORY_NORMAL);
	smlm_arena_t arenas[] = {
		{ .base = range.base, .memory_class = SMLM_MEMORY_FAST },
		{ .memory_class = SMLM_MEMORY_NORMAL },
	};
	smlm_err err;

	if (engine != NULL)
		return (SMLM_ERR_PORT);
	smlm_port_test_value("arena", "fast bytes", (uint32_t)fast);
	smlm_port_test_value("arena", "normal bytes", (uint32_t)normal);
	/* A class past the range's end has none of it, which init refuses. */
	if (fast > range.bytes)
		fast = range.bytes;
	arenas[0].bytes = fast;
	arenas[1].base = range.base + fast;
	arenas[1].bytes = range.bytes - fast;
	err = smlm_init(out, arenas, 2, config, &port);
	if (err == SMLM_OK)
		engine = *out;
	return (err);
}

static bool
run_case(void)
{
	return (smlm_port_test_report("threads", test_threads()) &&
	    smlm_port_test_run() && !asked_for_alarm);
}
#endif

#ifdef SMLM_ZEPHYR_CASE_FAULT
static bool
run_case(void)
{
	__asm__ volatile ("udf #0");
	return (false);
}
#endif

#ifdef SMLM_ZEPHYR_CASE_STACK
/* Volatile, so that each call keeps its frame. */
static uint32_t
deeper(volatile uint32_t *above)
{
	volatile uint32_t frame[16];

	frame[0] = *above + 1;
	return (frame[0] == 0 ? 0 : deeper(frame) + frame[0]);
}

static bool
run_case(void)
{
	volatile uint32_t start = 0;

	return (deeper(&start) == 0);
}
#endif

void
smlm_zephyr_main(void)
{
	smlm_zephyr_run_begin(SMLM_ZEPHYR_BUILD);
	smlm_zephyr_run_end(run_case() ? SMLM_RUN_RESULT_PASSED :
	    SMLM_RUN_RESULT_FAILED, 0);
}
