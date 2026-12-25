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

/*
 * The images of one program, runtime/test/device_apps/blink.sml, each built with
 * its project file, in which the line of the field "led" names the pin and may
 * state an end policy: those that the build was given, which is none where there
 * is no compiler.  The pin BLINK_NO_PIN is on no board.  BLINK_NO_END stands for
 * a line that states no end policy, whose program is the entry BLINK_FIRST_ENTRY.
 */
#define	BLINK_NO_PIN		"D77"
#define	BLINK_NO_END		"none"
#define	BLINK_FIRST_ENTRY	"main"

typedef struct smlm_asked_image {
	const char	*pin;
	const char	*end;		/* the policy, as the line states it */
	const char	*entry;		/* the function that is the process */
	const uint8_t	*image;
	size_t		 bytes;
} smlm_asked_image_t;

extern const smlm_asked_image_t smlm_blink_asked[];
extern const size_t smlm_blink_asked_count;

#endif /* !SMLM_BLINK_IMAGES_H */
