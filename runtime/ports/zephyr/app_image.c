/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The program of the firmware that holds one: the image that its build names. */

#include <stdalign.h>
#include <stdint.h>

#include "app_image.h"

alignas(8) static const uint8_t program[] = {
#embed SMLM_ZEPHYR_APP_IMAGE_FILE
};

smlm_image_t
smlm_zephyr_app_image(void)
{
	return ((smlm_image_t){ .bytes = program, .size = sizeof(program) });
}
