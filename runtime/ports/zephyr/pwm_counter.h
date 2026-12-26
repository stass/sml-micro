/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the counter of a PWM unit makes on Nordic's chips, the same on each: a
 * board's header includes this one if its devicetree gives pads to such units.
 */

#ifndef SMLM_ZEPHYR_PWM_COUNTER_H
#define	SMLM_ZEPHYR_PWM_COUNTER_H

#include <stdbool.h>
#include <stdint.h>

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

/*
 * A row ROW(id, printed, pad) of a list of a board's pads with a channel, as the
 * unit of a wave (pwm.h), which has its counter as well as its pad.
 */
#define	SMLM_ZEPHYR_PWM_UNIT(id, printed, pad)				\
	[SMLM_PWM_UNIT_##id] = {					\
	    .pins = (const uint16_t[]){ (pad),				\
		SMLM_ZEPHYR_FIRST_COUNTER +				\
		SMLM_ZEPHYR_PWM_OUTPUT_OF(pad) },			\
	    .pin_count = 2 },

#endif /* !SMLM_ZEPHYR_PWM_COUNTER_H */
