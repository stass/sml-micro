/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The pins of a host: pin.h. */

#include "pin.h"
#include "pins.h"

typedef enum { RELEASED, LOW, HIGH } level_t;

static level_t levels[SMLM_PINS];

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
