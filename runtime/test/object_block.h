/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * One block of words that holds a whole object memory, for the runners and
 * the firmware that start a process with no engine: the null word, then the
 * heap, the scratch, the start map of each, one bit per word of its space,
 * and the collector's mark bitmap, block table and mark stack.  Each of the
 * heap's and the scratch's words is a multiple of 32, so that every map is a
 * whole number of words.
 */

#ifndef OBJECT_BLOCK_H
#define OBJECT_BLOCK_H

#include <stdint.h>

#include "object.h"

#define	OBJECT_BLOCK_MARK_ENTRIES	UINT32_C(32)

/* The block's words for a heap and a scratch of so many. */
#ifdef SMLM_STRESS_COLLECT
#define	OBJECT_BLOCK_SHIFT(heap)	SMLM_SHIFT_ROOM(heap)
#else
#define	OBJECT_BLOCK_SHIFT(heap)	0
#endif
#define	OBJECT_BLOCK_WORDS(heap, scratch)	\
	(1 + (heap) + OBJECT_BLOCK_SHIFT(heap) + (scratch) +		\
	3 * ((heap) / 32) + (scratch) / 32 + 2 * OBJECT_BLOCK_MARK_ENTRIES)

/* The layout of such a block. */
static inline smlm_block_layout_t
object_block_layout(uint32_t heap, uint32_t scratch)
{
	smlm_block_layout_t layout = {
		.heap_at = 1,
		.heap_words = heap,
		.scratch_words = scratch,
		.mark_stack_entries = OBJECT_BLOCK_MARK_ENTRIES,
#ifdef SMLM_STRESS_COLLECT
		.heap_shift = OBJECT_BLOCK_SHIFT(heap),
#endif
	};

	layout.scratch_at = layout.heap_at + heap + OBJECT_BLOCK_SHIFT(heap);
	layout.heap_map_at = layout.scratch_at + scratch;
	layout.scratch_map_at = layout.heap_map_at + heap / 32;
	layout.mark_at = layout.scratch_map_at + scratch / 32;
	layout.blocks_at = layout.mark_at + heap / 32;
	layout.mark_stack_at = layout.blocks_at + heap / 32;
	return (layout);
}

#endif /* OBJECT_BLOCK_H */
