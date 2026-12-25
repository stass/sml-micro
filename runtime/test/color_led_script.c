/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The scripted port of color LEDs: color_led_script.h. */

#include <string.h>

#include "color_led_script.h"

smlm_color_led_script_t smlm_color_led_script;

void
smlm_color_led_store(const smlm_color_led_port_t *port, uint32_t place,
    uint32_t wire)
{
	smlm_color_led_script_t *const s = &smlm_color_led_script;

	(void)port;
	s->stores++;
	if (s->out != NULL || place >= SMLM_COLOR_LED_SCRIPT_PIXELS)
		s->forbidden++;
	else
		s->frame[place] = wire;
}

void
smlm_color_led_off(const smlm_color_led_port_t *port)
{
	smlm_color_led_script_t *const s = &smlm_color_led_script;

	(void)port;
	s->offs++;
	if (s->out != NULL)
		s->forbidden++;
	else
		memset(s->frame, 0, sizeof(s->frame));
}

void
smlm_color_led_start(smlm_color_led_generator_t *generator, uint32_t pin,
    uint32_t pixels, uint32_t bytes)
{
	smlm_color_led_script_t *const s = &smlm_color_led_script;

	s->starts++;
	if (s->out != NULL || pixels > SMLM_COLOR_LED_SCRIPT_PIXELS)
		s->forbidden++;
	s->out = generator;
	s->pin = pin;
	s->pixels = pixels;
	s->bytes = bytes;
	memcpy(s->sent, s->frame, sizeof(s->sent));
	smlm_pin_drive(pin, false);
}

void
smlm_color_led_ring(void)
{
	smlm_color_led_script.rings++;
}

bool
smlm_color_led_script_end(void)
{
	smlm_color_led_generator_t *const out = smlm_color_led_script.out;

	if (out == NULL)
		return (false);
	smlm_color_led_script.out = NULL;
	smlm_color_led_ended(out);
	return (true);
}
