/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The programs of the test of ticks (test_tick.c). */

#ifndef SMLM_TICK_IMAGES_H
#define SMLM_TICK_IMAGES_H

#include <stddef.h>
#include <stdint.h>

/* Each takes that many ticks, and no less time than least_us for them. */
typedef struct smlm_tick_program {
	const char	*name;
	const uint8_t	*image;
	size_t		 bytes;
	uint32_t	 ticks;
	uint32_t	 least_us;
} smlm_tick_program_t;

extern const smlm_tick_program_t smlm_tick_programs[];
extern const size_t smlm_tick_program_count;

#endif /* !SMLM_TICK_IMAGES_H */
