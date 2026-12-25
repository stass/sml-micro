/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The port's one engine, and the ways that reach it from other contexts: the
 * alarm's expiry, in the kernel's clock interrupt, and a post, from a handler
 * or a thread.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"

/* Stored on the engine thread, loaded in any context; NULL when quiet. */
static _Atomic(smlm_engine_t *) served;

static uint64_t
port_now(void *ctx)
{
	(void)ctx;
	return (smlm_zephyr_now());
}

static void
port_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	smlm_zephyr_alarm(at);
}

void
smlm_zephyr_alarm_fired(void)
{
	smlm_engine_t *engine = atomic_load_explicit(&served,
	    memory_order_acquire);

	if (engine != NULL)
		smlm_request_stop(engine);
}

bool
smlm_zephyr_post(uint32_t queue, const smlm_event_t *event)
{
	smlm_engine_t *engine = atomic_load_explicit(&served,
	    memory_order_acquire);

	if (engine == NULL || !smlm_post_isr(engine, queue, event))
		return (false);
	smlm_zephyr_doorbell_ring();
	return (true);
}

smlm_err
smlm_zephyr_init_scripted(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	smlm_engine_t *engine;
	smlm_err err;

	if (!smlm_zephyr_quiet())
		return (SMLM_ERR_PORT);
	err = smlm_init(&engine, arenas, count, cfg, port);
	if (err != SMLM_OK)
		return (err);
	atomic_store_explicit(&served, engine, memory_order_release);
	*out = engine;
	return (SMLM_OK);
}

smlm_err
smlm_zephyr_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg)
{
	const smlm_port_t port = {
		.now = port_now,
		.alarm = port_alarm,
		.tick_hz = smlm_zephyr_tick_hz,
	};

	return (smlm_zephyr_init_scripted(out, arenas, count, cfg, &port));
}

void
smlm_zephyr_quiesce(void)
{
	smlm_zephyr_alarm(SMLM_NEVER);
	atomic_store_explicit(&served, NULL, memory_order_release);
}

bool
smlm_zephyr_quiet(void)
{
	return (atomic_load_explicit(&served, memory_order_relaxed) == NULL &&
	    !smlm_zephyr_alarm_set());
}
