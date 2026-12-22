/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Posting from an interrupt handler through a port: each time the device
 * interrupts, its handler posts one record to queue 0 and counts the posts
 * refused.
 *
 * No source serves a queue yet, so the test reads the engine's ring to see
 * what an observation admitted, as the runtime's host tests do.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "engine.h"
#include "port_test.h"
#include "ring.h"

enum {
	RECORDS = 4,
	KIND = 0x5e,
};

static smlm_engine_t *engine;

/* The handler's entries and its refused posts; only it writes them. */
static _Atomic uint32_t entries;
static _Atomic uint32_t refusals;

static uint32_t
fired(void)
{
	return (atomic_load_explicit(&entries, memory_order_relaxed));
}

static uint32_t
refused(void)
{
	return (atomic_load_explicit(&refusals, memory_order_relaxed));
}

void
smlm_port_test_device_irq(void)
{
	const smlm_event_t event = { .kind = KIND, .value = fired() };

	if (!smlm_port_test_device_fired())
		return;
	if (!smlm_port_test_post(0, &event))
		atomic_store_explicit(&refusals, refused() + 1,
		    memory_order_relaxed);
	atomic_store_explicit(&entries, event.value + 1, memory_order_relaxed);
}

/* The device interrupts once, now, and its handler has run on return. */
static void
device_fire(void)
{
	uint32_t before = fired();

	smlm_port_test_device_at(0);
	while (fired() == before)
		;
}

static smlm_ring_t *
ring(void)
{
	return (smlm_engine_ring(engine, 0));
}

static uint32_t
run_slice(void)
{
	return (smlm_run(engine, 1000,
	    smlm_port_test_now() + smlm_port_test_ms).reason);
}

/* Before an engine, a post from the handler or the thread posts nothing. */
static bool
test_post_before_init(void)
{
	const char *name = "post_before_init";
	const smlm_event_t event = { .kind = KIND };
	uint32_t before = refused();

	device_fire();
	smlm_port_test_device_off();
	if (refused() != before + 1)
		return (smlm_port_test_fail(name, "handler's posts refused",
		    refused() - before));
	if (smlm_port_test_post(0, &event))
		return (smlm_port_test_fail(name, "thread's post accepted", 0));
	return (true);
}

/*
 * A source enabled before the engine is outside the contract: the port
 * refuses to initialize over each one it knows, and stores no engine.
 */
static bool
test_init_refuses_enabled_source(void)
{
	const char *name = "init_refuses_enabled_source";
	const smlm_config_t config = { .apps = 1 };
	uint32_t number = 0;

	for (; smlm_port_test_source_on(number); number++) {
		smlm_engine_t *e = NULL;
		smlm_err err = smlm_port_test_init(&e, &config);

		smlm_port_test_sources_off();
		if (err != SMLM_ERR_PORT || e != NULL)
			return (smlm_port_test_fail(name, "not refused, source",
			    number));
	}
	if (number == 0)
		return (smlm_port_test_fail(name, "sources", 0));
	return (true);
}

/*
 * A record the handler posts is published at once but admitted only at the
 * engine's next observation, the entry of the next run.
 */
static bool
test_admitted_at_next_observation(void)
{
	const char *name = "admitted_at_next_observation";
	uint32_t before = refused(), value = fired();
	uint32_t reason;
	smlm_event_t out;

	device_fire();
	if (refused() != before)
		return (smlm_port_test_fail(name, "post refused", 0));
	if (smlm_ring_take(ring(), RECORDS, &out))
		return (smlm_port_test_fail(name, "taken before an observation",
		    0));
	reason = run_slice();
	if (reason != SMLM_RUN_IDLE)
		return (smlm_port_test_fail(name, "run's reason",
		    reason));
	if (!smlm_ring_take(ring(), RECORDS, &out))
		return (smlm_port_test_fail(name, "not admitted by the run",
		    0));
	if (out.kind != KIND || out.value != value)
		return (smlm_port_test_fail(name, "record's value", out.value));
	if (smlm_ring_take(ring(), RECORDS, &out))
		return (smlm_port_test_fail(name, "a second record",
		    out.value));
	return (true);
}

/*
 * A full ring refuses the handler's post and counts the loss; the records
 * before it stay, in order.
 */
static bool
test_full_ring_counts_loss(void)
{
	const char *name = "full_ring_counts_loss";
	uint32_t before = refused(), first = fired();
	smlm_event_t out;

	for (uint32_t i = 0; i <= RECORDS; i++)
		device_fire();
	if (refused() != before + 1)
		return (smlm_port_test_fail(name, "refused posts",
		    refused() - before));
	if (smlm_ring_lost(ring()) != 1)
		return (smlm_port_test_fail(name, "losses",
		    smlm_ring_lost(ring())));
	(void)run_slice();
	for (uint32_t i = 0; i < RECORDS; i++)
		if (!smlm_ring_take(ring(), RECORDS, &out) ||
		    out.value != first + i)
			return (smlm_port_test_fail(name, "record", i));
	if (smlm_ring_take(ring(), RECORDS, &out))
		return (smlm_port_test_fail(name, "the lost record taken",
		    out.value));
	return (true);
}

/*
 * After quiesce every source is off, and a post finds no engine; the clock
 * still counts and wakes an idle, and the port takes another engine.
 */
static bool
test_quiesce_forgets_engine(void)
{
	const char *name = "quiesce_forgets_engine";
	const smlm_event_t event = { .kind = KIND };
	uint64_t wake;

	for (uint32_t number = 0; smlm_port_test_source_on(number); number++)
		;
	smlm_port_test_quiesce();
	if (!smlm_port_test_quiet())
		return (smlm_port_test_fail(name, "not quiet", 0));
	if (smlm_port_test_post(0, &event))
		return (smlm_port_test_fail(name, "post accepted", 0));
	wake = smlm_port_test_now() + smlm_port_test_ms;
	smlm_port_test_doorbell_clear();
	while (smlm_port_test_now() < wake)
		smlm_port_test_idle_until(wake);
	engine = smlm_port_test_engine(&(const smlm_config_t){ .apps = 1 });
	smlm_port_test_quiesce();
	return (engine != NULL);
}

bool
smlm_port_test_run(void)
{
	const smlm_config_t config = { .apps = 1, .queues = 1,
	    .queue_records = RECORDS };
	bool ok = true;

	ok &= smlm_port_test_report("post_before_init",
	    test_post_before_init());
	ok &= smlm_port_test_report("init_refuses_enabled_source",
	    test_init_refuses_enabled_source());
	engine = smlm_port_test_engine(&config);
	if (engine == NULL)
		return (false);
	ok &= smlm_port_test_report("admitted_at_next_observation",
	    test_admitted_at_next_observation());
	ok &= smlm_port_test_report("full_ring_counts_loss",
	    test_full_ring_counts_loss());
	ok &= smlm_port_test_report("quiesce_forgets_engine",
	    test_quiesce_forgets_engine());
	return (ok);
}
