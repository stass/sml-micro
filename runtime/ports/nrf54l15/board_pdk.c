/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of the nRF54L15-PDK (PCA10156 0.8.1): each pin that its schematic
 * takes to a contact of the headers and to no part of the board but an LED's
 * transistor or, on P2.07, the debugger's trace input, which listens; its name is
 * the port printed over the header with the number printed beside the contact.
 * The four LEDs are listed by their own names too, lit while the pin is high.
 *
 * Each contact is an input as well, an LED's under the contact's name alone; those
 * of P2 have no interrupt, so a watch of one tells of no change.  P0.04, P1.08,
 * P1.09 and P1.13, which a button shorts to ground, are inputs and no outputs,
 * under the contact's name and the button's, which admits the pull up alone.
 *
 * Left out: P0.00 to P0.03 and P1.06 and P1.07, the lines of two serial ports to the
 * debugger, which drives some of them; and what no contact reaches as the board
 * is delivered: P1.00 and P1.01, the 32 kHz crystal, P1.02 and P1.03, the NFC
 * antenna, and P2.00 to P2.05, the flash.
 */

#include "input.h"
#include "pins.h"

/* The contacts whose level can interrupt, and those of P2, whose level cannot. */
#define	TOLD(ROW)	\
	ROW(P1_10, "P1.10", 1 * 32 + 10)	\
	ROW(P1_11, "P1.11", 1 * 32 + 11)	\
	ROW(P1_12, "P1.12", 1 * 32 + 12)	\
	ROW(P1_14, "P1.14", 1 * 32 + 14)

#define	UNTOLD(ROW)	\
	ROW(P2_6, "P2.06", 2 * 32 + 6)	\
	ROW(P2_8, "P2.08", 2 * 32 + 8)	\
	ROW(P2_9, "P2.09", 2 * 32 + 9)	\
	ROW(P2_10, "P2.10", 2 * 32 + 10)

/* The one of them that the board holds low against the pad's pull up. */
#define	HELD_LOW(ROW)	\
	ROW(P2_7, "P2.07", 2 * 32 + 7)

#define	LEDS(ROW)	\
	ROW(LED0, "LED0", 2 * 32 + 9)	\
	ROW(LED1, "LED1", 1 * 32 + 10)	\
	ROW(LED2, "LED2", 2 * 32 + 7)	\
	ROW(LED3, "LED3", 1 * 32 + 14)

/* The buttons' contacts, inputs alone, and the buttons' own names. */
#define	BUTTON_CONTACTS(ROW)	\
	ROW(P1_13, "P1.13", 1 * 32 + 13)	\
	ROW(P1_9, "P1.09", 1 * 32 + 9)	\
	ROW(P1_8, "P1.08", 1 * 32 + 8)	\
	ROW(P0_4, "P0.04", 0 * 32 + 4)

#define	BUTTONS(ROW)	\
	ROW(BUTTON0, "BUTTON0", 1 * 32 + 13)	\
	ROW(BUTTON1, "BUTTON1", 1 * 32 + 9)	\
	ROW(BUTTON2, "BUTTON2", 1 * 32 + 8)	\
	ROW(BUTTON3, "BUTTON3", 0 * 32 + 4)

#define	OUTPUTS(ROW)	\
	TOLD(ROW)	\
	UNTOLD(ROW)	\
	HELD_LOW(ROW)	\
	LEDS(ROW)

#define	INPUTS(ROW)	\
	TOLD(ROW)	\
	UNTOLD(ROW)	\
	HELD_LOW(ROW)	\
	BUTTON_CONTACTS(ROW)	\
	BUTTONS(ROW)

static const smlm_range_t pull_down_or_none[SMLM_KINDS_PARAMETERS_Pin_input] = {
	[SMLM_KINDS_PARAMETER_Pin_input_pull] = {
	    SMLM_KINDS_WORD_Pin_input_pull_down,
	    SMLM_KINDS_WORD_Pin_input_pull_none },
};

#define	UNTOLD_ENTRY(id, printed, pin)					\
	SMLM_INPUT_ENTRY_OF(SMLM_INPUT_UNIT_##id, printed, pin,		\
	    smlm_input_every_pull, NULL)
#define	HELD_LOW_ENTRY(id, printed, pin)				\
	SMLM_INPUT_ENTRY_OF(SMLM_INPUT_UNIT_##id, printed, pin,		\
	    pull_down_or_none, NULL)
#define	BUTTON_ENTRY(id, printed, pin)					\
	SMLM_INPUT_ENTRY_OF(SMLM_INPUT_UNIT_##id, printed, pin,		\
	    smlm_input_pull_up, &smlm_input_ready[pin])

/* The console, the serial port 1 of the debugger. */
static const uint16_t console_pins[] = { 1 * 32 + 4, 1 * 32 + 5 };

enum {
	OUTPUTS(SMLM_PIN_NUMBER)
	INPUTS(SMLM_INPUT_NUMBER)
	CONSOLE
};

static const smlm_unit_t units[] = {
	OUTPUTS(SMLM_PIN_UNIT)
	INPUTS(SMLM_INPUT_UNIT)
	[CONSOLE] = { .pins = console_pins,
	    .pin_count = SMLM_PIN_COUNT(console_pins), .firmware = 1 },
};

static const smlm_device_t devices[] = {
	OUTPUTS(SMLM_PIN_ENTRY)
	TOLD(SMLM_INPUT_ENTRY)
	UNTOLD(UNTOLD_ENTRY)
	HELD_LOW(HELD_LOW_ENTRY)
	BUTTON_CONTACTS(SMLM_INPUT_ENTRY)
	BUTTONS(BUTTON_ENTRY)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P1.04", 1 * 32 + 4)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P1.05", 1 * 32 + 5)
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units), .pin_count = 96
};
