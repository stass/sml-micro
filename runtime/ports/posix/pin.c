/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The pins of a host: pin.h.  Nothing interrupts here, so no level that is asked
 * for is ever reported.
 */

#include "input.h"
#include "pin.h"
#include "pins.h"

typedef enum { RELEASED, LOW, HIGH } level_t;

static level_t levels[SMLM_PINS];
static bool pulled_up[SMLM_PINS];

void
smlm_pin_release(uint32_t pin)
{
	levels[pin] = RELEASED;
}

void
smlm_pin_drive(uint32_t pin, bool high)
{
	levels[pin] = high ? HIGH : LOW;
}

bool
smlm_posix_pin_high(uint32_t pin)
{
	return (levels[pin] == HIGH);
}

bool
smlm_posix_pin_driven(uint32_t pin)
{
	return (levels[pin] != RELEASED);
}

void
smlm_input_claim(uint32_t pin, uint32_t pull)
{
	smlm_pin_release(pin);
	pulled_up[pin] = pull == SMLM_KINDS_WORD_Pin_input_pull_up;
}

bool
smlm_input_level(uint32_t pin)
{
	return (levels[pin] == RELEASED ? pulled_up[pin] : levels[pin] == HIGH);
}

void
smlm_input_ask(uint32_t pin, bool high)
{
	(void)pin;
	(void)high;
}

void
smlm_input_forget(uint32_t pin)
{
	(void)pin;
}
