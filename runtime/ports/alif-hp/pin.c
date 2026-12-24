/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Alif Ensemble E7's output pins (pins.h), numbered as in pin.h.
 *
 * The hardware reference manual (AHRM0007 v2.11) gives the registers of a GPIO
 * port (13.5) and of the pin mux (7.5.3).  A GPIO port's register clock has no
 * gate: the one clock that software turns on, the debounce clock, serves inputs
 * alone (7.3.5.3.14).  The data and direction registers have a bit for each pin
 * of a port and are read, changed and written: the engine's thread alone uses a
 * port with a pin in the board's table.
 */

#include "pin.h"
#include "pins.h"

/*
 * The pad: the GPIO port's pin, its receiver on, driven both ways.  Its strength,
 * its speed and its hysteresis stay as they were.
 */
#define	PAD_FUNCTION	0x7u
#define	PAD_REN		(1u << 16)
#define	PAD_P		(3u << 19)	/* while not driven: high impedance */
#define	PAD_OPEN_DRAIN	(1u << 23)

static void
write_bit(volatile uint32_t *reg, uint32_t bit, bool value)
{
	*reg = value ? *reg | bit : *reg & ~bit;
}

void
smlm_pin_release(uint32_t pin)
{
	volatile uint32_t *pad = smlm_alif_hp_pad(pin);

	write_bit(smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_DDR),
	    1u << pin % 8, false);
	*pad = (*pad & ~(PAD_FUNCTION | PAD_P | PAD_OPEN_DRAIN)) | PAD_REN;
}

void
smlm_pin_drive(uint32_t pin, bool high)
{
	const uint32_t bit = 1u << pin % 8;

	write_bit(smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_DR), bit, high);
	write_bit(smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_DDR), bit, true);
}
