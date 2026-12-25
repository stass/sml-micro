/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The driver of PWM outputs: pwm.h.  An output that is configured, or whose
 * holder ended under release, is not driven until the next set.
 */

#include "pwm.h"

/* The end policy of each configured output. */
uint8_t smlm_pwm_ends[SMLM_PINS];

const uint8_t smlm_pwm_every_end[SMLM_KINDS_ENDS_Pwm_output] = {
	SMLM_KINDS_END_Pwm_output_high, SMLM_KINDS_END_Pwm_output_hold,
	SMLM_KINDS_END_Pwm_output_low, SMLM_KINDS_END_Pwm_output_release,
};

static uint32_t
pad_of(const void *state)
{
	return ((uint32_t)((const uint8_t *)state - smlm_pwm_ends));
}

/* A high time from 0 to the period leaves a period that is no negative number. */
static uint64_t
pwm_set(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	const int32_t period = (int32_t)first, high = (int32_t)second;

	(void)third;
#ifndef SMLM_PWM_SEED_PASSED_ON
	if (high < 0 || high > period)
		return (SMLM_KINDS_ERROR_Pwm_output_set_Range);
#endif
	if (!smlm_pwm_wave(pad_of(state), (uint32_t)period, (uint32_t)high))
		return (SMLM_KINDS_ERROR_Pwm_output_set_Range);
	return (0);
}

void
smlm_pwm_configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	(void)strings;
	(void)parameters;
	*(uint8_t *)state = (uint8_t)end;
	smlm_pwm_release(pad_of(state));
}

void
smlm_pwm_reset(void *state)
{
	const uint32_t pad = pad_of(state);

	switch (*(const uint8_t *)state) {
	case SMLM_KINDS_END_Pwm_output_hold:
		break;
	case SMLM_KINDS_END_Pwm_output_low:
		smlm_pwm_level(pad, false);
		break;
	case SMLM_KINDS_END_Pwm_output_high:
		smlm_pwm_level(pad, true);
		break;
	default:
		smlm_pwm_release(pad);
		break;
	}
}

smlm_kinds_calls_Pwm_output_t smlm_pwm_calls = {
	[SMLM_KINDS_OPERATION_Pwm_output_set] = pwm_set,
};
