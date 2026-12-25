/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Color LEDs on every port: the one driver of the kind ColorLed.strip, the three
 * functions that a port gives it and the report that it takes, and the rows of
 * which a board's table is made.
 *
 * What makes the signal is a generator, which serves one strip at a time and has
 * one frame, the colors of the strip's pixels in the form that the port's block
 * sends.  The frame is the program's or the wire's: the driver changes it only
 * while no frame is out, and the block reads it only from a start to its report.
 */

#ifndef SMLM_COLOR_LED_H
#define	SMLM_COLOR_LED_H

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "pins.h"
#include "smlm_kind_ColorLed_strip.h"

/*
 * The signal, from the datasheet of the WS2812B, whose family the LEDs are of: a
 * bit is a high time and a low time, each within the tolerance, and a line that
 * is low for the latch time shows what was sent.  That datasheet asks for a latch
 * time above 50 us, and other parts of the family for more.
 */
#define	SMLM_COLOR_LED_ZERO_HIGH_NS	400
#define	SMLM_COLOR_LED_ZERO_LOW_NS	850
#define	SMLM_COLOR_LED_ONE_HIGH_NS	800
#define	SMLM_COLOR_LED_ONE_LOW_NS	450
#define	SMLM_COLOR_LED_TOLERANCE_NS	150
#define	SMLM_COLOR_LED_LATCH_NS		300000

/* Whether a time that a port makes is within the tolerance of one above. */
#define	SMLM_COLOR_LED_WITHIN(made, wanted)				\
	((made) >= (wanted) - SMLM_COLOR_LED_TOLERANCE_NS &&		\
	(made) <= (wanted) + SMLM_COLOR_LED_TOLERANCE_NS)

/* A port's part of a generator, its block and its frame, which the port defines. */
typedef struct smlm_color_led_port smlm_color_led_port_t;

/*
 * A generator, of which a board states the port alone.  The driver keeps the rest
 * for the strip that is configured, whose state is so the generator's.  A handler
 * and the engine's thread share the atomic words, and the others do not change
 * after the configuration.  ready is the flag of the strip that is configured.
 */
typedef struct smlm_color_led_generator {
	const smlm_color_led_port_t	*port;
	uint32_t			 pin;
	uint32_t			 pixels;	/* the strip's */
	uint32_t			 order;		/* a word of the kind */
	uint32_t			 end;		/* an end policy */
	_Atomic(uint32_t)		 frame;		/* whose it is */
	_Atomic(uint32_t)		 ending;	/* 1 while a reset is due */
	_Atomic(uint32_t)		 refused;	/* 1 while it owes a signal */
	smlm_ready_t			 ready;
} smlm_color_led_generator_t;

/* A strip's place: the pad, and the generator that serves it. */
typedef struct smlm_color_led_strip {
	smlm_color_led_generator_t	*generator;
	uint32_t			 pin;
} smlm_color_led_strip_t;

/*
 * The port's side.  None of the four waits, and none is called while a frame of
 * the generator is out.
 *
 * smlm_color_led_store keeps the pixel at place, from 0: its bytes are those of
 * wire from the high one down, in the order in which they are sent, and the
 * lowest is 0 for a pixel of three.
 *
 * smlm_color_led_off turns each pixel of the whole frame off, within the price of
 * a reset.
 *
 * smlm_color_led_start takes the pad pin from whoever drove it and sends the
 * frame's first pixels, each of bytes bytes, 3 or 4, with no work of the
 * processor for a bit or a pixel.  Once the last bit is out and the line has been
 * low for the latch time, and not before, the port's handler calls
 * smlm_color_led_ended once.  The handler interrupts the engine's thread, on its
 * core.  smlm_color_led_ended may start the next frame before it returns, so the
 * handler has done with its interrupt by then; where it starts none, the generator
 * is quiet from its return.
 *
 * smlm_color_led_ring rings the port's doorbell, from the handler or the engine's
 * thread.
 *
 * A configuration comes with no frame out: a host that gives an engine up waits
 * until its generators are quiet before it starts another.
 */
void		smlm_color_led_store(const smlm_color_led_port_t *port,
		    uint32_t place, uint32_t wire);
void		smlm_color_led_off(const smlm_color_led_port_t *port);
void		smlm_color_led_start(smlm_color_led_generator_t *generator,
		    uint32_t pin, uint32_t pixels, uint32_t bytes);
void		smlm_color_led_ring(void);
void		smlm_color_led_ended(smlm_color_led_generator_t *generator);

/* The driver, whose state for a device is a smlm_color_led_strip_t. */
extern smlm_kinds_calls_ColorLed_strip_t smlm_color_led_calls;
smlm_device_configure_t		smlm_color_led_configure;
smlm_device_reset_t		smlm_color_led_reset;

/* Every end policy of the kind, which each entry admits. */
extern const uint8_t	smlm_color_led_every_end[SMLM_KINDS_ENDS_ColorLed_strip];

/*
 * The unit id of a strip on the pad pin, of the generator whose number among the
 * board's pins is generator_pin: a second strip of one generator is refused as a
 * second use of a pad is.
 */
#define	SMLM_COLOR_LED_UNIT(id, pin, generator_pin)			\
	[id] = { .pins = (const uint16_t[]){ (pin), (generator_pin) },	\
	    .pin_count = 2 },

/*
 * The entry of a strip of the unit in: its generator by, and the orders that it
 * admits, from least to greatest in the kind's numbers, which are the words'
 * alphabetical places, so that one order alone or all are a range.  A port's
 * declaration of a generator also declares the constant by_pixels, the pixels for
 * which its frame has room.
 */
#define	SMLM_COLOR_LED_ENTRY(in, printed, pad, by, least_order,		\
	    greatest_order)						\
	{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_ColorLed_strip],	\
	    .calls = smlm_color_led_calls, .reset = smlm_color_led_reset, \
	    .state = &(smlm_color_led_strip_t){				\
		.generator = &(by), .pin = (pad) },			\
	    .configure = smlm_color_led_configure,			\
	    .ready = &(by).ready, .name = (printed),			\
	    .admits = (const smlm_range_t[]){				\
		[SMLM_KINDS_PARAMETER_ColorLed_strip_order] = {		\
		    (least_order), (greatest_order) },			\
		[SMLM_KINDS_PARAMETER_ColorLed_strip_pixels] = {	\
		    1, by##_pixels } },					\
	    .ends = smlm_color_led_every_end,				\
	    .end_count = SMLM_KINDS_ENDS_ColorLed_strip,		\
	    .unit = (in), .places = 1 },

#endif /* !SMLM_COLOR_LED_H */
