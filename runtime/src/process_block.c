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
#include "registrations.h"
#include "scheduler.h"
#include "smlm_image.h"
#include "smlmicro.h"

/* The bound below which every offset of a block is a reference. */
#define	BLOCK_LIMIT	(UINT64_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT)

#define	SLOT_ALIGN	alignof(smlm_registration_t)

static_assert(alignof(smlm_process_storage_t) <= SMLM_ARENA_ALIGN &&
    alignof(smlm_objects_storage_t) <= SMLM_ARENA_ALIGN,
    "the start of a block is aligned for the process's records");
static_assert(sizeof(smlm_process_storage_t) %
    alignof(smlm_objects_storage_t) == 0 &&
    (sizeof(smlm_process_storage_t) + sizeof(smlm_objects_storage_t)) %
    alignof(smlm_inbox_t) == 0 &&
    alignof(smlm_inbox_t) % alignof(uint32_t) == 0,
    "each part of a block follows the one before it aligned");
static_assert(SMLM_ARENA_ALIGN % alignof(smlm_registration_t) == 0,
    "a registration slot is aligned where its offset in a block is");
static_assert(BLOCK_LIMIT <= SIZE_MAX, "a size_t holds every block's size");
static_assert(alignof(smlm_peers_t) <= SMLM_ARENA_ALIGN &&
    sizeof(smlm_peers_t) % alignof(smlm_process_slot_t) == 0 &&
    sizeof(smlm_process_slot_t) % alignof(uint32_t) == 0,
    "the slots follow the peers aligned, and words follow the slots");

static bool	append(size_t *end, size_t bytes, size_t *at);

bool
smlm_process_block(const smlm_class_t *c, uint32_t message_limit,
    smlm_process_block_t *out)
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
	const size_t inbox_at = objects_at + sizeof(smlm_objects_storage_t);
	const size_t stack_at = inbox_at +
	    (c->mailbox != 0 ? sizeof(smlm_inbox_t) : 0);
	const uint32_t ring = c->mailbox != 0 ?
	    c->mailbox_bytes / SMLM_IMAGE_WORD_BYTES : 0;
	uint64_t memory, ring_at, registrations_at, bytes;

	/* No term passes 2^34, so no sum here nears the end of 64 bits. */
	memory = (uint64_t)1 + heap + scratch + (uint64_t)3 * heap_map +
	    scratch_map + 2 * SMLM_MARK_STACK_ENTRIES;
	ring_at = stack_at + ((uint64_t)stack + memory) * SMLM_IMAGE_WORD_BYTES;
	bytes = registrations_at = ring_at +
	    (uint64_t)ring * SMLM_IMAGE_WORD_BYTES;
	if (c->registrations != 0) {
		registrations_at = (bytes + SLOT_ALIGN - 1) / SLOT_ALIGN *
		    SLOT_ALIGN;
		bytes = registrations_at +
		    smlm_registrations_bytes(c->registrations, message_limit);
	}
	if (bytes >= BLOCK_LIMIT)
		return (false);

	*out = (smlm_process_block_t){
		.bytes = (size_t)bytes,
		.objects_at = objects_at,
		.inbox_at = inbox_at,
		.stack_at = stack_at,
		.memory_at = stack_at + (size_t)stack * SMLM_IMAGE_WORD_BYTES,
		.ring_at = (size_t)ring_at,
		.registrations_at = (size_t)registrations_at,
		.stack_words = smlm_words(stack),
		.memory_words = (uint32_t)memory,
		.scratch_bytes = scratch * SMLM_IMAGE_WORD_BYTES,
		.ring_words = ring,
		.message_limit = message_limit,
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

/*
 * Starts the process of class c in slot slot, whose object memory objects and
 * mailbox, both in the block at base, are as a first process finds them.
 */
static smlm_start_outcome_t
enter(const smlm_process_block_t *block, void *base, const smlm_class_t *c,
    const smlm_code_t *code, const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects)
{
	smlm_process_slot_t *s = &peers->slots[slot];
	smlm_start_outcome_t outcome;
	smlm_process_t *process;
	uint8_t *at = base;
	const smlm_start_t start = {
		.code = code,
		.stack = (void *)(at + block->stack_at),
		.entry = smlm_function_id(c->entry),
		.stack_words = block->stack_words,
		.scratch_bytes = block->scratch_bytes,
		.objects = objects,
		.peers = peers,
		.slot = slot,
		.devices = s->held != NULL ? s->held->devices : 0,
	};

	outcome = smlm_process_start(&start, base, &process);
	if (!outcome.started)
		return (outcome);
	s->process = process;
	s->stack = start.stack;
	s->objects = objects;
	s->inbox = c->mailbox != 0 ? (void *)(at + block->inbox_at) : NULL;
#ifdef SMLM_PROCESS_BLOCK_SEED_SERIAL_AFRESH
	/* Seeded fault: a kept address names a target of the next process. */
	s->serial = 0;
#endif
	return (outcome);
}

smlm_start_outcome_t
smlm_process_block_start(const smlm_process_block_t *block, void *base,
    const smlm_class_t *c, const smlm_code_t *code, const smlm_peers_t *peers,
    uint32_t slot)
{
	smlm_objects_t *objects;
	smlm_inbox_t *inbox;
	uint8_t *at = base;

	/* The layout meets the rules of an object memory by construction. */
	if (!smlm_objects_init((void *)(at + block->objects_at),
	    (void *)(at + block->memory_at), block->memory_words,
	    &block->memory, code, &objects))
		__builtin_trap();
#ifdef SMLM_STRESS_COLLECT
	/* A test archive's processes collect at every collection point. */
	smlm_objects_collect_always(objects);
#endif
	if (c->mailbox != 0) {
		inbox = (void *)(at + block->inbox_at);
		*inbox = (smlm_inbox_t){ .descriptor = c->mailbox - 1 };
		smlm_mailbox_init(&inbox->mailbox, (void *)(at + block->ring_at),
		    block->ring_words, c->registrations);
		if (c->registrations != 0)
			smlm_registrations_init(&inbox->registrations,
			    at + block->registrations_at, c->registrations,
			    block->message_limit);
	}
	return (enter(block, base, c, code, peers, slot, objects));
}

smlm_start_outcome_t
smlm_process_block_begin(const smlm_process_block_t *block, void *base,
    const smlm_class_t *c, const smlm_code_t *code, const smlm_peers_t *peers,
    uint32_t slot)
{
	const smlm_process_slot_t *s = &peers->slots[slot];

	if (s->objects == NULL || !smlm_process_slot_can_begin(s))
		__builtin_trap();
	return (enter(block, base, c, code, peers, slot, s->objects));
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
smlm_app_layout(size_t at, uint32_t slots, uint32_t services,
    uint32_t timers, smlm_app_layout_t *l)
{
	const uint32_t words = smlm_sched_ready_words(slots);
	size_t bytes, service_bytes, timer_bytes, peers_at, slots_at, ready_at;
	size_t timers_at;

	if (ckd_mul(&bytes, (size_t)slots, sizeof(smlm_process_slot_t)) ||
	    ckd_add(&bytes, bytes, sizeof(smlm_peers_t)) ||
	    ckd_add(&bytes, bytes, (size_t)words * sizeof(uint32_t)) ||
	    ckd_mul(&service_bytes, (size_t)services, sizeof(uint32_t)) ||
	    ckd_add(&bytes, bytes, service_bytes) ||
	    !append(&at, bytes, &peers_at) ||
	    ckd_mul(&timer_bytes, (size_t)timers, SMLM_DUE_TIME_BYTES) ||
	    !append(&at, timer_bytes, &timers_at))
		return (false);
	slots_at = peers_at + sizeof(smlm_peers_t);
	ready_at = slots_at + slots * sizeof(smlm_process_slot_t);
	*l = (smlm_app_layout_t){
		.peers_at = peers_at,
		.slots_at = slots_at,
		.ready_at = ready_at,
		.services_at = ready_at + words * sizeof(uint32_t),
		.timers_at = timers_at,
		.normal = at,
	};
	return (true);
}

smlm_peers_t *
smlm_app_peers(const smlm_app_layout_t *l, void *normal, uint32_t slots)
{
	uint8_t *at = normal;
	smlm_peers_t *peers = (void *)(at + l->peers_at);

	*peers = (smlm_peers_t){
		.slots = (void *)(at + l->slots_at),
		.services = (void *)(at + l->services_at),
		.slot_count = slots,
		.registrations = 1,
	};
	return (peers);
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
