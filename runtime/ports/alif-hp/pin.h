/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The driver of output pins, and the table of the board's devices.  The unit is
 * a whole GPIO port, whose data and direction registers have a bit for each pin
 * and are read, changed and written: the engine's thread alone uses a port that
 * has a pin in the table of devices.
 */

#ifndef SMLM_ALIF_HP_PIN_H
#define	SMLM_ALIF_HP_PIN_H

#include <stdint.h>

#include "pin_output.h"
#include "smlmicro.h"

/* A pin's wiring and its end policy, a device's state here: nothing changes. */
typedef struct smlm_alif_hp_pin {
	uintptr_t	gpio;		/* the GPIO port's registers */
	uintptr_t	pad;		/* the pin's word of the pin mux */
	uint32_t	number;		/* the pin of the port */
	smlm_pin_end	end;
} smlm_alif_hp_pin_t;

/* A GPIO port's registers for its pins' levels and directions, by offset. */
#define	SMLM_ALIF_HP_GPIO_DR		0x00u
#define	SMLM_ALIF_HP_GPIO_DDR		0x04u
#define	SMLM_ALIF_HP_GPIO_EXT_PORTA	0x50u

/* The register at offset of the registers at base. */
static inline volatile uint32_t *
smlm_alif_hp_register(uintptr_t base, uint32_t offset)
{
	return ((volatile uint32_t *)(base + offset));
}

/*
 * LED 1's red part, lit while P6_2 is high: GPIO6 and the pin's pad word, for a
 * pin of the end policy end.
 */
#define	SMLM_ALIF_HP_LED_PIN	2u
#define	SMLM_ALIF_HP_LED_GPIO	((uintptr_t)0x49006000u)
#define	SMLM_ALIF_HP_LED_PAD	((uintptr_t)0x1a6030c8u)
#define	SMLM_ALIF_HP_LED(end_policy)					\
	{ .gpio = SMLM_ALIF_HP_LED_GPIO, .pad = SMLM_ALIF_HP_LED_PAD,	\
	    .number = SMLM_ALIF_HP_LED_PIN, .end = (end_policy) }

/* The kind's operations. */
extern smlm_device_call_t *const smlm_alif_hp_pin_calls[SMLM_PIN_OPERATIONS];

/*
 * The end policy: makes the pin an output of its GPIO port at the policy's
 * level, whatever its registers held.  The pin is quiet when it returns.
 */
smlm_device_reset_t	smlm_alif_hp_pin_reset;

/* The board's devices, by their place in the table. */
enum { SMLM_ALIF_HP_DEVICE_LED, SMLM_ALIF_HP_DEVICES };

extern const smlm_device_t smlm_alif_hp_devices[SMLM_ALIF_HP_DEVICES];

#endif /* !SMLM_ALIF_HP_PIN_H */
