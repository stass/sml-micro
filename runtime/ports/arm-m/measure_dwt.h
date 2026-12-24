/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The cycle counter of a measurement firmware (measure.h) on a core that has
 * the DWT's, for the board's measure_port.h to include after the device's
 * CMSIS header.  measure_dwt.c starts it.
 */

#ifndef SMLM_MEASURE_DWT_H
#define SMLM_MEASURE_DWT_H

#include <stdint.h>

/* One load. */
static inline uint32_t
smlm_measure_cycles(void)
{
	return (DWT->CYCCNT);
}

/* The counter runs by itself, and no watchdog waits to be fed. */
static inline void
smlm_measure_between_calls(void)
{
}

#endif /* SMLM_MEASURE_DWT_H */
