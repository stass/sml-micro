/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of the Raspberry Pi Pico: each GPIO that its pinout (RP-008309-DS-1)
 * takes to a contact at the board's edge, under the name that the board prints
 * there, and the LED, lit while GPIO 25 is high.  A contact printed with two
 * names at once, as GP26_A0, is listed under each of the two.  Each is listed as
 * an output pin and as a PWM output, and each but the LED's as an input pin.  The
 * BOOTSEL button is on the flash's chip select and on no GPIO.
 *
 * Left out: GPIO 23, the mode of the voltage regulator; and GPIO 24 and 29,
 * which sense the supplies.  None of the three reaches the board's edge.
 */

#include "board.h"

#define	CONTACTS(ROW)	\
	ROW(GP0, "GP0", 0)	\
	ROW(GP1, "GP1", 1)	\
	ROW(GP2, "GP2", 2)	\
	ROW(GP3, "GP3", 3)	\
	ROW(GP4, "GP4", 4)	\
	ROW(GP5, "GP5", 5)	\
	ROW(GP6, "GP6", 6)	\
	ROW(GP7, "GP7", 7)	\
	ROW(GP8, "GP8", 8)	\
	ROW(GP9, "GP9", 9)	\
	ROW(GP10, "GP10", 10)	\
	ROW(GP11, "GP11", 11)	\
	ROW(GP12, "GP12", 12)	\
	ROW(GP13, "GP13", 13)	\
	ROW(GP14, "GP14", 14)	\
	ROW(GP15, "GP15", 15)	\
	ROW(GP16, "GP16", 16)	\
	ROW(GP17, "GP17", 17)	\
	ROW(GP18, "GP18", 18)	\
	ROW(GP19, "GP19", 19)	\
	ROW(GP20, "GP20", 20)	\
	ROW(GP21, "GP21", 21)	\
	ROW(GP22, "GP22", 22)	\
	ROW(GP26, "GP26", 26)	\
	ROW(A0, "A0", 26)	\
	ROW(GP27, "GP27", 27)	\
	ROW(A1, "A1", 27)	\
	ROW(GP28, "GP28", 28)	\
	ROW(A2, "A2", 28)

#define	PADS(ROW)	\
	CONTACTS(ROW)	\
	ROW(LED, "LED", 25)

/* The analog inputs, by the converter's number of each. */
#define	ANALOG(ROW)	\
	ROW(GP26, "GP26", 0)	\
	ROW(GP27, "GP27", 1)	\
	ROW(GP28, "GP28", 2)	\
	ROW(A0, "A0", 0)	\
	ROW(A1, "A1", 1)	\
	ROW(A2, "A2", 2)

/* The converter's reference is the board's supply of 3.3 V, not measured. */
#ifdef SMLM_ANALOG_SEED_REFERENCE
const uint32_t smlm_analog_full_scale = 3000000;
#else
const uint32_t smlm_analog_full_scale = 3300000;
#endif

enum {
	PADS(SMLM_PIN_NUMBER)
	CONTACTS(SMLM_INPUT_NUMBER)
	PADS(SMLM_PWM_NUMBER)
	ANALOG(SMLM_ANALOG_NUMBER)
};

static const smlm_unit_t units[] = {
	PADS(SMLM_PIN_UNIT)
	CONTACTS(SMLM_INPUT_UNIT)
	PADS(SMLM_RP2040_PWM_UNIT)
	ANALOG(SMLM_RP2040_ANALOG_UNIT)
};

static const smlm_device_t devices[] = {
	PADS(SMLM_PIN_ENTRY)
	CONTACTS(SMLM_INPUT_ENTRY)
	PADS(SMLM_PWM_ENTRY)
	ANALOG(SMLM_ANALOG_ENTRY)
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units), .pin_count = SMLM_RP2040_PIN_COUNT
};
