/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A pin made of a GPIO that is no user pin, REFUSED: this must not compile. */

#include "pin.h"

const smlm_rp2040_pin_t refused = SMLM_RP2040_PIN(REFUSED, SMLM_PIN_END_OFF);
