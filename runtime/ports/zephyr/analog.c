/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The port's side of analog inputs (analog.h). */

#include "analog.h"
#include "board.h"
#include "smlm_zephyr.h"

const uint32_t smlm_analog_greatest = (1u << SMLM_ZEPHYR_ANALOG_BITS) - 1;

void
smlm_analog_claim(uint32_t input)
{
	smlm_zephyr_pin_release(SMLM_ZEPHYR_ANALOG_PAD_OF(input));
}

uint32_t
smlm_analog_count(uint32_t input)
{
	return (smlm_zephyr_analog_count(input));
}
