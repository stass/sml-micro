/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The clock, the alarm, the doorbell and the idle, from Zephyr's kernel.
 *
 * One count serves them all, the kernel's ticks since boot: the clock reads
 * it, and the alarm and the idle wait for an absolute tick of it, so neither
 * ends before the clock reads the time it was given.
 *
 * The doorbell is a semaphore that holds at most one, and only the engine
 * thread takes it.  The kernel tests it and puts the thread to wait with
 * interrupts masked throughout, so a ring falls either before the test, which
 * finds it, or after the thread waits, which it ends.  Ringing never waits.
 */

#include <zephyr/kernel.h>

#include "smlm_zephyr.h"

/*
 * A time from here on never comes, the engine's clock having ended before it;
 * below it the kernel's signed arithmetic holds every time.
 */
#define	SMLM_ZEPHYR_TICKS_END	((uint64_t)1 << 62)

static void
alarm_expired(struct k_timer *timer)
{
	ARG_UNUSED(timer);
	smlm_zephyr_alarm_fired();
}

static K_TIMER_DEFINE(alarm_timer, alarm_expired, NULL);
static K_SEM_DEFINE(doorbell, 0, 1);

const uint32_t smlm_zephyr_tick_hz = CONFIG_SYS_CLOCK_TICKS_PER_SEC;

uint64_t
smlm_zephyr_now(void)
{
	return ((uint64_t)k_uptime_ticks());
}

/*
 * A time that comes between the reading and the kernel's start of its timer
 * is a passed one to the kernel, which then fires at its next tick.
 */
void
smlm_zephyr_alarm(uint64_t at)
{
	if (at > smlm_zephyr_now() && at < SMLM_ZEPHYR_TICKS_END) {
		k_timer_start(&alarm_timer, K_TIMEOUT_ABS_TICKS((int64_t)at),
		    K_NO_WAIT);
		return;
	}
	k_timer_stop(&alarm_timer);
	if (at < SMLM_ZEPHYR_TICKS_END)
		smlm_zephyr_alarm_fired();
}

bool
smlm_zephyr_alarm_set(void)
{
	return (k_timer_remaining_ticks(&alarm_timer) != 0);
}

void
smlm_zephyr_doorbell_ring(void)
{
	k_sem_give(&doorbell);
}

void
smlm_zephyr_doorbell_clear(void)
{
	(void)k_sem_take(&doorbell, K_NO_WAIT);
}

void
smlm_zephyr_idle_until(uint64_t wake)
{
	if (wake <= smlm_zephyr_now())
		return;
	(void)k_sem_take(&doorbell, wake < SMLM_ZEPHYR_TICKS_END ?
	    K_TIMEOUT_ABS_TICKS((int64_t)wake) : K_FOREVER);
}
