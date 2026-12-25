/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Zephyr port's clock and alarm over an engine with nothing loaded, and
 * its quiet (port_test.h gives the frame).
 *
 * A poll is a run without fuel, which leaves the alarm as the test set it and
 * tells by its reason whether a stop had come.  Its return consumes one that
 * came behind the reason, so a test that polls for a time sets the alarm for it
 * before every poll, as the engine does before it hands out fuel.  An alarm
 * that has not come by BOUND after its time is taken never to come.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "port_test.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "test_source.h"

#define	BOUND	(100 * smlm_port_test_ms)

/* The time by which the kernel has run the handler of a time it was given. */
#define	LATE	smlm_zephyr_ticks_of(128 + SMLM_ZEPHYR_TEST_LATER_US)

static smlm_engine_t *engine;

/* No test here has the device interrupt. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}

static bool
poll_stop(void)
{
	return (smlm_run(engine, 0, SMLM_NEVER).reason == SMLM_RUN_STOP);
}

/* Disarms, and consumes a stop that came before. */
static void
disarm(void)
{
	smlm_zephyr_alarm(SMLM_NEVER);
	(void)poll_stop();
}

/*
 * Polls, the alarm set for at before each, until a stop or BOUND past at; seen
 * is the clock behind the last.
 */
static bool
wait_stop(uint64_t at, uint64_t *seen)
{
	for (;;) {
		bool stopped;

		smlm_zephyr_alarm(at);
		stopped = poll_stop();
		*seen = smlm_zephyr_now();
		if (stopped)
			return (true);
		if (*seen >= at + BOUND)
			return (false);
	}
}

/*
 * Whether the alarm, set for at and not again, has stopped the next poll by
 * LATE behind it.  Without a poll until then, no return consumes the stop.
 */
static bool
stops_by_itself(uint64_t at)
{
	while (smlm_zephyr_now() < at + LATE)
		;
	return (poll_stop());
}

/* For 200 ms an alarm fires every half millisecond, and no reading falls. */
static bool
test_readings_never_decrease(void)
{
	const char *name = "readings_never_decrease";
	uint64_t prev = smlm_zephyr_now(), end = prev + 200 * smlm_port_test_ms;
	uint64_t at = prev + smlm_port_test_ms / 2;
	uint32_t firings = 0;

	while (prev < end) {
		uint64_t reading;

		smlm_zephyr_alarm(at);
		if (poll_stop()) {
			firings++;
			at = smlm_zephyr_now() + smlm_port_test_ms / 2;
		}
		reading = smlm_zephyr_now();
		if (reading < prev)
			return (smlm_port_test_fail(name, "fell by",
			    (uint32_t)(prev - reading)));
		prev = reading;
	}
	disarm();
	return (firings >= 100 ||
	    smlm_port_test_fail(name, "too few firings", firings));
}

/*
 * A time that has passed, and the clock's own, each set over one still to
 * come, stop the very next poll, and leave none set.
 */
static bool
test_passed_time_stops(void)
{
	const char *name = "passed_time_stops";

	for (uint32_t before = 0; before < 3; before++) {
		uint64_t now = smlm_zephyr_now();

		smlm_zephyr_alarm(now + 1000 * smlm_port_test_ms);
		if (!smlm_zephyr_alarm_set())
			return (smlm_port_test_fail(name, "not set", before));
		if (poll_stop())
			return (smlm_port_test_fail(name, "stopped early",
			    before));
		smlm_zephyr_alarm(now - before);
		if (!poll_stop())
			return (smlm_port_test_fail(name, "no stop", before));
		if (smlm_zephyr_alarm_set())
			return (smlm_port_test_fail(name, "still set", before));
	}
	return (true);
}

/*
 * For each of the next times from one tick on, where a time passes as it is
 * set: an alarm set once stops by itself, and a poll that sees a stop sees a
 * clock at or past the time.
 */
static bool
test_not_early(void)
{
	const char *name = "not_early";
	uint32_t latest = 0;

	for (uint32_t ahead = 1; ahead <= 64; ahead++) {
		uint64_t at = smlm_zephyr_now() + ahead, seen;

		smlm_zephyr_alarm(at);
		if (!stops_by_itself(at))
			return (smlm_port_test_fail(name, "no expiry", ahead));
		at = smlm_zephyr_now() + ahead;
		if (!wait_stop(at, &seen))
			return (smlm_port_test_fail(name, "never fired",
			    ahead));
		if (seen < at)
			return (smlm_port_test_fail(name, "ticks early",
			    (uint32_t)(at - seen)));
		if (seen - at > latest)
			latest = (uint32_t)(seen - at);
	}
	smlm_port_test_value(name, "ticks late at most", latest);
	return (true);
}

/*
 * An alarm that came while interrupts were masked, its handler not yet run,
 * and was then replaced: no stop before the new time, and one at it.
 */
static bool
test_replaced(void)
{
	const char *name = "replaced";
	uint32_t key = smlm_zephyr_mask();
	/* Long enough that the call below still finds it to come. */
	uint64_t at = smlm_zephyr_now() + smlm_zephyr_ticks_of(32);
	bool stopped;

	smlm_zephyr_alarm(at);
	while (smlm_zephyr_now() < at + smlm_zephyr_ticks_of(64))
		;
	at = smlm_zephyr_now() + 5 * smlm_port_test_ms;
	smlm_zephyr_alarm(at);
	smlm_zephyr_unmask(key);
	stopped = poll_stop();
	if (stopped && smlm_zephyr_now() < at)
		return (smlm_port_test_fail(name, "the replaced time stopped",
		    0));
	return (stops_by_itself(at) ||
	    smlm_port_test_fail(name, "the new time never fired", 0));
}

/* No time past the clock's range comes, nor one the kernel cannot hold. */
static bool
test_never_fires(void)
{
	static const uint64_t times[] = { SMLM_NEVER, SMLM_NEVER - 1,
	    (uint64_t)INT64_MAX + 1, INT64_MAX, (uint64_t)1 << 62,
	    ((uint64_t)1 << 62) - 1, (uint64_t)1 << 32 };

	for (size_t i = 0; i < sizeof(times) / sizeof(times[0]); i++) {
		uint64_t end = smlm_zephyr_now() + 10 * smlm_port_test_ms;

		smlm_zephyr_alarm(times[i]);
		while (smlm_zephyr_now() < end)
			if (poll_stop())
				return (smlm_port_test_fail("never_fires",
				    "fired, number", (uint32_t)i));
	}
	disarm();
	return (true);
}

/* A stop between runs costs the next run, which spends nothing, and no more. */
static bool
test_stale_firing_costs_one_run(void)
{
	const char *name = "stale_firing_costs_one_run";
	uint64_t at = smlm_zephyr_now() + smlm_port_test_ms;
	smlm_result_t result;

	smlm_zephyr_alarm(at);
	while (smlm_zephyr_now() < at + smlm_port_test_ms)
		;
	result = smlm_run(engine, 1000, SMLM_NEVER);
	if (result.reason != SMLM_RUN_STOP || result.spent != 0)
		return (smlm_port_test_fail(name, "first run's reason",
		    result.reason));
	result = smlm_run(engine, 1000, SMLM_NEVER);
	return (result.reason == SMLM_RUN_IDLE ||
	    smlm_port_test_fail(name, "second run's reason", result.reason));
}

/*
 * While an engine is served the port is not quiet and takes no other.  Quiet,
 * its alarm is stopped, an expiry that waited behind the mask reaches no
 * engine, and a second engine starts with no stop left to it.
 */
static bool
test_second_engine(void)
{
	const char *name = "second_engine";
	const smlm_config_t config = { .apps = 1 };
	smlm_engine_t *second = NULL;
	uint32_t key;
	uint64_t at;

	if (smlm_zephyr_quiet())
		return (smlm_port_test_fail(name, "quiet while served", 0));
	if (smlm_port_test_init(&second, &config) != SMLM_ERR_PORT ||
	    second != NULL)
		return (smlm_port_test_fail(name, "a second taken", 0));

	key = smlm_zephyr_mask();
	at = smlm_zephyr_now() + 1;
	smlm_zephyr_alarm(at);
	while (smlm_zephyr_now() < at + smlm_zephyr_ticks_of(64))
		;
	smlm_zephyr_quiesce();
	smlm_zephyr_unmask(key);
	if (!smlm_zephyr_quiet())
		return (smlm_port_test_fail(name, "not quiet", 0));
	engine = smlm_port_test_engine(&config);
	if (engine == NULL)
		return (false);
	if (poll_stop())
		return (smlm_port_test_fail(name, "a stop of the first", 0));
	smlm_zephyr_alarm(smlm_zephyr_now());
	if (!poll_stop())
		return (smlm_port_test_fail(name, "no stop of its own", 0));
	smlm_zephyr_quiesce();
	return (true);
}

bool
smlm_port_test_run(void)
{
	bool ok = true;

	engine = smlm_port_test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return (false);
	ok &= smlm_port_test_report("readings_never_decrease",
	    test_readings_never_decrease());
	ok &= smlm_port_test_report("passed_time_stops",
	    test_passed_time_stops());
	ok &= smlm_port_test_report("not_early", test_not_early());
	ok &= smlm_port_test_report("replaced", test_replaced());
	ok &= smlm_port_test_report("never_fires", test_never_fires());
	ok &= smlm_port_test_report("stale_firing_costs_one_run",
	    test_stale_firing_costs_one_run());
	ok &= smlm_port_test_report("second_engine", test_second_engine());
	return (ok);
}
