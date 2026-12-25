/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A generator of a color LED's signal on the RP2040 (color_led.c), as a board's
 * table states one: a state machine with the DMA channel of its number, and the
 * frame.
 */

#ifndef SMLM_RP2040_GENERATOR_H
#define	SMLM_RP2040_GENERATOR_H

#include <stdint.h>

#include "color_led.h"

/* The generators that the port has, numbered from 0. */
#define	SMLM_RP2040_GENERATORS	2

/* The most pixels of a frame, whose bits a halfword counts, 32 for a pixel. */
#define	SMLM_RP2040_FRAME_PIXELS_MAX	2048

struct smlm_color_led_port {
	uint32_t	 machine;	/* below SMLM_RP2040_GENERATORS */
	uint32_t	 pixels;
	volatile uint32_t *words;	/* the frame's head, then a pixel each */
};

/* The generator name on machine, with a frame of count pixels. */
#define	SMLM_RP2040_GENERATOR(name, number, count)			\
	static_assert((number) < SMLM_RP2040_GENERATORS &&		\
	    (count) <= SMLM_RP2040_FRAME_PIXELS_MAX,			\
	    "a generator that the port lacks");				\
	enum { name##_pixels = (count) };				\
	static volatile uint32_t name##_words[1 + name##_pixels];	\
	/* Named, so that the board's table goes to flash without it. */ \
	static const smlm_color_led_port_t name##_port = {		\
		.machine = (number), .pixels = name##_pixels,		\
		.words = name##_words };				\
	static smlm_color_led_generator_t name = { .port = &name##_port }

#endif /* !SMLM_RP2040_GENERATOR_H */
