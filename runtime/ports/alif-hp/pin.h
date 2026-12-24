/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Where the registers of a pin are (pins.h).  A pin is its GPIO port's number
 * times 8 and its place in the port, for the ports 0 to 14; port 15 is another
 * module, with no pin mux.
 */

#ifndef SMLM_ALIF_HP_PIN_H
#define	SMLM_ALIF_HP_PIN_H

#include <stdint.h>

/* A GPIO port's registers for its pins' levels and directions, by offset. */
#define	SMLM_ALIF_HP_GPIO_DR		0x00u
#define	SMLM_ALIF_HP_GPIO_DDR		0x04u
#define	SMLM_ALIF_HP_GPIO_EXT_PORTA	0x50u

/* The register at offset of the GPIO port that has pin. */
static inline volatile uint32_t *
smlm_alif_hp_gpio(uint32_t pin, uint32_t offset)
{
	return ((volatile uint32_t *)((uintptr_t)0x49000000u +
	    pin / 8 * 0x1000u + offset));
}

/* The pin's word of the pin mux. */
static inline volatile uint32_t *
smlm_alif_hp_pad(uint32_t pin)
{
	return ((volatile uint32_t *)((uintptr_t)0x1a603000u + pin * 4));
}

#endif /* !SMLM_ALIF_HP_PIN_H */
