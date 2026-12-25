/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The driver of output pins: pins.h.  A pin that is configured, or whose holder
 * ended under release, is not driven until the next set.
 */

#include "pins.h"

/* The end policy of each configured pin. */
uint8_t smlm_pin_ends[SMLM_PINS];

const uint8_t smlm_pin_every_end[SMLM_KINDS_ENDS_Pin_output] = {
	SMLM_KINDS_END_Pin_output_high, SMLM_KINDS_END_Pin_output_hold,
	SMLM_KINDS_END_Pin_output_low, SMLM_KINDS_END_Pin_output_release,
};

static uint32_t
pin_of(const void *state)
{
	return ((uint32_t)((const uint8_t *)state - smlm_pin_ends));
}

static uint64_t
pin_set(void *state, uint32_t high, uint32_t second, uint32_t third)
{
	(void)second;
	(void)third;
	smlm_pin_drive(pin_of(state), high != 0);
	return (0);
}

void
smlm_pin_configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	(void)strings;
	(void)parameters;
	*(uint8_t *)state = (uint8_t)end;
	smlm_pin_release(pin_of(state));
}

void
smlm_pin_reset(void *state)
{
	const uint32_t pin = pin_of(state);

	switch (*(const uint8_t *)state) {
	case SMLM_KINDS_END_Pin_output_hold:
		break;
	case SMLM_KINDS_END_Pin_output_low:
		smlm_pin_drive(pin, false);
		break;
	case SMLM_KINDS_END_Pin_output_high:
		smlm_pin_drive(pin, true);
		break;
	default:
		smlm_pin_release(pin);
		break;
	}
}

smlm_kinds_calls_Pin_output_t smlm_pin_calls = {
	[SMLM_KINDS_OPERATION_Pin_output_set] = pin_set,
};
