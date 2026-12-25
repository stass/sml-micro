/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Seed: an alarm that drops a time that has passed. */

#include <zephyr/kernel.h>

void	__real_smlm_zephyr_alarm(uint64_t at);
void	__wrap_smlm_zephyr_alarm(uint64_t at);

void
__wrap_smlm_zephyr_alarm(uint64_t at)
{
	if (at > (uint64_t)k_uptime_ticks())
		__real_smlm_zephyr_alarm(at);
}
