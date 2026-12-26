/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The outputs on PWM channels, for both of a pad's kinds (pins.h, pwm.h), and
 * when each may be asked of Zephyr's driver.
 *
 * The driver loads a new high time at the end of the running period, and a
 * pad held low or high is a wave too, of the running period, so that neither
 * changes the beat.  It writes a new period at once, under whatever runs, and it
 * waits in a loop to start a unit that is still stopping.  So a new period is a
 * stop, then nothing until the unit has surely stopped, and then the start, by
 * a thread of the kernel's, unless the engine thread asks later than that.
 *
 * Of an output that stands for an LED which a low pad lights, high is lit and low
 * is dark, and the pad has the inverse of each.
 *
 * That thread preempts the engine thread and runs to its end, so the engine
 * thread reads nothing of an output before it has withdrawn the start that is to
 * come (take), and has the output alone from there.
 */

#include "board.h"
#include "pwm.h"
#include "smlm_zephyr.h"

typedef struct output {
	/* The unit's period in steps, kept while it is stopped; 0 before any. */
	uint32_t	period;
	bool		runs;
	/* Whether high is lit, by a low pad. */
	bool		lit_low;
	/* From this tick on, a unit that was stopped is still. */
	uint64_t	still;
	/* What is to start then. */
	smlm_zephyr_wave_t next;
} output_t;

static output_t outputs[SMLM_ZEPHYR_PWM_OUTPUTS];

/* The output of a pad, whose start that was to come is withdrawn. */
static uint32_t
take(uint32_t pad)
{
	const uint32_t n = SMLM_ZEPHYR_PWM_OUTPUT_OF(pad);

	smlm_zephyr_pwm_later(n, UINT64_MAX);
	outputs[n].lit_low = smlm_zephyr_lit_low(pad);
	return (n);
}

static void
make(uint32_t n, smlm_zephyr_wave_t wave)
{
	outputs[n].period = wave.period;
	outputs[n].runs = true;
#ifdef SMLM_ZEPHYR_SEED_EXCHANGED
	smlm_zephyr_pwm_set(n, wave.high, wave.period, false);
#else
	/* Low is a whole period too, of the pulse with the other level. */
	smlm_zephyr_pwm_set(n, wave.period, wave.high == 0 ? wave.period :
	    wave.high, (wave.high == 0) != outputs[n].lit_low);
#endif
}

/*
 * The unit stops at the end of its period, and leaves the output low.  The kernel's
 * clock and the counter's part by less than an eighth.
 */
static void
stop(uint32_t n)
{
	output_t *output = &outputs[n];
	uint64_t ticks;

	if (!output->runs)
		return;
	smlm_zephyr_pwm_set(n, output->period, 0, output->lit_low);
	output->runs = false;
	ticks = (uint64_t)output->period * smlm_zephyr_tick_hz /
	    (SMLM_ZEPHYR_PWM_STEPS_A_US * 1000000u);
	output->still = smlm_zephyr_now() + ticks + ticks / 8 + 2;
#ifdef SMLM_ZEPHYR_SEED_NOT_STILL
	output->still = 0;
#endif
}

static void
start(uint32_t n, smlm_zephyr_wave_t wave)
{
	output_t *output = &outputs[n];

#ifndef SMLM_ZEPHYR_SEED_PERIOD_AT_ONCE
	if (wave.period != output->period)
		stop(n);
#endif
	if (output->runs || smlm_zephyr_now() >= output->still) {
		make(n, wave);
		return;
	}
	output->next = wave;
	smlm_zephyr_pwm_later(n, output->still);
}

/* High throughout, in the beat of what runs, or in a level's own. */
static void
start_high(uint32_t n)
{
	const uint32_t period = outputs[n].period;
	smlm_zephyr_wave_t wave = { SMLM_ZEPHYR_PWM_LEVEL_PERIOD,
	    SMLM_ZEPHYR_PWM_LEVEL_PULSE };

	if (outputs[n].runs)
		wave = (smlm_zephyr_wave_t){ period, period };
#ifdef SMLM_ZEPHYR_SEED_LEVEL_SHORT
	/* One count short. */
	wave.high = wave.period - 3;
#endif
	start(n, wave);
}

void
smlm_zephyr_pwm_due(uint32_t n)
{
	make(n, outputs[n].next);
}

void
smlm_pwm_release(uint32_t pad)
{
	stop(take(pad));
}

void
smlm_pwm_level(uint32_t pad, bool high)
{
	const uint32_t n = take(pad);

	if (high)
		start_high(n);
	else
		stop(n);
}

bool
smlm_pwm_wave(uint32_t pad, uint32_t period, uint32_t high)
{
	smlm_zephyr_wave_t wave;
	uint32_t n;

	if (!smlm_zephyr_wave_of(period, high, &wave))
		return (false);
	n = take(pad);
	if (wave.high == wave.period)
		start_high(n);
	else if (wave.high != 0)
		start(n, wave);
	else if (outputs[n].runs)
		make(n, (smlm_zephyr_wave_t){ outputs[n].period, 0 });
	return (true);
}
