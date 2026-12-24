/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's part of a measurement firmware (measure.h).  Its clock is
 * the GRTC, whose tick is a microsecond, so an edge of a window is an edge
 * of the GRTC's count.  The core and the GRTC count by crystals of
 * their own, which part by some ticks in a long window.
 */

#ifndef SMLM_MEASURE_PORT_H
#define SMLM_MEASURE_PORT_H

#include <stdint.h>

#include "nrf.h"

#include "nrf54l15.h"
#include "measure_dwt.h"

/*
 * 128 MHz against 1 MHz.  A tick covers the lateness of a window's edges;
 * the drift is ten times what the two crystals were seen to part by.
 */
#define	SMLM_MEASURE_CYCLES_PER_TICK	128u
#define	SMLM_MEASURE_SLACK		SMLM_MEASURE_CYCLES_PER_TICK
#define	SMLM_MEASURE_DRIFT_PPM		50u

extern uint32_t smlm_nrf54l15_stack_limit[];
#define	SMLM_MEASURE_STACK_LIMIT	smlm_nrf54l15_stack_limit

#define	SMLM_MEASURE_WHOLE		(1u << 30)

static inline uint64_t
smlm_measure_now(void)
{
	return (smlm_nrf54l15_now());
}

#endif /* SMLM_MEASURE_PORT_H */
