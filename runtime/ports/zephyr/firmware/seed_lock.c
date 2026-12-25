/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Seed: a clock whose every reading holds the kernel's lock for longer than
 * the controller's interrupt may wait.
 */

#include <zephyr/kernel.h>

#include "test_source.h"

#ifndef LONGER_US
#define	LONGER_US	50
#endif

uint64_t	__real_smlm_zephyr_now(void);
uint64_t	__wrap_smlm_zephyr_now(void);

uint64_t
__wrap_smlm_zephyr_now(void)
{
	unsigned int key = irq_lock();

	k_busy_wait((uint32_t)((int32_t)smlm_zephyr_radio_allows_us() +
	    LONGER_US));
	irq_unlock(key);
	return (__real_smlm_zephyr_now());
}
