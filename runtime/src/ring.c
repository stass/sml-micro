/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A producer's queue ring (ring.h).  The
 * producer's call and the engine's two are each one pass: load the other
 * side's index once, decide with the arithmetic of ring.h, copy one record,
 * store the own index.  No loop waits for the other side.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "defs.h"
#include "ring.h"
#include "smlmicro.h"

/*
 * A ring: the three shared words of ring.h, the engine's admitted index,
 * and the slots.  Its bytes are in the NORMAL arena, after the engine's
 * other tables.
 */
struct smlm_ring {
	_Atomic uint32_t	published;	/* the producer's */
	_Atomic uint32_t	released;	/* the engine's */
	_Atomic uint32_t	lost;		/* the producer's */
	uint32_t		admitted;	/* the engine's alone */
	smlm_event_t		records[];
};

static_assert(SMLM_SHARED_WORDS_NEVER_WAIT,
    "an interrupt handler stores a ring's indices: lock-free, or the "
    "port's access functions");
static_assert(sizeof(_Atomic uint32_t) == sizeof(uint32_t),
    "a ring's shared word is a plain 32-bit word");
static_assert(sizeof(smlm_event_t) == 2 * sizeof(uint32_t),
    "an event has no padding");
static_assert(alignof(struct smlm_ring) <= SMLM_ARENA_ALIGN &&
    sizeof(struct smlm_ring) % SMLM_ARENA_ALIGN == 0 &&
    sizeof(smlm_event_t) % SMLM_ARENA_ALIGN == 0,
    "rings follow each other at aligned offsets");

uint64_t
smlm_ring_bytes(uint32_t capacity)
{
	return (sizeof(struct smlm_ring) +
	    (uint64_t)capacity * sizeof(smlm_event_t));
}

/*
 * The producer's own index needs no ordering: the port serializes the
 * producer's calls, which orders each after the last.  The acquire load of
 * released orders the engine's reads of a slot it released before this
 * call's write of that slot; the release store of published orders the
 * record's bytes before the index that shows them.
 */
bool
smlm_ring_post(smlm_ring_t *ring, uint32_t capacity, const smlm_event_t *event)
{
	uint32_t lost, published, released;

	released = atomic_load_explicit(&ring->released, memory_order_acquire);
	published = atomic_load_explicit(&ring->published,
	    memory_order_relaxed);
	if (!smlm_ring_has_room(published, released, capacity)) {
		lost = atomic_load_explicit(&ring->lost, memory_order_relaxed);
		if (lost != UINT32_MAX)
			atomic_store_explicit(&ring->lost, lost + 1,
			    memory_order_relaxed);
		return (false);
	}
	ring->records[smlm_ring_slot(published, capacity)] = *event;
#ifdef SMLM_RING_SEED_LOST_PUBLISH
	published--;
#endif
	atomic_store_explicit(&ring->published, published + 1,
	    memory_order_release);
	return (true);
}

/*
 * The one load of the published index, with acquire, so every record below
 * it is complete for the reads that follow.  released is the engine's own
 * word, so a relaxed load reads its last store.
 */
uint32_t
smlm_ring_admit(smlm_ring_t *ring, uint32_t capacity)
{
	uint32_t count, loaded, released;

	loaded = atomic_load_explicit(&ring->published, memory_order_acquire);
	released = atomic_load_explicit(&ring->released, memory_order_relaxed);
	if (!smlm_ring_admissible(loaded, ring->admitted, released, capacity))
		return (0);
	count = loaded - ring->admitted;
	ring->admitted = loaded;
	return (count);
}

const smlm_event_t *
smlm_ring_admitted(const smlm_ring_t *ring, uint32_t capacity,
    uint32_t count, uint32_t i)
{
	return (&ring->records[smlm_ring_slot(ring->admitted - count + i,
	    capacity)]);
}

/*
 * The release store of released comes after the slot's bytes are copied,
 * so the producer, whose acquire load sees it, writes that slot only after
 * the copy.
 */
bool
smlm_ring_take(smlm_ring_t *ring, uint32_t capacity, smlm_event_t *out)
{
	uint32_t released;

	released = atomic_load_explicit(&ring->released, memory_order_relaxed);
	if (released == ring->admitted)
		return (false);
	*out = ring->records[smlm_ring_slot(released, capacity)];
	atomic_store_explicit(&ring->released, released + 1,
	    memory_order_release);
	return (true);
}

uint32_t
smlm_ring_lost(const smlm_ring_t *ring)
{
	return (atomic_load_explicit(&ring->lost, memory_order_relaxed));
}
