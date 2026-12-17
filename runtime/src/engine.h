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
 * order of reservations.  How a failed load gives back what it took, and
 * who clears reserved bytes, is the loader's (engine_reservation_rules).
 */

#ifndef SMLM_ENGINE_H
#define SMLM_ENGINE_H

#include <stdbool.h>
#include <stddef.h>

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
 * Takes bytes, rounded up to SMLM_ARENA_ALIGN, from the front of what is
 * free in the arena of class cls, and returns its address, aligned to
 * SMLM_ARENA_ALIGN; NULL, taking nothing, when that arena has not that much
 * left, when the class has no arena (DMA without one), or when cls is not
 * a class.  The bytes are not cleared.
 */
void		*smlm_engine_reserve(smlm_engine_t *e, smlm_memory_class cls,
    size_t bytes);

#endif
