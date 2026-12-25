/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The seed: constants in flash that take the firmware's end past the start of the
 * app slot.
 */

#include "smlm_slot.h"

[[gnu::section(".images"), gnu::used, gnu::retain]] static const unsigned char
    filler[SMLM_SLOT_RP2040_HEADER_ADDRESS - SMLM_SLOT_RP2040_IDENTITY_ADDRESS] = {
	1 };
