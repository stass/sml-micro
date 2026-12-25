/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of the Adafruit KB2040: each GPIO that its schematic (commit b4160dc
 * of the maker's files) takes to a pad at the board's edge or to the I2C
 * connector, and to no part of the board but a pull-up, under the name of the
 * maker's pinout, D0 to A3; and, from TX on, under the one that the board prints
 * there where that is another: 7 for D7.  Each is listed as an output pin, as an
 * input pin and as a PWM output.
 *
 * GPIO 17 is the data input of the board's color LED, a part whose pixel is
 * green, red, blue: NEOPIXEL on the maker's pinout, and LED as on every board
 * that has one.
 *
 * GPIO 11 is the BOOT button's, which shorts it to ground: an input alone, BOOT
 * as the board prints it and BUTTON as the maker's pinout names it.  The pin, low,
 * pulls the flash's chip select down through a diode and a resistor, so no entry
 * drives it or asks for a pull down.
 *
 * Left out: the eight that go nowhere, 14 to 16 and 21 to 25.  The flash and USB, the
 * console's connector, have pins of their own, which are no GPIO.
 */

#include "board.h"

#define	PADS(ROW)	\
	ROW(D0, "D0", 0)	\
	ROW(D1, "D1", 1)	\
	ROW(D2, "D2", 2)	\
	ROW(D3, "D3", 3)	\
	ROW(D4, "D4", 4)	\
	ROW(D5, "D5", 5)	\
	ROW(D6, "D6", 6)	\
	ROW(D7, "D7", 7)	\
	ROW(D8, "D8", 8)	\
	ROW(D9, "D9", 9)	\
	ROW(D10, "D10", 10)	\
	ROW(SDA, "SDA", 12)	\
	ROW(SCL, "SCL", 13)	\
	ROW(SCK, "SCK", 18)	\
	ROW(MOSI, "MOSI", 19)	\
	ROW(MISO, "MISO", 20)	\
	ROW(A0, "A0", 26)	\
	ROW(A1, "A1", 27)	\
	ROW(A2, "A2", 28)	\
	ROW(A3, "A3", 29)	\
	ROW(PRINTED_TX, "TX", 0)	\
	ROW(PRINTED_RX, "RX", 1)	\
	ROW(PRINTED_2, "2", 2)	\
	ROW(PRINTED_3, "3", 3)	\
	ROW(PRINTED_4, "4", 4)	\
	ROW(PRINTED_5, "5", 5)	\
	ROW(PRINTED_6, "6", 6)	\
	ROW(PRINTED_7, "7", 7)	\
	ROW(PRINTED_8, "8", 8)	\
	ROW(PRINTED_9, "9", 9)	\
	ROW(PRINTED_10, "10", 10)	\
	ROW(PRINTED_CLK, "CLK", 18)	\
	ROW(PRINTED_MO, "MO", 19)	\
	ROW(PRINTED_MI, "MI", 20)

#define	BUTTONS(ROW)	\
	ROW(BOOT, "BOOT", 11)	\
	ROW(BUTTON, "BUTTON", 11)

#define	LED_GPIO	17

/* The analog inputs, by the converter's number of each. */
#define	ANALOG(ROW)	\
	ROW(A0, "A0", 0)	\
	ROW(A1, "A1", 1)	\
	ROW(A2, "A2", 2)	\
	ROW(A3, "A3", 3)

/* The converter's reference is the board's supply of 3.3 V, not measured. */
#ifdef SMLM_ANALOG_SEED_REFERENCE
const uint32_t smlm_analog_full_scale = 3000000;
#else
const uint32_t smlm_analog_full_scale = 3300000;
#endif

enum {
	PADS(SMLM_PIN_NUMBER)
	PADS(SMLM_INPUT_NUMBER)
	BUTTONS(SMLM_INPUT_NUMBER)
	PADS(SMLM_PWM_NUMBER)
	ANALOG(SMLM_ANALOG_NUMBER)
	UNIT_LED
};

SMLM_RP2040_GENERATOR(led_generator, 0, 1);

static const smlm_unit_t units[] = {
	PADS(SMLM_PIN_UNIT)
	PADS(SMLM_INPUT_UNIT)
	BUTTONS(SMLM_INPUT_UNIT)
	PADS(SMLM_RP2040_PWM_UNIT)
	ANALOG(SMLM_RP2040_ANALOG_UNIT)
	SMLM_COLOR_LED_UNIT(UNIT_LED, LED_GPIO, SMLM_RP2040_FIRST_GENERATOR)
};

#define	BUTTON_ENTRY(id, printed, pin)					\
	SMLM_INPUT_ENTRY_OF(SMLM_INPUT_UNIT_##id, printed, pin,		\
	    smlm_input_pull_up, &smlm_input_ready[pin])

#define	LED_ENTRY(printed)						\
	SMLM_COLOR_LED_ENTRY(UNIT_LED, printed, LED_GPIO, led_generator, \
	    SMLM_KINDS_WORD_ColorLed_strip_order_grb,			\
	    SMLM_KINDS_WORD_ColorLed_strip_order_grb)

static const smlm_device_t devices[] = {
	PADS(SMLM_PIN_ENTRY)
	PADS(SMLM_INPUT_ENTRY)
	BUTTONS(BUTTON_ENTRY)
	PADS(SMLM_PWM_ENTRY)
	ANALOG(SMLM_ANALOG_ENTRY)
	LED_ENTRY("NEOPIXEL")
	LED_ENTRY("LED")
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units), .pin_count = SMLM_RP2040_PIN_COUNT
};
