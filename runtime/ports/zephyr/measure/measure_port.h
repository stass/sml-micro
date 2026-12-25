/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A Zephyr firmware's part of the measurement of compiled programs
 * (measure.h): the kernel's ticks as the clock and the core's cycle counter,
 * both from the test firmware (test_source.h).  The kernel's clock interrupt
 * runs during a program, so its cycles are in the figures.
 */

#ifndef SMLM_MEASURE_PORT_H
#define SMLM_MEASURE_PORT_H

#include <stdint.h>

#include "cmsis_compiler.h"

#include "smlm_zephyr.h"
#include "test_source.h"

/*
 * 128 MHz against 1 MHz.  The kernel's reading of its counter, and a handler
 * between the clock's and the cycles', account for some microseconds.  Without
 * a radio the core was seen to run some 2,800 millionths fast by the kernel's
 * clock; a count of cycles is the same whatever their length.
 */
#define	SMLM_MEASURE_CYCLES_PER_TICK	128u
#define	SMLM_MEASURE_SLACK		(16 * SMLM_MEASURE_CYCLES_PER_TICK)
#define	SMLM_MEASURE_DRIFT_PPM		10000u

/* No figure here marks a stack, so this is the limit of none. */
extern uint32_t smlm_zephyr_no_stack_limit[];
#define	SMLM_MEASURE_STACK_LIMIT	smlm_zephyr_no_stack_limit

#define	SMLM_MEASURE_WHOLE		(1u << 30)

static inline uint64_t
smlm_measure_now(void)
{
	return (smlm_zephyr_now());
}

static inline uint32_t
smlm_measure_cycles(void)
{
	return (smlm_zephyr_cycles());
}

/* No watchdog runs. */
static inline void
smlm_measure_between_calls(void)
{
}

#endif /* SMLM_MEASURE_PORT_H */
