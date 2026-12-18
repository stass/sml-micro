/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's placement of memory, for the runtime's other modules and the
 * tests (design section 14, "Memory classes and arenas").
 *
 * The engine structure sits at the base of the NORMAL arena, followed by
 * the app table, the scheduler's books of the apps and the queues' rings
 * (ring.h), one after another in queue order; every later
 * reservation is taken from the front of what is free in the arena of its
 * class, and nothing is moved or reused for the life of the engine.  A FAST
 * reservation without a FAST arena comes from NORMAL.  Placement is
 * therefore a function of the configuration and the order of loads.
 *
 * A load reserves through smlm_engine_load() alone (design section 14,
 * "Reservation"), the funnel that takes the load's demand whole or not at
 * all, lets the load fill its blocks, and keeps them or gives back all of
 * them.  The marks it gives back to never leave it, so nothing outside the
 * engine can give back the engine's tables or another app's block.
 */

#ifndef SMLM_ENGINE_H
#define SMLM_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "ring.h"
#include "smlmicro.h"
#include "units.h"

typedef struct smlm_layout smlm_layout_t;

/*
 * The sizes smlm_required() reports and the places of the engine's tables,
 * every figure a multiple of SMLM_ARENA_ALIGN.
 */
struct smlm_layout {
	size_t	apps_at;	/* offset of the app table in NORMAL */
	size_t	books_at;	/* offset of the apps' books in NORMAL */
	size_t	rings_at;	/* offset of the first queue's ring in NORMAL */
	size_t	ring_bytes;	/* the bytes of each ring; 0 without queues */
	size_t	tables_end;	/* offset of NORMAL's first free byte */
	size_t	fast;		/* the FAST arena's size */
	size_t	normal;		/* the NORMAL arena's size beside a FAST arena */
	size_t	normal_and_fast; /* the NORMAL arena's size without one */
	size_t	dma;		/* the DMA arena's size */
};

/*
 * Lays out cfg for a target whose sizes reach at most limit, which is
 * SIZE_MAX for this one; false when a size, or the sum of NORMAL and FAST,
 * passes limit.  A smaller limit lets a host test check the arithmetic of a
 * narrower target.  Without queues, queue_records is not looked at.
 */
bool		smlm_engine_layout(const smlm_config_t *cfg, size_t limit,
    smlm_layout_t *out);

/*
 * What one load asks of the arenas, in bytes, which the funnel rounds up
 * to SMLM_ARENA_ALIGN: a block it keeps in FAST and one in NORMAL, and
 * admission's working memory in NORMAL, which it holds for the call alone.
 */
typedef struct smlm_demand smlm_demand_t;

struct smlm_demand {
	size_t	fast;
	size_t	normal;
	size_t	scratch;
};

/*
 * What smlm_load() asks of the arenas for an image whose code section is
 * code_bytes long and whose constant section is constants_bytes long, with
 * advances when the configuration charges fuel by blocks: the loader's one
 * statement of it, which a host also reads to size the shares of its
 * configuration for the images it will load.
 */
smlm_demand_t	smlm_load_demand(size_t code_bytes, size_t constants_bytes,
    bool advances);

/*
 * The blocks of a demand, each aligned to SMLM_ARENA_ALIGN and cleared to
 * zero; a block of no bytes is a valid address that the load must not
 * read or write.
 */
typedef struct smlm_grant smlm_grant_t;

struct smlm_grant {
	void	*fast;
	void	*normal;
	void	*scratch;
};

/*
 * What a load admits into its app slot: the admitted code, which lies in
 * the blocks of its grant or in the image, and the app's process and its
 * stack, in the blocks, or NULL for an app without one.
 */
typedef struct smlm_admitted smlm_admitted_t;

struct smlm_admitted {
	const smlm_code_t	*code;
	smlm_process_t		*process;
	const uint32_t		*stack;
};

/*
 * A load's work in the blocks of its grant: SMLM_OK with *out set to what
 * its app slot keeps, or the error that fails the load.  ctx is the load's
 * own.
 */
typedef smlm_err smlm_fill_t(void *ctx, const smlm_grant_t *grant,
    smlm_admitted_t *out);

/*
 * The one funnel of reservation.  Refuses with SMLM_ERR_UNSUPPORTED once
 * smlm_start() has activated the apps, with SMLM_ERR_APPS when every
 * app slot holds an app, and with SMLM_ERR_MEMORY when the demand passes
 * what a class has left of its share of the configuration; then takes the
 * whole demand, clears it, and calls fill on it.  When fill fails it gives
 * back everything it took, fills no slot and returns fill's error, and a
 * fill that succeeds without setting the code fails the same way, as
 * SMLM_ERR_IMAGE; otherwise it keeps the two blocks, gives back the
 * working memory and puts what fill admitted in the first empty slot, where
 * nothing runs before smlm_start() activates it.  A failed call leaves the
 * engine as it found it.
 */
smlm_err	smlm_engine_load(smlm_engine_t *e, const smlm_demand_t *demand,
    smlm_fill_t *fill, void *ctx);

/* Whether the configuration charges fuel by blocks (design section 9). */
bool		smlm_engine_charges_blocks(const smlm_engine_t *e);

/*
 * Whether the size bytes at bytes wrap the address space or share a byte
 * with one of the engine's arenas.
 */
bool		smlm_engine_overlaps(const smlm_engine_t *e, const void *bytes,
    size_t size);

/*
 * The ring of queue, or NULL when queue is not below the configuration's
 * queues; its capacity is the configuration's queue_records.  Every observation admits what its
 * producer has published (ring.h); no source of this build takes from it,
 * so the source that serves a queue (gate G8b) and the tests do.
 */
smlm_ring_t	*smlm_engine_ring(smlm_engine_t *e, uint32_t queue);

/* The admitted code of the app in slot, or NULL when the slot holds none. */
const smlm_code_t *smlm_engine_app(const smlm_engine_t *e, uint32_t slot);

/*
 * The test descriptor (plan item M2.4c), the stopgap until gate G8a's
 * process classes say which processes an image starts: a function of the
 * image that becomes the body of the app's one process, with a stack of
 * stack_words words.  smlm_load() gives an app no process; the loader's
 * smlm_load_body() is smlm_load() with a body, whose process storage and
 * stack the load reserves with the rest, and whose start, the class rules
 * of the entry function and its frame included, the load makes: a body
 * that breaks one fails the load as SMLM_ERR_IMAGE.
 */
typedef struct smlm_body smlm_body_t;

struct smlm_body {
	smlm_function_id_t	entry;
	smlm_words_t		stack_words;
};

smlm_err	smlm_load_body(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_body_t *body);

/*
 * Whether the process of the app in slot has ended, and if so the call of
 * the interpreter that ended it in *end and its stack in *stack, whose
 * first end->words words a RET of the entry frame returned: the stopgap
 * through which a host test reads what a body computed until gate G8a
 * says how a host learns of an app's end.
 */
bool		smlm_engine_ended(const smlm_engine_t *e, uint32_t slot,
    smlm_call_t *end, const uint32_t **stack);

#endif
