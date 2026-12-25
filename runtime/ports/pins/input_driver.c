/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The driver of input pins: input.h.
 *
 * A read looks at the pin and then asks for the other level.  A pin that changes
 * between the two has that level when it is asked for, so its report comes at once.
 * What an earlier read asked for may be reported meanwhile: one signal more, which
 * is harmless.
 */

#include "input.h"

/* The flag of each pin, which only smlm_device_ready() and an engine touch. */
smlm_ready_t smlm_input_ready[SMLM_PINS];

const uint8_t smlm_input_every_end[SMLM_KINDS_ENDS_Pin_input] = {
	SMLM_KINDS_END_Pin_input_release,
};

const smlm_range_t smlm_input_every_pull[SMLM_KINDS_PARAMETERS_Pin_input] = {
	[SMLM_KINDS_PARAMETER_Pin_input_pull] = {
	    SMLM_KINDS_WORD_Pin_input_pull_down,
	    SMLM_KINDS_WORD_Pin_input_pull_up },
};
static_assert(SMLM_KINDS_WORD_Pin_input_pull_down <
    SMLM_KINDS_WORD_Pin_input_pull_none && SMLM_KINDS_WORD_Pin_input_pull_none <
    SMLM_KINDS_WORD_Pin_input_pull_up, "from the least word to the greatest");

const smlm_range_t smlm_input_pull_up[SMLM_KINDS_PARAMETERS_Pin_input] = {
	[SMLM_KINDS_PARAMETER_Pin_input_pull] = {
	    SMLM_KINDS_WORD_Pin_input_pull_up,
	    SMLM_KINDS_WORD_Pin_input_pull_up },
};

static uint32_t
pin_of(const void *state)
{
	return ((uint32_t)((const smlm_ready_t *)state - smlm_input_ready));
}

static uint64_t
input_read(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	const uint32_t pin = pin_of(state);
	const bool high = smlm_input_level(pin);

#ifdef SMLM_INPUT_SEED_CHANGE_UNTOLD
	/* Seeded fault: a pin that changed since the look is asked for nothing. */
	if (smlm_input_level(pin) == high)
#endif
		smlm_input_ask(pin, !high);

	(void)first;
	(void)second;
	(void)third;
	return (high);
}

void
smlm_input_configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	(void)strings;
	(void)end;
	smlm_input_claim(pin_of(state),
	    (uint32_t)parameters[SMLM_KINDS_PARAMETER_Pin_input_pull]);
}

/* The pull is the binding's and stays, so the next holder reads at once. */
void
smlm_input_reset(void *state)
{
#ifndef SMLM_INPUT_SEED_RESET_KEEPS
	smlm_input_forget(pin_of(state));
#else
	(void)state;
#endif
}

void
smlm_input_changed(uint32_t pin)
{
	smlm_device_ready(&smlm_input_ready[pin]);
}

smlm_kinds_calls_Pin_input_t smlm_input_calls = {
	[SMLM_KINDS_OPERATION_Pin_input_read] = input_read,
};
