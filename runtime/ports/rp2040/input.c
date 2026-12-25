/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's input pins (input.h): a pin is its GPIO.
 *
 * The datasheet gives the bank's interrupts (2.19.3, 2.19.6.1): each GPIO has four
 * bits of a register that enables them for the first processor, of which this uses
 * the two of a level.  A level is not latched, so what was gone before the handler
 * looked is not reported, and one that is there when it is enabled interrupts at
 * once.  A write to a register's set or clear alias changes the bits that are 1 and
 * no other, so the thread and the handler, which interrupts it, need no lock.
 */

#include "hardware/regs/intctrl.h"
#include "hardware/structs/io_bank0.h"
#include "hardware/structs/nvic.h"
#include "hardware/structs/pads_bank0.h"
#include "hardware/structs/sio.h"

#include "input.h"
#include "rp2040.h"

/* The GPIOs of a register, the bits of one, and their mask. */
enum {
	GPIOS = 8,
	BITS = 4,
	EVERY = (1 << BITS) - 1,
};

/* The pad's bits for a pull, a word of the kind. */
static uint32_t
pull_bits(uint32_t pull)
{
	if (pull == SMLM_KINDS_WORD_Pin_input_pull_up)
		return (PADS_BANK0_GPIO0_PUE_BITS);
	if (pull == SMLM_KINDS_WORD_Pin_input_pull_down)
		return (PADS_BANK0_GPIO0_PDE_BITS);
	return (0);
}

void
smlm_input_forget(uint32_t pin)
{
	hw_clear_bits(&io_bank0_hw->proc0_irq_ctrl.inte[pin / GPIOS],
	    (uint32_t)EVERY << pin % GPIOS * BITS);
}

void
smlm_input_claim(uint32_t pin, uint32_t pull)
{
	smlm_input_forget(pin);
	sio_hw->gpio_oe_clr = 1u << pin;
	/* The processor's pin, with none of the register's overrides. */
	io_bank0_hw->io[pin].ctrl = IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_SIO_0 <<
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_LSB;
	pads_bank0_hw->io[pin] = PADS_BANK0_GPIO0_IE_BITS |
	    PADS_BANK0_GPIO0_SCHMITT_BITS | pull_bits(pull) |
	    PADS_BANK0_GPIO0_DRIVE_VALUE_4MA << PADS_BANK0_GPIO0_DRIVE_LSB;
	nvic_hw->iser = 1u << IO_IRQ_BANK0;
}

bool
smlm_input_level(uint32_t pin)
{
	return ((sio_hw->gpio_in >> pin & 1u) != 0);
}

void
smlm_input_ask(uint32_t pin, bool high)
{
	smlm_input_forget(pin);
	hw_set_bits(&io_bank0_hw->proc0_irq_ctrl.inte[pin / GPIOS],
	    (high ? IO_BANK0_PROC0_INTE0_GPIO0_LEVEL_HIGH_BITS :
	    IO_BANK0_PROC0_INTE0_GPIO0_LEVEL_LOW_BITS) << pin % GPIOS * BITS);
}

/* The bank's interrupt, which stays until no enabled level is there. */
void
smlm_rp2040_input_irq(void)
{
	for (uint32_t i = 0; i < SMLM_RP2040_INPUT_REGISTERS; i++) {
		uint32_t found = io_bank0_hw->proc0_irq_ctrl.ints[i];

		hw_clear_bits(&io_bank0_hw->proc0_irq_ctrl.inte[i], found);
		for (uint32_t pin = i * GPIOS; found != 0; pin++, found >>= BITS)
			if ((found & EVERY) != 0)
				smlm_input_changed(pin);
	}
#ifndef SMLM_RP2040_SEED_INPUT_UNRUNG
	smlm_rp2040_doorbell_ring();
#endif
}
