/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The pins of a host (pins.h), which are in memory: what a test reads there. */

#ifndef SMLM_POSIX_PIN_H
#define	SMLM_POSIX_PIN_H

#include <stdbool.h>
#include <stdint.h>

/* A pin's level, low while it is not driven, and whether it is driven. */
bool		smlm_posix_pin_high(uint32_t pin);
bool		smlm_posix_pin_driven(uint32_t pin);

#endif /* !SMLM_POSIX_PIN_H */
