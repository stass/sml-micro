/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Every user pin through the driver (port_test.h): with all of them outputs at
 * the low level, each is driven high alone, and all of them are read back.  A
 * pin that another part drives, or two that touch, fail it, so nothing may be
 * wired to the board.
 */

#include <stdbool.h>
#include <stdint.h>

#include "hardware/structs/sio.h"

#include "pin.h"
#include "pin_level.h"
#include "port_test.h"

enum { GPIOS = 30 };

/*
 * The levels of the user pins once the pin gpio has been driven high or low.
 * The seed drives GPIO 1 in the place of GPIO 0.
 */
static uint32_t
levels_after(uint32_t gpio, bool high)
{
	smlm_rp2040_pin_t pin = { .number = gpio,
	    .end = high ? SMLM_PIN_END_ON : SMLM_PIN_END_OFF };

#ifdef SMLM_RP2040_SEED_WRONG_PIN
	if (gpio == 0)
		pin.number = 1;
#endif
	smlm_rp2040_pin_reset(&pin);
	return (smlm_rp2040_pin_levels() & SMLM_KB2040_USER_PINS);
}

static bool
is_user_pin(uint32_t gpio)
{
	return ((SMLM_KB2040_USER_PINS >> gpio & 1u) != 0);
}

/* No device interrupts here. */
void
smlm_port_test_device_irq(void)
{
}

bool
smlm_port_test_run(void)
{
	uint32_t pins = 0;

	for (uint32_t gpio = 0; gpio < GPIOS; gpio++)
		if (is_user_pin(gpio)) {
			(void)levels_after(gpio, false);
			pins++;
		}
	smlm_port_test_value("user_pins", "pins", pins);
	for (uint32_t gpio = 0; gpio < GPIOS; gpio++) {
		if (!is_user_pin(gpio))
			continue;
		if (levels_after(gpio, true) != 1u << gpio)
			return (smlm_port_test_fail("user_pins", "high", gpio));
		if (levels_after(gpio, false) != 0)
			return (smlm_port_test_fail("user_pins", "low", gpio));
	}
	if (sio_hw->gpio_oe != SMLM_KB2040_USER_PINS)
		return (smlm_port_test_fail("user_pins", "outputs",
		    sio_hw->gpio_oe));
	return (smlm_port_test_report("user_pins", true));
}
