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
 * the app table; every later reservation is taken from the front of what is
 * free in the arena of its class, and nothing is moved or reused for the
 * life of the engine.  A FAST reservation without a FAST arena comes from
 * NORMAL.  Placement is therefore a function of the configuration and the
 * order of loads.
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
#include "smlmicro.h"

typedef struct smlm_layout smlm_layout_t;

/*
 * The sizes smlm_required() reports and the places of the engine's tables,
 * every figure a multiple of SMLM_ARENA_ALIGN.
 */
struct smlm_layout {
	size_t	apps_at;	/* offset of the app table in NORMAL */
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
 * narrower target.  Queues are left out: this build offers none.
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
 * A load's work in the blocks of its grant: SMLM_OK with *code set to the
 * admitted code its app slot keeps, which lies in the blocks or in the
 * image, or the error that fails the load.  ctx is the load's own.
 */
typedef smlm_err smlm_fill_t(void *ctx, const smlm_grant_t *grant,
    const smlm_code_t **code);

/*
 * The one funnel of reservation.  Refuses with SMLM_ERR_APPS when every
 * app slot holds an app, and with SMLM_ERR_MEMORY when the demand passes
 * what a class has left of its share of the configuration; then takes the
 * whole demand, clears it, and calls fill on it.  When fill fails it gives
 * back everything it took, fills no slot and returns fill's error, and a
 * fill that succeeds without setting *code fails the same way, as
 * SMLM_ERR_IMAGE; otherwise it keeps the two blocks, gives back the working memory and
 * puts the code in the first empty slot.  A failed call leaves the engine
 * as it found it.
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

/* The admitted code of the app in slot, or NULL when the slot holds none. */
const smlm_code_t *smlm_engine_app(const smlm_engine_t *e, uint32_t slot);

#endif
