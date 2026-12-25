/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What stands in for a wire at a pad (test_pads.h): the pad's own output, turned
 * on in its registers beside whatever Zephyr's driver knows of the pin.
 */

#include <zephyr/kernel.h>

#include <hal/nrf_gpio.h>

#include "test_pads.h"

/* The driver's handler writes the same register, so it is kept out. */
static void
set_output(uint32_t pin, nrf_gpio_pin_dir_t dir, nrf_gpio_pin_drive_t drive)
{
	const unsigned int key = irq_lock();

	nrf_gpio_reconfigure(pin, &dir, NULL, NULL, &drive, NULL);
	irq_unlock(key);
}

void
smlm_zephyr_pads_wire(uint32_t pin, bool part)
{
	nrf_gpio_pin_set(pin);
	set_output(pin, NRF_GPIO_PIN_DIR_OUTPUT, part ? NRF_GPIO_PIN_S0S1 :
	    NRF_GPIO_PIN_S0D1);
}

void
smlm_zephyr_pads_unwire(uint32_t pin)
{
	set_output(pin, NRF_GPIO_PIN_DIR_INPUT, NRF_GPIO_PIN_S0S1);
}

void
smlm_zephyr_pads_hold(uint32_t pin, bool high)
{
	nrf_gpio_pin_write(pin, high);
}

bool
smlm_zephyr_pads_high(uint32_t pin)
{
	return (nrf_gpio_pin_read(pin) != 0);
}

bool
smlm_zephyr_pads_driven(uint32_t pin)
{
	return (nrf_gpio_pin_dir_get(pin) == NRF_GPIO_PIN_DIR_OUTPUT);
}

bool
smlm_zephyr_pads_asked(uint32_t pin)
{
	return (nrf_gpio_pin_sense_get(pin) != NRF_GPIO_PIN_NOSENSE);
}
