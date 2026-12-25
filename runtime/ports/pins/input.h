/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Input pins on every port: the one driver of the kind Pin.input, the functions
 * that a port gives it, and the rows of which a board's table of inputs is made.
 * A pin has the number that pins.h gives it.
 *
 * The driver signals a pin's watch when the pin has the level that the last read
 * did not answer.  Each read asks the port for that level, and a handler that
 * found it asks for nothing: so a pin costs at most one interrupt for each read,
 * whatever is wired to it.
 */

#ifndef SMLM_INPUT_H
#define	SMLM_INPUT_H

#include <stdbool.h>
#include <stdint.h>

#include "pins.h"
#include "smlm_kind_Pin_input.h"

/*
 * The port's side.
 *
 * smlm_input_claim makes the pin an input that nothing drives, whatever its
 * registers held, with the pull that is a word of the kind, and with no level
 * asked for.  The pull holds a pin with nothing wired to it before a process runs.
 *
 * smlm_input_level answers whether the pin is high.
 *
 * smlm_input_ask asks for one report once the pin is high, or low, in place of
 * what was asked before; a pin that has the level already is reported at once.
 * The port's handler, which interrupts the engine's thread on its core, takes the
 * asking back, calls smlm_input_changed once for the pin and then rings the port's
 * doorbell.  A port with no interrupt for a pin does nothing, and the pin's entry
 * names no ready flag.
 *
 * smlm_input_forget takes the asking back.
 */
void		smlm_input_claim(uint32_t pin, uint32_t pull);
bool		smlm_input_level(uint32_t pin);
void		smlm_input_ask(uint32_t pin, bool high);
void		smlm_input_forget(uint32_t pin);
void		smlm_input_changed(uint32_t pin);

/* The driver, whose state for a pin is the pin's flag, whose place is the pin. */
extern smlm_ready_t		smlm_input_ready[SMLM_PINS];
extern smlm_kinds_calls_Pin_input_t smlm_input_calls;
smlm_device_configure_t		smlm_input_configure;
smlm_device_reset_t		smlm_input_reset;

extern const uint8_t	smlm_input_every_end[SMLM_KINDS_ENDS_Pin_input];

/* The pulls that an entry admits: every one, or up alone. */
extern const smlm_range_t	smlm_input_every_pull[SMLM_KINDS_PARAMETERS_Pin_input];
extern const smlm_range_t	smlm_input_pull_up[SMLM_KINDS_PARAMETERS_Pin_input];

/*
 * A row ROW(id, printed, pin) of a list of inputs: the unit's number, the unit,
 * and the entry of a pin that has an interrupt, with every pull.
 */
#define	SMLM_INPUT_NUMBER(id, printed, pin)	SMLM_INPUT_UNIT_##id,
#define	SMLM_INPUT_UNIT(id, printed, pin)				\
	[SMLM_INPUT_UNIT_##id] = {					\
	    .pins = (const uint16_t[]){ (pin) }, .pin_count = 1 },
#define	SMLM_INPUT_ENTRY(id, printed, pin)				\
	SMLM_INPUT_ENTRY_OF(SMLM_INPUT_UNIT_##id, printed, pin,		\
	    smlm_input_every_pull, &smlm_input_ready[pin])

/* An entry of the unit in: the pulls that it admits, and its flag or NULL. */
#define	SMLM_INPUT_ENTRY_OF(in, printed, pin, pulls, flag)		\
	{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_Pin_input],		\
	    .calls = smlm_input_calls, .reset = smlm_input_reset,	\
	    .state = &smlm_input_ready[SMLM_PIN_CHECKED(pin)],		\
	    .configure = smlm_input_configure, .ready = (flag),		\
	    .name = (printed), .admits = (pulls),			\
	    .ends = smlm_input_every_end,				\
	    .end_count = SMLM_KINDS_ENDS_Pin_input,			\
	    .unit = (in), .places = 1 },

#endif /* !SMLM_INPUT_H */
