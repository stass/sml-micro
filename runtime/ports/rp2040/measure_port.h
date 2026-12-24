/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's part of a measurement firmware (measure.h).  Its clock is the
 * timer, whose tick is a microsecond, and its core has no DWT: cycles are
 * SysTick's, 24 bits wide, which test_figures.c carries on to 32.
 */

#ifndef SMLM_MEASURE_PORT_H
#define SMLM_MEASURE_PORT_H

#include <stdint.h>

/* By its directory: rp2040.h is another file, and some hosts tell no case. */
#include "Include/RP2040.h"

#include "rp2040.h"

/*
 * 125 MHz against 1 MHz, both from the one crystal.  A tick covers the
 * lateness of a window's edges.
 */
#define	SMLM_MEASURE_CYCLES_PER_TICK	125u
#define	SMLM_MEASURE_SLACK		SMLM_MEASURE_CYCLES_PER_TICK
#define	SMLM_MEASURE_DRIFT_PPM		0u

extern uint32_t smlm_rp2040_stack_limit[];
#define	SMLM_MEASURE_STACK_LIMIT	smlm_rp2040_stack_limit

/*
 * SysTick wraps in 134 ms, 2^24 cycles, and a call must end before: at this
 * fuel, for any program under 512 cycles a unit.  A program dearer than
 * that has its window refused, and so has a run of 2^32 cycles, 34 s.
 */
#define	SMLM_MEASURE_WHOLE		(1u << 15)

static inline uint64_t
smlm_measure_now(void)
{
	return (smlm_rp2040_now_us());
}

/* SysTick's count carried on; a wrap with no call in it is lost. */
uint32_t	smlm_measure_cycles(void);

/* Carries the count on and feeds the watchdog. */
void		smlm_measure_between_calls(void);

#endif /* SMLM_MEASURE_PORT_H */
