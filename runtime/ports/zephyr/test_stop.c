/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * How long the engine takes to come back from a request to stop, and how much
 * longer a stretch of its work takes than alone, without the radio and beside
 * it.  Every figure is in cycles of the core, by its own counter.
 *
 * A handler asks for each stop at a time that moves over a program's turns.
 * The longest time to a return is the figure that a board states for a load,
 * and the test fails above it.  That the check bites, and how well the
 * lengthening tells what ran above the engine, is shown with a handler and
 * with a thread that are busy for a known time.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "port_test.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "test_program.h"
#include "test_radio.h"
#include "test_source.h"

#define	CYCLES(us)	((uint32_t)(us) * SMLM_ZEPHYR_TEST_CYCLES_PER_US)

/* The longest stops that the board states, in microseconds. */
#define	STOP_ALONE_US	50
#define	STOP_ON_AIR_US	200

/* The known time, and how far the lengthening may part from it. */
#define	BURDEN_US	1000
#define	RECOVERED_US	60

/* No request comes sooner behind the one before, nor later. */
#define	ASK_LEAST_US	200
#define	ASK_SPAN_US	3000
#define	ASK_STEP_US	37

alignas(8) static const uint8_t alone[] = {
#embed "busy_alone.img"
};
alignas(8) static const uint8_t turns[] = {
#embed "busy_turns.img"
};

/* A grant that no turn here uses up. */
#define	GRANT	1000000000u

static smlm_engine_t *engine;
static _Atomic uint32_t asked_at;
static _Atomic bool asked;

void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
	atomic_store_explicit(&asked_at, smlm_zephyr_cycles(),
	    memory_order_relaxed);
	atomic_store_explicit(&asked, true, memory_order_release);
	smlm_request_stop(engine);
}

typedef struct figure {
	uint32_t	count;
	uint32_t	least;
	uint32_t	most;
	uint64_t	sum;
} figure_t;

static void
sample(figure_t *figure, uint32_t value)
{
	if (figure->count == 0 || value < figure->least)
		figure->least = value;
	if (value > figure->most)
		figure->most = value;
	figure->sum += value;
	figure->count++;
}

static void
say_figure(const char *name, const figure_t *figure)
{
	smlm_port_test_value(name, "count", figure->count);
	smlm_port_test_value(name, "least", figure->least);
	smlm_port_test_value(name, "mean", figure->count == 0 ? 0 :
	    (uint32_t)(figure->sum / figure->count));
	smlm_port_test_value(name, "most", figure->most);
}

/* What is kept busy above the engine while a figure is taken. */
typedef enum burden { NONE, HANDLER, THREAD } burden_t;

static uint64_t
seconds_from_now(uint32_t seconds)
{
	return (smlm_port_test_now() + (uint64_t)seconds * 1000 *
	    smlm_port_test_ms);
}

/* The time from each request to the return, over so many seconds. */
static figure_t
stops(uint32_t seconds, burden_t burden)
{
	const uint64_t end = seconds_from_now(seconds);
	figure_t figure = { 0 };

	for (uint32_t i = 0; smlm_port_test_now() < end; i++) {
		uint64_t at = smlm_port_test_now() + smlm_zephyr_ticks_of(
		    ASK_LEAST_US + i * ASK_STEP_US % ASK_SPAN_US);
		smlm_result_t run;

		atomic_store_explicit(&asked, false, memory_order_relaxed);
		if (burden != NONE)
			smlm_zephyr_burden_at(at + smlm_zephyr_ticks_of(i % 32),
			    BURDEN_US, burden == THREAD);
		smlm_port_test_device_at(at);
		do
			run = smlm_run(engine, GRANT, SMLM_NEVER);
		while (!atomic_load_explicit(&asked, memory_order_acquire));
		if (run.reason == SMLM_RUN_STOP)
			sample(&figure, smlm_zephyr_cycles() -
			    atomic_load_explicit(&asked_at,
			    memory_order_relaxed));
	}
	return (figure);
}

/* The time of one grant of fuel, over so many seconds. */
static figure_t
stretches(uint32_t fuel, uint32_t seconds, burden_t burden)
{
	const uint64_t end = seconds_from_now(seconds);
	figure_t figure = { 0 };

	while (smlm_port_test_now() < end) {
		uint32_t start;

		if (burden != NONE)
			smlm_zephyr_burden_at(smlm_port_test_now() +
			    smlm_zephyr_ticks_of(100), BURDEN_US,
			    burden == THREAD);
		start = smlm_zephyr_cycles();
		(void)smlm_run(engine, fuel, SMLM_NEVER);
		sample(&figure, smlm_zephyr_cycles() - start);
	}
	return (figure);
}

/* The core's cycles in a tenth of a second by the kernel's clock. */
static void
say_clock(const char *name)
{
	figure_t figure = { 0 };

	for (uint32_t i = 0; i < 20; i++) {
		uint32_t key = smlm_zephyr_mask();
		uint64_t from = smlm_port_test_now(), to = from +
		    100 * smlm_port_test_ms;
		uint32_t start = smlm_zephyr_cycles();

		smlm_zephyr_unmask(key);
		while (smlm_port_test_now() < to)
			;
		key = smlm_zephyr_mask();
		to = smlm_port_test_now();
		start = smlm_zephyr_cycles() - start;
		smlm_zephyr_unmask(key);
		sample(&figure, (uint32_t)((uint64_t)start * 100 *
		    smlm_port_test_ms / (to - from)));
	}
	say_figure(name, &figure);
}

static bool
within(const char *name, const figure_t *figure, uint32_t us)
{
	say_figure(name, figure);
	return (figure->least != 0 && figure->most <= CYCLES(us));
}

static const struct stretch {
	const char	*alone;
	const char	*on_air;
	uint32_t	 fuel;
} lengths[] = {
	{ "stretch_1 alone", "stretch_1 on air", 1000 },
	{ "stretch_2 alone", "stretch_2 on air", 8000 },
	{ "stretch_3 alone", "stretch_3 on air", 64000 },
	{ "stretch_4 alone", "stretch_4 on air", 512000 },
};
enum { LENGTHS = sizeof(lengths) / sizeof(lengths[0]), KNOWN = 1 };

static uint32_t alone_least[LENGTHS];

/* A known time above the engine lengthens the known stretch by it. */
static bool
recovers(const char *name, burden_t burden)
{
	figure_t figure = stretches(lengths[KNOWN].fuel, 3, burden);
	const uint32_t with = alone_least[KNOWN] + CYCLES(BURDEN_US);

	say_figure(name, &figure);
	return (figure.least >= with &&
	    figure.most <= with + CYCLES(RECOVERED_US));
}

static bool
test_stretches_alone(void)
{
	engine = smlm_port_test_program("busy_alone", alone, sizeof(alone));
	if (engine == NULL)
		return (false);
	/* The first grants find a cold cache and a program at its start. */
	(void)stretches(lengths[0].fuel, 1, NONE);
	for (size_t i = 0; i < LENGTHS; i++) {
		figure_t figure = stretches(lengths[i].fuel, 5, NONE);

		say_figure(lengths[i].alone, &figure);
		alone_least[i] = figure.least;
	}
	return (recovers("stretch_2 with a busy handler", HANDLER) &&
	    recovers("stretch_2 with a busy thread", THREAD));
}

static bool
test_stops_alone(void)
{
	figure_t figure;
	bool ok;

	smlm_port_test_quiesce();
	engine = smlm_port_test_program("busy_turns", turns, sizeof(turns));
	if (engine == NULL)
		return (false);
	figure = stops(20, NONE);
	ok = within("stop alone", &figure, STOP_ALONE_US);
	/* Each breaks the figure of a firmware with nothing above the engine. */
	figure = stops(5, HANDLER);
	ok = !within("stop with a busy handler", &figure, STOP_ALONE_US) &&
	    figure.most >= CYCLES(BURDEN_US) && ok;
	figure = stops(5, THREAD);
	ok = !within("stop with a busy thread", &figure, STOP_ALONE_US) &&
	    figure.most >= CYCLES(BURDEN_US) && ok;
	return (ok);
}

static bool
test_on_air(void)
{
	figure_t figure = stops(60, NONE);
	bool ok = within("stop on air", &figure, STOP_ON_AIR_US);

	figure = stops(60, NONE);
	ok = within("stop on air again", &figure, STOP_ON_AIR_US) && ok;
	smlm_port_test_quiesce();
	engine = smlm_port_test_program("busy_alone", alone, sizeof(alone));
	if (engine == NULL)
		return (false);
	(void)stretches(lengths[0].fuel, 1, NONE);
	for (size_t i = 0; i < LENGTHS; i++) {
		figure = stretches(lengths[i].fuel, 20, NONE);
		say_figure(lengths[i].on_air, &figure);
		smlm_port_test_value(lengths[i].on_air, "longer by most",
		    figure.most - alone_least[i]);
	}
	return (ok);
}

bool
smlm_port_test_run(void)
{
	smlm_zephyr_cycles_start();
	say_clock("cycles of 100 ms alone");
	if (!smlm_port_test_report("stretches_alone",
	    test_stretches_alone()) ||
	    !smlm_port_test_report("stops_alone", test_stops_alone()) ||
	    !smlm_zephyr_on_air())
		return (false);
	/* The wait for the radio slept, which stops the counter. */
	smlm_zephyr_cycles_start();
	say_clock("cycles of 100 ms on air");
	return (smlm_port_test_report("on_air", test_on_air()) &&
	    smlm_zephyr_stayed_on_air());
}
