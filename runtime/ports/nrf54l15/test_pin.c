/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's side of the blink test (port_test.h): LED 0 under each end
 * policy, read back through its input buffer.
 */

#include <stdbool.h>
#include <stdint.h>

#include "nrf.h"

#include "pin.h"
#include "port_test.h"

#define	PIN(policy)							\
	{ .kind = &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT],	\
	    .calls = smlm_nrf54l15_pin_calls,				\
	    .reset = smlm_nrf54l15_pin_reset,				\
	    .state = &leds[(policy)] }

static smlm_nrf54l15_pin_t leds[] = {
	[SMLM_PIN_END_OFF] = SMLM_NRF54L15_LED(SMLM_PIN_END_OFF),
	[SMLM_PIN_END_ON] = SMLM_NRF54L15_LED(SMLM_PIN_END_ON),
	[SMLM_PIN_END_HOLD] = SMLM_NRF54L15_LED(SMLM_PIN_END_HOLD),
};

const smlm_device_t smlm_port_test_pins[] = {
	[SMLM_PIN_END_OFF] = PIN(SMLM_PIN_END_OFF),
	[SMLM_PIN_END_ON] = PIN(SMLM_PIN_END_ON),
	[SMLM_PIN_END_HOLD] = PIN(SMLM_PIN_END_HOLD),
};

const smlm_device_t *const smlm_port_test_led =
    &smlm_nrf54l15_devices[SMLM_NRF54L15_DEVICE_LED];

void
smlm_port_test_pin_start(const smlm_device_t *pin)
{
	smlm_nrf54l15_pin_reset(pin->state);
}

/* The RISC-V core, which never runs here, is given the pin. */
void
smlm_port_test_pin_spoil(bool high)
{
	const uint32_t bit = 1u << SMLM_NRF54L15_LED_PIN;

	if (high)
		NRF_P2_S->OUTSET = bit;
	else
		NRF_P2_S->OUTCLR = bit;
	NRF_P2_S->PIN_CNF[SMLM_NRF54L15_LED_PIN] =
	    GPIO_PIN_CNF_DIR_Input << GPIO_PIN_CNF_DIR_Pos |
	    GPIO_PIN_CNF_INPUT_Disconnect << GPIO_PIN_CNF_INPUT_Pos |
	    GPIO_PIN_CNF_DRIVE0_D0 << GPIO_PIN_CNF_DRIVE0_Pos |
	    GPIO_PIN_CNF_DRIVE1_D1 << GPIO_PIN_CNF_DRIVE1_Pos |
	    GPIO_PIN_CNF_CTRLSEL_VPR << GPIO_PIN_CNF_CTRLSEL_Pos;
}

bool
smlm_port_test_pin_high(void)
{
	return ((NRF_P2_S->IN >> SMLM_NRF54L15_LED_PIN & 1u) != 0);
}
