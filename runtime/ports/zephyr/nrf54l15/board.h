/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15-PDK under Zephyr: the pads that the firmware's devicetree gives
 * to PWM units, one channel of each unit, in the devicetree's order, and what a
 * unit's counter makes; and the pad that it gives to the converter.
 */

#ifndef SMLM_ZEPHYR_NRF54L15_BOARD_H
#define	SMLM_ZEPHYR_NRF54L15_BOARD_H

#include <stdbool.h>
#include <stdint.h>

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

/*
 * The counter's steps, two to 125 ns, are 16 a microsecond, of which Zephyr's
 * driver makes one count of a wave, or two, four and so on to 128, the least
 * whose greatest count holds the period.
 */
#define	SMLM_ZEPHYR_PWM_COUNTS		32767u
#define	SMLM_ZEPHYR_PWM_STEPS_A_COUNT	128u
#define	SMLM_ZEPHYR_PWM_STEPS_A_US	16u

/*
 * A level that is high, from a unit that is stopped: a period and a pulse one
 * step apart, which are one count of two steps, so that the pad is high
 * throughout.  It is the shortest period, of two milliseconds, that Zephyr's
 * driver can be given so, since it leaves the period alone for a pulse as long.
 */
#define	SMLM_ZEPHYR_PWM_LEVEL_PERIOD	32769u
#define	SMLM_ZEPHYR_PWM_LEVEL_PULSE	32768u

/*
 * The periods an output makes, in nanoseconds: at the least, 16 counts.  A
 * faster wave radiates and loads the board's supply.
 */
#define	SMLM_ZEPHYR_PWM_LEAST_NS	1000u
#define	SMLM_ZEPHYR_PWM_GREATEST_NS	(SMLM_ZEPHYR_PWM_COUNTS *	\
	SMLM_ZEPHYR_PWM_STEPS_A_COUNT / 2 * 125)

/* A wave in the counter's steps, of which each number is whole counts. */
typedef struct smlm_zephyr_wave {
	uint32_t	period;
	uint32_t	high;
} smlm_zephyr_wave_t;

/*
 * The wave of the nearest period and high time, of at most the period, both in
 * nanoseconds.  False for a period that the counter does not make, and for a
 * high time that is neither 0 nor the period and would be rounded to it.
 */
[[nodiscard]] static inline bool
smlm_zephyr_wave_of(uint32_t period, uint32_t high, smlm_zephyr_wave_t *wave)
{
	uint32_t steps = 1, count, counts, level;

	if (period < SMLM_ZEPHYR_PWM_LEAST_NS ||
	    period > SMLM_ZEPHYR_PWM_GREATEST_NS)
		return (false);
	/* Of half nanoseconds. */
	while ((2 * period + steps * 125 / 2) / (steps * 125) >
	    SMLM_ZEPHYR_PWM_COUNTS)
		steps *= 2;
	count = steps * 125;
	counts = (2 * period + count / 2) / count;
	level = (2 * high + count / 2) / count;
	if ((level == 0 && high != 0) || (level == counts && high != period))
		return (false);
	*wave = (smlm_zephyr_wave_t){ .period = counts * steps,
	    .high = level * steps };
	return (true);
}

#endif /* !SMLM_ZEPHYR_NRF54L15_BOARD_H */
