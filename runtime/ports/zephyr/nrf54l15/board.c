/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of the nRF54L15-PDK (PCA10156 0.8.1) under Zephyr.  A pin's name is
 * the port printed over the header with the number printed beside the contact, and
 * an LED and a button have the board's own names for them too.
 *
 * LED1 and LED3, lit while their pad is high, are each a level or a wave.  Both
 * kinds of a pad go through the PWM channel that the devicetree gives it, which
 * holds the pad low while it makes no wave: before the first set, and after an end
 * of release.  The other outputs, LED0 and LED2 among them, are plain pins.
 *
 * The plain outputs' contacts are inputs too, and those that a button joins to
 * ground are inputs and no outputs.  A button has no resistor, so under its own name
 * it has the pull up alone.  The board holds P2.07 low against the pad's pull up,
 * which its entry leaves out.  Port P2 has no interrupt, and its inputs no ready
 * flag.
 *
 * P1.12 is the converter's input too, whose full scale is the board's supply as it is
 * delivered, 1.8 V.
 *
 * Left out: P0.00 to P0.03 and P1.06 and P1.07, the lines of two serial ports to
 * the debugger, which drives some of them; and what no contact reaches as the board
 * is delivered: P1.00 and P1.01, the 32 kHz crystal, P1.02 and P1.03, the NFC
 * antenna, and P2.00 to P2.05, the flash.
 */

#include "analog.h"
#include "board.h"
#include "input.h"
#include "pins.h"
#include "pwm.h"

/* The pads of PWM channels. */
#define	LIGHTS(ROW)	\
	ROW(P1_10, "P1.10", SMLM_ZEPHYR_LED1)	\
	ROW(LED1, "LED1", SMLM_ZEPHYR_LED1)	\
	ROW(P1_14, "P1.14", SMLM_ZEPHYR_LED3)	\
	ROW(LED3, "LED3", SMLM_ZEPHYR_LED3)

#define	PLAIN(ROW)	\
	ROW(P1_11, "P1.11", 1 * 32 + 11)	\
	ROW(P1_12, "P1.12", 1 * 32 + 12)	\
	ROW(P2_6, "P2.06", 2 * 32 + 6)	\
	ROW(P2_8, "P2.08", 2 * 32 + 8)	\
	ROW(P2_10, "P2.10", 2 * 32 + 10)	\
	ROW(P2_9, "P2.09", 2 * 32 + 9)	\
	ROW(LED0, "LED0", 2 * 32 + 9)	\
	ROW(P2_7, "P2.07", 2 * 32 + 7)	\
	ROW(LED2, "LED2", 2 * 32 + 7)

#define	CONTACTS(ROW)	\
	ROW(P1_11, "P1.11", 1 * 32 + 11)	\
	ROW(P1_12, "P1.12", 1 * 32 + 12)	\
	ROW(P1_13, "P1.13", 1 * 32 + 13)	\
	ROW(P1_9, "P1.09", 1 * 32 + 9)	\
	ROW(P1_8, "P1.08", 1 * 32 + 8)	\
	ROW(P0_4, "P0.04", 0 * 32 + 4)

/* The contacts of the port without an interrupt. */
#define	UNTOLD(ROW)	\
	ROW(P2_6, "P2.06", 2 * 32 + 6)	\
	ROW(P2_8, "P2.08", 2 * 32 + 8)	\
	ROW(P2_10, "P2.10", 2 * 32 + 10)	\
	ROW(P2_9, "P2.09", 2 * 32 + 9)

/* The one of them that the board holds low against the pad's pull up. */
#define	HELD_LOW(ROW)	\
	ROW(P2_7, "P2.07", 2 * 32 + 7)

#define	BUTTONS(ROW)	\
	ROW(BUTTON0, "BUTTON0", 1 * 32 + 13)	\
	ROW(BUTTON1, "BUTTON1", 1 * 32 + 9)	\
	ROW(BUTTON2, "BUTTON2", 1 * 32 + 8)	\
	ROW(BUTTON3, "BUTTON3", 0 * 32 + 4)

#define	OUTPUTS(ROW)	LIGHTS(ROW)	PLAIN(ROW)
#define	INPUTS(ROW)	\
	CONTACTS(ROW)	UNTOLD(ROW)	HELD_LOW(ROW)	BUTTONS(ROW)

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

/* The pads of the converter's inputs, by their places in the devicetree. */
#define	ANALOG(ROW)	\
	ROW(P1_12, "P1.12", 0)

#define	ANALOG_UNIT(id, printed, input)					\
	[SMLM_ANALOG_UNIT_##id] = {					\
	    .pins = (const uint16_t[]){ SMLM_ZEPHYR_ANALOG_PAD_OF(input) }, \
	    .pin_count = 1 },

const uint32_t smlm_analog_full_scale = SMLM_ZEPHYR_ANALOG_FULL_MV * 1000;

/* A wave has its counter as well as its pad. */
#define	PWM_UNIT(id, printed, pad)					\
	[SMLM_PWM_UNIT_##id] = {					\
	    .pins = (const uint16_t[]){ (pad),				\
		SMLM_ZEPHYR_FIRST_COUNTER +				\
		SMLM_ZEPHYR_PWM_OUTPUT_OF(pad) },			\
	    .pin_count = 2 },

/* The console, the serial port 1 of the debugger. */
static const uint16_t console_pins[] = { 1 * 32 + 4, 1 * 32 + 5 };

enum {
	OUTPUTS(SMLM_PIN_NUMBER)
	LIGHTS(SMLM_PWM_NUMBER)
	INPUTS(SMLM_INPUT_NUMBER)
	ANALOG(SMLM_ANALOG_NUMBER)
	CONSOLE
};

static const smlm_unit_t units[] = {
	OUTPUTS(SMLM_PIN_UNIT)
	LIGHTS(PWM_UNIT)
	INPUTS(SMLM_INPUT_UNIT)
	ANALOG(ANALOG_UNIT)
	[CONSOLE] = { .pins = console_pins,
	    .pin_count = SMLM_PIN_COUNT(console_pins), .firmware = 1 },
};

static const smlm_device_t devices[] = {
	OUTPUTS(SMLM_PIN_ENTRY)
	LIGHTS(SMLM_PWM_ENTRY)
	CONTACTS(SMLM_INPUT_ENTRY)
	UNTOLD(UNTOLD_ENTRY)
	HELD_LOW(HELD_LOW_ENTRY)
	BUTTONS(BUTTON_ENTRY)
	ANALOG(SMLM_ANALOG_ENTRY)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P1.04", 1 * 32 + 4)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P1.05", 1 * 32 + 5)
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units),
	.pin_count = SMLM_ZEPHYR_FIRST_COUNTER + SMLM_ZEPHYR_PWM_OUTPUTS
};
