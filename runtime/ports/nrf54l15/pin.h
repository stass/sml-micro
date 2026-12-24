/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The driver of output pins, and the table of the board's devices.  A pin is a
 * unit of its own: the driver writes the port's registers that act on the pins
 * whose bits are written, and the pin's own configuration word.  A file that
 * uses SMLM_NRF54L15_LED includes nrf.h before this one.
 */

#ifndef SMLM_NRF54L15_PIN_H
#define	SMLM_NRF54L15_PIN_H

#include <stdint.h>

#include "pin_output.h"
#include "smlmicro.h"

/* A pin's wiring and its end policy, a device's state here: nothing changes. */
typedef struct smlm_nrf54l15_pin {
	uintptr_t	port;		/* the GPIO port's registers */
	uint32_t	number;		/* the pin of the port */
	smlm_pin_end	end;
} smlm_nrf54l15_pin_t;

/* LED 0's pin, of the end policy end; its port is P2. */
#define	SMLM_NRF54L15_LED_PIN	9u
#define	SMLM_NRF54L15_LED(end_policy)					\
	{ .port = NRF_P2_S_BASE, .number = SMLM_NRF54L15_LED_PIN,	\
	    .end = (end_policy) }

/* The kind's operations. */
extern smlm_device_call_t *const smlm_nrf54l15_pin_calls[SMLM_PIN_OPERATIONS];

/*
 * The end policy: makes the pin an output of the application core at the
 * policy's level, whatever its registers held.  The pin is quiet when it
 * returns.
 */
smlm_device_reset_t	smlm_nrf54l15_pin_reset;

/* The board's devices, by their place in the table. */
enum { SMLM_NRF54L15_DEVICE_LED, SMLM_NRF54L15_DEVICES };

extern const smlm_device_t smlm_nrf54l15_devices[SMLM_NRF54L15_DEVICES];

#endif /* !SMLM_NRF54L15_PIN_H */
