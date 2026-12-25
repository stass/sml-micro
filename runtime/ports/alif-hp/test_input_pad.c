/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Alif DevKit's side of the test of its input pins (test_input.h).
 *
 * A pad that is an output reads as its data register and raises no interrupt, so
 * it cannot stand in for a button by its own output.  It is driven for a moment,
 * and its pull, or the translator behind it, keeps the level from there on.
 */

#include "alif_hp.h"
#include "pin.h"
#include "test_input.h"

/* P0_0 and P0_1, as the program's project file names them. */
const uint32_t smlm_test_input_button = 0;
const uint32_t smlm_test_input_led = 1;

/* Of the pad's word: who holds the pin while the port does not drive it. */
#define	PAD_P		(3u << 19)
#define	PAD_P_UP	(1u << 19)
#define	PAD_P_DOWN	(2u << 19)

void
smlm_test_input_put(uint32_t pin, bool high)
{
	volatile uint32_t *pad = smlm_alif_hp_pad(pin);
	volatile uint32_t *data = smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_DR);
	volatile uint32_t *direction = smlm_alif_hp_gpio(pin,
	    SMLM_ALIF_HP_GPIO_DDR);
	const volatile uint32_t *level = smlm_alif_hp_gpio(pin,
	    SMLM_ALIF_HP_GPIO_EXT_PORTA);
	const uint32_t bit = 1u << pin % 8;

	*pad = (*pad & ~PAD_P) | (high ? PAD_P_UP : PAD_P_DOWN);
	*data = high ? *data | bit : *data & ~bit;
	*direction |= bit;
	(void)*direction;
	/* A translator takes some tens of nanoseconds to come round. */
	for (uint32_t i = 0; i < 100; i++)
		__NOP();
	*direction &= ~bit;
	(void)*level;
	(void)*level;
	__DSB();
	__ISB();
}

/* P3_4, P3_5 and P8_3, which a translator holds high, and P0_6, held low. */
bool
smlm_test_input_held(uint32_t pin)
{
	return (pin == 3 * 8 + 4 || pin == 3 * 8 + 5 || pin == 8 * 8 + 3 ||
	    pin == 6);
}

bool
smlm_test_input_asked(uint32_t pin)
{
	return (NVIC_GetEnableIRQ((IRQn_Type)(SMLM_ALIF_HP_IRQ_GPIO + pin)) !=
	    0);
}

void
smlm_test_input_cycles_start(void)
{
	DCB->DEMCR |= DCB_DEMCR_TRCENA_Msk;
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
}

uint32_t
smlm_test_input_cycles(void)
{
	return (DWT->CYCCNT);
}
