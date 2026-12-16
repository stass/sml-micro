/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The C interface between an SMLMicro engine and the firmware that hosts it.
 *
 * The host owns the RAM of the arenas and the bytes of every image for the
 * engine's lifetime; the runtime never allocates memory of its own.  Only
 * smlm_post_isr() and smlm_request_stop() may be called from an interrupt
 * handler; every other function that operates on an engine is called from
 * the one thread that owns it.
 *
 * A type whose contents a design gate has not settled yet is declared
 * incomplete, and its comment names that gate.
 */

#ifndef SMLMICRO_H
#define SMLMICRO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The outcome of a call that can fail. */
typedef enum smlm_err {
	SMLM_OK = 0,
	/* The call belongs to the interface; this build does not offer it. */
	SMLM_ERR_UNSUPPORTED,
} smlm_err;

/*
 * The kind of RAM an arena is.  FAST holds process blocks that should sit in
 * tightly coupled memory, NORMAL the other process blocks and the engine's
 * tables, DMA the pool blocks and transfer records that devices reach.
 * Numbering starts at 1 so that a zeroed arena descriptor names no class.
 */
typedef enum smlm_memory_class {
	SMLM_MEMORY_FAST = 1,
	SMLM_MEMORY_NORMAL,
	SMLM_MEMORY_DMA,
} smlm_memory_class;

typedef struct smlm_arena smlm_arena_t;

/*
 * A block of RAM the host lends the engine, one per memory class.  Alignment
 * and placement are settled by gate G2.
 */
struct smlm_arena {
	void			*base;
	size_t			 bytes;
	smlm_memory_class	 memory_class;
};

/* An engine; it lives in the arenas, and the host holds only a pointer. */
typedef struct smlm_engine smlm_engine_t;

/* What the host configures: settled by gate G2. */
typedef struct smlm_config smlm_config_t;

/* The clock, idle primitive, doorbell and drivers of a host: gate G2. */
typedef struct smlm_port smlm_port_t;

/* The queue an interrupt handler posts events to: gate G2. */
typedef struct smlm_port_queue smlm_port_queue_t;

/* A fixed-size event record posted from an interrupt handler: gate G8b. */
typedef struct smlm_event smlm_event_t;

/* An app's image as the loader receives it: gate G8a. */
typedef struct smlm_image smlm_image_t;

/* The imports and limits the host grants an app: gate G8a. */
typedef struct smlm_policy smlm_policy_t;

/* The identity of a loaded app: gate G8a. */
typedef struct smlm_app_id smlm_app_id;

/*
 * Why smlm_run() returned, the fuel it spent, the fuel the next step needs
 * when the grant was too small, the next mandatory wake time, whether work is
 * pending and the sleep information: gates G1 and G2.
 */
typedef struct smlm_result smlm_result_t;

/* What the engine reports to the host's watchdog policy: gates G8b and G6. */
typedef struct smlm_health_report smlm_health_report_t;

/*
 * Bytes the arena of class cls must hold for configuration cfg, or SIZE_MAX
 * when that size overflows.
 */
size_t		smlm_required(const smlm_config_t *cfg, smlm_memory_class cls);

/*
 * Initializes an engine in the given arenas and stores it in *out.  Nothing
 * from an earlier engine may still write to the arenas.
 */
smlm_err	smlm_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port);

/* Checks an image without an engine, using only the scratch memory given. */
smlm_err	smlm_verify(const void *image, size_t bytes, void *scratch,
    size_t scratch_bytes);

/*
 * Validates an app's image against policy and reserves everything it needs;
 * starts nothing.
 */
smlm_err	smlm_load(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, smlm_app_id *out);

/* Activates the loaded apps; no process runs before this call. */
smlm_err	smlm_start(smlm_engine_t *e);

/*
 * Runs the engine on at most fuel units of the host's grant, until the
 * deadline on the port's clock or a stop request.
 */
smlm_result_t	smlm_run(smlm_engine_t *e, uint32_t fuel, uint64_t deadline);

/*
 * Asks smlm_run() to return at its next stop poll.  The request stays set
 * until the host thread clears it before calling smlm_run(), so a request
 * made during a run is never lost; how it clears it is settled by gate G2.
 */
void		smlm_request_stop(smlm_engine_t *e);

/* Copies one event into q; false when q is full. */
bool		smlm_post_isr(smlm_port_queue_t *q, const smlm_event_t *event);

/* Starts draining an app; a separate event reports when the drain is done. */
smlm_err	smlm_stop(smlm_engine_t *e, smlm_app_id app);

/* Fills *out with the engine's current health facts. */
void		smlm_health(const smlm_engine_t *e, smlm_health_report_t *out);

/*
 * Writes a bounded, self-describing snapshot of the engine's state into
 * buffer and returns the bytes written.
 */
size_t		smlm_snapshot(const smlm_engine_t *e, void *buffer, size_t bytes);

#endif
