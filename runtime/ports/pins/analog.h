/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Analog inputs on every port: the one driver of the kind Analog.input, what a
 * port gives it, and the entry of a board's table.  An input is a number of the
 * converter's, below SMLM_ANALOG_INPUTS.
 */

#ifndef SMLM_ANALOG_H
#define	SMLM_ANALOG_H

#include <stdint.h>

#include "smlm_kind_Analog_input.h"
#include "smlm_kinds.h"
#include "smlmicro.h"

/* More than any port numbers. */
#define	SMLM_ANALOG_INPUTS	8

/*
 * The port's side, called on the engine's thread alone.  smlm_analog_claim takes
 * an input's pad from everything digital and gets the converter ready.
 * smlm_analog_count makes one conversion, holding the processor for the time that
 * the chip gives it and never longer, and answers from 0 to
 * smlm_analog_greatest, which is at most 65535: 0 for one that is not done then.
 */
void		smlm_analog_claim(uint32_t input);
[[nodiscard]] uint32_t	smlm_analog_count(uint32_t input);
extern const uint32_t	smlm_analog_greatest;

/* The board's: the voltage of the greatest count, in microvolts. */
extern const uint32_t	smlm_analog_full_scale;

/*
 * A count as a part of full, which is at most INT32_MAX, rounded to the nearest:
 * the greatest count is full itself.
 */
[[nodiscard]] static inline uint32_t
smlm_analog_scaled(uint32_t count, uint32_t greatest, uint32_t full)
{
	return (count * (full / greatest) +
	    (count * (full % greatest) + greatest / 2) / greatest);
}

/* The driver, whose state for an input is the input's place here, no more. */
extern uint8_t			smlm_analog_inputs[SMLM_ANALOG_INPUTS];
extern smlm_kinds_calls_Analog_input_t smlm_analog_calls;
smlm_device_configure_t		smlm_analog_configure;
smlm_device_reset_t		smlm_analog_reset;
extern const uint8_t	smlm_analog_every_end[SMLM_KINDS_ENDS_Analog_input];

/* A row ROW(id, printed, input) of a list of inputs: the unit's number, the entry. */
#define	SMLM_ANALOG_NUMBER(id, printed, input)	SMLM_ANALOG_UNIT_##id,

#define	SMLM_ANALOG_ENTRY(id, printed, input)				\
	{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_Analog_input],	\
	    .calls = smlm_analog_calls, .reset = smlm_analog_reset,	\
	    .state = &smlm_analog_inputs[input],			\
	    .configure = smlm_analog_configure, .name = (printed),	\
	    .ends = smlm_analog_every_end,				\
	    .end_count = SMLM_KINDS_ENDS_Analog_input,			\
	    .unit = SMLM_ANALOG_UNIT_##id, .places = 1 },

#endif /* !SMLM_ANALOG_H */
