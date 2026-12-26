/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A port's doorbell and idle, and the host loop built from them around an
 * engine with nothing loaded.  The device's handler records an event and
 * rings the doorbell, as a handler that posts does.
 *
 * A port's time may be its host's, so no check here is a duration.  An idle
 * that never returns is caught by the runner's deadline.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "port_test.h"

enum {
	EVENTS = 3,
	SLICE_FUEL = 1000,
};

static smlm_engine_t *engine;

/*
 * Device events the handler recorded; those the host loop handled, and the
 * last one it requests.
 */
static _Atomic uint32_t events;
static uint32_t handled;
static uint32_t last;

void
smlm_port_test_device_irq(void)
{
	if (!smlm_port_test_device_fired())
		return;
	/* No other context writes it. */
	atomic_store_explicit(&events, atomic_load_explicit(&events,
	    memory_order_relaxed) + 1, memory_order_relaxed);
	smlm_port_test_doorbell_ring();
}

static uint32_t
recorded(void)
{
	return (atomic_load_explicit(&events, memory_order_relaxed));
}

/* An idle with nothing rung returns once wake has come, having slept. */
static bool
test_idle_until_wake(void)
{
	uint64_t wake = smlm_port_test_now() + 2 * smlm_port_test_ms;
	uint32_t sleeps = 0;

	smlm_port_test_doorbell_clear();
	while (smlm_port_test_now() < wake) {
		smlm_port_test_idle_until(wake);
		sleeps++;
	}
	/* An idle that returned at once each time would pass through often. */
	if (sleeps == 0 || sleeps > 100)
		return (smlm_port_test_fail("idle_until_wake", "sleeps",
		    sleeps));
	return (true);
}

/* A doorbell rung before the idle keeps it from sleeping at all. */
static bool
test_idle_rung_returns(void)
{
	smlm_port_test_doorbell_clear();
	smlm_port_test_doorbell_ring();
	smlm_port_test_idle_until(SMLM_NEVER);
	return (true);
}

/*
 * The race the idle closes: the device's interrupt arrives after the idle
 * has tested the doorbell and before it sleeps.  Interrupts are masked
 * here, so the handler cannot ring before the test; the interrupt is
 * pending when the idle sleeps with no wake time, the sleep ends at once,
 * and the handler rings once the mask is lifted, by the idle or here.
 */
static bool
test_idle_closes_the_race(void)
{
	const char *name = "idle_closes_the_race";
	uint32_t before = recorded(), masked;

	smlm_port_test_doorbell_clear();
	__asm__ volatile ("cpsid i" : : : "memory");
	smlm_port_test_device_at(smlm_port_test_now());
	smlm_port_test_idle_until(SMLM_NEVER);
	masked = recorded();
	__asm__ volatile ("cpsie i\n\tisb" : : : "memory");
	if (smlm_port_test_idle_keeps_mask && masked != before)
		return (smlm_port_test_fail(name, "handler ran while masked",
		    0));
	if (recorded() != before + 1)
		return (smlm_port_test_fail(name, "handler's runs",
		    recorded() - before));
	return (true);
}

/* The firmware's work: one device event handled, the next one requested. */
static bool
firmware_work(void)
{
	if (handled == recorded())
		return (false);
	handled++;
	if (handled < last)
		smlm_port_test_device_at(smlm_port_test_now() +
		    smlm_port_test_ms);
	return (true);
}

/*
 * The host loop: clear, run a slice, do the firmware's work or sleep until
 * the run's wake time.  The engine has nothing to run, so every run returns
 * IDLE with no wake time, and only the device's doorbell wakes the loop,
 * which sleeps before each event.  On an emulator two events can fall inside
 * one sleep, so there it need only have slept instead of spinning; and its host
 * can hold it past a slice's deadline, after which the loop goes round again.
 */
static bool
test_host_loop(void)
{
	const char *name = "host_loop";
	uint32_t least = smlm_port_test_board_clock ? EVENTS : 1, sleeps = 0;

	handled = recorded();
	last = handled + EVENTS;
	smlm_port_test_device_at(smlm_port_test_now() + smlm_port_test_ms);
	while (handled < last) {
		smlm_result_t result;

		smlm_port_test_doorbell_clear();
		result = smlm_run(engine, SLICE_FUEL,
		    smlm_port_test_now() + smlm_port_test_ms);
		if (result.reason == SMLM_RUN_DEADLINE &&
		    !smlm_port_test_board_clock)
			continue;
		if (result.reason != SMLM_RUN_IDLE)
			return (smlm_port_test_fail(name, "run's reason",
			    result.reason));
		if (firmware_work())
			continue;
		smlm_port_test_idle_until(result.wake);
		sleeps++;
	}
	if (sleeps < least)
		return (smlm_port_test_fail(name, "sleeps", sleeps));
	return (true);
}

bool
smlm_port_test_run(void)
{
	bool ok = true;

	engine = smlm_port_test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return (false);
	ok &= smlm_port_test_report("idle_until_wake", test_idle_until_wake());
	ok &= smlm_port_test_report("idle_rung_returns",
	    test_idle_rung_returns());
	ok &= smlm_port_test_report("idle_closes_the_race",
	    test_idle_closes_the_race());
	ok &= smlm_port_test_report("host_loop", test_host_loop());
	smlm_port_test_device_off();
	smlm_port_test_quiesce();
	return (ok);
}
