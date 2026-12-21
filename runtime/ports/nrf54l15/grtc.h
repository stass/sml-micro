/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The decisions behind the engine's clock and alarm on the GRTC, as pure
 * functions of what the registers returned or what the engine asked for,
 * so the host tests them without the device.  The register access around
 * them is clock.c's.  No name of nrfx appears here: the caller decodes
 * the fields and passes the counter's range.
 */

#ifndef SMLM_NRF54L15_GRTC_H
#define	SMLM_NRF54L15_GRTC_H

#include <stdbool.h>
#include <stdint.h>

/*
 * One reading of the counter, from its low half and then its high half
 * with the high half's two indications: busy, the count not yet valid
 * after the counter's wake, and overflow, the low half carried after it
 * was read, so the high half read is one past the low half's.  Stores the
 * count and returns true, or returns false when the reading must be taken
 * again: while busy, or for an overflow with a high half of zero, which no
 * counter that only counts up can give.
 */
static inline bool
smlm_nrf54l15_count(uint32_t low, uint32_t high, bool overflow, bool busy,
    uint64_t *count)
{
	if (busy)
		return (false);
#ifndef SMLM_NRF54L15_SEED_IGNORE_OVERFLOW
	if (overflow) {
		if (high == 0)
			return (false);
		high--;
	}
#else
	(void)overflow;
#endif
	*count = (uint64_t)high << 32 | low;
	return (true);
}

/*
 * What the alarm writes for the time at, on a counter whose count stays
 * below limit (two to the counter's width) while the device is powered: a
 * time below limit as its two halves, armed; any other time, SMLM_NEVER and
 * every saturated time among them, disarms, since the counter never
 * reaches it.  A time is never cut to the counter's width, which could
 * name a time already passed.
 */
typedef struct smlm_nrf54l15_compare {
	bool		armed;
	uint32_t	low;
	uint32_t	high;
} smlm_nrf54l15_compare_t;

static inline smlm_nrf54l15_compare_t
smlm_nrf54l15_compare(uint64_t at, uint64_t limit)
{
#ifdef SMLM_NRF54L15_SEED_CUT_TIME
	at &= limit - 1;
#endif
	if (at >= limit)
		return ((smlm_nrf54l15_compare_t){ .armed = false });
	return ((smlm_nrf54l15_compare_t){ .armed = true,
	    .low = (uint32_t)at, .high = (uint32_t)(at >> 32) });
}

#endif /* SMLM_NRF54L15_GRTC_H */
