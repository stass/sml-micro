/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Zephyr port to the firmware's code that is compiled with the runtime:
 * its one engine, and what gives that engine work.  smlm_zephyr.h has the
 * doorbell and the idle.
 */

#ifndef SMLM_ZEPHYR_PORT_H
#define	SMLM_ZEPHYR_PORT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlmicro.h"

/*
 * On the engine thread: smlm_init on the kernel's clock and alarm.  The port
 * serves one engine, and answers SMLM_ERR_PORT unless it is quiet.
 */
smlm_err	smlm_zephyr_init(smlm_engine_t **out,
		    const smlm_arena_t arenas[], size_t count,
		    const smlm_config_t *cfg);

/* The same on a port of the caller's, in logical time: no alarm. */
smlm_err	smlm_zephyr_init_scripted(smlm_engine_t **out,
		    const smlm_arena_t arenas[], size_t count,
		    const smlm_config_t *cfg, const smlm_port_t *port);

/*
 * From a handler or any thread, and it never waits: posts one record to a
 * queue of the engine and rings the doorbell.  False when no engine is served
 * or its queue is full, which the engine counts.  Two posts to one queue must
 * not overlap, or a record is lost and none counts it: give each context that
 * posts a queue of its own.
 */
bool	smlm_zephyr_post(uint32_t queue, const smlm_event_t *event);

/*
 * On the engine thread: the port's share of making the arenas quiet.  The
 * alarm is stopped and the engine forgotten, after which no post reaches it.
 * No other context is then inside the port: on the one core each runs above
 * the engine thread and leaves the port without waiting.  The clock counts on
 * and the idle still waits.  quiet tells whether the port is so.
 */
void	smlm_zephyr_quiesce(void);
bool	smlm_zephyr_quiet(void);

#endif /* SMLM_ZEPHYR_PORT_H */
