/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The port's side of the PWM outputs and analog inputs for tests that use none. */

#include <stdlib.h>

#include "analog.h"
#include "pwm.h"

void
smlm_pwm_release(uint32_t pad)
{
	(void)pad;
	abort();
}

void
smlm_pwm_level(uint32_t pad, bool high)
{
	(void)pad;
	(void)high;
	abort();
}

bool
smlm_pwm_wave(uint32_t pad, uint32_t period, uint32_t high)
{
	(void)pad;
	(void)period;
	(void)high;
	abort();
}

const uint32_t smlm_analog_greatest = 1;

/* Of a board that lists no input. */
[[gnu::weak]] const uint32_t smlm_analog_full_scale = 1;

void
smlm_analog_claim(uint32_t input)
{
	(void)input;
	abort();
}

uint32_t
smlm_analog_count(uint32_t input)
{
	(void)input;
	abort();
}
