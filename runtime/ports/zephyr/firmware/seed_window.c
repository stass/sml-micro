/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Seed: a doorbell that is a flag, and an idle that tests it and then sleeps,
 * in two steps with interrupts open between them.  A ring wakes the sleeping
 * thread, so only one that falls between the two is lost.
 */

#include <zephyr/kernel.h>

extern const k_tid_t smlmicro;

static atomic_t rung;

void	__wrap_smlm_zephyr_doorbell_ring(void);
void	__wrap_smlm_zephyr_doorbell_clear(void);
void	__wrap_smlm_zephyr_idle_until(uint64_t wake);

void
__wrap_smlm_zephyr_doorbell_ring(void)
{
	atomic_set(&rung, 1);
	k_wakeup(smlmicro);
}

void
__wrap_smlm_zephyr_doorbell_clear(void)
{
	atomic_clear(&rung);
}

void
__wrap_smlm_zephyr_idle_until(uint64_t wake)
{
	if (atomic_clear(&rung) != 0)
		return;
	/* Long enough for a sweep's steps to fall into. */
	k_busy_wait(5);
	k_sleep(wake < (uint64_t)INT64_MAX / 2 ?
	    K_TIMEOUT_ABS_TICKS((int64_t)wake) : K_FOREVER);
}
