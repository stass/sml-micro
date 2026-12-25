/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * How long the engine thread's calls of the kernel can hold the radio's
 * interrupts back, against what the controller allows.
 *
 * A call is timed whole with interrupts masked around it, so that nothing else
 * is in its time: no stretch that it masks by itself is longer.  An idle that
 * waits is timed from its start to where the kernel puts the core to sleep,
 * and what it masks on the way lies between.  One that a handler of the radio's
 * interrupted has the handler in its time, and is left out.  Beside the radio
 * each call comes a millisecond behind the one before, so that the radio's own
 * code has been in the cache.
 *
 * The controller's interrupt takes its own time to where it must be done.  It
 * is measured with the engine thread asleep, so the way out of the sleep, which
 * is masked too, is in it.  A call and that time together must fit what the
 * controller allows.  At the end a program that computes and waits in turns
 * runs, and the interrupt must have come in time then too.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "port_test.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "test_program.h"
#include "test_radio.h"
#include "test_source.h"

#define	CYCLES(us)	((uint32_t)(us) * SMLM_ZEPHYR_TEST_CYCLES_PER_US)
/* An event of the radio's, from its preparation to its last handler. */
#define	NEAR_US		5000
#define	SOON		(smlm_zephyr_now() + smlm_zephyr_ticks_of(500))

alignas(8) static const uint8_t turns[] = {
#embed "busy_turns.img"
};

/* No test here has the device interrupt. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}

static void
read_clock(void)
{
	(void)smlm_zephyr_now();
}

static uint64_t alarm_time;

static void
set_alarm(void)
{
	smlm_zephyr_alarm(alarm_time);
}

static void
passed_alarm(void)
{
	smlm_zephyr_alarm(0);
}

static void
stop_alarm(void)
{
	smlm_zephyr_alarm(SMLM_NEVER);
}

static void
no_wait(void)
{
	smlm_zephyr_idle_until(0);
}

static void
rung_idle(void)
{
	smlm_zephyr_idle_until(alarm_time);
}

static const struct call {
	const char	*name;
	void		(*call)(void);
} calls[] = {
	{ "the clock", read_clock },
	{ "an alarm set", set_alarm },
	{ "an alarm replaced", set_alarm },
	{ "an alarm for a passed time", passed_alarm },
	{ "an alarm stopped", stop_alarm },
	{ "a ring", smlm_zephyr_doorbell_ring },
	{ "a second ring", smlm_zephyr_doorbell_ring },
	{ "an idle behind a ring", rung_idle },
	{ "an idle whose time has passed", no_wait },
	{ "a doorbell cleared", smlm_zephyr_doorbell_clear },
};
enum { CALLS = sizeof(calls) / sizeof(calls[0]) };

/* A sleep of the core stops its counter and turns it off. */
static void
wait_us(uint32_t us)
{
	smlm_zephyr_doorbell_clear();
	smlm_zephyr_idle_until(smlm_zephyr_now() + smlm_zephyr_ticks_of(us));
	smlm_zephyr_cycles_start();
}

/*
 * Says the longest of each call and of an idle that waits, and returns the
 * longest of all, or 0 when one took no time: the counter stood.
 */
static uint32_t
longest(uint32_t rounds)
{
	uint32_t most[CALLS] = { 0 }, idle = 0, all;
	bool counted = true;

	for (uint32_t round = 0; round < rounds; round++) {
		uint32_t sent;

		for (size_t i = 0; i < CALLS; i++) {
			uint32_t key, start, took;

			alarm_time = SOON + i;
			key = smlm_zephyr_mask();
			start = smlm_zephyr_cycles();
			calls[i].call();
			took = smlm_zephyr_cycles() - start;
			smlm_zephyr_unmask(key);
			if (took > most[i])
				most[i] = took;
			/* A ring must stay for the call behind it. */
			if (calls[i].call != smlm_zephyr_doorbell_ring)
				wait_us(1000);
		}
		/* The radio's handlers come close to its packets alone. */
		sent = smlm_zephyr_radio_sent();
		wait_us(NEAR_US);
		smlm_zephyr_doorbell_clear();
		all = smlm_zephyr_cycles();
		smlm_zephyr_idle_until(smlm_zephyr_now() +
		    smlm_zephyr_ticks_of(400));
		all = smlm_zephyr_asleep_at() - all;
		wait_us(NEAR_US);
		if (all > idle && sent == smlm_zephyr_radio_sent())
			idle = all;
	}
	all = idle;
	for (size_t i = 0; i < CALLS; i++) {
		smlm_port_test_value(calls[i].name, "cycles", most[i]);
		if (most[i] > all)
			all = most[i];
		counted = counted && most[i] != 0;
	}
	smlm_port_test_value("an idle that waits", "cycles", idle);
	return (counted && idle != 0 ? all : 0);
}

/* The interrupt's latest while the program runs, or 0 and a line. */
static uint32_t
latest_beside(uint32_t seconds)
{
	smlm_engine_t *engine = smlm_port_test_program("busy_turns", turns,
	    sizeof(turns));
	uint64_t end = smlm_zephyr_now() + (uint64_t)seconds *
	    smlm_zephyr_tick_hz;

	if (engine == NULL)
		return (0);
	(void)smlm_zephyr_radio_latest_us();
	while (smlm_zephyr_now() < end)
		(void)smlm_run(engine, 100000, SMLM_NEVER);
	smlm_port_test_quiesce();
	return (smlm_zephyr_radio_latest_us());
}

static bool
test_masked(void)
{
	const uint32_t allows = smlm_zephyr_radio_allows_us();
	uint32_t own, all, beside;

	wait_us(10000000);
	own = smlm_zephyr_radio_latest_us();
	all = longest(500);
	beside = latest_beside(30);
	smlm_port_test_value("the radio", "allows us", allows);
	smlm_port_test_value("the radio", "takes itself us", own);
	smlm_port_test_value("the radio", "beside a program us", beside);
	smlm_port_test_value("the longest call", "cycles", all);
	if (own == 0 || all == 0 || beside == 0)
		return (smlm_port_test_fail("masked", "nothing measured", 0));
	return ((beside < allows && CYCLES(own) + all < CYCLES(allows)) ||
	    smlm_port_test_fail("masked", "longer than the radio allows",
	    all));
}

bool
smlm_port_test_run(void)
{
	smlm_zephyr_cycles_start();
	return (smlm_port_test_report("without_the_radio", longest(200) != 0) &&
	    smlm_zephyr_on_air() &&
	    smlm_port_test_report("masked", test_masked()) &&
	    smlm_zephyr_stayed_on_air());
}
