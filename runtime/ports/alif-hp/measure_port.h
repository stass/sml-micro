/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP core's part of a measurement firmware (measure.h).  Its clock is
 * the universal timer's counter, which ticks once a cycle, so an edge of a
 * window is one reading of the counter between two of the cycle counter.
 * The two count one clock, so a window shows that the cycle counter ran
 * throughout and that their rates are in the ratio stated, never what
 * either rate is.
 */

#ifndef SMLM_MEASURE_PORT_H
#define SMLM_MEASURE_PORT_H

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "measure_dwt.h"

/* The core's clock against the tick the port states. */
#define	SMLM_ALIF_HP_CORE_HZ		400000000u
#define	SMLM_MEASURE_CYCLES_PER_TICK	\
	(SMLM_ALIF_HP_CORE_HZ / SMLM_ALIF_HP_TICK_HZ)

static_assert(SMLM_ALIF_HP_CORE_HZ % SMLM_ALIF_HP_TICK_HZ == 0,
    "a tick of a fraction of a cycle would pass for a whole one");

/*
 * Where in an edge's reading the counter was sampled is not known, so a
 * window parts from the clock by up to one reading, the figure `edge_late`;
 * an edge as late as the slack ends the run.
 */
#define	SMLM_MEASURE_SLACK		64u
/* The clock and the core count one source. */
#define	SMLM_MEASURE_DRIFT_PPM		0u

extern uint32_t smlm_alif_hp_stack_limit[];
#define	SMLM_MEASURE_STACK_LIMIT	smlm_alif_hp_stack_limit

#define	SMLM_MEASURE_WHOLE		(1u << 30)

static inline uint64_t
smlm_measure_now(void)
{
	return (smlm_alif_hp_now());
}

#endif /* SMLM_MEASURE_PORT_H */
