/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The port's outputs, from the board's table through both drivers and the glue,
 * over a fake of Zephyr's PWM interface: which waves each pad then has, period by
 * period, and that no call waits.  The fake has a unit's counter in steps and
 * what the driver of the real one does with each call.
 *
 * It runs over the table of each board, whose build says how many outputs there are
 * (SMLM_FAKE_OUTPUTS), whether a low pad lights them (SMLM_TEST_LIT_LOW), and whether
 * a unit makes a level itself (SMLM_FAKE_IDLE_LEVEL) or is stopped for one.  A high
 * time here is the output's: of a light, the time that it is lit.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "board.h"
#include "fake_pwm.h"
#include "load_two.h"
#include "pins.h"
#include "pwm.h"
#include "smlm_zephyr.h"

enum {
	STEPS_A_TICK = 16000000 / CONFIG_SYS_CLOCK_TICKS_PER_SEC,
	PERIODS = 64,
	US = 1000,
	MS = 1000 * US,
};

const uint32_t smlm_zephyr_tick_hz = CONFIG_SYS_CLOCK_TICKS_PER_SEC;

/* The first output, and the last with another name of its pad if it has one. */
#if SMLM_FAKE_OUTPUTS == 2
#define	FIRST		"LED1"
#define	LAST		"LED3"
#define	LAST_TOO	"P1.14"
const struct device smlm_fake_units[] = { { 0 }, { 1 } };
#else
#define	FIRST		"LD2R"
#define	LAST		"LD2B"
#define	LAST_TOO	"LD2B"
const struct device smlm_fake_units[] = { { 0 }, { 1 }, { 2 } };
#endif

/* What a channel makes: a pulse, in steps, and whether the pad is low for it. */
typedef struct channel {
	uint32_t	pulse;
	bool		inverted;
} channel_t;

typedef struct unit {
	channel_t	channels[2];
	uint32_t	needed;		/* the channels, by bits, with a wave */
	bool		at_rest;	/* the pad while the unit is stopped */
	uint32_t	asked;		/* the driver's period */
	uint32_t	shift;		/* and divider */
	uint32_t	period;		/* what the counter makes of them */
	uint32_t	high;		/* the running period's steps that are high */
	bool		runs;
	bool		stops;		/* at the end of the period, or has */
	uint64_t	began;		/* the running period */
	/* The periods that ended since the test looked. */
	uint32_t	count;
	uint32_t	highs[PERIODS];
	uint32_t	periods[PERIODS];
} unit_t;

static unit_t units[SMLM_FAKE_OUTPUTS];
static uint64_t steps;
/* The calls of Zephyr's driver. */
static uint32_t calls;
static struct k_work_delayable *works[SMLM_FAKE_OUTPUTS];
static uint32_t work_count;
/* Whether the kernel's thread runs what is due just before it is withdrawn. */
static bool overtakes;

#define	CHECK(condition)	check((condition), #condition, __LINE__)

static void
check(bool condition, const char *text, int line)
{
	if (condition)
		return;
	fprintf(stderr, "line %d: %s\n", line, text);
	exit(1);
}

uint64_t
smlm_zephyr_now(void)
{
	return (steps / STEPS_A_TICK);
}

void
k_panic(void)
{
	check(false, "the driver refused a wave", __LINE__);
	abort();
}

void
k_work_init_delayable(struct k_work_delayable *work,
    void (*handler)(struct k_work *work))
{
	work->work.handler = handler;
	works[work_count++] = work;
}

int
k_work_schedule(struct k_work_delayable *work, k_timeout_t at)
{
	work->scheduled = true;
	work->at = -2 - at.ticks;
	return (1);
}

int
k_work_cancel_delayable(struct k_work_delayable *work)
{
	const bool runs = overtakes && work->scheduled;

	work->scheduled = false;
	if (runs) {
		steps = (uint64_t)work->at * STEPS_A_TICK;
		work->work.handler(&work->work);
	}
	return (0);
}

/* Nothing is converted here. */
uint32_t
smlm_zephyr_analog_count(uint32_t input)
{
	CHECK(input != input);
	return (0);
}

/* No plain pin is asked for here. */
void
smlm_zephyr_pin_release(uint32_t pin)
{
	CHECK(pin != pin);
}

void
smlm_zephyr_pin_drive(uint32_t pin, bool high)
{
	(void)high;
	CHECK(pin != pin);
}

void
smlm_zephyr_pin_claim(uint32_t pin, bool up, bool down)
{
	(void)up;
	(void)down;
	CHECK(pin != pin);
}

bool
smlm_zephyr_pin_high(uint32_t pin)
{
	CHECK(pin != pin);
	return (false);
}

void
smlm_zephyr_pin_ask(uint32_t pin, bool high)
{
	(void)high;
	CHECK(pin != pin);
}

void
smlm_zephyr_pin_forget(uint32_t pin)
{
	CHECK(pin != pin);
}

void
smlm_zephyr_doorbell_ring(void)
{
	CHECK(false);
}

/* The steps of a period for which the output is high, by the channel of its pad. */
static uint32_t
high_of(const unit_t *unit)
{
	const channel_t *channel = &unit->channels[0];
	const uint32_t pulse = channel->pulse < unit->period ? channel->pulse :
	    unit->period;

	return (channel->inverted != SMLM_TEST_LIT_LOW ? unit->period - pulse : pulse);
}

/* The periods of a unit that end by now. */
static void
turn(unit_t *unit)
{
	while (unit->runs && steps - unit->began >= unit->period) {
		CHECK(unit->count < PERIODS);
		unit->highs[unit->count] = unit->high;
		unit->periods[unit->count++] = unit->period;
		unit->began += unit->period;
		unit->high = high_of(unit);
		unit->runs = !unit->stops;
		CHECK((unit->runs || unit->at_rest == SMLM_TEST_LIT_LOW) &&
		    "a unit stopped for a level that is high");
	}
}

int
pwm_set_cycles(const struct device *dev, uint32_t channel, uint32_t period,
    uint32_t pulse, pwm_flags_t flags)
{
	unit_t *unit = &units[dev->number];
	const bool inverted = flags == PWM_POLARITY_INVERTED;
	bool needs = false;

	CHECK(channel < 2);
	calls++;
	if (pulse > period)
		return (-1);
	turn(unit);
	if (pulse != 0 && pulse == period) {
		pulse = UINT32_MAX;
		needs = SMLM_FAKE_IDLE_LEVEL;
	} else if (pulse != 0) {
		if (period != unit->asked) {
			/* The driver writes it at once. */
			CHECK(!unit->runs && "a new period under a wave");
			CHECK((unit->needed & ~(1u << channel)) == 0);
			unit->asked = period;
			unit->shift = 0;
			while (period >> unit->shift > SMLM_ZEPHYR_PWM_COUNTS)
				unit->shift++;
			unit->period = period >> unit->shift << unit->shift;
		}
		pulse = pulse >> unit->shift << unit->shift;
		needs = true;
	}
	unit->channels[channel] = (channel_t){ pulse, inverted };
	if (needs) {
		unit->needed |= 1u << channel;
	} else {
		unit->needed &= ~(1u << channel);
		if (channel == 0 && !SMLM_FAKE_IDLE_LEVEL)
			unit->at_rest = (pulse != 0) != inverted;
	}
	if (unit->needed == 0) {
		unit->stops = true;
		return (0);
	}
	if (unit->stops) {
		CHECK(!unit->runs && "the call waits for the stop");
		unit->stops = false;
	}
	if (!unit->runs) {
		unit->runs = true;
		unit->began = steps;
		unit->high = high_of(unit);
	}
	return (0);
}

/* Time goes on, by ticks, and the work whose time comes is done. */
static void
pass(uint32_t ns)
{
	const uint64_t until = steps + (uint64_t)ns * 16 / 1000;

	while (steps < until) {
		const uint64_t tick = (steps / STEPS_A_TICK + 1) * STEPS_A_TICK;

		steps = tick < until ? tick : until;
		for (uint32_t i = 0; i < SMLM_FAKE_OUTPUTS; i++)
			turn(&units[i]);
		for (uint32_t i = 0; i < work_count; i++)
			if (works[i]->scheduled &&
			    works[i]->at <= (int64_t)smlm_zephyr_now()) {
				works[i]->scheduled = false;
				works[i]->work.handler(&works[i]->work);
			}
	}
}

/* An entry of the table, configured anew with an end policy. */
static const smlm_device_t *
entry(uint32_t kind, const char *name, uint32_t end)
{
	const smlm_device_t *device = smlm_board.devices;

	while (device->kind != &smlm_kinds_table[kind] ||
	    strcmp(device->name, name) != 0)
		CHECK(++device < smlm_board.devices + smlm_board.device_count);
	device->configure(device->state, NULL, NULL, end);
	return (device);
}

static uint64_t
set(const smlm_device_t *led, uint32_t period, uint32_t high)
{
	return (led->calls[SMLM_KINDS_OPERATION_Pwm_output_set](led->state,
	    period, high, 0));
}

static uint64_t
level(const smlm_device_t *led, bool high)
{
	return (led->calls[SMLM_KINDS_OPERATION_Pin_output_set](led->state,
	    high, 0, 0));
}

/* A quiet unit, and none of its past. */
static unit_t *
rest(uint32_t n)
{
	pass(600 * MS);
	units[n].count = 0;
	CHECK(!units[n].runs);
	return (&units[n]);
}

static bool
ended(const unit_t *unit, uint32_t i, uint32_t period, uint32_t high)
{
	return (i < unit->count && unit->periods[i] == period &&
	    unit->highs[i] == high);
}

static void
test_rounding(void)
{
	static const struct {
		uint32_t	period, high;
		smlm_zephyr_wave_t wave;
	} made[] = {
		{ 1000, 500, { 16, 8 } }, { 1000000, 370000, { 16000, 5920 } },
		{ 2047937, 1000, { 32767, 16 } },
		{ 2047969, 1000, { 32768, 16 } },
		{ 20000000, 1500000, { 320000, 24000 } },
		{ 262136000, 262128000, { 32767 * 128, 32766 * 128 } },
		{ 262136000, 262136000, { 32767 * 128, 32767 * 128 } },
		{ 1000, 0, { 16, 0 } }, { 1000, 1000, { 16, 16 } },
	};
	static const uint32_t refused[][2] = { { 0, 0 }, { 999, 500 },
	    { 262136001, 1000000 }, { INT32_MAX, 1 }, { 1000, 31 },
	    { 1000, 970 }, { 262136000, 3999 }, { 262136000, 262132001 } };
	smlm_zephyr_wave_t wave;

	for (size_t i = 0; i < ARRAY_SIZE(made); i++) {
		CHECK(smlm_zephyr_wave_of(made[i].period, made[i].high, &wave));
		CHECK(wave.period == made[i].wave.period);
		CHECK(wave.high == made[i].wave.high);
	}
	for (size_t i = 0; i < ARRAY_SIZE(refused); i++)
		CHECK(!smlm_zephyr_wave_of(refused[i][0], refused[i][1], &wave));
	/* Zephyr's driver takes the least divider that its counter can. */
	for (uint32_t ns = 1000; ns <= SMLM_ZEPHYR_PWM_GREATEST_NS; ns += 997) {
		uint32_t shift = 0;

		CHECK(smlm_zephyr_wave_of(ns, ns, &wave));
		while (wave.period >> shift > SMLM_ZEPHYR_PWM_COUNTS)
			shift++;
		CHECK(shift <= 7);
		CHECK(wave.period >> shift << shift == wave.period);
	}
}

/* Every refusal of the kind, each of which leaves the wave as it was. */
static void
test_range(void)
{
	static const int32_t refused[][2] = { { 1 * MS, -1 },
	    { 1 * MS, 1500 * US }, { 1 * MS, 1 * MS + 1 },
	    { 1 * MS, INT32_MAX }, { -1, 0 }, { 0, 0 },
	    { 999, 0 }, { 262136001, 0 }, { 1 * MS, 1 }, { 1 * MS, 1 * MS - 1 } };
	const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pwm_output, FIRST,
	    SMLM_KINDS_END_Pwm_output_release);
	unit_t *unit = rest(0);

	CHECK(set(led, 1 * MS, 250 * US) == 0);
	for (size_t i = 0; i < ARRAY_SIZE(refused); i++)
		CHECK(set(led, (uint32_t)refused[i][0], (uint32_t)refused[i][1])
		    == SMLM_KINDS_ERROR_Pwm_output_set_Range);
	pass(10 * MS);
	CHECK(unit->count == 10);
	for (uint32_t i = 0; i < 10; i++)
		CHECK(ended(unit, i, 16000, 4000));
	led->reset(led->state);
}

/* A new high time, 0 and the whole period among them, keeps the beat. */
static void
test_high(void)
{
	static const uint32_t high[] = { 100 * US, 0, 0, 1 * MS, 400 * US, 0,
	    900 * US };
	const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pwm_output, LAST_TOO,
	    SMLM_KINDS_END_Pwm_output_release);
	unit_t *unit = rest(SMLM_FAKE_OUTPUTS - 1);

	CHECK(set(led, 1 * MS, 500 * US) == 0);
	for (size_t i = 0; i < ARRAY_SIZE(high); i++) {
		pass(300 * US);
		CHECK(set(led, 1 * MS, 700 * US) == 0);
		pass(300 * US);
		CHECK(set(led, 1 * MS, high[i]) == 0);
		pass(400 * US);
	}
	pass(1 * MS);
	CHECK(ended(unit, 0, 16000, 8000));
	for (uint32_t i = 0; i < ARRAY_SIZE(high); i++)
		CHECK(ended(unit, i + 1, 16000, high[i] / 1000 * 16));
	led->reset(led->state);
}

/*
 * A new period: the old wave ends whole, and the new one begins after no more
 * than the old period and an eighth, whichever set and wherever came last.
 */
static void
test_period(void)
{
	const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pwm_output, FIRST,
	    SMLM_KINDS_END_Pwm_output_release);
	unit_t *unit = rest(0);

	for (uint32_t at = 0; at < 20; at++) {
		uint64_t asked;

		CHECK(set(led, 20 * MS, 1500 * US) == 0);
		pass((20 + at) * MS);
		unit->count = 0;
		CHECK(set(led, 5 * MS, 1 * MS) == 0);
		CHECK(set(led, 5 * MS, 0) == 0);
		CHECK(set(led, 2 * MS, 0) == 0);
		CHECK(set(led, 2 * MS, 700 * US) == 0);
		asked = steps;
		pass(30 * MS);
		CHECK(ended(unit, 0, 320000, 24000));
		for (uint32_t i = 1; i < unit->count; i++)
			CHECK(ended(unit, i, 32000, 11200));
		CHECK(unit->count > 1);
		CHECK(unit->began - (unit->count - 1) * 32000 - asked <=
		    320000 / 8 * 9 + 4 * STEPS_A_TICK);
		led->reset(led->state);
		(void)rest(0);
	}
}

/* A start that falls due as it is withdrawn: the next set knows what runs. */
static void
test_overtaken(void)
{
	static const uint32_t high[] = { 0, 262136000, 5 * MS };
	const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pwm_output, FIRST,
	    SMLM_KINDS_END_Pwm_output_high);

	for (uint32_t i = 0; i < 2 * ARRAY_SIZE(high); i++) {
		(void)rest(0);
		CHECK(set(led, 1 * MS, 500 * US) == 0);
		pass(3 * MS);
		CHECK(set(led, SMLM_ZEPHYR_PWM_GREATEST_NS, 100 * MS) == 0);
		overtakes = true;
		if (i < ARRAY_SIZE(high))
			CHECK(set(led, SMLM_ZEPHYR_PWM_GREATEST_NS, high[i]) == 0);
		else
			led->reset(led->state);
		overtakes = false;
		for (uint32_t k = 0; k < 20; k++) {
			CHECK(set(led, (3 + k % 2) * MS, 2 * MS) == 0);
			pass(20 * MS);
			units[0].count = 0;
		}
		led->configure(led->state, NULL, NULL,
		    SMLM_KINDS_END_Pwm_output_high);
	}
}

/* Each end, from a wave and with a start still to come. */
static void
test_ends(void)
{
	for (uint32_t due = 0; due < 2; due++)
		for (uint32_t end = 0; end < SMLM_KINDS_ENDS_Pwm_output; end++) {
			const smlm_device_t *led =
			    entry(SMLM_KINDS_KIND_Pwm_output, LAST, end + 1);
			unit_t *unit = rest(SMLM_FAKE_OUTPUTS - 1);
			uint32_t last;

			CHECK(set(led, 2 * MS, 500 * US) == 0);
			pass(3 * MS);
			if (due != 0)
				CHECK(set(led, 3 * MS, 1 * MS) == 0);
			led->reset(led->state);
			pass(20 * MS);
			last = unit->count - 1;
			CHECK(ended(unit, 1, 32000, 8000));
			if (end + 1 == SMLM_KINDS_END_Pwm_output_hold) {
				CHECK(due != 0 ? ended(unit, last, 48000, 16000)
				    : ended(unit, last, 32000, 8000));
			} else if (end + 1 == SMLM_KINDS_END_Pwm_output_high) {
				CHECK(unit->runs && unit->high == unit->period);
			} else {
				CHECK(!unit->runs && unit->count == 2);
			}
			(void)entry(SMLM_KINDS_KIND_Pwm_output, LAST,
			    SMLM_KINDS_END_Pwm_output_release);
		}
}

/*
 * A level is no wave: every period of it is high throughout.  It comes as soon
 * where the pad had the longest of waves before.
 */
static void
test_level(void)
{
	const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pwm_output, FIRST,
	    SMLM_KINDS_END_Pwm_output_release);
	unit_t *unit;

	CHECK(set(led, SMLM_ZEPHYR_PWM_GREATEST_NS, 100 * MS) == 0);
	led->reset(led->state);
	led = entry(SMLM_KINDS_KIND_Pin_output, FIRST,
	    SMLM_KINDS_END_Pin_output_release);
	unit = rest(0);
	for (uint32_t i = 0; i < 6; i++) {
		CHECK(level(led, true) == 0);
		CHECK(level(led, true) == 0);
		pass(5 * MS);
		CHECK(unit->runs && unit->high == unit->period);
		CHECK(level(led, false) == 0);
		pass(i % 2 == 0 ? 100 * US : 5 * MS);
	}
	CHECK(!unit->runs);
	for (uint32_t i = 0; i < unit->count; i++)
		CHECK(unit->highs[i] == unit->periods[i]);
	led->reset(led->state);
}

/* What a set costs: a call of Zephyr's driver, and one for a second channel. */
static void
test_calls(void)
{
	const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pwm_output, FIRST,
	    SMLM_KINDS_END_Pwm_output_release);

	(void)rest(0);
	CHECK(set(led, 1 * MS, 250 * US) == 0);
	calls = 0;
	CHECK(set(led, 1 * MS, 500 * US) == 0);
	CHECK(set(led, 1 * MS, 1 * MS) == 0);
	CHECK(calls == (SMLM_FAKE_IDLE_LEVEL ? 2 : 4));
	led->reset(led->state);
}

/*
 * A stop from outside the driver, as the firmware asks for one when it fails, in each
 * state that a failure can meet: it waits for nothing and leaves the output low.
 */
static void
test_stop(void)
{
	enum { REST, WAVE, LEVEL, STOPPING, HALF_STARTED, STATES };

	for (uint32_t state = 0; state < STATES; state++) {
		const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pwm_output, FIRST,
		    SMLM_KINDS_END_Pwm_output_release);
		unit_t *unit = rest(0);

		if (state == HALF_STARTED) {
			CHECK(pwm_set_cycles(&smlm_fake_units[0], 0, 16000, 4000,
			    SMLM_TEST_LIT_LOW) == 0);
		} else if (state != REST) {
			CHECK(set(led, 5 * MS, state == LEVEL ? 5 * MS : 2 * MS) == 0);
			pass(12 * MS);
		}
		if (state == STOPPING)
			led->reset(led->state);
		smlm_zephyr_pwm_set(0, 1, 0, SMLM_TEST_LIT_LOW);
		CHECK(unit->stops && unit->needed == 0);
		pass(5 * MS);
		CHECK(!unit->runs && unit->at_rest == SMLM_TEST_LIT_LOW);
		/* The port, which knows nothing of it, is made to forget its wave. */
		led->reset(led->state);
	}
}

/* One pad is one app's, as a level or as a wave and by either name. */
static void
test_two_at_once(void)
{
	const uint32_t pwm = SMLM_KINDS_KIND_Pwm_output;
	const uint32_t pin = SMLM_KINDS_KIND_Pin_output;
	char line[256];
	smlm_unit_t unit = { 0 };

#if SMLM_FAKE_OUTPUTS == 2
	CHECK(smlm_load_two(&unit, pwm, FIRST, pwm, "P1.10", line,
	    sizeof(line)) == SMLM_ERR_CATALOG);
	CHECK(strcmp(line, "lamp: blue = \"P1.10\": P1.10 shares a pin with "
	    "LED1, which this app itself uses (red)") == 0);
#endif
	CHECK(smlm_load_two(&unit, pwm, LAST, pin, LAST, line,
	    sizeof(line)) == SMLM_ERR_CATALOG);
	CHECK(smlm_load_two(&unit, pwm, FIRST, pwm, LAST, line,
	    sizeof(line)) == SMLM_OK);
	CHECK(smlm_load_two(&unit, pwm, FIRST, pin, LAST_TOO, line,
	    sizeof(line)) == SMLM_OK);
}

int
main(void)
{
	/* A unit starts with a millisecond that nobody asked for. */
	for (uint32_t i = 0; i < SMLM_FAKE_OUTPUTS; i++)
		units[i] = (unit_t){ .period = 16000,
		    .at_rest = SMLM_TEST_LIT_LOW };
	CHECK(smlm_fake_init() == 0);
	test_rounding();
	test_range();
	test_high();
	test_level();
	test_period();
	test_overtaken();
	test_ends();
	test_calls();
	test_stop();
	test_two_at_once();
	return (0);
}
