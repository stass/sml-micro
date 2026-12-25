/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The outputs on PWM channels, on the board (port_test.h): what LED1's pad does
 * under both kinds, every edge of it timed through the pad's own input
 * (test_pad.h).  The counter and the timer count one clock, so a wave is right to
 * a step, whatever that clock's own rate is.
 *
 * Each wave has its period and its high time.  A sweep of the high time, with
 * each change at another place in the period, shows each value in its turn, no
 * other width and no other period; one of the period shows whole pulses of the
 * old wave and then of the new, and how long the pad is low between.  A high
 * time of 0 or of the period keeps the beat, a refused set changes nothing, a
 * level has no edge but its own, and each end leaves what it states.  Then two
 * compiled programs, whose project files name LED1, dim it and blink it.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "board.h"
#include "engine.h"
#include "led1_images.h"
#include "pins.h"
#include "port_test.h"
#include "pwm.h"
#include "smlm_isa.h"
#include "test_pad.h"
#include "test_source.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))

enum {
	US = 1000,
	MS = 1000 * US,
	STEPS_A_US = SMLM_ZEPHYR_PWM_STEPS_A_US,
	/* The most cycles that a set may take, a tenth of a millisecond alone. */
	SET_CYCLES = 128 * (100 + SMLM_ZEPHYR_TEST_LATER_US),
	GRANT = 10000,
};

static uint32_t longest_set;

/* Nothing here turns the device on. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}

static void
settle(uint32_t us)
{
	const uint64_t end = smlm_port_test_now() +
	    (uint64_t)us * smlm_port_test_ms / 1000;

	while (smlm_port_test_now() <= end)
		;
}

/* LED1's entry of a kind, configured with an end policy. */
static const smlm_device_t *
led1(uint32_t kind, uint32_t end)
{
	const smlm_device_t *device = smlm_board.devices;

	while (device->kind != &smlm_kinds_table[kind] ||
	    device->name[0] != 'L' || device->name[3] != '1')
		device++;
	device->configure(device->state, NULL, NULL, end);
	return (device);
}

static void
note_call(uint32_t from)
{
	const uint32_t cycles = smlm_zephyr_cycles() - from;

	if (cycles > longest_set)
		longest_set = cycles;
}

static bool
set(const smlm_device_t *led, uint32_t period, uint32_t high)
{
	const uint32_t from = smlm_zephyr_cycles();
	const uint64_t answer =
	    led->calls[SMLM_KINDS_OPERATION_Pwm_output_set](led->state, period,
	    high, 0);

	note_call(from);
	return (answer == 0);
}

static void
level(const smlm_device_t *led, bool high)
{
	const uint32_t from = smlm_zephyr_cycles();

	(void)led->calls[SMLM_KINDS_OPERATION_Pin_output_set](led->state, high,
	    0, 0);
	note_call(from);
}

static bool
near(uint32_t a, uint32_t b)
{
	return (a - b + 1 <= 2);
}

/* The stretches of a record between two edges, the first of them high. */
typedef struct stretches {
	const uint32_t	*edges;
	uint32_t	 count;
} stretches_t;

static bool
stretches_of(const char *name, stretches_t *found)
{
	const smlm_zephyr_pad_record_t record = smlm_zephyr_pad_unwatch();
	const uint32_t skipped = record.first_rises ? 0 : 1;

	if (record.lost)
		return (smlm_port_test_fail(name, "an edge lost, after",
		    record.count));
	if (record.count < skipped + 3)
		return (smlm_port_test_fail(name, "edges", record.count));
	*found = (stretches_t){ record.edges + skipped,
	    record.count - skipped - 1 };
	return (true);
}

static uint32_t
stretch(const stretches_t *of, uint32_t i)
{
	return (of->edges[i + 1] - of->edges[i]);
}

/* Every pulse has a width and every period, a pulse and what follows, a length. */
static bool
one_wave(const char *name, const stretches_t *of, smlm_zephyr_wave_t wave)
{
	for (uint32_t i = 0; i < of->count; i += 2) {
		if (!near(stretch(of, i), wave.high))
			return (smlm_port_test_fail(name, "a pulse, steps",
			    stretch(of, i)));
		if (i + 1 < of->count && !near(of->edges[i + 2] - of->edges[i],
		    wave.period))
			return (smlm_port_test_fail(name, "a period, steps",
			    of->edges[i + 2] - of->edges[i]));
	}
	return (true);
}

static bool
test_waves(void)
{
	static const struct {
		const char	*name;
		uint32_t	period, high;
		smlm_zephyr_wave_t wave;
	} waves[] = {
		{ "a lamp, 1 ms and 370 us", 1 * MS, 370 * US, { 16000, 5920 } },
		{ "a servo, 20 ms and 1.5 ms", 20 * MS, 1500 * US,
		    { 320000, 24000 } },
		{ "a tone, 440 Hz", 2272727, 1136363, { 36364, 18182 } },
#ifndef SMLM_ZEPHYR_RADIO
		/* On air an edge may be written down after the next. */
		{ "fast, 20 us and 4 us", 20 * US, 4 * US, { 320, 64 } },
#endif
		{ "the longest, high 100 ms", SMLM_ZEPHYR_PWM_GREATEST_NS,
		    100 * MS, { 4194176, 1600000 } },
	};
	const smlm_device_t *led = led1(SMLM_KINDS_KIND_Pwm_output,
	    SMLM_KINDS_END_Pwm_output_release);

	for (uint32_t i = 0; i < COUNT(waves); i++) {
		const uint32_t us = waves[i].period / US;
		stretches_t found;

		if (!set(led, waves[i].period, waves[i].high))
			return (smlm_port_test_fail(waves[i].name, "refused", 0));
		settle(i == 0 ? 2 * us : 2 * us + 2 * waves[i - 1].period / US);
		smlm_zephyr_pad_watch();
		settle(8 * us);
		if (!stretches_of(waves[i].name, &found) ||
		    !one_wave(waves[i].name, &found, waves[i].wave))
			return (false);
		smlm_port_test_value(waves[i].name, "period asked, ns",
		    waves[i].period);
		smlm_port_test_value(waves[i].name, "period found, steps",
		    found.edges[2] - found.edges[0]);
		smlm_port_test_value(waves[i].name, "high time asked, ns",
		    waves[i].high);
		smlm_port_test_value(waves[i].name, "high time found, steps",
		    stretch(&found, 0));
	}
	led->reset(led->state);
	settle(300 * US);
	return (!smlm_zephyr_pad_high() ||
	    smlm_port_test_fail("waves", "high after the release", 0));
}

/* The counter's own clock beside the kernel's, over a second. */
static bool
test_rate(void)
{
	const uint32_t from = smlm_zephyr_pad_steps();
	uint32_t steps;

	settle(1000 * US);
	steps = smlm_zephyr_pad_steps() - from;
	smlm_port_test_value("rate", "steps in a second", steps);
	return ((steps > STEPS_A_US * 900000 && steps < STEPS_A_US * 1060000) ||
	    smlm_port_test_fail("rate", "past the oscillator's", steps));
}

static uint32_t
swept(uint32_t i)
{
	return (10 + i * 7919 % 181);
}

/* 600 high times, each set at another place in a period of 200 us. */
static bool
test_high(void)
{
	enum { SETS = 600, PERIOD_US = 200 };
	static const char name[] = "high_sweep";
	const smlm_device_t *led = led1(SMLM_KINDS_KIND_Pwm_output,
	    SMLM_KINDS_END_Pwm_output_release);
	stretches_t found;
	uint32_t shown = 0;

	if (!set(led, PERIOD_US * US, swept(0) * US))
		return (smlm_port_test_fail(name, "refused", 0));
	settle(3 * PERIOD_US);
	smlm_zephyr_pad_watch();
	for (uint32_t i = 1; i < SETS; i++) {
		if (!set(led, PERIOD_US * US, swept(i) * US))
			return (smlm_port_test_fail(name, "refused", i));
		settle(PERIOD_US + 40 + i * 37 % PERIOD_US);
	}
	settle(2 * PERIOD_US);
	if (!stretches_of(name, &found))
		return (false);
	for (uint32_t i = 0; i < found.count; i += 2) {
		const uint32_t high = stretch(&found, i);

		if (!near(high, swept(shown) * STEPS_A_US) &&
		    !near(high, swept(++shown) * STEPS_A_US))
			return (smlm_port_test_fail(name,
			    "a width of neither wave, steps", high));
		if (i + 1 < found.count && !near(found.edges[i + 2] -
		    found.edges[i], PERIOD_US * STEPS_A_US))
			return (smlm_port_test_fail(name, "a period, steps",
			    found.edges[i + 2] - found.edges[i]));
	}
	led->reset(led->state);
	smlm_port_test_value(name, "pulses", found.count / 2);
	smlm_port_test_value(name, "high times shown in turn", shown + 1);
	return (shown + 1 == SETS ||
	    smlm_port_test_fail(name, "high times shown", shown + 1));
}

/* Each period to the next, from places all over the old one. */
static bool
test_period(void)
{
	static const uint32_t waves[][2] = { { 100, 30 }, { 1000, 700 },
	    { 250, 120 }, { 5000, 400 }, { 130, 90 }, { 3000, 2900 },
	    { 60, 25 }, { 20000, 1500 } };
	enum {
		WAVES = COUNT(waves),
		ROUNDS = 10,
		SLACK_US = 60 + SMLM_ZEPHYR_TEST_LATER_US,
	};
	static const char name[] = "period_sweep";
	const smlm_device_t *led = led1(SMLM_KINDS_KIND_Pwm_output,
	    SMLM_KINDS_END_Pwm_output_release);
	uint32_t pulses = 0, over = 0;

	if (!set(led, waves[0][0] * US, waves[0][1] * US))
		return (smlm_port_test_fail(name, "refused", 0));
	settle(50000);
	for (uint32_t i = 0; i < ROUNDS * WAVES; i++) {
		const uint32_t *old = waves[i % WAVES];
		const uint32_t *new = waves[(i + 1) % WAVES];
		uint32_t shown = 0, low = 0, low_most;
		stretches_t found;

		smlm_zephyr_pad_watch();
		settle(2 * old[0] + old[0] * (i / WAVES) / ROUNDS);
		if (!set(led, new[0] * US, new[1] * US))
			return (smlm_port_test_fail(name, "refused", i));
		settle(old[0] / 8 * 9 + 4 * new[0] + SLACK_US);
		if (!stretches_of(name, &found))
			return (false);
		for (uint32_t k = 0; k < found.count; k += 2) {
			const uint32_t *wave;

			if (shown == 0 && !near(stretch(&found, k),
			    old[1] * STEPS_A_US)) {
				shown = k;
				low = k == 0 ? 0 : stretch(&found, k - 1);
			}
			wave = shown == 0 ? old : new;
			if (!near(stretch(&found, k), wave[1] * STEPS_A_US))
				return (smlm_port_test_fail(name,
				    "a width of neither wave, steps",
				    stretch(&found, k)));
			/* What comes before a pulse of the same wave. */
			if (k != 0 && k != shown && !near(stretch(&found, k - 1),
			    (wave[0] - wave[1]) * STEPS_A_US))
				return (smlm_port_test_fail(name,
				    "a low of neither wave, steps",
				    stretch(&found, k - 1)));
		}
		if (shown == 0)
			return (smlm_port_test_fail(name, "no new wave", i));
		pulses += found.count / 2;
		low_most = (old[0] - old[1] + old[0] / 8 * 9 + SLACK_US) *
		    STEPS_A_US;
		if (low > low_most || low + 1 < (old[0] - old[1]) * STEPS_A_US)
			return (smlm_port_test_fail(name,
			    "low between two waves, steps", low));
		low -= (old[0] - old[1]) * STEPS_A_US;
		if (low * 100 / (old[0] * STEPS_A_US) > over && old[0] >= 1000)
			over = low * 100 / (old[0] * STEPS_A_US);
	}
	led->reset(led->state);
	settle(50000);
	smlm_port_test_value(name, "pulses", pulses);
	smlm_port_test_value(name,
	    "longest low between, hundredths of the old period", over);
	return (true);
}

/* 0 and the whole period are levels, after which the beat is as before. */
static bool
test_beat(void)
{
	static const uint32_t high[] = { 300, 0, 600, 1000, 300, 0, 1000, 450 };
	enum { TURNS = 40, PERIOD_US = 1000 };
	static const char name[] = "beat";
	const smlm_device_t *led = led1(SMLM_KINDS_KIND_Pwm_output,
	    SMLM_KINDS_END_Pwm_output_release);
	stretches_t found;

	(void)set(led, PERIOD_US * US, high[0] * US);
	settle(3 * PERIOD_US);
	smlm_zephyr_pad_watch();
	for (uint32_t i = 1; i <= TURNS; i++) {
		static const int32_t refused[][2] = { { 1 * MS, -1 },
		    { 1 * MS, 1500 * US }, { 1 * MS, 1 }, { 999, 500 },
		    { SMLM_ZEPHYR_PWM_GREATEST_NS + 1, 1 * MS }, { -1, -1 } };
		const int32_t *none = refused[i % COUNT(refused)];

		(void)set(led, PERIOD_US * US, high[i % COUNT(high)] * US);
		if (set(led, (uint32_t)none[0], (uint32_t)none[1]))
			return (smlm_port_test_fail(name, "not refused", i));
		settle(2 * PERIOD_US + i * 131 % PERIOD_US);
	}
	if (!stretches_of(name, &found))
		return (false);
	for (uint32_t i = 2; i <= found.count; i += 2) {
		const uint32_t period = PERIOD_US * STEPS_A_US;
		const uint32_t rest = (found.edges[i] - found.edges[0]) % period;

		if (rest > 1 && rest < period - 1)
			return (smlm_port_test_fail(name, "off the beat, steps",
			    rest));
	}
	led->reset(led->state);
	settle(2 * PERIOD_US);
	return (true);
}

/* A level has an edge where it changes and none beside. */
static bool
test_levels(void)
{
	enum { CHANGES = 10, HELD_US = 20000 };
	static const char name[] = "levels";
	const smlm_device_t *led = led1(SMLM_KINDS_KIND_Pin_output,
	    SMLM_KINDS_END_Pin_output_release);
	smlm_zephyr_pad_record_t record;

	settle(HELD_US);
	smlm_zephyr_pad_watch();
	for (uint32_t i = 0; i < CHANGES; i++) {
		level(led, i % 2 == 0);
		settle(HELD_US);
		if (smlm_zephyr_pad_high() != (i % 2 == 0))
			return (smlm_port_test_fail(name, "not the level", i));
	}
	record = smlm_zephyr_pad_unwatch();
	led->reset(led->state);
	if (record.lost)
		return (smlm_port_test_fail(name, "an edge lost, after",
		    record.count));
	return (record.count == CHANGES ||
	    smlm_port_test_fail(name, "edges", record.count));
}

/* Each end policy under a wave: the last pulse is whole. */
static bool
test_ends(void)
{
	static const char name[] = "ends";
	const smlm_zephyr_wave_t wave = { 16000, 4000 };

	for (uint32_t end = 1; end <= SMLM_KINDS_ENDS_Pwm_output; end++) {
		const smlm_device_t *led = led1(SMLM_KINDS_KIND_Pwm_output, end);
		const bool held = end == SMLM_KINDS_END_Pwm_output_hold;
		const bool high = end == SMLM_KINDS_END_Pwm_output_high;
		stretches_t found;

		settle(3000);
		(void)set(led, 1 * MS, 250 * US);
		smlm_zephyr_pad_watch();
		settle(8100);
		led->reset(led->state);
		settle(4000);
		if (!stretches_of(name, &found) || !one_wave(name, &found, wave))
			return (false);
		if ((found.count > 20) != held)
			return (smlm_port_test_fail(name, "went on, or not",
			    end));
		if (!held && smlm_zephyr_pad_high() != high)
			return (smlm_port_test_fail(name, "the level", end));
	}
	(void)led1(SMLM_KINDS_KIND_Pwm_output,
	    SMLM_KINDS_END_Pwm_output_release);
	settle(3000);
	return (true);
}

/* A compiled program on an engine with the board's table, to its end. */
static bool
run(const char *name, const smlm_image_t *image)
{
	const smlm_config_t config = { .apps = 1, .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .board = &smlm_board,
	    .fast_bytes = 8192, .normal_bytes = 32768 };
	static const smlm_policy_t any = { .entry_count = SMLM_EVERY_ENTRY };
	const uint32_t *stack;
	smlm_engine_t *engine;
	smlm_result_t ran;
	smlm_call_t end;
	smlm_err err;

	if ((engine = smlm_port_test_engine(&config)) == NULL)
		return (false);
	err = smlm_load(engine, image, &any, NULL);
	if (err == SMLM_OK)
		err = smlm_start(engine);
	if (err != SMLM_OK)
		return (smlm_port_test_fail(name, "start", err));
	do {
		smlm_port_test_doorbell_clear();
		ran = smlm_run(engine, GRANT, smlm_port_test_now() +
		    5 * smlm_port_test_ms);
		if (ran.reason == SMLM_RUN_IDLE && ran.wake != SMLM_NEVER)
			smlm_port_test_idle_until(ran.wake);
	} while (ran.reason == SMLM_RUN_GRANT || ran.reason == SMLM_RUN_STOP ||
	    (ran.reason == SMLM_RUN_IDLE && ran.wake != SMLM_NEVER));
	if (!smlm_engine_ended(engine, 0, 0, &end, &stack) ||
	    end.result != SMLM_ISA_RESULT_RETURNED)
		return (smlm_port_test_fail(name, "did not return", ran.reason));
	settle(5000);
	smlm_port_test_quiesce();
	return (true);
}

/* Every pulse is a brightness that the program set, at the wave's beat. */
static bool
test_fade(void)
{
	enum { PERIOD = 1000 * STEPS_A_US, STEP = PERIOD / 10, LEAST = 8 };
	static const char name[] = "fade";
	stretches_t found;
	uint32_t seen = 0, shown = 0;

	smlm_zephyr_pad_watch();
	if (!run(name, &smlm_led1_fade) || !stretches_of(name, &found))
		return (false);
	for (uint32_t i = 0; i < found.count; i += 2) {
		const uint32_t high = stretch(&found, i);
		const uint32_t parts = (high + 1) / STEP;
		const uint32_t beat = (found.edges[i] - found.edges[0] + 1) %
		    PERIOD;

		if (!near(high, parts * STEP) || beat > 2)
			return (smlm_port_test_fail(name,
			    "a pulse of no brightness, steps", high));
		if (parts < 10)
			seen |= 1u << parts;
	}
	for (uint32_t i = 1; i < 10; i++)
		shown += seen >> i & 1;
	smlm_port_test_value(name, "pulses", (found.count + 1) / 2);
	smlm_port_test_value(name, "brightnesses shown of 9", shown);
	return (shown >= LEAST || smlm_port_test_fail(name, "shown", shown));
}

static bool
test_blink(void)
{
	enum { CHANGES = 6, LEAST_US = 17000, MOST_US = 23000 };
	static const char name[] = "blink";
	stretches_t found;

	smlm_zephyr_pad_watch();
	if (!run(name, &smlm_led1_blink) || !stretches_of(name, &found))
		return (false);
	for (uint32_t i = 0; i < found.count; i++)
		if (stretch(&found, i) < LEAST_US * STEPS_A_US ||
		    stretch(&found, i) > MOST_US * STEPS_A_US)
			return (smlm_port_test_fail(name,
			    "no fiftieth of a second, steps",
			    stretch(&found, i)));
	return (found.count == CHANGES - 1 ||
	    smlm_port_test_fail(name, "stretches", found.count));
}

bool
smlm_port_test_run(void)
{
	bool passed;

	smlm_zephyr_cycles_start();
	passed = smlm_port_test_report("waves", test_waves()) &&
	    smlm_port_test_report("rate", test_rate()) &&
	    smlm_port_test_report("high_sweep", test_high()) &&
	    smlm_port_test_report("period_sweep", test_period()) &&
	    smlm_port_test_report("beat", test_beat()) &&
	    smlm_port_test_report("levels", test_levels()) &&
	    smlm_port_test_report("ends", test_ends()) &&
	    smlm_port_test_report("fade", test_fade()) &&
	    smlm_port_test_report("blink", test_blink());
	smlm_port_test_value("set", "longest call, cycles", longest_set);
	return (passed && smlm_port_test_report("set",
	    longest_set <= SET_CYCLES));
}
