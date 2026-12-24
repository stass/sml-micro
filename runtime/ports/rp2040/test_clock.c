/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040 port's time over an engine with nothing loaded, as a test of
 * port_test.h: a passed time stops the first poll, no stop comes before the
 * time armed, a time whose low half matches laps before it stops nothing,
 * a time replaced after it fired stops nothing before the new one; and a
 * host loop that has nothing to do for longer than the watchdog's period,
 * on a bus where nothing moves, goes on.  Built with SMLM_RP2040_EXCHANGE, the
 * test is of the shared words' exchange instead: a stop requested inside it is
 * not lost.
 *
 * Polls consume the stop, so the test arms the alarm as smlm_run does,
 * before it polls.
 */

#include <stdint.h>

#include "hardware/structs/nvic.h"
#include "hardware/structs/timer.h"
#include "hardware/sync.h"

#include "port_test.h"
#include "rp2040.h"
#include "timer.h"

#define MS		(SMLM_RP2040_TICK_HZ / 1000u)
/* A stop that has not come by then is taken never to come. */
#define NEVER_BOUND	(20u * MS)
/* Longer than two of the watchdog's periods. */
#define LONG_IDLE	(20u * SMLM_RP2040_TICK_HZ)

static smlm_engine_t *engine;

static bool
poll_stop(void)
{
	return (smlm_run(engine, 0, SMLM_NEVER).reason == SMLM_RUN_STOP);
}

#ifndef SMLM_RP2040_EXCHANGE
/* Polls until a stop, or until the bound; seen is the clock after it. */
static bool
wait_stop(uint64_t bound, uint64_t *seen)
{
	bool stopped;

	do {
		stopped = poll_stop();
		*seen = smlm_rp2040_now_us();
	} while (!stopped && *seen < bound);
	return (stopped);
}

/* Arms at and wants a stop at it or after. */
static bool
stops_at(const char *name, uint64_t at)
{
	uint64_t seen;

	smlm_rp2040_alarm(at);
	if (!wait_stop(smlm_rp2040_now_us() + NEVER_BOUND, &seen))
		return (smlm_port_test_fail(name, "no stop", 0));
	return (seen >= at || smlm_port_test_fail(name, "early by",
	    (uint32_t)(at - seen)));
}

/*
 * The smlm_run that polls arms the alarm of its own wait, which is never, so
 * the time is armed for each poll where a stop is wanted later.
 */
static bool
stops_later(const char *name, uint64_t at)
{
	uint64_t bound = at + NEVER_BOUND, seen;

	do {
		smlm_rp2040_alarm(at);
		if (poll_stop()) {
			seen = smlm_rp2040_now_us();
			return (seen >= at || smlm_port_test_fail(name,
			    "early by", (uint32_t)(at - seen)));
		}
	} while (smlm_rp2040_now_us() < bound);
	return (smlm_port_test_fail(name, "no stop", 0));
}

/*
 * No stop comes of a time whose low half matches a lap before it, and the
 * alarm is armed again after that match.
 */
static bool
test_lap_ahead(void)
{
	static const char name[] = "lap_ahead";
	uint64_t now = smlm_rp2040_now_us(), seen = now;

	smlm_rp2040_alarm((UINT64_C(1) << 32) + now + 2 * MS);
	while (seen < now + NEVER_BOUND)
		seen = smlm_rp2040_now_us();
	if ((timer_hw->armed & 1u << SMLM_RP2040_ALARM_ENGINE) == 0)
		return (smlm_port_test_fail(name, "not armed again", 0));
	return (!poll_stop() || smlm_port_test_fail(name, "stopped", 0));
}

/* A time that fired while masked, replaced by a later one. */
static bool
test_replaced(void)
{
	uint32_t mask = save_and_disable_interrupts();
	uint64_t later = smlm_rp2040_now_us() + 5 * MS;

	smlm_rp2040_alarm(later - 6 * MS);
	smlm_rp2040_alarm(later);
	restore_interrupts(mask);
	return (stops_later("replaced", later));
}

static bool
test_long_idle(void)
{
	uint64_t until = smlm_rp2040_now_us() + LONG_IDLE;

	smlm_rp2040_doorbell_clear();
	while (smlm_rp2040_now_us() < until)
		smlm_rp2040_idle_until(SMLM_NEVER);
	return (true);
}

#endif

/* The device's interrupt requests a stop. */
void
smlm_port_test_device_irq(void)
{
	if (smlm_port_test_device_fired())
		smlm_request_stop(engine);
}

#ifdef SMLM_RP2040_EXCHANGE
/* Set to have the device interrupt inside the next exchange. */
static bool interrupt_exchange;

void
smlm_rp2040_in_exchange(void)
{
	if (!interrupt_exchange)
		return;
	interrupt_exchange = false;
	smlm_port_test_device_at(smlm_rp2040_now_us());
}

/*
 * A stop requested between the load and the store of the exchange that ends
 * a run is seen by the next run.
 */
static bool
test_exchange_keeps_request(void)
{
	static const char name[] = "exchange_keeps_request";
	bool stopped;

	interrupt_exchange = true;
	(void)poll_stop();
	stopped = poll_stop();
	smlm_port_test_device_off();
	if (interrupt_exchange)
		return (smlm_port_test_fail(name, "no exchange", 0));
	return (stopped || smlm_port_test_fail(name, "stop lost", 0));
}
#endif

bool
smlm_port_test_run(void)
{
	bool ok = true;

	engine = smlm_port_test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return (false);
#ifdef SMLM_RP2040_EXCHANGE
	ok &= smlm_port_test_report("exchange_keeps_request",
	    test_exchange_keeps_request());
#else
	ok &= smlm_port_test_report("passed_time", stops_at("passed_time",
	    smlm_rp2040_now_us() - 1));
	ok &= smlm_port_test_report("not_early", stops_later("not_early",
	    smlm_rp2040_now_us() + 2 * MS));
	ok &= smlm_port_test_report("lap_ahead", test_lap_ahead());
	ok &= smlm_port_test_report("replaced", test_replaced());
	ok &= smlm_port_test_report("long_idle", test_long_idle());
#endif
	smlm_port_test_quiesce();
	return (ok);
}
