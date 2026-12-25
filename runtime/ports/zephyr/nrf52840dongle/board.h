/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The nRF52840 Dongle under Zephyr: its pads and which of them a light is on. */

#ifndef SMLM_ZEPHYR_NRF52840DONGLE_BOARD_H
#define	SMLM_ZEPHYR_NRF52840DONGLE_BOARD_H

#include <stdbool.h>
#include <stdint.h>

/* A pad is its port's number times 32 and its place in the port. */
enum {
	SMLM_ZEPHYR_LD1 = 0 * 32 + 6,
	SMLM_ZEPHYR_LD2_RED = 0 * 32 + 8,
	SMLM_ZEPHYR_LD2_GREEN = 1 * 32 + 9,
	SMLM_ZEPHYR_LD2_BLUE = 0 * 32 + 12,
	SMLM_ZEPHYR_PADS = 2 * 32,
};

/* Whether the pad's one use is an LED that the pad, low, lights. */
static inline bool
smlm_zephyr_lit_low(uint32_t pad)
{
#ifndef SMLM_ZEPHYR_SEED_LIT_HIGH
	return (pad == SMLM_ZEPHYR_LD1 || pad == SMLM_ZEPHYR_LD2_RED ||
	    pad == SMLM_ZEPHYR_LD2_GREEN || pad == SMLM_ZEPHYR_LD2_BLUE);
#else
	/* Seeded fault: a light's sense forgotten. */
	(void)pad;
	return (false);
#endif
}

#endif /* !SMLM_ZEPHYR_NRF52840DONGLE_BOARD_H */
