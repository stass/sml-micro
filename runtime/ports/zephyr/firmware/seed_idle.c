/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Seed: an idle that sleeps for the wake time and never sees the doorbell. */

#include <zephyr/kernel.h>

void	__wrap_smlm_zephyr_idle_until(uint64_t wake);

void
__wrap_smlm_zephyr_idle_until(uint64_t wake)
{
	k_sleep(wake < (uint64_t)INT64_MAX / 2 ?
	    K_TIMEOUT_ABS_TICKS((int64_t)wake) : K_FOREVER);
}
