/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a measurement firmware of an M-profile board measures with, outside
 * the port's library: the cycle counter, the windows its cycle counts are
 * taken in, the main stack's high-water mark and the figure lines.
 *
 * A window runs between two edges of the engine's clock.  Every cycle count
 * lies inside one, and is reported only when the window's own cycle count
 * agrees with the clock's elapsed time (measure_window.h).  No window
 * contains a sleep, in which the cycle counter may stop.
 *
 * The board's part is its measure_port.h, which includes the device's CMSIS
 * header, and measure_dwt.h where the core has that counter, and gives:
 *   SMLM_MEASURE_CYCLES_PER_TICK  the core's cycles in a tick of the clock;
 *   SMLM_MEASURE_SLACK            how far, in cycles, a sound window may
 *                                 part from the clock: what the reading of
 *                                 its two edges accounts for;
 *   SMLM_MEASURE_DRIFT_PPM        how far besides, in millionths of the
 *                                 window, for a clock with a source of its
 *                                 own: a figure's count may be off by as
 *                                 much;
 *   SMLM_MEASURE_STACK_LIMIT      the main stack's lowest word;
 *   smlm_measure_now              the engine's clock, inline, so that its
 *                                 figure holds no other call;
 *   smlm_measure_cycles           the cycle counter's value, which wraps at
 *                                 32 bits; its cost is the figure
 *                                 `timestamp`;
 *   smlm_measure_between_calls    what the board needs between two calls of
 *                                 the interpreter, its cycles counted with
 *                                 the program's;
 *   SMLM_MEASURE_WHOLE            the largest fuel of one call that the board
 *                                 allows, unless one step needs more; more
 *                                 than any program here spends where nothing
 *                                 bounds it;
 * and the firmware defines the three functions declared next.
 */

#ifndef SMLM_MEASURE_H
#define SMLM_MEASURE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "measure_port.h"

/* Why a run failed, as its status. */
enum {
	SMLM_MEASURE_WINDOW_REFUSED = 3,
	/* A quantity that cannot be: an interrupt before its cause. */
	SMLM_MEASURE_IMPOSSIBLE = 4,
	SMLM_MEASURE_NO_MARK = 5,
};

/*
 * A reading of the clock and of the cycle counter together: the cycles are
 * read just after the clock was at ticks, at most late cycles after.
 */
typedef struct smlm_measure_edge {
	uint64_t	ticks;
	uint32_t	cycles;
	uint32_t	late;
} smlm_measure_edge_t;

/*
 * The board's: an edge, read with interrupts masked; one line of the run's
 * block; and the run ended as failed with a status, what its last line.
 */
smlm_measure_edge_t	smlm_measure_edge(void);
void			smlm_measure_write(const char *text);
[[noreturn]] void	smlm_measure_give_up(uint32_t status,
			    const char *what);

/* One measured quantity over its samples; start one with { 0 }. */
typedef struct smlm_measure_figure {
	uint32_t	samples;
	uint32_t	min;
	uint32_t	max;
	uint64_t	sum;
} smlm_measure_figure_t;

/*
 * Enables the cycle counter, in the boot that runs the test, since the end
 * of the debugger's session that loaded the firmware disabled it.
 */
void	smlm_measure_cycles_start(void);

/*
 * Ends the window that opened at open and writes its line, "window NAME
 * TICKS CYCLES".  When the two disagree the line is "window NAME refused
 * TICKS CYCLES" and the run ends as failed, so nothing measured inside the
 * window is reported.
 */
void	smlm_measure_window_close(const char *name,
	    smlm_measure_edge_t open);

/*
 * A window of a wait alone, ticks long: the cross-check.  A firmware's first
 * window is one named wait_1ms, where the runner expects a seed's refusal.
 */
void	smlm_measure_wait(const char *name, uint64_t ticks);

/*
 * A window with two figures: two loads of the cycle counter with nothing
 * between them, and with one reading of the engine's clock.  Each includes
 * one timestamp's cost, as every other cycle count does.
 */
void	smlm_measure_readings(void);

void	smlm_measure_sample(smlm_measure_figure_t *figure, uint32_t value);

/*
 * Writes "figure NAME UNIT SAMPLES PER MIN MAX SUM", where each sample is
 * the cost of per units of work (dispatches, bytes, or one).  Counts are
 * eight hex digits, the sum sixteen.
 */
void	smlm_measure_write_figure(const char *name, const char *unit,
	    uint32_t per, const smlm_measure_figure_t *figure);

/*
 * The main stack's high-water mark.  paint fills the stack below the
 * caller's frame; sample_mark takes as a sample how many bytes below that
 * frame the deepest word written since lies, handlers' frames included, and
 * ends the run when the stack's lowest word does not hold the paint, so no
 * mark exists.  Growth of less than SMLM_MEASURE_STACK_GAP bytes reads as
 * about that much, and a frame reserved but never written is not seen.
 * check_mark ends the run unless the mark finds a frame known to be written
 * and nothing far below it.
 */
enum { SMLM_MEASURE_STACK_GAP = 64 };

void	smlm_measure_stack_paint_below(uintptr_t sp);
void	smlm_measure_sample_mark(smlm_measure_figure_t *figure);
void	smlm_measure_check_mark(void);

static inline void
smlm_measure_stack_paint(void)
{
	smlm_measure_stack_paint_below(__get_MSP());
}

#endif /* SMLM_MEASURE_H */
