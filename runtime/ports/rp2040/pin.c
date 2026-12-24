/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Output pins and the board's devices: pin.h.
 *
 * The datasheet gives the registers: the processor's (2.3.1.2), where a write
 * of a set or a clear register changes the pins whose bits are 1 and no other,
 * so no other context that drives a pin has to be kept out; the choice of who
 * controls a pin (2.19.6.1); and its pad (2.19.6.3).  Startup takes the last
 * two out of reset.
 */

#include <stdbool.h>
#include <stdint.h>

#include "hardware/structs/io_bank0.h"
#include "hardware/structs/pads_bank0.h"
#include "hardware/structs/sio.h"

#include "pin.h"

/*
 * A pad of 4 mA and slow edges, no pull, its output on.  Its input is on too,
 * so that the pin's level can be read back.
 */
#define	PIN_PAD								\
	(PADS_BANK0_GPIO0_IE_BITS | PADS_BANK0_GPIO0_SCHMITT_BITS |	\
	PADS_BANK0_GPIO0_DRIVE_VALUE_4MA << PADS_BANK0_GPIO0_DRIVE_LSB)

static void
drive(const smlm_rp2040_pin_t *pin, bool high)
{
	const uint32_t bit = 1u << pin->number;

	if (high)
		sio_hw->gpio_set = bit;
	else
		sio_hw->gpio_clr = bit;
}

static uint64_t
pin_set(void *state, uint32_t high, uint32_t second, uint32_t third)
{
	(void)second;
	(void)third;
	drive(state, high != 0);
	return (0);
}

void
smlm_rp2040_pin_reset(void *state)
{
	const smlm_rp2040_pin_t *pin = state;

	/* The level first, so that a pin made an output has no other. */
	if (pin->end != SMLM_PIN_END_HOLD)
		drive(pin, pin->end == SMLM_PIN_END_ON);
	sio_hw->gpio_oe_set = 1u << pin->number;
	/* The processor's pin, with none of the register's overrides. */
	io_bank0_hw->io[pin->number].ctrl =
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_SIO_0 <<
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_LSB;
	/* The pad last: it may have held the output off. */
	pads_bank0_hw->io[pin->number] = PIN_PAD;
}

smlm_device_call_t *const smlm_rp2040_pin_calls[SMLM_PIN_OPERATIONS] = {
	[SMLM_PIN_SET] = pin_set,
};

/*
 * The board has no LED that a level lights: its color LED takes a data signal.
 * D2 is a pad for a part that a person wires.
 */
static smlm_rp2040_pin_t d2 = SMLM_RP2040_PIN(SMLM_RP2040_D2_GPIO,
    SMLM_PIN_END_OFF);

const smlm_device_t smlm_rp2040_devices[SMLM_RP2040_DEVICES] = {
	[SMLM_RP2040_DEVICE_D2] = {
	    .kind = &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT],
	    .calls = smlm_rp2040_pin_calls,
	    .reset = smlm_rp2040_pin_reset,
	    .state = &d2 },
};
