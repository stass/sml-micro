/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of the nRF54L15-PDK (PCA10156 0.8.1) under Zephyr: LED1 and LED3,
 * lit while their pad is high, each a level or a wave, under its own name and
 * the one that the board prints beside its contact.  Both kinds of a pad go
 * through the PWM channel that the devicetree gives it, which holds the pad low
 * while it makes no wave: before the first set, and after an end of release.
 */

#include "board.h"
#include "pins.h"
#include "pwm.h"

#define	OUTPUTS(ROW)	\
	ROW(P1_10, "P1.10", SMLM_ZEPHYR_LED1)	\
	ROW(LED1, "LED1", SMLM_ZEPHYR_LED1)	\
	ROW(P1_14, "P1.14", SMLM_ZEPHYR_LED3)	\
	ROW(LED3, "LED3", SMLM_ZEPHYR_LED3)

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
	OUTPUTS(SMLM_PWM_NUMBER)
	CONSOLE
};

static const smlm_unit_t units[] = {
	OUTPUTS(SMLM_PIN_UNIT)
	OUTPUTS(PWM_UNIT)
	[CONSOLE] = { .pins = console_pins,
	    .pin_count = SMLM_PIN_COUNT(console_pins), .firmware = 1 },
};

static const smlm_device_t devices[] = {
	OUTPUTS(SMLM_PIN_ENTRY)
	OUTPUTS(SMLM_PWM_ENTRY)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P1.04", 1 * 32 + 4)
	SMLM_PIN_ENTRY_OF(CONSOLE, "P1.05", 1 * 32 + 5)
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units),
	.pin_count = SMLM_ZEPHYR_FIRST_COUNTER + SMLM_ZEPHYR_PWM_OUTPUTS
};
