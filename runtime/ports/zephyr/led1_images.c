/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The compiled programs of the test of the lights (test_lights.c). */

#include "led1_images.h"

alignas(8) static const uint8_t fade[] = {
#embed "led1_fade.img"
};

alignas(8) static const uint8_t blink[] = {
#embed "led1_blink.img"
};

const smlm_image_t smlm_led1_fade = { .bytes = fade, .size = sizeof(fade) };
const smlm_image_t smlm_led1_blink = { .bytes = blink, .size = sizeof(blink) };
