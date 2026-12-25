/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The test firmware's source of work and its finer clock (test_source.h). */

#include <zephyr/kernel.h>
#include <zephyr/tracing/tracing.h>

#include <cmsis_core.h>

#include "test_source.h"

const uint32_t smlm_port_test_ms =
    DIV_ROUND_UP(CONFIG_SYS_CLOCK_TICKS_PER_SEC, 1000);

static K_SEM_DEFINE(asked, 0, 1);
/* Written while the timer is stopped. */
static bool by_thread;
static void (*called)(void);
/* What the thread does when it is asked. */
static void (*thread_does)(void);

static void
source_expired(struct k_timer *timer)
{
	ARG_UNUSED(timer);
	if (by_thread)
		k_sem_give(&asked);
	else
		called();
}

static K_TIMER_DEFINE(source, source_expired, NULL);

static void
publish(void *a, void *b, void *c)
{
	ARG_UNUSED(a);
	ARG_UNUSED(b);
	ARG_UNUSED(c);
	for (;;) {
		(void)k_sem_take(&asked, K_FOREVER);
		thread_does();
	}
}

K_THREAD_DEFINE(publisher, 1024, publish, NULL, NULL, NULL,
    SMLM_ZEPHYR_TEST_PRIORITY, 0, 0);

void
smlm_zephyr_source_at(uint64_t at, bool thread, void (*fired)(void))
{
	k_timer_stop(&source);
	by_thread = thread;
	called = fired;
	if (thread)
		thread_does = fired;
	k_timer_start(&source, K_TIMEOUT_ABS_TICKS((int64_t)at), K_NO_WAIT);
}

void
smlm_zephyr_source_off(void)
{
	k_timer_stop(&source);
}

/* A core without a Secure state has no bit that stops its count there. */
#ifndef DWT_CTRL_CYCDISS_Msk
#define	DWT_CTRL_CYCDISS_Msk	0u
#endif

/* Moves over the engine's steps, being no multiple of what repeats there. */
#define	DISTURBED_US	97

extern const k_tid_t smlmicro;

/* Written by the handler while the timer runs, by the engine thread before. */
static struct {
	uintptr_t	from;
	uintptr_t	to;
	uint32_t	fired;
	atomic_t	handlers;
	atomic_t	threads;
	atomic_t	inside;
} disturbance;

static void
thread_disturbs(void)
{
	smlm_zephyr_write_registers();
	(void)atomic_inc(&disturbance.threads);
}

static void
handler_disturbs(struct k_timer *timer)
{
	ARG_UNUSED(timer);
	if (k_current_get() == smlmicro) {
		const struct arch_esf *frame =
		    (const struct arch_esf *)__get_PSP();
		uintptr_t at = frame->basic.pc;

		(void)atomic_inc(&disturbance.handlers);
		if (at >= disturbance.from && at < disturbance.to)
			(void)atomic_inc(&disturbance.inside);
	}
	if (disturbance.fired++ % 2 != 0)
		k_sem_give(&asked);
	smlm_zephyr_write_registers();
}

static K_TIMER_DEFINE(disturber, handler_disturbs, NULL);

void
smlm_zephyr_disturb(uintptr_t from, uintptr_t to)
{
	k_timer_stop(&source);
	thread_does = thread_disturbs;
	disturbance.from = from;
	disturbance.to = to;
	(void)atomic_clear(&disturbance.handlers);
	(void)atomic_clear(&disturbance.threads);
	(void)atomic_clear(&disturbance.inside);
	k_timer_start(&disturber, K_USEC(DISTURBED_US), K_USEC(DISTURBED_US));
}

smlm_zephyr_disturbed_t
smlm_zephyr_disturbed(void)
{
	return ((smlm_zephyr_disturbed_t){
	    .handlers = (uint32_t)atomic_get(&disturbance.handlers),
	    .threads = (uint32_t)atomic_get(&disturbance.threads),
	    .inside = (uint32_t)atomic_get(&disturbance.inside) });
}

smlm_zephyr_disturbed_t
smlm_zephyr_disturb_off(void)
{
	k_timer_stop(&disturber);
	return (smlm_zephyr_disturbed());
}

/* The kernel fills a stack with one byte before its thread starts. */
uint32_t
smlm_zephyr_stack_deepest(void)
{
	size_t unused = 0;

	(void)k_thread_stack_space_get(smlmicro, &unused);
	return ((uint32_t)(smlmicro->stack_info.size - unused));
}

void
smlm_zephyr_cycles_start(void)
{
	CoreDebug->DEMCR |= CoreDebug_DEMCR_TRCENA_Msk;
	DWT->CTRL = (DWT->CTRL & ~DWT_CTRL_CYCDISS_Msk) |
	    DWT_CTRL_CYCCNTENA_Msk;
	__DSB();
	__ISB();
}

uint32_t
smlm_zephyr_cycles(void)
{
	return (DWT->CYCCNT);
}

uint32_t
smlm_zephyr_mask(void)
{
	return (irq_lock());
}

void
smlm_zephyr_unmask(uint32_t key)
{
	irq_unlock(key);
}

/*
 * The kernel's ticks are a whole number of its counter's cycles, counted from
 * a cycle that is a whole number of ticks too, so that number of ticks is the
 * same at every reading that no edge falls into.  A tick of one cycle has nothing
 * within it, and an edge falls into every reading.
 */
uint64_t
smlm_zephyr_us_since(uint64_t tick)
{
	const uint64_t per_tick = CONFIG_SYS_CLOCK_HW_CYCLES_PER_SEC /
	    CONFIG_SYS_CLOCK_TICKS_PER_SEC;
	uint64_t before, cycles, ticks;

	do {
		before = (uint64_t)k_uptime_ticks();
		cycles = k_cycle_get_64();
		ticks = (uint64_t)k_uptime_ticks();
	} while (before != ticks && per_tick != 1);
	return ((cycles % per_tick + (ticks - tick) * per_tick) *
	    1000000u / CONFIG_SYS_CLOCK_HW_CYCLES_PER_SEC);
}

/*
 * The cycles of the kernel's counter that the core has slept, which the
 * kernel tells of with interrupts masked, just before each sleep and behind it.
 */
static uint32_t slept;
static uint32_t fell_asleep;
static uint32_t asleep_at;

void
sys_trace_idle(void)
{
	fell_asleep = k_cycle_get_32();
	asleep_at = DWT->CYCCNT;
}

void
sys_trace_idle_exit(void)
{
	slept += k_cycle_get_32() - fell_asleep;
}

uint32_t
smlm_zephyr_awake(void)
{
	return (k_cycle_get_32() - slept);
}

uint32_t
smlm_zephyr_asleep_at(void)
{
	return (asleep_at);
}

/* Written while the timer is stopped. */
static uint32_t burden_cycles;
static bool burden_by_thread;

/* By the core's own counter, at the rate that the crystal gives it. */
static void
bear(void)
{
	uint32_t start = DWT->CYCCNT;

	while (DWT->CYCCNT - start < burden_cycles)
		;
}

static void
burden_expired(struct k_timer *timer)
{
	ARG_UNUSED(timer);
	if (burden_by_thread)
		k_sem_give(&asked);
	else
		bear();
}

static K_TIMER_DEFINE(burden, burden_expired, NULL);

void
smlm_zephyr_burden_at(uint64_t at, uint32_t us, bool thread)
{
	k_timer_stop(&burden);
	burden_cycles = us * SMLM_ZEPHYR_TEST_CYCLES_PER_US;
	burden_by_thread = thread;
	if (thread)
		thread_does = bear;
	k_timer_start(&burden, K_TIMEOUT_ABS_TICKS((int64_t)at), K_NO_WAIT);
}
