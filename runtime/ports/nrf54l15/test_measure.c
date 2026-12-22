/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The cycle counter, measurement windows, stack mark and figure lines of a
 * measurement firmware (test_measure.h).
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "nrf.h"

#include "nrf54l15.h"
#include "test_measure.h"
#include "window.h"

extern uint32_t smlm_nrf54l15_stack_limit[];

enum {
	STACK_PATTERN = 0x5ac3a53cu,
#ifndef SMLM_NRF54L15_SEED_UNPAINTED
	PAINT = STACK_PATTERN,
#else
	/* Seeded fault: a paint the mark does not know. */
	PAINT = 0,
#endif
	LINE_BYTES = 128,
};

/* The stack pointer paint was given; mark measures from it. */
static uintptr_t painted_below;

void
smlm_nrf54l15_cycles_start(void)
{
	CoreDebug->DEMCR |= CoreDebug_DEMCR_TRCENA_Msk;
#ifndef SMLM_NRF54L15_SEED_CYCDISS
	DWT->CTRL = (DWT->CTRL & ~DWT_CTRL_CYCDISS_Msk) |
	    DWT_CTRL_CYCCNTENA_Msk;
#else
	/* Seeded fault: the counter disabled in Secure state. */
	DWT->CTRL |= DWT_CTRL_CYCDISS_Msk | DWT_CTRL_CYCCNTENA_Msk;
#endif
	__DSB();
	__ISB();
}

smlm_nrf54l15_edge_t
smlm_nrf54l15_edge(void)
{
	volatile NRF_GRTC_SYSCOUNTER_Type *counter =
	    &NRF_GRTC_S->SYSCOUNTER[GRTC_IRQ_GROUP];
	uint32_t primask = __get_PRIMASK();
	uint32_t old, low, earlier, last, cycles;
	uint64_t before;

	/*
	 * The mask holds the count's one reader to this loop, and the active
	 * request, made after the engine's clock found the count valid, keeps
	 * it valid.
	 */
	__disable_irq();
	before = smlm_nrf54l15_now();
	counter->ACTIVE = GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Active <<
	    GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Pos;
	last = smlm_nrf54l15_cycles();
	old = counter->SYSCOUNTERL;
	cycles = smlm_nrf54l15_cycles();
	do {
		earlier = last;
		last = cycles;
		low = counter->SYSCOUNTERL;
		cycles = smlm_nrf54l15_cycles();
	} while (low == old);
	counter->ACTIVE = GRTC_SYSCOUNTER_ACTIVE_ACTIVE_NotActive <<
	    GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Pos;
	__set_PRIMASK(primask);
	/*
	 * The reading before the last began after earlier and gave the old
	 * count, so the edge came after earlier.
	 */
	return ((smlm_nrf54l15_edge_t){
		.ticks = before + (low - (uint32_t)before),
		.cycles = cycles,
		.late = cycles - earlier,
	});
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

bool
smlm_nrf54l15_window_close(const char *name, smlm_nrf54l15_edge_t open)
{
	smlm_nrf54l15_edge_t end = smlm_nrf54l15_edge();
	uint64_t ticks = end.ticks - open.ticks;
	uint32_t cycles = end.cycles - open.cycles;
	bool agrees = smlm_nrf54l15_window_agrees(ticks, cycles,
	    SMLM_NRF54L15_CYCLES_PER_TICK);
	line_t line = { .length = 0 };

	append(&line, "window ");
	append(&line, name);
	if (!agrees)
		append(&line, " refused");
	append_hex(&line, ticks, 8);
	append_hex(&line, cycles, 8);
	(void)smlm_nrf54l15_write_out(line.text);
	return (agrees);
}

void
smlm_nrf54l15_sample(smlm_nrf54l15_figure_t *figure, uint32_t value)
{
	if (figure->samples == 0 || value < figure->min)
		figure->min = value;
	if (value > figure->max)
		figure->max = value;
	figure->sum += value;
	figure->samples++;
}

void
smlm_nrf54l15_write_figure(const char *name, const char *unit, uint32_t per,
    const smlm_nrf54l15_figure_t *figure)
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
	(void)smlm_nrf54l15_write_out(line.text);
}

void
smlm_nrf54l15_stack_paint_below(uintptr_t sp)
{
	uint32_t primask = __get_PRIMASK();
	volatile uint32_t *word = smlm_nrf54l15_stack_limit;
	uint32_t *end;

	/* No handler may use the stack while it is written. */
	__disable_irq();
	end = (uint32_t *)(__get_MSP() - SMLM_NRF54L15_STACK_GAP);
	while (word < end)
		*word++ = PAINT;
	painted_below = sp;
	__set_PRIMASK(primask);
}

uint32_t
smlm_nrf54l15_stack_mark(void)
{
	const volatile uint32_t *word = smlm_nrf54l15_stack_limit;

	if (*word != STACK_PATTERN)
		return (0);
	while ((uintptr_t)word < painted_below && *word == STACK_PATTERN)
		word++;
	return ((uint32_t)(painted_below - (uintptr_t)word));
}
