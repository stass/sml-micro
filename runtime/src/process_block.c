/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The memory of processes: process_block.h.
 */

#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>

#include "defs.h"
#include "process_block.h"
#include "scheduler.h"
#include "smlm_image.h"
#include "smlmicro.h"

/* The bound below which every offset of a block is a reference. */
#define	BLOCK_LIMIT	(UINT64_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT)

static_assert(alignof(smlm_process_storage_t) <= SMLM_ARENA_ALIGN &&
    alignof(smlm_objects_storage_t) <= SMLM_ARENA_ALIGN,
    "the start of a block is aligned for the process's records");
static_assert(sizeof(smlm_process_storage_t) %
    alignof(smlm_objects_storage_t) == 0 &&
    (sizeof(smlm_process_storage_t) + sizeof(smlm_objects_storage_t)) %
    alignof(uint32_t) == 0,
    "each part of a block follows the one before it aligned");
static_assert(BLOCK_LIMIT <= SIZE_MAX, "a size_t holds every block's size");
static_assert(alignof(smlm_process_slot_t) <= SMLM_ARENA_ALIGN &&
    sizeof(smlm_process_slot_t) % alignof(uint32_t) == 0,
    "the slots begin aligned, and the ready words follow them");

static bool	append(size_t *end, size_t bytes, size_t *at);

bool
smlm_process_block(const smlm_class_t *c, smlm_process_block_t *out)
{
	const uint32_t stack = c->stack_bytes / SMLM_IMAGE_WORD_BYTES;
	const uint32_t space = c->heap_space_bytes / SMLM_IMAGE_WORD_BYTES;
	const uint32_t scratch = c->scratch_bytes / SMLM_IMAGE_WORD_BYTES;
	/* Word 0 of the heap space is the one null names. */
	const uint32_t heap = space > 0 ? space - 1 : 0;
	/* Its maps cover the whole space, so its first word has a bit too. */
	const uint32_t heap_map = smlm_start_map_words(space);
	const uint32_t scratch_map = smlm_start_map_words(scratch);
	const size_t objects_at = sizeof(smlm_process_storage_t);
	const size_t stack_at = objects_at + sizeof(smlm_objects_storage_t);
	uint64_t memory, bytes;

	/* No term passes 2^32, so no sum here nears the end of 64 bits. */
	memory = (uint64_t)1 + heap + scratch + (uint64_t)3 * heap_map +
	    scratch_map + 2 * SMLM_MARK_STACK_ENTRIES;
	bytes = stack_at + ((uint64_t)stack + memory) * SMLM_IMAGE_WORD_BYTES;
	if (bytes >= BLOCK_LIMIT)
		return (false);

	*out = (smlm_process_block_t){
		.bytes = (size_t)bytes,
		.objects_at = objects_at,
		.stack_at = stack_at,
		.memory_at = stack_at + (size_t)stack * SMLM_IMAGE_WORD_BYTES,
		.stack_words = smlm_words(stack),
		.memory_words = (uint32_t)memory,
		.scratch_bytes = scratch * SMLM_IMAGE_WORD_BYTES,
		.memory = {
			.heap_at = 1,
			.heap_words = heap,
			.scratch_words = scratch,
			.mark_stack_entries = SMLM_MARK_STACK_ENTRIES,
		},
	};
	out->memory.scratch_at = out->memory.heap_at + heap;
	out->memory.heap_map_at = out->memory.scratch_at + scratch;
	out->memory.scratch_map_at = out->memory.heap_map_at + heap_map;
	out->memory.mark_at = out->memory.scratch_map_at + scratch_map;
	out->memory.blocks_at = out->memory.mark_at + heap_map;
	out->memory.mark_stack_at = out->memory.blocks_at + heap_map;
	return (true);
}

smlm_start_outcome_t
smlm_process_block_start(const smlm_process_block_t *block, void *base,
    const smlm_class_t *c, const smlm_code_t *code, smlm_process_t **process)
{
	uint8_t *at = base;
	smlm_start_t start = {
		.code = code,
		.stack = (void *)(at + block->stack_at),
		.entry = smlm_function_id(c->entry),
		.stack_words = block->stack_words,
		.scratch_bytes = block->scratch_bytes,
	};

	/* The layout meets the rules of an object memory by construction. */
	if (!smlm_objects_init((void *)(at + block->objects_at),
	    (void *)(at + block->memory_at), block->memory_words,
	    &block->memory, code, &start.objects))
		__builtin_trap();
#ifdef SMLM_STRESS_COLLECT
	/* A test archive's processes collect at every collection point. */
	smlm_objects_collect_always(start.objects);
#endif
	return (smlm_process_start(&start, base, process));
}

const uint32_t *
smlm_process_block_stack(const smlm_process_block_t *block, const void *base)
{
	return ((const void *)((const uint8_t *)base + block->stack_at));
}

/*
 * Appends bytes at the first multiple of SMLM_ARENA_ALIGN from *end on: *at is
 * where they lie and *end what follows them.  False, changing nothing, when an
 * offset passes SIZE_MAX.
 */
static bool
append(size_t *end, size_t bytes, size_t *at)
{
	size_t start, past;

	if (ckd_add(&start, *end, (size_t)SMLM_ARENA_ALIGN - 1))
		return (false);
	start &= ~((size_t)SMLM_ARENA_ALIGN - 1);
	if (ckd_add(&past, start, bytes))
		return (false);
	*at = start;
	*end = past;
	return (true);
}

bool
smlm_app_layout(size_t at, uint32_t slots, smlm_app_layout_t *l)
{
	const uint32_t words = smlm_sched_ready_words(slots);
	size_t bytes, slots_at;

	if (ckd_mul(&bytes, (size_t)slots, sizeof(smlm_process_slot_t)) ||
	    ckd_add(&bytes, bytes, (size_t)words * sizeof(uint32_t)) ||
	    !append(&at, bytes, &slots_at))
		return (false);
	*l = (smlm_app_layout_t){
		.slots_at = slots_at,
		.ready_at = slots_at + slots * sizeof(smlm_process_slot_t),
		.normal = at,
	};
	return (true);
}

bool
smlm_app_layout_class(smlm_app_layout_t *l, smlm_memory_class memory,
    size_t bytes, uint32_t slots, smlm_block_run_t *run)
{
	size_t at, run_bytes, stride;

	if (ckd_add(&stride, bytes, (size_t)SMLM_ARENA_ALIGN - 1))
		return (false);
	stride &= ~((size_t)SMLM_ARENA_ALIGN - 1);
#ifdef SMLM_PROCESS_BLOCK_SEED_OVERLAP
	/* Seeded fault: a block's last words are its neighbor's first. */
	stride -= SMLM_ARENA_ALIGN;
#endif
#ifndef SMLM_PROCESS_BLOCK_SEED_WRAP
	if (ckd_mul(&run_bytes, stride, slots))
		return (false);
#else
	/* Seeded fault: the product a 32-bit target keeps without the check. */
	run_bytes = (uint32_t)(stride * slots);
#endif
#ifdef SMLM_PROCESS_BLOCK_SEED_SLOT_SHORT
	/* Seeded fault: one block fewer than the class has slots. */
	run_bytes -= stride;
#endif
	if (!append(memory == SMLM_MEMORY_FAST ? &l->fast : &l->normal,
	    run_bytes, &at))
		return (false);
	*run = (smlm_block_run_t){ .at = at, .stride = stride };
	return (true);
}
