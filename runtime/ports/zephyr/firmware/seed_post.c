/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Seed: a post from a handler that is dropped, and answered as taken. */

#include <zephyr/kernel.h>

bool	__real_smlm_zephyr_post(uint32_t queue, const void *event);
bool	__wrap_smlm_zephyr_post(uint32_t queue, const void *event);

bool
__wrap_smlm_zephyr_post(uint32_t queue, const void *event)
{
	return (k_is_in_isr() || __real_smlm_zephyr_post(queue, event));
}
