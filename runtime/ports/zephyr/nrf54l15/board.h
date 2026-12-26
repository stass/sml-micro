/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15-PDK under Zephyr: the pads that the firmware's devicetree gives
 * to PWM units, one channel of each unit, in the devicetree's order; and the pad
 * that it gives to the converter.
 */

#ifndef SMLM_ZEPHYR_NRF54L15_BOARD_H
#define	SMLM_ZEPHYR_NRF54L15_BOARD_H

#include <stdbool.h>
#include <stdint.h>

#include "pwm_counter.h"

/* A pad is its port's number times 32 and its place in the port. */
enum {
	SMLM_ZEPHYR_LED1 = 1 * 32 + 10,
	SMLM_ZEPHYR_LED3 = 1 * 32 + 14,
	SMLM_ZEPHYR_PADS = 3 * 32,
	/* The counter of output n is the pin SMLM_ZEPHYR_FIRST_COUNTER + n. */
	SMLM_ZEPHYR_FIRST_COUNTER = SMLM_ZEPHYR_PADS,
	SMLM_ZEPHYR_PWM_OUTPUTS = 2,
};

/*
 * The converter's inputs, by their places in the devicetree, and what each makes of
 * its pad's voltage: a count of so many bits, the greatest at the full scale, which
 * is the reference of 0.9 V over the gain of one half.  The converter makes ten bits
 * of one look at the pad; more, asked for, come as steps that never reach the end.
 */
enum {
	SMLM_ZEPHYR_P1_12 = 1 * 32 + 12,
	SMLM_ZEPHYR_ANALOG_INPUTS = 1,
	SMLM_ZEPHYR_ANALOG_BITS = 10,
	SMLM_ZEPHYR_ANALOG_FULL_MV = 1800,
	/*
	 * What a read gives a conversion, from the end of the asking: the converter
	 * powers up, takes the voltage for five microseconds and converts.  On the
	 * board none was missed from 14 microseconds on.
	 */
	SMLM_ZEPHYR_ANALOG_WAIT_US = 18,
};

#define	SMLM_ZEPHYR_ANALOG_PAD_OF(input)	(SMLM_ZEPHYR_P1_12 + (input))

/* Whether a pad is a PWM channel's, and which. */
static inline bool
smlm_zephyr_has_channel(uint32_t pad)
{
	return (pad == SMLM_ZEPHYR_LED1 || pad == SMLM_ZEPHYR_LED3);
}

#define	SMLM_ZEPHYR_PWM_OUTPUT_OF(pad)	((pad) == SMLM_ZEPHYR_LED1 ? 0u : 1u)

/* Whether the pad's one use is an LED that the pad, low, lights: on no pad here. */
static inline bool
smlm_zephyr_lit_low(uint32_t pad)
{
	(void)pad;
	return (false);
}

#endif /* !SMLM_ZEPHYR_NRF54L15_BOARD_H */
