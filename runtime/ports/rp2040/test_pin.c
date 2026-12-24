/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's side of the blink test (port_test.h): D2 under each end policy,
 * read back through its pad's input.
 */

#include <stdbool.h>
#include <stdint.h>

#include "hardware/structs/io_bank0.h"
#include "hardware/structs/pads_bank0.h"
#include "hardware/structs/sio.h"

#include "pin.h"
#include "pin_level.h"
#include "port_test.h"

#define	PIN(policy)							\
	{ .kind = &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT],	\
	    .calls = smlm_rp2040_pin_calls,				\
	    .reset = smlm_rp2040_pin_reset,				\
	    .state = &wired[(policy)] }

static smlm_rp2040_pin_t wired[] = {
	[SMLM_PIN_END_OFF] = SMLM_RP2040_PIN(SMLM_RP2040_D2_GPIO,
	    SMLM_PIN_END_OFF),
	[SMLM_PIN_END_ON] = SMLM_RP2040_PIN(SMLM_RP2040_D2_GPIO,
	    SMLM_PIN_END_ON),
	[SMLM_PIN_END_HOLD] = SMLM_RP2040_PIN(SMLM_RP2040_D2_GPIO,
	    SMLM_PIN_END_HOLD),
};

const smlm_device_t smlm_port_test_pins[] = {
	[SMLM_PIN_END_OFF] = PIN(SMLM_PIN_END_OFF),
	[SMLM_PIN_END_ON] = PIN(SMLM_PIN_END_ON),
	[SMLM_PIN_END_HOLD] = PIN(SMLM_PIN_END_HOLD),
};

const smlm_device_t *const smlm_port_test_led =
    &smlm_rp2040_devices[SMLM_RP2040_DEVICE_D2];

void
smlm_port_test_pin_start(const smlm_device_t *pin)
{
	smlm_rp2040_pin_reset(pin->state);
}

/*
 * The pin is given to a state machine, which never runs here and whose output
 * the pin then has upside down, with the pad's input and output off.
 */
void
smlm_port_test_pin_spoil(bool high)
{
	const uint32_t bit = 1u << SMLM_RP2040_D2_GPIO;

	if (high)
		sio_hw->gpio_set = bit;
	else
		sio_hw->gpio_clr = bit;
	sio_hw->gpio_oe_clr = bit;
	pads_bank0_hw->io[SMLM_RP2040_D2_GPIO] = PADS_BANK0_GPIO0_OD_BITS;
	io_bank0_hw->io[SMLM_RP2040_D2_GPIO].ctrl =
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_PIO0_0 <<
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_LSB |
	    IO_BANK0_GPIO0_CTRL_OUTOVER_VALUE_INVERT <<
	    IO_BANK0_GPIO0_CTRL_OUTOVER_LSB;
}

bool
smlm_port_test_pin_high(void)
{
	return ((smlm_rp2040_pin_levels() >> SMLM_RP2040_D2_GPIO & 1u) != 0);
}
