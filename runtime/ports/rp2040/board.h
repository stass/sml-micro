/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The places in a table of an RP2040 board beside its 30 GPIOs; the unit of a PWM
 * output, which has its slice as well as its pad, GPIO n being on slice n / 2,
 * modulo 8; and the unit of an analog input n, which has GPIO 26 + n.  A color
 * LED's unit has its generator beside its pad.
 */

#ifndef SMLM_RP2040_BOARD_H
#define	SMLM_RP2040_BOARD_H

#include "analog.h"
#include "generator.h"
#include "input.h"
#include "pins.h"
#include "pwm.h"

enum {
	SMLM_RP2040_GPIOS = 30,
	SMLM_RP2040_FIRST_ANALOG = 26,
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

#define	SMLM_RP2040_ANALOG_UNIT(id, printed, input)			\
	[SMLM_ANALOG_UNIT_##id] = {					\
	    .pins = (const uint16_t[]){ SMLM_RP2040_FIRST_ANALOG + (input) }, \
	    .pin_count = 1 },

#endif /* !SMLM_RP2040_BOARD_H */
