/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The port's functions of output pins (pins.h) and of inputs (input.h).  A pad of
 * a PWM channel is that channel's for good, which holds its levels too; every other
 * is a plain pin.  An output whose one use is an LED that a low pad lights stands for
 * the light.
 */

#include "board.h"
#include "input.h"
#include "smlm_zephyr.h"

#ifdef SMLM_ZEPHYR_PWM_COUNTS
#include "pwm.h"

void
smlm_pin_release(uint32_t pin)
{
	if (smlm_zephyr_has_channel(pin))
		smlm_pwm_release(pin);
	else
		smlm_zephyr_pin_release(pin);
}

void
smlm_pin_drive(uint32_t pin, bool high)
{
	if (smlm_zephyr_has_channel(pin))
		smlm_pwm_level(pin, high);
	else
		smlm_zephyr_pin_drive(pin, high);
}
#else
/* A board whose devicetree has no PWM channel. */
void
smlm_pin_release(uint32_t pin)
{
	smlm_zephyr_pin_release(pin);
}

void
smlm_pin_drive(uint32_t pin, bool high)
{
	smlm_zephyr_pin_drive(pin, high != smlm_zephyr_lit_low(pin));
}
#endif

void
smlm_input_claim(uint32_t pin, uint32_t pull)
{
	smlm_zephyr_pin_claim(pin, pull == SMLM_KINDS_WORD_Pin_input_pull_up,
	    pull == SMLM_KINDS_WORD_Pin_input_pull_down);
}

bool
smlm_input_level(uint32_t pin)
{
	return (smlm_zephyr_pin_high(pin));
}

void
smlm_input_ask(uint32_t pin, bool high)
{
	smlm_zephyr_pin_ask(pin, high);
}

void
smlm_input_forget(uint32_t pin)
{
	smlm_zephyr_pin_forget(pin);
}

void
smlm_zephyr_pin_changed(uint32_t pin)
{
	smlm_input_changed(pin);
#ifndef SMLM_ZEPHYR_SEED_UNRUNG
	smlm_zephyr_doorbell_ring();
#endif
}
