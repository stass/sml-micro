/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's side of the tests of its pins (port_test.h): a pin is read back
 * through its pad's input.
 */

#include "hardware/structs/io_bank0.h"
#include "hardware/structs/pads_bank0.h"
#include "hardware/structs/sio.h"

#include "pin_level.h"
#include "port_test.h"

/* The board has no LED that a level lights: a pad for a part that one wires. */
const char smlm_port_test_pin_name[] = "D7";

/*
 * The pin is given to a state machine, which never runs here and whose output
 * the pin then has upside down, with the pad's input and output off.
 */
void
smlm_port_test_pin_spoil(uint32_t pin, bool high)
{
	const uint32_t bit = 1u << pin;

	if (high)
		sio_hw->gpio_set = bit;
	else
		sio_hw->gpio_clr = bit;
	sio_hw->gpio_oe_clr = bit;
	pads_bank0_hw->io[pin] = PADS_BANK0_GPIO0_OD_BITS;
	io_bank0_hw->io[pin].ctrl = IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_PIO0_0 <<
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_LSB |
	    IO_BANK0_GPIO0_CTRL_OUTOVER_VALUE_INVERT <<
	    IO_BANK0_GPIO0_CTRL_OUTOVER_LSB;
}

bool
smlm_port_test_pin_high(uint32_t pin)
{
	return ((smlm_rp2040_pin_levels() >> pin & 1u) != 0);
}

/* What reaches the pad: any control but the processor's counts as driving. */
bool
smlm_port_test_pin_driven(uint32_t pin)
{
	return ((io_bank0_hw->io[pin].status &
	    IO_BANK0_GPIO0_STATUS_OETOPAD_BITS) != 0);
}

/* A pin is read here while it is driven. */
bool
smlm_port_test_pin_unreadable(uint32_t pin)
{
	(void)pin;
	return (false);
}
