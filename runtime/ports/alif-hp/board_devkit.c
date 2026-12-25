/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of the Alif Ensemble E7 DevKit: each pin that its schematic
 * (220-00301-E) takes to a contact of the headers and to no part of the board but
 * a pull resistor, a level translator or an LED's transistor, under the name of
 * the contact.  A contact named C is behind a translator, at the voltage of the
 * expansion header.  An LED of three colors, printed once, has a name for each
 * with the color's letter behind it, lit while the pin is high.  P1_0 and P1_1
 * are free while the jumpers of J26 stand as delivered.  Each contact is an input
 * too, with the pulls that change its level on this board; an LED's pin is one
 * under its contact's name.
 *
 * Left out, for what of the board is wired to them: P0_7, a potentiometer; P3_3,
 * P5_0 to P5_3, P7_0 and P7_1, the SD card; P3_7 and P4_0 to P4_7, trace and
 * debug, without which no probe reaches the board; P5_4, P6_7, P8_6, P8_7 and
 * P9_0, the microphones; P6_0, P10_5, P10_6 and port 11, Ethernet; P7_6, P7_7
 * and P8_4, the motion sensor; P0_3, P6_1, P7_2, P7_3, P7_5 and P9_1 to P9_4,
 * the camera and the display; P8_5, the second debug port; port 15, the
 * joystick, whose registers have a clock of 32 kHz, so that one read of them takes
 * 0.17 ms, and the display's and the memories' resets; and those that no contact
 * reaches as the board is delivered.
 */

#include "input.h"
#include "pins.h"

/* The contacts that nothing but the pad holds. */
#define	FREE(ROW)	\
	ROW(P0_0, "P0_0", 0 * 8 + 0)	\
	ROW(P0_1, "P0_1", 0 * 8 + 1)	\
	ROW(P0_2, "P0_2", 0 * 8 + 2)	\
	ROW(P0_4, "P0_4", 0 * 8 + 4)	\
	ROW(P0_5, "P0_5", 0 * 8 + 5)	\
	ROW(P1_0, "P1_0", 1 * 8 + 0)	\
	ROW(P1_1, "P1_1", 1 * 8 + 1)	\
	ROW(P1_2, "P1_2", 1 * 8 + 2)	\
	ROW(P1_3, "P1_3", 1 * 8 + 3)	\
	ROW(P1_7, "P1_7", 1 * 8 + 7)	\
	ROW(P3_6, "P3_6", 3 * 8 + 6)	\
	ROW(P6_3, "P6_3", 6 * 8 + 3)	\
	ROW(P6_5, "P6_5", 6 * 8 + 5)	\
	ROW(P8_2, "P8_2", 8 * 8 + 2)	\
	ROW(P13_0, "P13_0", 13 * 8 + 0)	\
	ROW(P13_1, "P13_1", 13 * 8 + 1)	\
	ROW(P13_2, "P13_2", 13 * 8 + 2)	\
	ROW(P13_3, "P13_3", 13 * 8 + 3)	\
	ROW(P13_4, "P13_4", 13 * 8 + 4)	\
	ROW(P13_5, "P13_5", 13 * 8 + 5)	\
	ROW(P13_6, "P13_6", 13 * 8 + 6)	\
	ROW(P13_7, "P13_7", 13 * 8 + 7)	\
	ROW(P14_0, "P14_0", 14 * 8 + 0)	\
	ROW(P14_1, "P14_1", 14 * 8 + 1)	\
	ROW(P14_2, "P14_2", 14 * 8 + 2)	\
	ROW(P14_3, "P14_3", 14 * 8 + 3)	\
	ROW(P14_4, "P14_4", 14 * 8 + 4)	\
	ROW(P14_5, "P14_5", 14 * 8 + 5)	\
	ROW(P14_6, "P14_6", 14 * 8 + 6)	\
	ROW(P14_7, "P14_7", 14 * 8 + 7)

/* Those behind a translator that keeps the last level, and the pads' own contacts. */
#define	KEPT(ROW)	\
	ROW(P1_4, "P1_4", 1 * 8 + 4)	\
	ROW(P1_5, "P1_5", 1 * 8 + 5)	\
	ROW(P5_6, "P5_6", 5 * 8 + 6)	\
	ROW(P8_1, "P8_1", 8 * 8 + 1)	\
	ROW(P12_0, "P12_0", 12 * 8 + 0)	\
	ROW(C6_2, "C6_2", 6 * 8 + 2)	\
	ROW(C6_4, "C6_4", 6 * 8 + 4)	\
	ROW(C6_6, "C6_6", 6 * 8 + 6)	\
	ROW(C7_4, "C7_4", 7 * 8 + 4)	\
	ROW(C12_0, "C12_0", 12 * 8 + 0)	\
	ROW(C12_3, "C12_3", 12 * 8 + 3)	\
	ROW(CK_TX, "CK_TX", 1 * 8 + 4)	\
	ROW(CK_RX, "CK_RX", 1 * 8 + 5)	\
	ROW(CK_PWM, "CK_PWM", 5 * 8 + 6)	\
	ROW(CK_INT, "CK_INT", 8 * 8 + 1)	\
	ROW(CK_MISO, "CK_MISO", 12 * 8 + 4)	\
	ROW(CK_MOSI, "CK_MOSI", 12 * 8 + 5)	\
	ROW(CK_SCK, "CK_SCK", 12 * 8 + 6)	\
	ROW(CK_CS, "CK_CS", 12 * 8 + 7)

/* Those that the translator for open-drain lines holds high. */
#define	HELD_HIGH(ROW)	\
	ROW(P3_4, "P3_4", 3 * 8 + 4)	\
	ROW(P3_5, "P3_5", 3 * 8 + 5)	\
	ROW(P8_3, "P8_3", 8 * 8 + 3)	\
	ROW(CK_SCL, "CK_SCL", 3 * 8 + 4)	\
	ROW(CK_SDA, "CK_SDA", 3 * 8 + 5)	\
	ROW(CK_RST, "CK_RST", 8 * 8 + 3)

/* The one that half of a voltage divider, 49.9 kOhm to ground, holds low. */
#define	HELD_LOW(ROW)	\
	ROW(P0_6, "P0_6", 0 * 8 + 6)

#define	LEDS(ROW)	\
	ROW(D10_R, "D10_R", 12 * 8 + 3)	\
	ROW(D10_G, "D10_G", 7 * 8 + 4)	\
	ROW(D10_B, "D10_B", 12 * 8 + 0)	\
	ROW(D11_R, "D11_R", 6 * 8 + 2)	\
	ROW(D11_G, "D11_G", 6 * 8 + 4)	\
	ROW(D11_B, "D11_B", 6 * 8 + 6)

#define	CONTACTS(ROW)	\
	FREE(ROW)	\
	KEPT(ROW)	\
	HELD_HIGH(ROW)	\
	HELD_LOW(ROW)

#define	OUTPUTS(ROW)	\
	CONTACTS(ROW)	\
	LEDS(ROW)

/* The console, UART4 to the board's USB bridge. */
static const uint16_t console_pins[] = { 12 * 8 + 1, 12 * 8 + 2 };

/* The pulls of a pad that the board holds as well: those that change its level. */
#define	PULLS(name, from, to)						\
	static const smlm_range_t name[SMLM_KINDS_PARAMETERS_Pin_input] = { \
		[SMLM_KINDS_PARAMETER_Pin_input_pull] = {		\
		    SMLM_KINDS_WORD_Pin_input_pull_##from,		\
		    SMLM_KINDS_WORD_Pin_input_pull_##to },		\
	}
PULLS(pull_none, none, none);
PULLS(pull_none_or_up, none, up);
PULLS(pull_down_or_none, down, none);

#define	KEPT_ENTRY(id, printed, pin)	INPUT_ENTRY(id, printed, pin, pull_none)
#define	HIGH_ENTRY(id, printed, pin)	INPUT_ENTRY(id, printed, pin, pull_none_or_up)
#define	LOW_ENTRY(id, printed, pin)	INPUT_ENTRY(id, printed, pin, pull_down_or_none)
#define	INPUT_ENTRY(id, printed, pin, pulls)				\
	SMLM_INPUT_ENTRY_OF(SMLM_INPUT_UNIT_##id, printed, pin, pulls,	\
	    &smlm_input_ready[pin])

enum {
	OUTPUTS(SMLM_PIN_NUMBER)
	CONTACTS(SMLM_INPUT_NUMBER)
	CONSOLE
};

static const smlm_unit_t units[] = {
	OUTPUTS(SMLM_PIN_UNIT)
	CONTACTS(SMLM_INPUT_UNIT)
	[CONSOLE] = { .pins = console_pins,
	    .pin_count = SMLM_PIN_COUNT(console_pins), .firmware = 1 },
};

static const smlm_device_t devices[] = {
	OUTPUTS(SMLM_PIN_ENTRY)
	FREE(SMLM_INPUT_ENTRY)
	KEPT(KEPT_ENTRY)
	HELD_HIGH(HIGH_ENTRY)
	HELD_LOW(LOW_ENTRY)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P12_1", 12 * 8 + 1)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P12_2", 12 * 8 + 2)
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units), .pin_count = 120
};
