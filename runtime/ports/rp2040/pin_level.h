/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What the tests of output pins read: the level of each GPIO's pad. */

#ifndef SMLM_RP2040_PIN_LEVEL_H
#define	SMLM_RP2040_PIN_LEVEL_H

#include <stdint.h>

#include "hardware/structs/sio.h"

#include "rp2040.h"

/*
 * The level of each GPIO whose pad has its input on, a bit for each, a whole
 * microsecond after the call, so that what was just written has reached the pad
 * and come back.
 */
static inline uint32_t
smlm_rp2040_pin_levels(void)
{
	const uint64_t from = smlm_rp2040_now_us();

	while (smlm_rp2040_now_us() < from + 2)
		continue;
	return (sio_hw->gpio_in);
}

#endif /* !SMLM_RP2040_PIN_LEVEL_H */
