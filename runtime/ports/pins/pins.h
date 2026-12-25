/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Output pins on every port: the one driver of the kind Pin.output, the two
 * functions that a port gives it, and the rows of which a board's table of pins
 * is made.  A pin is a number that the port gives a pad, below SMLM_PINS.
 */

#ifndef SMLM_PINS_H
#define	SMLM_PINS_H

#include <stdbool.h>
#include <stdint.h>

#include "smlm_kind_Pin_output.h"
#include "smlm_kinds.h"
#include "smlmicro.h"

/* More than any port numbers, unless a port's build says how many it does. */
#ifndef SMLM_PINS
#define	SMLM_PINS	128
#endif

/*
 * The port's side.  smlm_pin_release leaves the pin as the board's own reset
 * leaves it to what is wired there, not driven, whatever its registers held,
 * and ready to be driven.  What a pad has beside, as its strength, stays where the
 * port says so.  smlm_pin_drive drives a pin that was released once:
 * the level comes first, so that the pin has no other as it becomes an output.
 */
void		smlm_pin_release(uint32_t pin);
void		smlm_pin_drive(uint32_t pin, bool high);

/* The driver, whose state for a pin is the pin's place in smlm_pin_ends. */
extern uint8_t			smlm_pin_ends[SMLM_PINS];
extern smlm_kinds_calls_Pin_output_t smlm_pin_calls;
smlm_device_configure_t		smlm_pin_configure;
smlm_device_reset_t		smlm_pin_reset;

/* Every end policy of the kind, which an entry of a plain pin admits. */
extern const uint8_t	smlm_pin_every_end[SMLM_KINDS_ENDS_Pin_output];

/* The board's table, of the one board that a firmware is built for. */
extern const smlm_board_t	smlm_board;

/*
 * A row ROW(id, printed, pin) of a list of output pins: a name for the
 * compiler, the name that the board prints, and the pin.  The three below make
 * of the list the units' numbers, the units and the entries.  Each entry has a
 * unit of its own, so two names of one pad are two units on one pin.
 */
#define	SMLM_PIN_NUMBER(id, printed, pin)	SMLM_PIN_UNIT_##id,
#define	SMLM_PIN_UNIT(id, printed, pin)					\
	[SMLM_PIN_UNIT_##id] = {					\
	    .pins = (const uint16_t[]){ (pin) }, .pin_count = 1 },
#define	SMLM_PIN_ENTRY(id, printed, pin)				\
	SMLM_PIN_ENTRY_OF(SMLM_PIN_UNIT_##id, printed, pin)

/* The pin, a constant, which does not compile unless the driver has room. */
#define	SMLM_PIN_CHECKED(pin)						\
	((pin) + 0 * sizeof(struct {					\
	    static_assert((pin) < SMLM_PINS, "a pin beyond the driver's"); \
	    char unused; }))

/* An entry of the unit in, which may have other pins and be the firmware's. */
#define	SMLM_PIN_ENTRY_OF(in, printed, pin)				\
	{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_Pin_output],	\
	    .calls = smlm_pin_calls, .reset = smlm_pin_reset,		\
	    .state = &smlm_pin_ends[SMLM_PIN_CHECKED(pin)],		\
	    .configure = smlm_pin_configure, .name = (printed),		\
	    .ends = smlm_pin_every_end,					\
	    .end_count = SMLM_KINDS_ENDS_Pin_output,			\
	    .unit = (in), .places = 1 },

#define	SMLM_PIN_COUNT(array)						\
	((uint32_t)(sizeof(array) / sizeof((array)[0])))

#endif /* !SMLM_PINS_H */
