/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The driver of output pins, and the table of the board's devices.  A pin is a
 * unit of its own: the driver writes the registers that change the pins whose
 * bits are written, and the pin's own two configuration words.
 */

#ifndef SMLM_RP2040_PIN_H
#define	SMLM_RP2040_PIN_H

#include <stdint.h>

#include "pin_output.h"
#include "smlmicro.h"

/*
 * The GPIOs that a program may have on the KB2040, a bit for each: those that
 * its schematic takes to a pad at the board's edge or to the I2C connector and
 * to no part of the board but a pull-up.  They are D0 to D10, SDA and SCL,
 * SCK, MOSI and MISO, and A0 to A3.  What is left out: GPIO 11, which the BOOT
 * button shorts to ground and which, low, pulls the flash's chip select down
 * through a diode and a resistor; GPIO 17, the data input of the color LED; and
 * the eight that go nowhere.  The flash and USB have pins of their own, which
 * are no GPIO of this bank.
 */
#define	SMLM_KB2040_USER_PINS						\
	(0x7ffu | 1u << 12 | 1u << 13 | 7u << 18 | 0xfu << 26)

/*
 * A pin's wiring and its end policy, a device's state here: nothing changes.
 * SMLM_RP2040_PIN makes a table's; the driver itself checks no number.
 */
typedef struct smlm_rp2040_pin {
	uint32_t	number;		/* the GPIO */
	smlm_pin_end	end;
} smlm_rp2040_pin_t;

/*
 * The state of the user pin gpio, a constant, under the end policy end_policy;
 * a GPIO that is no user pin does not compile.
 */
#define	SMLM_RP2040_PIN(gpio, end_policy)				\
	{ .number = (gpio) + 0 * sizeof(struct {			\
	    static_assert((SMLM_KB2040_USER_PINS >> (gpio) & 1u) != 0,	\
		"the board uses this GPIO itself or takes it nowhere");	\
	    char unused; }),						\
	    .end = (end_policy) }

/* The kind's operations. */
extern smlm_device_call_t *const smlm_rp2040_pin_calls[SMLM_PIN_OPERATIONS];

/*
 * The end policy: makes the pin an output of the processor at the policy's
 * level, whatever its registers held.  The pin is quiet when it returns.
 */
smlm_device_reset_t	smlm_rp2040_pin_reset;

/* The board's devices, by their place in the table. */
enum { SMLM_RP2040_DEVICE_D2, SMLM_RP2040_DEVICES };
#define	SMLM_RP2040_D2_GPIO	2u

extern const smlm_device_t smlm_rp2040_devices[SMLM_RP2040_DEVICES];

#endif /* !SMLM_RP2040_PIN_H */
