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
 * there where that is another: 7 for D7.
 *
 * Left out: GPIO 11, which the BOOT button shorts to ground and which, low,
 * pulls the flash's chip select down through a diode and a resistor; GPIO 17,
 * the data input of the color LED; and the eight that go nowhere, 14 to 16 and
 * 21 to 25.  The flash and USB, the console's connector, have pins of their own,
 * which are no GPIO.  The board has no LED that a level lights.
 */

#include "pins.h"

#define	OUTPUTS(ROW)	\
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

enum {
	OUTPUTS(SMLM_PIN_NUMBER)
};

static const smlm_unit_t units[] = {
	OUTPUTS(SMLM_PIN_UNIT)
};

static const smlm_device_t devices[] = {
	OUTPUTS(SMLM_PIN_ENTRY)
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units), .pin_count = 30
};
