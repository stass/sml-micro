/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's output pins (pins.h): a pin is its GPIO.
 *
 * The datasheet gives the registers: the processor's (2.3.1.2), where a write
 * of a set or a clear register changes the pins whose bits are 1 and no other,
 * so no other context that drives a pin has to be kept out; the choice of who
 * controls a pin (2.19.6.1); and its pad (2.19.6.3).  Startup takes the last
 * two out of reset.
 */

#include "hardware/structs/io_bank0.h"
#include "hardware/structs/pads_bank0.h"
#include "hardware/structs/sio.h"

#include "pins.h"

/*
 * The pad as its reset leaves it: 4 mA, slow edges and a pull-down, which holds
 * what is wired there while nothing drives the pin.  Its input is on, so that
 * the pin's level can be read back.
 */
#define	PIN_PAD								\
	(PADS_BANK0_GPIO0_IE_BITS | PADS_BANK0_GPIO0_SCHMITT_BITS |	\
	PADS_BANK0_GPIO0_PDE_BITS |					\
	PADS_BANK0_GPIO0_DRIVE_VALUE_4MA << PADS_BANK0_GPIO0_DRIVE_LSB)
static_assert(PIN_PAD == PADS_BANK0_GPIO0_RESET, "the pad of a reset");

void
smlm_pin_release(uint32_t pin)
{
	sio_hw->gpio_oe_clr = 1u << pin;
	/* The processor's pin, with none of the register's overrides. */
	io_bank0_hw->io[pin].ctrl = IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_SIO_0 <<
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_LSB;
	pads_bank0_hw->io[pin] = PIN_PAD;
}

void
smlm_pin_drive(uint32_t pin, bool high)
{
	const uint32_t bit = 1u << pin;

	if (high)
		sio_hw->gpio_set = bit;
	else
		sio_hw->gpio_clr = bit;
	sio_hw->gpio_oe_set = bit;
}
