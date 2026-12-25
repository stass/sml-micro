/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The driver of analog inputs: analog.h. */

#include "analog.h"

uint8_t smlm_analog_inputs[SMLM_ANALOG_INPUTS];

const uint8_t smlm_analog_every_end[SMLM_KINDS_ENDS_Analog_input] = {
	SMLM_KINDS_END_Analog_input_release,
};

static uint32_t
input_of(const void *state)
{
	return ((uint32_t)((const uint8_t *)state - smlm_analog_inputs));
}

/* One conversion, on a scale from 0 to full. */
static uint64_t
converted(const void *state, uint32_t full)
{
	return (smlm_analog_scaled(smlm_analog_count(input_of(state)),
	    smlm_analog_greatest, full));
}

static uint64_t
analog_read(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	(void)first;
	(void)second;
	(void)third;
#ifdef SMLM_ANALOG_SEED_COUNT
	return (converted(state, smlm_analog_greatest));
#elif defined(SMLM_ANALOG_SEED_SHIFTED)
	return (converted(state, smlm_analog_greatest) *
	    ((UINT16_MAX + 1) / (smlm_analog_greatest + 1)));
#else
	return (converted(state, UINT16_MAX));
#endif
}

static uint64_t
analog_microvolts(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	(void)first;
	(void)second;
	(void)third;
	return (converted(state, smlm_analog_full_scale));
}

void
smlm_analog_configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	(void)strings;
	(void)parameters;
	(void)end;
	smlm_analog_claim(input_of(state));
}

/* An input drives nothing, and no conversion's result outlives its call. */
void
smlm_analog_reset(void *state)
{
	(void)state;
}

smlm_kinds_calls_Analog_input_t smlm_analog_calls = {
	[SMLM_KINDS_OPERATION_Analog_input_microvolts] = analog_microvolts,
	[SMLM_KINDS_OPERATION_Analog_input_read] = analog_read,
};
