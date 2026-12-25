/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A port of color LEDs on a host (color_led.h), for one generator at a time: it
 * keeps the frame, records what it is asked and ends a frame when it is told to.
 */

#ifndef SMLM_COLOR_LED_SCRIPT_H
#define	SMLM_COLOR_LED_SCRIPT_H

#include <stdbool.h>
#include <stdint.h>

#include "color_led.h"

#define	SMLM_COLOR_LED_SCRIPT_PIXELS	8

typedef struct smlm_color_led_script {
	/* The frame, and what the last start sent of it. */
	uint32_t			 frame[SMLM_COLOR_LED_SCRIPT_PIXELS];
	uint32_t			 sent[SMLM_COLOR_LED_SCRIPT_PIXELS];
	uint32_t			 pin;
	uint32_t			 pixels;
	uint32_t			 bytes;
	/* The generator whose frame is out, or null. */
	smlm_color_led_generator_t	*out;
	uint32_t			 stores;
	uint32_t			 offs;
	uint32_t			 starts;
	/* Calls that came while a frame was out, or past the frame. */
	uint32_t			 forbidden;
	uint32_t			 rings;
} smlm_color_led_script_t;

extern smlm_color_led_script_t	smlm_color_led_script;

/* Ends the frame that is out, as a port's handler does; false with none out. */
bool	smlm_color_led_script_end(void);

#endif /* !SMLM_COLOR_LED_SCRIPT_H */
