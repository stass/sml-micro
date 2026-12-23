/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The compiled programs that test_app.c loads, constant data in the
 * firmware: app_images.rb builds each from its source and manifest and
 * writes the tables' source.
 */

#ifndef SMLM_APP_IMAGES_H
#define	SMLM_APP_IMAGES_H

#include <stddef.h>
#include <stdint.h>

/*
 * A program: its image, how many words each of its processes returned on the
 * host, 1 or 0, and that word.
 */
typedef struct smlm_app_program {
	const char	*name;
	const uint8_t	*image;
	size_t		 bytes;
	uint32_t	 words;
	uint32_t	 returned;
} smlm_app_program_t;

/* The first is quick to run and at most a KB. */
extern const smlm_app_program_t	smlm_app_programs[];
extern const size_t		smlm_app_program_count;

/* A program whose heap cannot hold its data: it faults and returns nothing. */
extern const smlm_app_program_t	smlm_app_small_heap;

#endif /* SMLM_APP_IMAGES_H */
