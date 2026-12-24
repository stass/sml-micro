/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's side of the tests of its pins (port_test.h): a pin is read back
 * through its input buffer.
 */

#include "nrf.h"

#include "port_test.h"

const char smlm_port_test_pin_name[] = "LED0";

static NRF_GPIO_Type *
port_of(uint32_t pin)
{
	return (pin < 32 ? NRF_P0_S : pin < 64 ? NRF_P1_S : NRF_P2_S);
}

/* The RISC-V core, which never runs here, is given the pin. */
void
smlm_port_test_pin_spoil(uint32_t pin, bool high)
{
	NRF_GPIO_Type *port = port_of(pin);
	const uint32_t bit = 1u << pin % 32;

	if (high)
		port->OUTSET = bit;
	else
		port->OUTCLR = bit;
	port->PIN_CNF[pin % 32] =
	    GPIO_PIN_CNF_DIR_Input << GPIO_PIN_CNF_DIR_Pos |
	    GPIO_PIN_CNF_INPUT_Disconnect << GPIO_PIN_CNF_INPUT_Pos |
	    GPIO_PIN_CNF_DRIVE0_D0 << GPIO_PIN_CNF_DRIVE0_Pos |
	    GPIO_PIN_CNF_DRIVE1_D1 << GPIO_PIN_CNF_DRIVE1_Pos |
	    GPIO_PIN_CNF_CTRLSEL_VPR << GPIO_PIN_CNF_CTRLSEL_Pos;
}

/* A write reaches the pin some cycles later: the read waits them out. */
bool
smlm_port_test_pin_high(uint32_t pin)
{
	for (uint32_t i = 0; i < 32; i++)
		__NOP();
	return ((port_of(pin)->IN >> pin % 32 & 1u) != 0);
}

bool
smlm_port_test_pin_driven(uint32_t pin)
{
	const uint32_t cnf = port_of(pin)->PIN_CNF[pin % 32];

	return ((cnf & GPIO_PIN_CNF_DIR_Msk) != 0 ||
	    (cnf & GPIO_PIN_CNF_CTRLSEL_Msk) !=
	    GPIO_PIN_CNF_CTRLSEL_GPIO << GPIO_PIN_CNF_CTRLSEL_Pos);
}

/* A pin is read here while it is driven. */
bool
smlm_port_test_pin_unreadable(uint32_t pin)
{
	(void)pin;
	return (false);
}
