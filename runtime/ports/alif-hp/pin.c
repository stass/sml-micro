/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Output pins and the board's devices: pin.h.
 *
 * The hardware reference manual (AHRM0007 v2.11) gives the registers of a GPIO
 * port (13.5) and of the pin mux (7.5.3).  A GPIO port's register clock has no
 * gate: the one clock that software turns on, the debounce clock, serves inputs
 * alone (7.3.5.3.14).
 *
 * The board's schematic (220-00301-E) has two things on P6_2: the gate of the
 * transistor that lights LED 1's red part (sheets 2 and 6), and a level
 * translator to contact C6_2 of the expansion header (sheet 7).  No other part
 * of the board drives it.
 */

#include <stdbool.h>
#include <stdint.h>

#include "pin.h"

/* The pad: the GPIO port's pin, its receiver on, driven both ways. */
#define	PAD_FUNCTION	0x7u
#define	PAD_REN		(1u << 16)
#define	PAD_P		(3u << 19)	/* while not driven: high impedance */
#define	PAD_OPEN_DRAIN	(1u << 23)

static void
write_bit(volatile uint32_t *reg, uint32_t number, bool value)
{
	const uint32_t bit = 1u << number;

	*reg = value ? *reg | bit : *reg & ~bit;
}

static uint64_t
pin_set(void *state, uint32_t high, uint32_t second, uint32_t third)
{
	const smlm_alif_hp_pin_t *pin = state;

	(void)second;
	(void)third;
	write_bit(smlm_alif_hp_register(pin->gpio, SMLM_ALIF_HP_GPIO_DR),
	    pin->number, high != 0);
	return (0);
}

void
smlm_alif_hp_pin_reset(void *state)
{
	const smlm_alif_hp_pin_t *pin = state;
	volatile uint32_t *pad = smlm_alif_hp_register(pin->pad, 0);

	/* The level first, so that a pin made an output has no other. */
	if (pin->end != SMLM_PIN_END_HOLD)
		(void)pin_set(state, pin->end == SMLM_PIN_END_ON, 0, 0);
	write_bit(smlm_alif_hp_register(pin->gpio, SMLM_ALIF_HP_GPIO_DDR),
	    pin->number, true);
	*pad = (*pad & ~(PAD_FUNCTION | PAD_P | PAD_OPEN_DRAIN)) | PAD_REN;
}

smlm_device_call_t *const smlm_alif_hp_pin_calls[SMLM_PIN_OPERATIONS] = {
	[SMLM_PIN_SET] = pin_set,
};

static smlm_alif_hp_pin_t led = SMLM_ALIF_HP_LED(SMLM_PIN_END_OFF);

const smlm_device_t smlm_alif_hp_devices[SMLM_ALIF_HP_DEVICES] = {
	[SMLM_ALIF_HP_DEVICE_LED] = {
	    .kind = &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT],
	    .calls = smlm_alif_hp_pin_calls,
	    .reset = smlm_alif_hp_pin_reset,
	    .state = &led },
};
