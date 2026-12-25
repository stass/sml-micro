/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Zephyr port to the ports' shared tests (port_test.h): its functions
 * under the tests' names, one engine at a time in the range that Zephyr's
 * link reserves, and the source of the test firmware as their device.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "port_test.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "smlm_zephyr_run.h"
#include "test_source.h"

/* A tick that no test reaches, for an alarm that is only to be set. */
#define	DISTANT	((uint64_t)1 << 40)

/* Set by the source, cleared by the device's handler, in one context. */
static _Atomic bool fired;

static void
device_fires(void)
{
	atomic_store_explicit(&fired, true, memory_order_relaxed);
	smlm_port_test_device_irq();
}

bool
smlm_port_test_device_fired(void)
{
	return (atomic_exchange_explicit(&fired, false,
	    memory_order_relaxed));
}

void
smlm_port_test_device_at(uint64_t at)
{
	smlm_zephyr_source_at(at, false, device_fires);
}

void
smlm_port_test_device_off(void)
{
	smlm_zephyr_source_off();
}

uint64_t
smlm_port_test_now(void)
{
	return (smlm_zephyr_now());
}

void
smlm_port_test_doorbell_ring(void)
{
	smlm_zephyr_doorbell_ring();
}

void
smlm_port_test_doorbell_clear(void)
{
	smlm_zephyr_doorbell_clear();
}

void
smlm_port_test_idle_until(uint64_t wake)
{
	smlm_zephyr_idle_until(wake);
}

bool
smlm_port_test_post(uint32_t queue, const smlm_event_t *event)
{
	return (smlm_zephyr_post(queue, event));
}

void
smlm_port_test_quiesce(void)
{
	smlm_zephyr_quiesce();
}

/* The port has one source of its own, the alarm. */
bool
smlm_port_test_source_on(uint32_t number)
{
	if (number != 0)
		return (false);
	smlm_zephyr_alarm(DISTANT);
	return (true);
}

void
smlm_port_test_sources_off(void)
{
	smlm_zephyr_alarm(SMLM_NEVER);
}

bool
smlm_port_test_quiet(void)
{
	return (smlm_zephyr_quiet());
}

uint64_t
smlm_port_test_us_since(uint64_t tick)
{
	return (smlm_zephyr_us_since(tick));
}

void
smlm_port_test_awake_start(void)
{
}

uint32_t
smlm_port_test_awake(void)
{
	return (smlm_zephyr_awake());
}

/* No watchdog runs. */
void
smlm_port_test_pass(void)
{
}

void
smlm_port_test_say(const char *line)
{
	smlm_zephyr_run_say(line);
}

/* Splits the port's range between the two classes the configuration sizes. */
smlm_err
smlm_port_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	smlm_zephyr_range_t range = smlm_zephyr_arena();
	size_t fast = smlm_required(config, SMLM_MEMORY_FAST);
	smlm_arena_t arenas[] = {
		{ .base = range.base, .memory_class = SMLM_MEMORY_FAST },
		{ .memory_class = SMLM_MEMORY_NORMAL },
	};

	/* A class past the range's end has none of it, which init refuses. */
	if (fast > range.bytes)
		fast = range.bytes;
	arenas[0].bytes = fast;
	arenas[1].base = range.base + fast;
	arenas[1].bytes = range.bytes - fast;
	return (smlm_zephyr_init(out, arenas, 2, config));
}
