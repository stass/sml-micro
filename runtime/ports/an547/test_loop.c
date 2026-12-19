/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AN547 port's doorbell and idle (idle.c) under QEMU, and the host loop
 * built from them around an engine with nothing
 * loaded.  System timer 2 plays a device: its handler records an event and
 * rings the doorbell, as a handler that posts does.
 *
 * QEMU's time is the host's, so no check here is a duration.  An idle that
 * never returns is caught by qemu_run.rb's deadline.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "an547.h"
#include "smlmicro.h"
#include "test_an547.h"

enum {
	MS = SMLM_AN547_TICK_HZ / 1000,
	SLICE_FUEL = 1000,
	SLICE_TICKS = MS,
	EVENTS = 3,
};

static smlm_engine_t *engine;

/*
 * Device events recorded by the handler; those the host loop handled, and
 * the last one it requests.
 */
static _Atomic uint32_t events;
static uint32_t handled;
static uint32_t last;

void
smlm_an547_device_irq(void)
{
	smlm_an547_timer(2)->ctl = 0;
	__builtin_arm_dsb(0xf);
	atomic_fetch_add_explicit(&events, 1, memory_order_relaxed);
	smlm_an547_doorbell_ring();
}

/* The device interrupts at at. */
static void
device_at(uint64_t at)
{
	smlm_an547_timer_t *timer = smlm_an547_timer(2);

	timer->cval_lo = (uint32_t)at;
	timer->cval_hi = (uint32_t)(at >> 32);
	timer->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
	*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_DEVICE;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
}

/* An idle with nothing rung and no interrupt returns once wake has come. */
static bool
test_idle_until_wake(void)
{
	const char *name = "idle_until_wake";
	uint64_t wake = smlm_an547_now() + 2 * MS;
	uint32_t sleeps = 0;

	smlm_an547_doorbell_clear();
	while (smlm_an547_now() < wake) {
		smlm_an547_idle_until(wake);
		sleeps++;
	}
	if (sleeps == 0)
		return test_fail(name, "never slept", 0);
	return true;
}

/* A doorbell rung before the idle keeps it from sleeping at all. */
static bool
test_idle_rung_returns(void)
{
	smlm_an547_doorbell_clear();
	smlm_an547_doorbell_ring();
	smlm_an547_idle_until(SMLM_NEVER);
	return true;
}

/*
 * The race the idle closes: the device's interrupt arrives after the idle
 * has tested the doorbell and before it sleeps.  Interrupts are masked
 * here, so the handler cannot ring before the test; the interrupt is
 * pending when the idle sleeps, the sleep ends at once, and the handler
 * rings once the mask is lifted.
 */
static bool
test_idle_closes_the_race(void)
{
	const char *name = "idle_closes_the_race";
	uint32_t before = atomic_load_explicit(&events, memory_order_relaxed);

	smlm_an547_doorbell_clear();
	__asm__ volatile ("cpsid i" : : : "memory");
	device_at(smlm_an547_now());
	smlm_an547_idle_until(SMLM_NEVER);
	if (atomic_load_explicit(&events, memory_order_relaxed) != before) {
		__asm__ volatile ("cpsie i" : : : "memory");
		return test_fail(name, "handler ran while masked", 0);
	}
	__asm__ volatile ("cpsie i" : : : "memory");
	__builtin_arm_isb(0xf);
	if (atomic_load_explicit(&events, memory_order_relaxed) != before + 1)
		return test_fail(name, "handler did not run after the mask", 0);
	return true;
}

/* The firmware's work: one device event handled, the next one requested. */
static bool
firmware_work(void)
{
	if (handled == atomic_load_explicit(&events, memory_order_relaxed))
		return false;
	handled++;
	if (handled < last)
		device_at(smlm_an547_now() + MS);
	return true;
}

/*
 * The host loop: clear, run a slice, do the firmware's
 * work or sleep until the run's wake time.  The engine has nothing to run,
 * so every run returns IDLE with no wake time, and only the device's
 * doorbell wakes the loop.  QEMU's timer follows the host clock, so on a
 * loaded host two events can fall inside one sleep: the case asserts what
 * holds on every schedule, that every event is handled, the run ended idle
 * and the loop slept at least once instead of spinning.
 */
static bool
test_host_loop(void)
{
	const char *name = "host_loop";
	uint32_t sleeps = 0;

	handled = atomic_load_explicit(&events, memory_order_relaxed);
	last = handled + EVENTS;
	device_at(smlm_an547_now() + MS);
	while (handled < last) {
		smlm_result_t result;

		smlm_an547_doorbell_clear();
		result = smlm_run(engine, SLICE_FUEL,
		    smlm_an547_now() + SLICE_TICKS);
		if (result.reason != SMLM_RUN_IDLE)
			return test_fail(name, "run's reason",
			    (uint32_t)result.reason);
		if (firmware_work())
			continue;
		smlm_an547_idle_until(result.wake);
		sleeps++;
	}
	if (sleeps == 0)
		return test_fail(name, "never slept", 0);
	return true;
}

int
smlm_an547_main(void)
{
	bool ok = true;

	engine = test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return SMLM_AN547_EXIT_FAIL;
	ok &= test_report("idle_until_wake", test_idle_until_wake());
	ok &= test_report("idle_rung_returns", test_idle_rung_returns());
	ok &= test_report("idle_closes_the_race", test_idle_closes_the_race());
	ok &= test_report("host_loop", test_host_loop());
	*smlm_an547_nvic_icer = 1u << SMLM_AN547_IRQ_DEVICE;
	smlm_an547_quiesce();
	return ok ? SMLM_AN547_EXIT_PASS : SMLM_AN547_EXIT_FAIL;
}
