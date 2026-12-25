/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The driver of color LEDs: color_led.h.
 *
 * A reset may meet a frame that is out, which only its report ends.  The report's
 * handler interrupts the thread and never the reverse, so it is enough that the
 * reset leaves its mark before it looks whether a frame is out: a report that comes
 * after the mark settles the reset, and one that comes before it has given the
 * frame back.  Nothing is masked, and no reset is lost.
 */

#include "color_led.h"

/* Whose the frame is: the program's, or the wire's. */
enum {
	PROGRAMS,
	SHOWN,		/* a show's, or the configuration's */
	DARK,		/* a reset's, all off, after which the pad is released */
};

const uint8_t smlm_color_led_every_end[SMLM_KINDS_ENDS_ColorLed_strip] = {
	SMLM_KINDS_END_ColorLed_strip_hold, SMLM_KINDS_END_ColorLed_strip_off,
};

static smlm_color_led_generator_t *
generator_of(const void *state)
{
	return (((const smlm_color_led_strip_t *)state)->generator);
}

/* Whether a pixel has a white byte, its fourth. */
static bool
has_white(uint32_t order)
{
	return (order == SMLM_KINDS_WORD_ColorLed_strip_order_grbw ||
	    order == SMLM_KINDS_WORD_ColorLed_strip_order_rgbw);
}

/* The bytes of a color as the order sends them, the first one highest. */
static uint32_t
wire_of(uint32_t color, uint32_t order)
{
	const uint32_t red = color >> 16 & 0xff;
	const uint32_t green = color >> 8 & 0xff;
	const uint32_t blue = color & 0xff;
	const uint32_t white = has_white(order) ? color >> 24 : 0;

	if (order == SMLM_KINDS_WORD_ColorLed_strip_order_rgb ||
	    order == SMLM_KINDS_WORD_ColorLed_strip_order_rgbw)
		return (red << 24 | green << 16 | blue << 8 | white);
	return (green << 24 | red << 16 | blue << 8 | white);
}

/* Hands the frame to the wire, for SHOWN or DARK. */
static void
send(smlm_color_led_generator_t *g, uint32_t frame)
{
	atomic_store(&g->frame, frame);
	smlm_color_led_start(g, g->pin, g->pixels, has_white(g->order) ? 4 : 3);
}

/*
 * Says that the frame is the program's again, if it was refused meanwhile.  No
 * frame is out, so no handler comes between.
 */
static void
tell(smlm_color_led_generator_t *g)
{
	if (atomic_load(&g->refused) == 0)
		return;
	atomic_store(&g->refused, 0);
	smlm_device_ready(&g->ready);
	smlm_color_led_ring();
}

/*
 * Notes a refusal, for the signal at the end of the frame.  The frame may have
 * ended since it was found out, before the note: then the signal is due now.
 */
static uint64_t
refuse(smlm_color_led_generator_t *g, uint32_t status)
{
	atomic_store(&g->refused, 1);
	if (atomic_load(&g->frame) == PROGRAMS)
		tell(g);
	return (status);
}

/*
 * Carries out a reset that is due, with no frame out: the next holder finds the
 * frame off under either policy, and under off the strip is dark first.
 */
static void
settle(smlm_color_led_generator_t *g)
{
	smlm_color_led_off(g->port);
	if (g->end == SMLM_KINDS_END_ColorLed_strip_off)
		send(g, DARK);
	else
		atomic_store(&g->ending, 0);
}

static uint64_t
strip_set(void *state, uint32_t index, uint32_t color, uint32_t third)
{
	smlm_color_led_generator_t *const g = generator_of(state);

	(void)third;
	if (atomic_load(&g->frame) != PROGRAMS)
		return (refuse(g, SMLM_KINDS_ERROR_ColorLed_strip_set_Busy));
	if (index >= g->pixels)		/* one below 0 among them */
		return (SMLM_KINDS_ERROR_ColorLed_strip_set_Range);
	smlm_color_led_store(g->port, index, wire_of(color, g->order));
	return (0);
}

static uint64_t
strip_show(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	smlm_color_led_generator_t *const g = generator_of(state);

	(void)first;
	(void)second;
	(void)third;
	if (atomic_load(&g->frame) != PROGRAMS)
		return (refuse(g, SMLM_KINDS_ERROR_ColorLed_strip_show_Busy));
	send(g, SHOWN);
	return (0);
}

static uint64_t
strip_length(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	(void)first;
	(void)second;
	(void)third;
	return (generator_of(state)->pixels);
}

/*
 * The strip is made dark whatever its end policy: LEDs that kept their power
 * through a reset of the chip kept their light.
 */
void
smlm_color_led_configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	smlm_color_led_generator_t *const g = generator_of(state);

	(void)strings;
	g->pin = ((const smlm_color_led_strip_t *)state)->pin;
	g->pixels = (uint32_t)
	    parameters[SMLM_KINDS_PARAMETER_ColorLed_strip_pixels];
	g->order = (uint32_t)
	    parameters[SMLM_KINDS_PARAMETER_ColorLed_strip_order];
	g->end = end;
	smlm_color_led_off(g->port);
	send(g, SHOWN);
}

void
smlm_color_led_reset(void *state)
{
	smlm_color_led_generator_t *const g = generator_of(state);

	atomic_store(&g->ending, 1);
	/* The report may have settled it between the two words. */
	if (atomic_load(&g->frame) == PROGRAMS && atomic_load(&g->ending) != 0)
		settle(g);
}

void
smlm_color_led_ended(smlm_color_led_generator_t *g)
{
	/* A reset's own frame also settles one that came during it. */
	if (atomic_load(&g->frame) == DARK) {
		smlm_pin_release(g->pin);
		atomic_store(&g->ending, 0);
	}
	atomic_store(&g->frame, PROGRAMS);
	if (atomic_load(&g->ending) != 0)
		settle(g);
	if (atomic_load(&g->frame) == PROGRAMS)
		tell(g);
}

smlm_kinds_calls_ColorLed_strip_t smlm_color_led_calls = {
	[SMLM_KINDS_OPERATION_ColorLed_strip_length] = strip_length,
	[SMLM_KINDS_OPERATION_ColorLed_strip_set] = strip_set,
	[SMLM_KINDS_OPERATION_ColorLed_strip_show] = strip_show,
};
