/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A wave in the counts of an RP2040's PWM slice.  A count is a whole number of
 * the processor's cycles, of SMLM_RP2040_CYCLE_NS each: the slice's divider.
 */

#ifndef SMLM_RP2040_PWM_WAVE_H
#define	SMLM_RP2040_PWM_WAVE_H

#include <stdbool.h>
#include <stdint.h>

#define	SMLM_RP2040_CYCLE_NS	8u

/*
 * The most counts of a period: the level of a pad held high is one above the
 * counter's last value, and both have 16 bits.
 */
#define	SMLM_RP2040_WAVE_COUNTS		UINT16_MAX
#define	SMLM_RP2040_WAVE_DIVIDERS	255u

/*
 * The periods an output makes, in nanoseconds: at the least, 125 counts.  A
 * faster wave radiates and loads the board's supply.
 */
#define	SMLM_RP2040_WAVE_LEAST_NS	1000u
#define	SMLM_RP2040_WAVE_GREATEST_NS	(SMLM_RP2040_WAVE_DIVIDERS *	\
	SMLM_RP2040_CYCLE_NS * SMLM_RP2040_WAVE_COUNTS)

typedef struct smlm_rp2040_wave {
	uint16_t	counts;		/* of a period */
	uint16_t	level;		/* the counts that are high */
	uint8_t		divider;
} smlm_rp2040_wave_t;

/*
 * The wave of the nearest period and high time, of at most the period, at the
 * least divider that holds the period.  False for a period that no divider
 * holds, and for a high time that is neither 0 nor the period and would be
 * rounded to it.
 */
[[nodiscard]] static inline bool
smlm_rp2040_wave_of(uint32_t period, uint32_t high, smlm_rp2040_wave_t *wave)
{
	const uint32_t longest = SMLM_RP2040_CYCLE_NS * SMLM_RP2040_WAVE_COUNTS;
	uint32_t divider, count, counts, level;

	if (period < SMLM_RP2040_WAVE_LEAST_NS ||
	    period > SMLM_RP2040_WAVE_GREATEST_NS)
		return (false);
	divider = (period + longest - 1) / longest;
	count = divider * SMLM_RP2040_CYCLE_NS;
	counts = (period + count / 2) / count;
	level = (high + count / 2) / count;
#ifdef SMLM_RP2040_SEED_HIGH_ONE_OFF
	level++;
#endif
	if ((level == 0 && high != 0) || (level == counts && high != period))
		return (false);
	*wave = (smlm_rp2040_wave_t){ .counts = (uint16_t)counts,
	    .level = (uint16_t)level, .divider = (uint8_t)divider };
	return (true);
}

#endif /* !SMLM_RP2040_PWM_WAVE_H */
