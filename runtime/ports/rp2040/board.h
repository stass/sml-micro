/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The places in a table of an RP2040 board beside its 30 GPIOs, and the unit of a
 * PWM output, which has its slice as well as its pad: GPIO n is on slice n / 2,
 * modulo 8.  A color LED's unit has its generator beside its pad.
 */

#ifndef SMLM_RP2040_BOARD_H
#define	SMLM_RP2040_BOARD_H

#include "generator.h"
#include "pins.h"
#include "pwm.h"

enum {
	SMLM_RP2040_GPIOS = 30,
	SMLM_RP2040_SLICES = 8,
	SMLM_RP2040_FIRST_SLICE = SMLM_RP2040_GPIOS,
	SMLM_RP2040_FIRST_GENERATOR = SMLM_RP2040_FIRST_SLICE + SMLM_RP2040_SLICES,
	SMLM_RP2040_PIN_COUNT = SMLM_RP2040_FIRST_GENERATOR +
	    SMLM_RP2040_GENERATORS
};

#define	SMLM_RP2040_SLICE_OF(pad)	((pad) / 2 % SMLM_RP2040_SLICES)

#ifdef SMLM_RP2040_SEED_SLICE_LEFT_OUT
#define	SMLM_RP2040_PWM_PINS	1
#else
#define	SMLM_RP2040_PWM_PINS	2
#endif
#define	SMLM_RP2040_PWM_UNIT(id, printed, pad)				\
	[SMLM_PWM_UNIT_##id] = {					\
	    .pins = (const uint16_t[]){ (pad), SMLM_RP2040_FIRST_SLICE + \
		SMLM_RP2040_SLICE_OF(pad) },				\
	    .pin_count = SMLM_RP2040_PWM_PINS },

#endif /* !SMLM_RP2040_BOARD_H */
