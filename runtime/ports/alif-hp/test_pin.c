/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Alif DevKit's side of the blink test (port_test.h): LED 1's red part
 * under each end policy.
 *
 * A read of an output gives the port's data register, not the pin.  So the pin
 * is read as an input, for as long as two reads take, with the pad's bus keeper
 * on, which keeps the level that the pin had, as the board's level translator
 * does: a pin that was never driven, or whose pad is another function's, does
 * not follow the levels written for it.
 */

#include <stdbool.h>
#include <stdint.h>

#include "alif_hp.h"
#include "pin.h"
#include "port_test.h"

#define	PIN(policy)							\
	{ .kind = &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT],	\
	    .calls = smlm_alif_hp_pin_calls,				\
	    .reset = smlm_alif_hp_pin_reset,				\
	    .state = &leds[(policy)] }

/* Of the pad's word. */
#define	BUS_KEEPER	(3u << 19)
#define	PAD_OPEN_DRAIN	(1u << 23)
#define	PAD_UART2_CTS	2u

static smlm_alif_hp_pin_t leds[] = {
	[SMLM_PIN_END_OFF] = SMLM_ALIF_HP_LED(SMLM_PIN_END_OFF),
	[SMLM_PIN_END_ON] = SMLM_ALIF_HP_LED(SMLM_PIN_END_ON),
	[SMLM_PIN_END_HOLD] = SMLM_ALIF_HP_LED(SMLM_PIN_END_HOLD),
};

const smlm_device_t smlm_port_test_pins[] = {
	[SMLM_PIN_END_OFF] = PIN(SMLM_PIN_END_OFF),
	[SMLM_PIN_END_ON] = PIN(SMLM_PIN_END_ON),
	[SMLM_PIN_END_HOLD] = PIN(SMLM_PIN_END_HOLD),
};

const smlm_device_t *const smlm_port_test_led =
    &smlm_alif_hp_devices[SMLM_ALIF_HP_DEVICE_LED];

void
smlm_port_test_pin_start(const smlm_device_t *pin)
{
	smlm_alif_hp_pin_reset(pin->state);
}

/* The pad is given to an input of another part, UART2's CTS. */
void
smlm_port_test_pin_spoil(bool high)
{
	const uint32_t bit = 1u << SMLM_ALIF_HP_LED_PIN;
	volatile uint32_t *data = smlm_alif_hp_register(SMLM_ALIF_HP_LED_GPIO,
	    SMLM_ALIF_HP_GPIO_DR);
	volatile uint32_t *direction = smlm_alif_hp_register(
	    SMLM_ALIF_HP_LED_GPIO, SMLM_ALIF_HP_GPIO_DDR);

	*data = high ? *data | bit : *data & ~bit;
	*direction &= ~bit;
	*smlm_alif_hp_register(SMLM_ALIF_HP_LED_PAD, 0) =
	    PAD_OPEN_DRAIN | PAD_UART2_CTS;
	__DSB();
}

bool
smlm_port_test_pin_high(void)
{
	volatile uint32_t *pad = smlm_alif_hp_register(SMLM_ALIF_HP_LED_PAD, 0);
	volatile uint32_t *direction = smlm_alif_hp_register(
	    SMLM_ALIF_HP_LED_GPIO, SMLM_ALIF_HP_GPIO_DDR);
	const volatile uint32_t *level = smlm_alif_hp_register(
	    SMLM_ALIF_HP_LED_GPIO, SMLM_ALIF_HP_GPIO_EXT_PORTA);
	const uint32_t pad_was = *pad, direction_was = *direction;
	uint32_t read;

	*pad = pad_was | BUS_KEEPER;
	__DSB();
	*direction = direction_was & ~(1u << SMLM_ALIF_HP_LED_PIN);
	__DSB();
	/* The first read may find what the port took before the change. */
	(void)*level;
	read = *level;
	*direction = direction_was;
	__DSB();
	*pad = pad_was;
	__DSB();
	return ((read >> SMLM_ALIF_HP_LED_PIN & 1u) != 0);
}
