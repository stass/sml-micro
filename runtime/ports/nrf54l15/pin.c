/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Output pins and the board's devices: pin.h.
 *
 * The datasheet (4503_018 v1.0, 8.8.8) gives the registers.  A write of OUTSET
 * or OUTCLR changes the pins whose bits are 1 and no other, so no other context
 * that drives a pin of the port has to be kept out.  The input buffer stays
 * connected, so that the pin's level can be read back in IN.
 */

#include <stdbool.h>
#include <stdint.h>

#include "nrf.h"

#include "pin.h"

/* An output of standard drive, no pull, no sense, its control GPIO's. */
#define	PIN_OUTPUT							\
	((GPIO_PIN_CNF_DIR_Output << GPIO_PIN_CNF_DIR_Pos) |		\
	(GPIO_PIN_CNF_INPUT_Connect << GPIO_PIN_CNF_INPUT_Pos) |	\
	(GPIO_PIN_CNF_PULL_Disabled << GPIO_PIN_CNF_PULL_Pos) |		\
	(GPIO_PIN_CNF_DRIVE0_S0 << GPIO_PIN_CNF_DRIVE0_Pos) |		\
	(GPIO_PIN_CNF_DRIVE1_S1 << GPIO_PIN_CNF_DRIVE1_Pos) |		\
	(GPIO_PIN_CNF_SENSE_Disabled << GPIO_PIN_CNF_SENSE_Pos) |	\
	(GPIO_PIN_CNF_CTRLSEL_GPIO << GPIO_PIN_CNF_CTRLSEL_Pos))

static NRF_GPIO_Type *
port_of(const smlm_nrf54l15_pin_t *pin)
{
	return ((NRF_GPIO_Type *)pin->port);
}

static void
drive(const smlm_nrf54l15_pin_t *pin, bool high)
{
	const uint32_t bit = 1u << pin->number;

	if (high)
		port_of(pin)->OUTSET = bit;
	else
		port_of(pin)->OUTCLR = bit;
}

static uint64_t
pin_set(void *state, uint32_t high, uint32_t second, uint32_t third)
{
	(void)second;
	(void)third;
	drive(state, high != 0);
	return (0);
}

/* The end policy's level, where it has one. */
static void
drive_to_end(const smlm_nrf54l15_pin_t *pin)
{
	if (pin->end != SMLM_PIN_END_HOLD)
		drive(pin, pin->end == SMLM_PIN_END_ON);
}

void
smlm_nrf54l15_pin_reset(void *state)
{
	const smlm_nrf54l15_pin_t *pin = state;

	/*
	 * The level first, so that a pin made an output has no other; and again
	 * after: the datasheet (8.8.4) has the port ignore a write for a pin that
	 * is under another part's control, which the configuration takes back.
	 */
	drive_to_end(pin);
	port_of(pin)->PIN_CNF[pin->number] = PIN_OUTPUT;
	drive_to_end(pin);
}

smlm_device_call_t *const smlm_nrf54l15_pin_calls[SMLM_PIN_OPERATIONS] = {
	[SMLM_PIN_SET] = pin_set,
};

/*
 * LED 0, green, lit while P2.09 is high (nRF54L15 DK Hardware v0.9.1, the PDK's
 * own, table 7 and figure 9).  The pin's one other use is a trace line of the
 * debug connector (table 5), which nothing here turns on.
 */
static smlm_nrf54l15_pin_t led = SMLM_NRF54L15_LED(SMLM_PIN_END_OFF);

const smlm_device_t smlm_nrf54l15_devices[SMLM_NRF54L15_DEVICES] = {
	[SMLM_NRF54L15_DEVICE_LED] = {
	    .kind = &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT],
	    .calls = smlm_nrf54l15_pin_calls,
	    .reset = smlm_nrf54l15_pin_reset,
	    .state = &led },
};
