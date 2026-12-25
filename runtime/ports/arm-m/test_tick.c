/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A compiled process that takes the ticks of a repeating timer, on a port's
 * host loop (port_test.h), which idles between them: how late after its due
 * time the idle ends, how late the run ends that served the tick, and for what
 * share of the time the core sleeps.  Each program returns when it has had its
 * ticks, in no less time than they take and at most a period more, so the
 * program that counts them as time is right.
 *
 * The port has a count that stands while the core sleeps.  The test first
 * holds it against a stretch without sleep, which gives its rate, and against
 * a sleep alone, and gives no figure when it does not tell them apart.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "container.h"
#include "engine.h"
#include "port_test.h"
#include "smlm_image.h"
#include "smlm_isa.h"

#include "tick_images.h"

enum {
	GRANT = 10000,
	SLICE_MS = 5,
	STRETCH_MS = 20,
	/* Of ten thousand parts, the most that a sleep alone may be awake. */
	SLEEP_AWAKE = 200,
	WHOLE = 10000,
};

/* Nothing here turns the device on. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}

typedef struct figure {
	uint32_t	least;
	uint32_t	most;
	uint32_t	sum;
	uint32_t	count;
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
say_figure(const char *name, const char *least, const char *mean,
    const char *most, const figure_t *figure)
{
	smlm_port_test_value(name, least, figure->least);
	smlm_port_test_value(name, mean, figure->count == 0 ? 0 :
	    figure->sum * 10 / figure->count);
	smlm_port_test_value(name, most, figure->most);
}

/* A window of time and of the count awake in it. */
typedef struct window {
	uint64_t	from;
	uint32_t	awake;
} window_t;

static window_t
window_open(void)
{
	return ((window_t){ .from = smlm_port_test_now(),
	    .awake = smlm_port_test_awake() });
}

/* The count awake for each millisecond of the window. */
static uint32_t
awake_per_ms(const window_t *window)
{
	uint32_t awake = smlm_port_test_awake() - window->awake;

	return ((uint32_t)((uint64_t)awake * 1000 /
	    smlm_port_test_us_since(window->from)));
}

/*
 * The count in a millisecond without sleep; zero when it does not stand while
 * the core sleeps.
 */
static uint32_t
awake_rate(void)
{
	uint64_t end = smlm_port_test_now() + STRETCH_MS * smlm_port_test_ms;
	window_t window = window_open();
	uint32_t awake, asleep;

	while (smlm_port_test_now() < end)
		;
	awake = awake_per_ms(&window);
	smlm_port_test_doorbell_clear();
	window = window_open();
	smlm_port_test_idle_until(end + STRETCH_MS * smlm_port_test_ms);
	asleep = awake_per_ms(&window);
	smlm_port_test_value("awake count", "a ms awake", awake);
	smlm_port_test_value("awake count", "a ms asleep", asleep);
	return ((uint64_t)asleep * WHOLE <= (uint64_t)awake * SLEEP_AWAKE ?
	    awake : 0);
}

static uint32_t
round_up(size_t bytes)
{
	return ((uint32_t)((bytes + SMLM_ARENA_ALIGN - 1) &
	    ~(size_t)(SMLM_ARENA_ALIGN - 1)));
}

/* An engine with the program loaded and started, or NULL. */
static smlm_engine_t *
start(const smlm_tick_program_t *program)
{
	const smlm_image_t image = { .bytes = program->image,
	    .size = program->bytes };
	smlm_config_t config = { .apps = 1 };
	smlm_container_t container;
	smlm_sections_t sections;
	smlm_engine_t *engine;
	smlm_demand_t demand;
	smlm_err err;

	if (smlm_container_read(program->image, program->bytes, &container) !=
	    SMLM_CONTAINER_ACCEPTED) {
		(void)smlm_port_test_fail(program->name, "container", 0);
		return (NULL);
	}
	sections = smlm_image_sections(&container);
	err = smlm_load_demand(&sections, &demand);
	config.fast_bytes = round_up(demand.fast);
	config.normal_bytes = round_up(demand.normal) +
	    round_up(demand.scratch);
	if (err != SMLM_OK ||
	    (engine = smlm_port_test_engine(&config)) == NULL)
		return (NULL);
	err = smlm_load(engine, &image, NULL, NULL);
	if (err == SMLM_OK)
		err = smlm_start(engine);
	if (err != SMLM_OK) {
		(void)smlm_port_test_fail(program->name, "start", err);
		return (NULL);
	}
	return (engine);
}

static bool
test_ticks(const smlm_tick_program_t *program, uint32_t rate)
{
	const char *name = program->name;
	figure_t woken = { 0 }, served = { 0 };
	smlm_engine_t *engine = start(program);
	const uint32_t *stack;
	const uint32_t least_us = program->ticks * program->period_us;
	uint32_t awake, us;
	uint64_t due = 0;
	window_t window;
	smlm_call_t end;

	if (engine == NULL)
		return (false);
	window = window_open();
	for (;;) {
		smlm_result_t run;

		smlm_port_test_pass();
		smlm_port_test_doorbell_clear();
		run = smlm_run(engine, GRANT, smlm_port_test_now() +
		    SLICE_MS * smlm_port_test_ms);
		if (run.reason == SMLM_RUN_GRANT || run.reason == SMLM_RUN_STOP)
			continue;
		if (run.reason != SMLM_RUN_IDLE)
			return (smlm_port_test_fail(name, "run", run.reason));
		if (due != 0)
			sample(&served, (uint32_t)smlm_port_test_us_since(due));
		if (run.wake == SMLM_NEVER)
			break;
		due = run.wake;
		if (smlm_port_test_now() >= due)
			continue;
		smlm_port_test_idle_until(due);
		if (smlm_port_test_now() < due)
			return (smlm_port_test_fail(name, "woken early", 0));
		sample(&woken, (uint32_t)smlm_port_test_us_since(due));
	}
	awake = awake_per_ms(&window);
	us = (uint32_t)smlm_port_test_us_since(window.from);
	if (!smlm_engine_ended(engine, 0, 0, &end, &stack) ||
	    end.result != SMLM_ISA_RESULT_RETURNED)
		return (smlm_port_test_fail(name, "did not return", 0));
	smlm_port_test_quiesce();
	smlm_port_test_value(name, "us in all", us);
	smlm_port_test_value(name, "idles", woken.count);
	say_figure(name, "woken late us least", "woken late us mean x10",
	    "woken late us most", &woken);
	say_figure(name, "served late us least", "served late us mean x10",
	    "served late us most", &served);
	smlm_port_test_value(name, "asleep of 10000", WHOLE -
	    (uint32_t)((uint64_t)awake * WHOLE / rate));
	if (us < least_us)
		return (smlm_port_test_fail(name, "ticks came early", us));
	if (us > least_us + program->period_us)
		return (smlm_port_test_fail(name, "ticks fell behind", us));
	/* An idle for each tick; one that spun would pass through often. */
	return (woken.count <= 2 * program->ticks ||
	    smlm_port_test_fail(name, "too many idles", woken.count));
}

bool
smlm_port_test_run(void)
{
	uint32_t rate;

	smlm_port_test_awake_start();
	rate = awake_rate();
	if (rate == 0)
		return (smlm_port_test_fail("awake count",
		    "goes on in a sleep", 0));
	for (size_t i = 0; i < smlm_tick_program_count; i++)
		if (!smlm_port_test_report(smlm_tick_programs[i].name,
		    test_ticks(&smlm_tick_programs[i], rate)))
			return (false);
	return (true);
}
