/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The kind Pin.output as every board has it: its one operation and its end
 * policies, and the table of kinds that a board hands an engine.  Each board's
 * port has the driver and the table of its devices.
 */

#ifndef SMLM_PIN_OUTPUT_H
#define	SMLM_PIN_OUTPUT_H

#include <stdint.h>

#include "smlmicro.h"

/* Pin.set: the argument is the level, high unless it is 0; no result. */
enum { SMLM_PIN_SET, SMLM_PIN_OPERATIONS };

/*
 * What becomes of the pin when its holder ends, a board's choice for each pin:
 * driven low, driven high, or driven on at the level last written for it.
 */
typedef enum smlm_pin_end {
	SMLM_PIN_END_OFF,
	SMLM_PIN_END_ON,
	SMLM_PIN_END_HOLD,
	SMLM_PIN_ENDS
} smlm_pin_end;

/*
 * The kind's identification, as an initializer of its bytes: chosen by hand, and
 * no digest of a declaration.
 */
#define	SMLM_PIN_OUTPUT_IDENTIFICATION	{ 'P', 'i', 'n', '.', 'o', 'u', 't', 0 }

/* The table of kinds. */
enum { SMLM_BOARD_KIND_PIN_OUTPUT, SMLM_BOARD_KINDS };

extern const smlm_kind_t smlm_board_kinds[SMLM_BOARD_KINDS];

#endif /* !SMLM_PIN_OUTPUT_H */
