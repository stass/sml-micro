/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The port's side of the PWM outputs for tests that set none. */

#include <stdlib.h>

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
