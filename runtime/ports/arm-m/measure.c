/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The cycle counter, measurement windows, stack mark and figure lines of a
 * measurement firmware (measure.h).
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "measure.h"
#include "measure_window.h"

enum {
	STACK_PATTERN = 0x5ac3a53cu,
#ifndef SMLM_MEASURE_SEED_UNPAINTED
	PAINT = STACK_PATTERN,
#else
	/* Seeded fault: a paint the mark does not know. */
	PAINT = 0,
#endif
	LINE_BYTES = 128,
	READINGS = 1000,
	PROBE_BYTES = 512,
};

/* The stack pointer paint was given; the mark measures from it. */
static uintptr_t painted_below;

void
smlm_measure_cycles_start(void)
{
	CoreDebug->DEMCR |= CoreDebug_DEMCR_TRCENA_Msk;
#ifndef SMLM_MEASURE_SEED_CYCDISS
	DWT->CTRL = (DWT->CTRL & ~DWT_CTRL_CYCDISS_Msk) |
	    DWT_CTRL_CYCCNTENA_Msk;
#else
	/* Seeded fault: the counter disabled in Secure state. */
	DWT->CTRL |= DWT_CTRL_CYCDISS_Msk | DWT_CTRL_CYCCNTENA_Msk;
#endif
	__DSB();
	__ISB();
}

/* A line of the test's own text being built; what does not fit is left out. */
typedef struct line {
	char	text[LINE_BYTES];
	size_t	length;
} line_t;

static void
append(line_t *line, const char *text)
{
	for (; *text != '\0' && line->length < LINE_BYTES - 1; text++)
		line->text[line->length++] = *text;
	line->text[line->length] = '\0';
}

/* A space, then the low digits hex digits of value. */
static void
append_hex(line_t *line, uint64_t value, int digits)
{
	char text[2] = "";

	append(line, " ");
	for (int shift = 4 * (digits - 1); shift >= 0; shift -= 4) {
		text[0] = "0123456789abcdef"[(value >> shift) & 0xf];
		append(line, text);
	}
}

void
smlm_measure_window_close(const char *name, smlm_measure_edge_t open)
{
	smlm_measure_edge_t end = smlm_measure_edge();
	uint64_t ticks = end.ticks - open.ticks;
	uint32_t cycles = end.cycles - open.cycles;
	bool agrees = smlm_measure_window_agrees(ticks, cycles,
	    SMLM_MEASURE_CYCLES_PER_TICK, SMLM_MEASURE_SLACK,
	    SMLM_MEASURE_DRIFT_PPM);
	line_t line = { .length = 0 };

	append(&line, "window ");
	append(&line, name);
	if (!agrees)
		append(&line, " refused");
	append_hex(&line, ticks, 8);
	append_hex(&line, cycles, 8);
	smlm_measure_write(line.text);
	if (!agrees)
		smlm_measure_give_up(SMLM_MEASURE_WINDOW_REFUSED,
		    "window refused");
}

void
smlm_measure_wait(const char *name, uint64_t ticks)
{
	smlm_measure_edge_t open = smlm_measure_edge();

#ifdef SMLM_MEASURE_SEED_COUNTER_PAUSED
	/* Seeded fault: the counter off for ten times the slack. */
	DWT->CTRL &= ~DWT_CTRL_CYCCNTENA_Msk;
	while (smlm_measure_now() < open.ticks +
	    10 * SMLM_MEASURE_SLACK / SMLM_MEASURE_CYCLES_PER_TICK)
		;
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
#endif
	while (smlm_measure_now() < open.ticks + ticks)
		;
	smlm_measure_window_close(name, open);
}

void
smlm_measure_readings(void)
{
	smlm_measure_figure_t timestamp = { 0 }, now = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();

	for (int i = 0; i < READINGS; i++) {
		uint32_t start = smlm_measure_cycles();
		uint32_t end = smlm_measure_cycles();

		smlm_measure_sample(&timestamp, end - start);
	}
	for (int i = 0; i < READINGS; i++) {
		uint32_t start = smlm_measure_cycles();
		uint32_t end;

		(void)smlm_measure_now();
		end = smlm_measure_cycles();
		smlm_measure_sample(&now, end - start);
	}
	smlm_measure_window_close("readings", open);
	smlm_measure_write_figure("timestamp", "cycles", 1, &timestamp);
	smlm_measure_write_figure("now", "cycles", 1, &now);
}

void
smlm_measure_sample(smlm_measure_figure_t *figure, uint32_t value)
{
	if (figure->samples == 0 || value < figure->min)
		figure->min = value;
	if (value > figure->max)
		figure->max = value;
	figure->sum += value;
	figure->samples++;
}

void
smlm_measure_write_figure(const char *name, const char *unit, uint32_t per,
    const smlm_measure_figure_t *figure)
{
	line_t line = { .length = 0 };

	append(&line, "figure ");
	append(&line, name);
	append(&line, " ");
	append(&line, unit);
	append_hex(&line, figure->samples, 8);
	append_hex(&line, per, 8);
	append_hex(&line, figure->min, 8);
	append_hex(&line, figure->max, 8);
	append_hex(&line, figure->sum, 16);
	smlm_measure_write(line.text);
}

void
smlm_measure_stack_paint_below(uintptr_t sp)
{
	uint32_t primask = __get_PRIMASK();
	volatile uint32_t *word = SMLM_MEASURE_STACK_LIMIT;
	uint32_t *end;

	/* No handler may use the stack while it is written. */
	__disable_irq();
	end = (uint32_t *)(__get_MSP() - SMLM_MEASURE_STACK_GAP);
	while (word < end)
		*word++ = PAINT;
	painted_below = sp;
	__set_PRIMASK(primask);
}

/* The bytes below the painter's frame the stack grew, 0 for no mark. */
static uint32_t
stack_mark(void)
{
	const volatile uint32_t *word = SMLM_MEASURE_STACK_LIMIT;

	if (*word != STACK_PATTERN)
		return (0);
	while ((uintptr_t)word < painted_below && *word == STACK_PATTERN)
		word++;
	return ((uint32_t)(painted_below - (uintptr_t)word));
}

void
smlm_measure_sample_mark(smlm_measure_figure_t *figure)
{
	uint32_t mark = stack_mark();

	if (mark == 0)
		smlm_measure_give_up(SMLM_MEASURE_NO_MARK, "no stack mark");
	smlm_measure_sample(figure, mark);
}

/* Writes every byte of a frame of PROBE_BYTES. */
[[gnu::noinline]] static void
write_deep_frame(void)
{
	volatile uint8_t frame[PROBE_BYTES];

	for (size_t i = 0; i < sizeof(frame); i++)
		frame[i] = (uint8_t)i;
}

void
smlm_measure_check_mark(void)
{
	uint32_t mark;

	smlm_measure_stack_paint();
	write_deep_frame();
	mark = stack_mark();
	if (mark < PROBE_BYTES || mark > PROBE_BYTES + SMLM_MEASURE_STACK_GAP)
		smlm_measure_give_up(SMLM_MEASURE_NO_MARK,
		    "the stack mark misses a frame");
}
