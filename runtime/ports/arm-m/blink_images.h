/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The images of the blink test (test_blink.c), written by hand and laid out on
 * the host by runtime/test/blink_images.c.  The one process holds an output
 * pin, its class's field BLINK_FIELD, and has a timer of BLINK_PERIOD_US.  It
 * sets the pin high, then low, and so on, once a period, sets times in all; one
 * period after the last it calls the pin by a word that names none of its
 * devices, which is its fault.
 */

#ifndef SMLM_BLINK_IMAGES_H
#define	SMLM_BLINK_IMAGES_H

#include <stddef.h>
#include <stdint.h>

#define	BLINK_FIELD		"led"
#define	BLINK_PERIOD_US		200000

typedef struct smlm_blink_image {
	const uint8_t	*image;
	size_t		 bytes;
	uint32_t	 sets;
} smlm_blink_image_t;

/* One that ends with the pin high, and one that ends with it low. */
extern const smlm_blink_image_t smlm_blink_ends_high;
extern const smlm_blink_image_t smlm_blink_ends_low;

#endif /* !SMLM_BLINK_IMAGES_H */
