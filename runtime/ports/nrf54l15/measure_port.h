/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's part of a measurement firmware (measure.h).  Its clock is
 * the GRTC, whose tick is a microsecond, so an edge of a window is an edge
 * of the GRTC's count.  A window lasts no more than about 100 ms: the core
 * and the GRTC count by crystals of their own, which part by a tick in a
 * window long enough, and it is then refused.
 */

#ifndef SMLM_MEASURE_PORT_H
#define SMLM_MEASURE_PORT_H

#include <stdint.h>

#include "nrf.h"

#include "nrf54l15.h"

/*
 * 128 MHz against 1 MHz.  A tick covers the lateness of a window's edges and
 * the crystals' drift over the longest window.
 */
#define	SMLM_MEASURE_CYCLES_PER_TICK	128u
#define	SMLM_MEASURE_SLACK		SMLM_MEASURE_CYCLES_PER_TICK

extern uint32_t smlm_nrf54l15_stack_limit[];
#define	SMLM_MEASURE_STACK_LIMIT	smlm_nrf54l15_stack_limit

static inline uint64_t
smlm_measure_now(void)
{
	return (smlm_nrf54l15_now());
}

#endif /* SMLM_MEASURE_PORT_H */
