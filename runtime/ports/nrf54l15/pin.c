/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's output pins (pins.h): a pin is its port's number times 32 and
 * its place in the port.
 *
 * The datasheet (4503_018 v1.0, 8.8.8) gives the registers.  A write of OUTSET
 * or OUTCLR changes the pins whose bits are 1 and no other, so no other context
 * that drives a pin of the port has to be kept out.  A driven pin's input buffer
 * is connected, so that its level can be read back in IN.
 */

#include "nrf.h"

#include "pins.h"

/* An input that nothing reads, with no pull, its control GPIO's: a reset's. */
#define	PIN_RELEASED							\
	((GPIO_PIN_CNF_INPUT_Disconnect << GPIO_PIN_CNF_INPUT_Pos) |	\
	(GPIO_PIN_CNF_CTRLSEL_GPIO << GPIO_PIN_CNF_CTRLSEL_Pos))
static_assert(PIN_RELEASED == GPIO_PIN_CNF_ResetValue, "a reset's pin");

/* An output of standard drive, no pull, no sense, its control GPIO's. */
#define	PIN_OUTPUT							\
	((GPIO_PIN_CNF_DIR_Output << GPIO_PIN_CNF_DIR_Pos) |		\
	(GPIO_PIN_CNF_INPUT_Connect << GPIO_PIN_CNF_INPUT_Pos) |	\
	(GPIO_PIN_CNF_PULL_Disabled << GPIO_PIN_CNF_PULL_Pos) |		\
	(GPIO_PIN_CNF_DRIVE0_S0 << GPIO_PIN_CNF_DRIVE0_Pos) |		\
	(GPIO_PIN_CNF_DRIVE1_S1 << GPIO_PIN_CNF_DRIVE1_Pos) |		\
	(GPIO_PIN_CNF_SENSE_Disabled << GPIO_PIN_CNF_SENSE_Pos) |	\
	(GPIO_PIN_CNF_CTRLSEL_GPIO << GPIO_PIN_CNF_CTRLSEL_Pos))

static NRF_GPIO_Type *
port_of(uint32_t pin)
{
	return (pin < 32 ? NRF_P0_S : pin < 64 ? NRF_P1_S : NRF_P2_S);
}

void
smlm_pin_release(uint32_t pin)
{
	port_of(pin)->PIN_CNF[pin % 32] = PIN_RELEASED;
}

void
smlm_pin_drive(uint32_t pin, bool high)
{
	NRF_GPIO_Type *port = port_of(pin);
	const uint32_t bit = 1u << pin % 32;

	if (high)
		port->OUTSET = bit;
	else
		port->OUTCLR = bit;
	port->PIN_CNF[pin % 32] = PIN_OUTPUT;
}
