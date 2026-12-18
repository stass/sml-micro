/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Posting from an interrupt handler on the AN547 (design section 14, "The
 * queues" and "Quiescence") under QEMU.  System timer 2 plays a device:
 * each time it fires, its handler posts one record to queue 0 through
 * smlm_an547_post() and counts the posts refused.
 *
 * No source serves a queue yet (tracker event_record_stopgap), so the test
 * reads the engine's ring (runtime/src/ring.h) to see what an observation
 * admitted, as the runtime's host tests do.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "an547.h"
#include "engine.h"
#include "ring.h"
#include "smlmicro.h"
#include "test_an547.h"

enum {
	MS = SMLM_AN547_TICK_HZ / 1000,
	RECORDS = 4,
	KIND = 0x5e,
};

static smlm_engine_t *engine;

/*
 * The handler's entries and its refused posts.  Only the handler writes
 * them, and it is not reentered, so a load and a store suffice.
 */
static _Atomic uint32_t fired;
static _Atomic uint32_t refused;

void
smlm_an547_device_irq(void)
{
	uint32_t n = atomic_load_explicit(&fired, memory_order_relaxed);
	const smlm_event_t event = { .kind = KIND, .value = n };

	smlm_an547_timer(2)->ctl = 0;
	__builtin_arm_dsb(0xf);
	atomic_store_explicit(&fired, n + 1, memory_order_relaxed);
	if (!smlm_an547_post(0, &event))
		atomic_store_explicit(&refused,
		    atomic_load_explicit(&refused, memory_order_relaxed) + 1,
		    memory_order_relaxed);
}

/* The device fires once, now, and its handler has run on return. */
static void
device_fire(void)
{
	smlm_an547_timer_t *timer = smlm_an547_timer(2);
	uint32_t before = atomic_load_explicit(&fired, memory_order_relaxed);

	timer->cval_lo = 0;
	timer->cval_hi = 0;
	timer->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
	*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_DEVICE;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	while (atomic_load_explicit(&fired, memory_order_relaxed) == before)
		;
}

/* The device's line disabled at the NVIC, as before an engine. */
static void
device_line_off(void)
{
	*smlm_an547_nvic_icer = 1u << SMLM_AN547_IRQ_DEVICE;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	*smlm_an547_nvic_icpr = 1u << SMLM_AN547_IRQ_DEVICE;
}

static smlm_ring_t *
ring(void)
{
	return smlm_engine_ring(engine, 0);
}

/* Before an engine, a post from the handler or the thread posts nothing. */
static bool
test_post_before_init(void)
{
	const char *name = "post_before_init";
	const smlm_event_t event = { .kind = KIND };
	uint32_t before = atomic_load_explicit(&refused, memory_order_relaxed);

	device_fire();
	device_line_off();
	if (atomic_load_explicit(&refused, memory_order_relaxed) != before + 1)
		return test_fail(name, "handler's post not refused", 0);
	if (smlm_an547_post(0, &event))
		return test_fail(name, "thread's post accepted", 0);
	return true;
}

/*
 * A source enabled before the engine is outside the contract (design
 * section 14, "Quiescence"): the port refuses to initialize over one,
 * enabled at the NVIC or at the device, and stores no engine.
 */
static bool
test_init_refuses_enabled_source(void)
{
	const char *name = "init_refuses_enabled_source";
	const smlm_config_t config = { .apps = 1 };
	smlm_an547_timer_t *timer = smlm_an547_timer(2);
	smlm_engine_t *e = NULL;
	smlm_err err;

	*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_DEVICE;
	err = smlm_an547_init(&e, NULL, 0, &config);
	device_line_off();
	if (err != SMLM_ERR_PORT || e != NULL)
		return test_fail(name, "line enabled: error", (uint32_t)err);
	timer->cval_lo = 0xffffffffu;
	timer->cval_hi = 0xffffffffu;
	timer->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
	err = smlm_an547_init(&e, NULL, 0, &config);
	timer->ctl = 0;
	if (err != SMLM_ERR_PORT || e != NULL)
		return test_fail(name, "device enabled: error", (uint32_t)err);
	return true;
}

/*
 * A record the handler posts is published at once but admitted only at the
 * engine's next observation, the entry of the next run.
 */
static bool
test_admitted_at_next_observation(void)
{
	const char *name = "admitted_at_next_observation";
	uint32_t before = atomic_load_explicit(&refused, memory_order_relaxed);
	uint32_t value = atomic_load_explicit(&fired, memory_order_relaxed);
	smlm_event_t out;
	smlm_result_t result;

	device_fire();
	if (atomic_load_explicit(&refused, memory_order_relaxed) != before)
		return test_fail(name, "post refused", 0);
	if (smlm_ring_take(ring(), RECORDS, &out))
		return test_fail(name, "taken before an observation", 0);
	result = smlm_run(engine, 1000, smlm_an547_now() + MS);
	if (result.reason != SMLM_RUN_IDLE)
		return test_fail(name, "run's reason", (uint32_t)result.reason);
	if (!smlm_ring_take(ring(), RECORDS, &out))
		return test_fail(name, "not admitted by the run", 0);
	if (out.kind != KIND || out.value != value)
		return test_fail(name, "record's value", out.value);
	if (smlm_ring_take(ring(), RECORDS, &out))
		return test_fail(name, "a second record", out.value);
	return true;
}

/*
 * A full ring refuses the handler's post and counts the loss; the records
 * before it stay, in order.
 */
static bool
test_full_ring_counts_loss(void)
{
	const char *name = "full_ring_counts_loss";
	uint32_t before = atomic_load_explicit(&refused, memory_order_relaxed);
	uint32_t first = atomic_load_explicit(&fired, memory_order_relaxed);
	smlm_event_t out;

	for (uint32_t i = 0; i <= RECORDS; i++)
		device_fire();
	if (atomic_load_explicit(&refused, memory_order_relaxed) != before + 1)
		return test_fail(name, "refused posts",
		    atomic_load_explicit(&refused, memory_order_relaxed) -
		    before);
	if (smlm_ring_lost(ring()) != 1)
		return test_fail(name, "losses", smlm_ring_lost(ring()));
	(void)smlm_run(engine, 1000, smlm_an547_now() + MS);
	for (uint32_t i = 0; i < RECORDS; i++)
		if (!smlm_ring_take(ring(), RECORDS, &out) ||
		    out.value != first + i)
			return test_fail(name, "record", i);
	if (smlm_ring_take(ring(), RECORDS, &out))
		return test_fail(name, "the lost record taken", out.value);
	return true;
}

/*
 * After smlm_an547_quiesce() the device is disabled at its source and its
 * line, and a post finds no engine.
 */
static bool
test_quiesce_forgets_engine(void)
{
	const char *name = "quiesce_forgets_engine";
	const smlm_event_t event = { .kind = KIND };

	uint32_t last = *smlm_an547_ictr & SMLM_AN547_ICTR_INTLINESNUM;

	/* The last line the core implements, enabled; nothing drives it. */
	smlm_an547_nvic_iser[last] = 1u << 31;
	*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_DEVICE;
	smlm_an547_timer(2)->cval_lo = 0xffffffffu;
	smlm_an547_timer(2)->cval_hi = 0xffffffffu;
	smlm_an547_timer(2)->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
	smlm_an547_quiesce();
	if (smlm_an547_timer(2)->ctl != 0)
		return test_fail(name, "device's control",
		    smlm_an547_timer(2)->ctl);
	for (uint32_t w = 0; w <= last; w++)
		if (smlm_an547_nvic_iser[w] != 0 || smlm_an547_nvic_ispr[w] != 0)
			return test_fail(name, "lines enabled or pending in word",
			    w);
	if (smlm_an547_post(0, &event))
		return test_fail(name, "post accepted", 0);
	return true;
}

int
smlm_an547_main(void)
{
	const smlm_config_t config = { .apps = 1, .queues = 1,
	    .queue_records = RECORDS };
	bool ok = true;

	ok &= test_report("post_before_init", test_post_before_init());
	ok &= test_report("init_refuses_enabled_source",
	    test_init_refuses_enabled_source());
	engine = test_engine(&config);
	if (engine == NULL)
		return SMLM_AN547_EXIT_FAIL;
	ok &= test_report("admitted_at_next_observation",
	    test_admitted_at_next_observation());
	ok &= test_report("full_ring_counts_loss",
	    test_full_ring_counts_loss());
	ok &= test_report("quiesce_forgets_engine",
	    test_quiesce_forgets_engine());
	return ok ? SMLM_AN547_EXIT_PASS : SMLM_AN547_EXIT_FAIL;
}
