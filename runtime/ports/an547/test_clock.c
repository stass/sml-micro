/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AN547 port's clock and alarm (clock.c) under QEMU, through the port's
 * functions and an engine with nothing loaded.  The test plays the engine:
 * it arms the alarm before the slice the alarm limits, as smlm_run does
 * before a hand-out of fuel, and polls the stop flag with smlm_run, which
 * returns SMLM_RUN_STOP when the flag is set and SMLM_RUN_IDLE otherwise.
 *
 * Every poll is a run of its own, and every return of a run consumes the
 * stop flag, STOP or not (design section 11, "The stop flag"), while a
 * firing is one request: one the handler makes after a poll has read the
 * flag and before that run returns is consumed by a run that returns IDLE.
 * So a case that waits for a firing arms the alarm before every poll, as
 * the engine arms before every run that hands out fuel: arming again makes
 * the timer fire again, at once if its time has passed.
 *
 * QEMU's time is the host's, so no check here is a duration (design section
 * 15): a firing before its time fails, and a firing that has not come by a
 * second of counter time after its time is taken never to come.  Nor does
 * a check assume how soon the guest gets from one step to the next: a
 * setting to be replaced or disarmed is armed with interrupts masked up to
 * the replacement, so that even when its time passes first, its pending
 * entry finds the setting gone and requests no stop.
 *
 * The counter is moved forward to just below a carry of its low word before
 * each test that reads or arms across one, so a read that tears the two
 * words apart, or an alarm armed with one word only, shows.  It only ever
 * moves forward, so the clock never decreases.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "an547.h"
#include "smlmicro.h"
#include "test_an547.h"

enum {
	MS = SMLM_AN547_TICK_HZ / 1000,
	US_100 = SMLM_AN547_TICK_HZ / 10000,
	/* A firing this late is taken never to come. */
	NEVER_BOUND = SMLM_AN547_TICK_HZ,
};

static smlm_engine_t *engine;

static bool
poll_stop(void)
{
	return (smlm_run(engine, 0, SMLM_NEVER).reason == SMLM_RUN_STOP);
}

/* Interrupts masked: a firing stays pending until unmask(). */
static void
mask(void)
{
	__asm__ volatile ("cpsid i" : : : "memory");
}

/* Interrupts unmasked; a pending entry is taken before the return. */
static void
unmask(void)
{
	__asm__ volatile ("cpsie i" : : : "memory");
	__builtin_arm_isb(0xf);
}

/* The counter set to count; it reads at least that afterwards. */
static bool
set_counter(const char *name, uint64_t count)
{
	smlm_an547_counter_control->cntcr = 0;
	smlm_an547_counter_control->cntcv_lo = (uint32_t)count;
	smlm_an547_counter_control->cntcv_hi = (uint32_t)(count >> 32);
	smlm_an547_clock_start();
	if (smlm_an547_now() < count)
		return test_fail(name, "counter not set, low word",
		    (uint32_t)smlm_an547_now());
	return true;
}

/* The count a little below the k-th carry of the low word. */
static uint64_t
below_carry(uint64_t k, uint64_t ticks)
{
	return (k << 32) - ticks;
}

/*
 * Across sixteen carries of the low word every reading is at least the one
 * before it and less than 2^31 ticks after it: a torn read is 2^32 off.
 */
static bool
test_clock_reads_whole(void)
{
	const char *name = "clock_reads_whole";

	for (uint64_t k = 1; k <= 16; k++) {
		uint64_t prev, reading;

		if (!set_counter(name, below_carry(k, US_100)))
			return false;
		prev = smlm_an547_now();
		do {
			reading = smlm_an547_now();
			if (reading < prev)
				return test_fail(name, "reading decreased, carry",
				    (uint32_t)k);
			if (reading - prev >= (uint64_t)1 << 31)
				return test_fail(name, "reading jumped, carry",
				    (uint32_t)k);
			prev = reading;
		} while (reading < (k << 32) + US_100);
	}
	return true;
}

/*
 * A slice of short units, each armed (the file comment) and followed by a
 * poll, to end a millisecond after it starts and long enough to run for a
 * second: the alarm cuts it short.  Fails when the alarm never fires.
 */
static bool
test_alarm_cuts_slice_short(void)
{
	const char *name = "alarm_cuts_slice_short";
	uint64_t start, at;

	if (!set_counter(name, below_carry(17, MS / 2)))
		return false;
	start = smlm_an547_now();
	at = start + MS;
	for (;;) {
		uint64_t unit;

		smlm_an547_alarm(at);
		unit = smlm_an547_now();
		if (unit >= at + NEVER_BOUND) {
			smlm_an547_alarm(SMLM_NEVER);
			return test_fail(name,
			    "the alarm never fired; units ran to tick (low)",
			    (uint32_t)unit);
		}
		while (smlm_an547_now() < unit + US_100)
			;
		if (poll_stop())
			break;
	}
	smlm_an547_alarm(SMLM_NEVER);
	return true;
}

/* A poll that sees the stop sees a clock at or past the time armed. */
static bool
test_alarm_not_early(void)
{
	const char *name = "alarm_not_early";
	uint64_t at;

	if (!set_counter(name, below_carry(18, MS / 2)))
		return false;
	at = smlm_an547_now() + MS;
	for (;;) {
		bool stopped;
		uint64_t reading;

		smlm_an547_alarm(at);
		stopped = poll_stop();
		reading = smlm_an547_now();
		if (stopped && reading < at) {
			smlm_an547_alarm(SMLM_NEVER);
			return test_fail(name, "fired early, ticks before",
			    (uint32_t)(at - reading));
		}
		if (stopped)
			break;
		if (reading >= at + NEVER_BOUND)
			return test_fail(name, "never fired", 0);
	}
	smlm_an547_alarm(SMLM_NEVER);
	return true;
}

/*
 * An alarm armed for a time that has passed sets the stop flag before the
 * slice it limits starts: the slice's first poll sees it.
 */
static bool
test_alarm_passed_stops_first_poll(void)
{
	const char *name = "alarm_passed_stops_first_poll";
	bool stopped;

	smlm_an547_alarm(smlm_an547_now() - 1);
	stopped = poll_stop();
	smlm_an547_alarm(SMLM_NEVER);
	if (!stopped)
		return test_fail(name, "first poll found no stop", 0);
	return true;
}

/*
 * Arming replaces the time armed, and SMLM_NEVER disarms: neither the
 * replaced time nor a disarmed one stops a run.  Each setting that goes is
 * armed masked (the file comment), so its own time passing before the
 * guest replaces it is no firing.
 */
static bool
test_alarm_replaced_and_disarmed(void)
{
	const char *name = "alarm_replaced_and_disarmed";
	uint64_t at, reading;

	at = smlm_an547_now() + 3 * MS;
	mask();
	smlm_an547_alarm(at - 2 * MS);
	smlm_an547_alarm(at);
	unmask();
	do {
		reading = smlm_an547_now();
		if (reading >= at + NEVER_BOUND)
			return test_fail(name, "the replacement never fired", 0);
		smlm_an547_alarm(at);
	} while (!poll_stop());
	reading = smlm_an547_now();
	if (reading < at)
		return test_fail(name, "the replaced time fired, ticks before",
		    (uint32_t)(at - reading));

	at = smlm_an547_now() + MS;
	mask();
	smlm_an547_alarm(at);
	smlm_an547_alarm(SMLM_NEVER);
	unmask();
	while (smlm_an547_now() < at + 2 * MS)
		if (poll_stop())
			return test_fail(name, "a disarmed alarm fired", 0);
	return true;
}

/*
 * A setting that fires while its handler cannot run, and is then replaced
 * by a later time or disarmed, leaves its interrupt pending; the handler
 * that pending entry runs finds the setting gone and requests no stop.  A
 * stop the poll sees at or after the later time is that time's own firing,
 * not the replaced setting's.
 */
static bool
test_replaced_firing_requests_no_stop(void)
{
	const char *name = "replaced_firing_requests_no_stop";
	const uint64_t replacements[] = { 0, SMLM_NEVER };

	for (size_t i = 0; i < 2; i++) {
		uint64_t later = smlm_an547_now() + NEVER_BOUND;
		bool stopped;

		mask();
		smlm_an547_alarm(smlm_an547_now() - 1);
		while ((*smlm_an547_nvic_ispr &
		    (1u << SMLM_AN547_IRQ_ALARM)) == 0)
			;
		smlm_an547_alarm(replacements[i] == 0 ? later : SMLM_NEVER);
		unmask();
		stopped = poll_stop() && smlm_an547_now() < later;
		smlm_an547_alarm(SMLM_NEVER);
		if (stopped)
			return test_fail(name, "a replaced setting stopped, case",
			    (uint32_t)i);
	}
	return true;
}

/*
 * A firing that lands while no run is in progress costs the next run,
 * which returns at once with nothing spent, and no run after it.  Its
 * handler has run once the timer reads disabled.
 */
static bool
test_stale_firing_costs_one_run(void)
{
	const char *name = "stale_firing_costs_one_run";
	uint64_t at = smlm_an547_now() + MS;
	smlm_result_t result;

	smlm_an547_alarm(at);
	while ((smlm_an547_timer(0)->ctl & SMLM_AN547_TIMER_CTL_ENABLE) != 0)
		if (smlm_an547_now() >= at + NEVER_BOUND)
			return test_fail(name, "never fired", 0);
	result = smlm_run(engine, 1000, SMLM_NEVER);
	if (result.reason != SMLM_RUN_STOP)
		return test_fail(name, "first run's reason",
		    (uint32_t)result.reason);
	if (result.spent != 0)
		return test_fail(name, "first run spent", result.spent);
	result = smlm_run(engine, 1000, SMLM_NEVER);
	if (result.reason != SMLM_RUN_IDLE)
		return test_fail(name, "second run's reason",
		    (uint32_t)result.reason);
	return true;
}

/* The port holds one engine, because it has one alarm. */
static bool
test_one_engine(void)
{
	const char *name = "one_engine";
	const smlm_config_t config = { .apps = 1 };
	smlm_engine_t *second = NULL;
	smlm_err err;

	err = smlm_an547_init(&second, NULL, 0, &config);
	if (err != SMLM_ERR_PORT)
		return test_fail(name, "second engine's error", (uint32_t)err);
	if (second != NULL)
		return test_fail(name, "second engine stored", 0);
	return true;
}

int
smlm_an547_main(void)
{
	bool ok = true;

	engine = test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return SMLM_AN547_EXIT_FAIL;
	ok &= test_report("one_engine", test_one_engine());
	ok &= test_report("clock_reads_whole", test_clock_reads_whole());
	ok &= test_report("alarm_cuts_slice_short",
	    test_alarm_cuts_slice_short());
	ok &= test_report("alarm_not_early", test_alarm_not_early());
	ok &= test_report("alarm_passed_stops_first_poll",
	    test_alarm_passed_stops_first_poll());
	ok &= test_report("alarm_replaced_and_disarmed",
	    test_alarm_replaced_and_disarmed());
	ok &= test_report("replaced_firing_requests_no_stop",
	    test_replaced_firing_requests_no_stop());
	ok &= test_report("stale_firing_costs_one_run",
	    test_stale_firing_costs_one_run());
	smlm_an547_quiesce();
	return ok ? SMLM_AN547_EXIT_PASS : SMLM_AN547_EXIT_FAIL;
}
