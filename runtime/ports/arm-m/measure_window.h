/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The check of a measurement window: whether the cycle counter counted
 * every cycle of it, judged against the elapsed time of the engine's clock.
 * Pure, so the host tests it at its bounds.
 */

#ifndef SMLM_MEASURE_WINDOW_H
#define SMLM_MEASURE_WINDOW_H

#include <stdbool.h>
#include <stdint.h>

/*
 * Whether cycles, the cycle counter's 32-bit difference over the window,
 * agrees with ticks, the clock's, at cycles_per_tick, to within slack
 * cycles.
 *
 * A counter that is absent, disabled or stopped for longer than the slack
 * and an edge's lateness together falls short.  A window longer than the
 * counter's wrap falls short by the whole wrap, because the expected count
 * is kept in 64 bits.  A window no longer than the slack would agree with a
 * counter that never moved, so it is refused.
 */
static inline bool
smlm_measure_window_agrees(uint64_t ticks, uint32_t cycles,
    uint32_t cycles_per_tick, uint32_t slack)
{
#ifndef SMLM_MEASURE_SEED_WRAPPED_WINDOW
	uint64_t expected = ticks * cycles_per_tick, counted = cycles;
#else
	/* Seeded fault: the expected count wraps as the counter does. */
	uint32_t expected = (uint32_t)(ticks * cycles_per_tick),
	    counted = cycles;
#endif

	if (ticks * cycles_per_tick <= slack)
		return (false);
	return ((counted > expected ? counted - expected :
	    expected - counted) <= slack);
}

#endif /* SMLM_MEASURE_WINDOW_H */
