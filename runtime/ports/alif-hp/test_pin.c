/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Alif DevKit's side of the blink test (port_test.h): LED 1's red part
 * under each end policy.
 *
 * A read of an output gives the port's data register, not the pin.  So the pin
 * is read as an input, for as long as two reads take, with the pad's bus keeper
 * on, which keeps the level that the pin had, as the board's level translator
 * does: a pin that was never driven, or whose pad is another function's, does
 * not follow the levels written for it.
 */

#include <stdbool.h>
#include <stdint.h>

#include "alif_hp.h"
#include "pin.h"
#include "port_test.h"

/* Of the pad's word. */
#define	PAD_FUNCTION	0x7u
#define	BUS_KEEPER	(3u << 19)
#define	PAD_OPEN_DRAIN	(1u << 23)
#define	PAD_OTHER_PART	2u

/* LED 1's red part. */
const char smlm_port_test_pin_name[] = "D11_R";

/* The pad is given to another part, which is not set up: UART2 for the LED's. */
void
smlm_port_test_pin_spoil(uint32_t pin, bool high)
{
	const uint32_t bit = 1u << pin % 8;
	volatile uint32_t *data = smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_DR);

	*data = high ? *data | bit : *data & ~bit;
	*smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_DDR) &= ~bit;
	*smlm_alif_hp_pad(pin) = PAD_OPEN_DRAIN | PAD_OTHER_PART;
	__DSB();
}

bool
smlm_port_test_pin_high(uint32_t pin)
{
	volatile uint32_t *pad = smlm_alif_hp_pad(pin);
	volatile uint32_t *direction = smlm_alif_hp_gpio(pin,
	    SMLM_ALIF_HP_GPIO_DDR);
	const volatile uint32_t *level = smlm_alif_hp_gpio(pin,
	    SMLM_ALIF_HP_GPIO_EXT_PORTA);
	const uint32_t pad_was = *pad, direction_was = *direction;
	uint32_t read;

	*pad = pad_was | BUS_KEEPER;
	__DSB();
	*direction = direction_was & ~(1u << pin % 8);
	__DSB();
	/* The first read may find what the port took before the change. */
	(void)*level;
	read = *level;
	*direction = direction_was;
	__DSB();
	*pad = pad_was;
	__DSB();
	return ((read >> pin % 8 & 1u) != 0);
}

/* Any function of the pad but the port's counts as driving. */
bool
smlm_port_test_pin_driven(uint32_t pin)
{
	return ((*smlm_alif_hp_pad(pin) & PAD_FUNCTION) != 0 ||
	    (*smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_DDR) >> pin % 8 &
	    1u) != 0);
}

/*
 * P3_4 and P3_5 go to a translator for open-drain lines, which pulls both up as
 * soon as they are not driven, and a pin is read here as an input.
 */
bool
smlm_port_test_pin_unreadable(uint32_t pin)
{
	return (pin == 3 * 8 + 4 || pin == 3 * 8 + 5);
}
