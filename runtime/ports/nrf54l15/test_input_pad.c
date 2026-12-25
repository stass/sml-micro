/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's side of the test of its input pins (test_input.h): the pad's own
 * output drives the pin, whose input buffer and sense go on as they were.
 */

#include "nrf.h"

#include "test_input.h"

/* P1.11 and P1.12, as the program's project file names them. */
const uint32_t smlm_test_input_button = 1 * 32 + 11;
const uint32_t smlm_test_input_led = 1 * 32 + 12;

static NRF_GPIO_Type *
port_of(uint32_t pin)
{
	return (pin < 32 ? NRF_P0_S : pin < 64 ? NRF_P1_S : NRF_P2_S);
}

/* The level reaches the pin and its event the core some cycles later. */
void
smlm_test_input_put(uint32_t pin, bool high)
{
	NRF_GPIO_Type *port = port_of(pin);
	const uint32_t bit = 1u << pin % 32;

	if (high)
		port->OUTSET = bit;
	else
		port->OUTCLR = bit;
	port->DIRSET = bit;
	for (uint32_t i = 0; i < 100; i++)
		__NOP();
}

/* An LED's transistor has 1 MOhm to ground, which holds no pin. */
bool
smlm_test_input_held(uint32_t pin)
{
	(void)pin;
	return (false);
}

bool
smlm_test_input_asked(uint32_t pin)
{
	return ((port_of(pin)->PIN_CNF[pin % 32] & GPIO_PIN_CNF_SENSE_Msk) !=
	    0);
}

void
smlm_test_input_cycles_start(void)
{
	DCB->DEMCR |= DCB_DEMCR_TRCENA_Msk;
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
}

uint32_t
smlm_test_input_cycles(void)
{
	return (DWT->CYCCNT);
}
