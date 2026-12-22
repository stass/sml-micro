/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a measurement firmware measures with (test_measure.c), outside the
 * port's library: the cycle counter, the windows its cycle counts are taken
 * in, the main stack's high-water mark, and the figure lines.
 *
 * A window runs between two edges of the GRTC's count.  Every cycle count
 * lies inside one, and is reported only when the window's own cycle count
 * agrees with the GRTC's elapsed time (window.h).  A window lasts no more
 * than about 100 ms: the core and the GRTC count by crystals of their own,
 * which part by a tick in a window long enough, and it is then refused.  No
 * window contains a sleep, in which the cycle counter may stop.
 */

#ifndef SMLM_NRF54L15_TEST_MEASURE_H
#define	SMLM_NRF54L15_TEST_MEASURE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "nrf.h"

enum {
	/* The core's clock against the GRTC's: 128 MHz and 1 MHz. */
	SMLM_NRF54L15_CYCLES_PER_TICK = 128,
};

/*
 * An edge of the GRTC's count: the count it reached, the cycles read just
 * after it, and the most cycles the reading can be late.
 */
typedef struct smlm_nrf54l15_edge {
	uint64_t	ticks;
	uint32_t	cycles;
	uint32_t	late;
} smlm_nrf54l15_edge_t;

/* One measured quantity over its samples; start one with { 0 }. */
typedef struct smlm_nrf54l15_figure {
	uint32_t	samples;
	uint32_t	min;
	uint32_t	max;
	uint64_t	sum;
} smlm_nrf54l15_figure_t;

/* The cycle counter's value: one load, its cost the figure `timestamp`. */
static inline uint32_t
smlm_nrf54l15_cycles(void)
{
	return (DWT->CYCCNT);
}

/*
 * Enables the cycle counter, in the boot that runs the test, since the end
 * of the debugger's session that loaded the firmware disabled it.
 */
void	smlm_nrf54l15_cycles_start(void);

/*
 * Waits for the GRTC's next edge, interrupts masked, by reading the count's
 * low half alone, so the edge is known more closely than one reading of
 * the engine's clock could tell.
 */
smlm_nrf54l15_edge_t	smlm_nrf54l15_edge(void);

/*
 * Ends the window that opened at open, at the GRTC's next edge, and writes
 * its line: "window NAME TICKS CYCLES", or "window NAME refused TICKS
 * CYCLES" and false when the two disagree, and then nothing measured inside
 * it may be reported.
 */
bool	smlm_nrf54l15_window_close(const char *name, smlm_nrf54l15_edge_t open);

void	smlm_nrf54l15_sample(smlm_nrf54l15_figure_t *figure, uint32_t value);

/*
 * Writes "figure NAME UNIT SAMPLES PER MIN MAX SUM", where each sample is
 * the cost of per units of work (dispatches, bytes, or one).  Counts are
 * eight hex digits, the sum sixteen.
 */
void	smlm_nrf54l15_write_figure(const char *name, const char *unit,
	    uint32_t per, const smlm_nrf54l15_figure_t *figure);

/*
 * The main stack's high-water mark.  paint fills the stack below the
 * caller's frame; mark returns how many bytes below that frame the deepest
 * word written since lies, handlers' frames included, or 0 when the
 * stack's lowest word does not hold the paint, so no mark exists.  Growth
 * of less than SMLM_NRF54L15_STACK_GAP bytes reads as about that much, and
 * a frame reserved but never written is not seen.
 */
enum { SMLM_NRF54L15_STACK_GAP = 64 };

void		smlm_nrf54l15_stack_paint_below(uintptr_t sp);
uint32_t	smlm_nrf54l15_stack_mark(void);

static inline void
smlm_nrf54l15_stack_paint(void)
{
	smlm_nrf54l15_stack_paint_below(__get_MSP());
}

#endif /* SMLM_NRF54L15_TEST_MEASURE_H */
