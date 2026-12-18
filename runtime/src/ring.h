/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A producer's queue ring (design section 14, "The queues"): capacity
 * fixed-size event records, written by one producer, an interrupt handler
 * through smlm_post_isr(), and read by the engine thread.
 *
 * Three words are shared, each a lock-free 32-bit atomic that one side
 * stores and the other loads, never a read-modify-write:
 *
 *   published	the producer's count of records it has written; stored
 *		with release after the record's bytes, loaded with acquire
 *		by the engine's observation alone;
 *   released	the engine's count of records it has finished with; stored
 *		with release after the slot's bytes were read, loaded with
 *		acquire by the producer before it writes a slot;
 *   lost	the producer's count of the posts it refused because the
 *		ring was full, stopping at 2^32 - 1; no decision reads it.
 *
 * The engine also keeps admitted, the published index its last observation
 * loaded, which only it reads or writes.  It reads only the records in
 * [released, admitted), so it never reads a slot the producer may still be
 * writing, and the producer writes only while published - released is
 * below the capacity, so it never writes a slot the engine may still read.
 *
 * The indices are free-running and wrap at 2^32; every comparison of two of
 * them is one unsigned subtraction, and a slot is an index modulo the
 * capacity, a power of two, so both sides agree on it across the wrap.  The
 * capacity is the engine's copy of the configuration, passed to every call,
 * never read from the ring.  A ring whose bytes are all zero is empty.
 *
 * The arithmetic is the inline functions below, pure and without atomics,
 * so that a bounded check (test/cbmc/ring_indices.c) covers every capacity
 * and every pair of indices, the wrap included.
 *
 * SMLM_RING_SEED_FULL_LATE, SMLM_RING_SEED_MASK_CAPACITY and
 * SMLM_RING_SEED_LOST_PUBLISH plant a fault that the ring's tests and the
 * bounded check must catch: a full ring that takes one more record, a slot
 * masked by the capacity instead of the capacity less 1, and a post that
 * reports success without publishing its record.
 */

#ifndef SMLM_RING_H
#define SMLM_RING_H

#include <stdbool.h>
#include <stdint.h>

#include "smlmicro.h"

typedef struct smlm_ring smlm_ring_t;

/*
 * Whether the producer may write a record: the ring holds published -
 * released records, which is at most capacity, and is full at capacity.
 */
static inline bool
smlm_ring_has_room(uint32_t published, uint32_t released, uint32_t capacity)
{
#ifdef SMLM_RING_SEED_FULL_LATE
	return (published - released <= capacity);
#else
	return (published - released < capacity);
#endif
}

/* The slot an index names: below capacity, a power of two. */
static inline uint32_t
smlm_ring_slot(uint32_t index, uint32_t capacity)
{
#ifdef SMLM_RING_SEED_MASK_CAPACITY
	return (index & capacity);
#else
	return (index & (capacity - 1));
#endif
}

/*
 * Whether an observation may admit up to loaded, the published index it
 * loaded, when it has admitted up to admitted and the engine has released
 * up to released (admitted - released at most capacity): exactly when
 * loaded is at or past admitted and at most capacity past released.  A
 * producer keeps to that, so a value outside it is one that broke the
 * ring's contract, and the observation admits nothing of it.
 */
static inline bool
smlm_ring_admissible(uint32_t loaded, uint32_t admitted, uint32_t released,
    uint32_t capacity)
{
	return (loaded - admitted <= capacity - (admitted - released));
}

/*
 * The bytes of a ring of capacity records, a multiple of SMLM_ARENA_ALIGN;
 * a ring needs no stricter alignment than that.
 */
uint64_t	smlm_ring_bytes(uint32_t capacity);

/*
 * The producer's side: copies *event into the next slot and publishes it,
 * or, when the ring is full, counts a loss and returns false.
 */
bool		smlm_ring_post(smlm_ring_t *ring, uint32_t capacity,
    const smlm_event_t *event);

/*
 * The observation's read of the ring, on the engine thread: one acquire
 * load of the published index.  Admits what was published up to it and
 * returns how many records that adds; 0, admitting nothing, for an index
 * outside smlm_ring_admissible().
 */
uint32_t	smlm_ring_admit(smlm_ring_t *ring, uint32_t capacity);
/*
 * The ith, from 0, of the count records the last smlm_ring_admit() added,
 * i < count, which is what that call returned: an admitted slot, which the
 * producer does not write until the engine releases it.  For the replay
 * trace, which records each admitted record whole.
 */
const smlm_event_t *smlm_ring_admitted(const smlm_ring_t *ring,
    uint32_t capacity, uint32_t count, uint32_t i);

/*
 * The engine's side, on the engine thread: copies the oldest admitted
 * record to *out and releases its slot; false when nothing admitted is
 * left.  The record is the engine's copy from here on.
 */
bool		smlm_ring_take(smlm_ring_t *ring, uint32_t capacity,
    smlm_event_t *out);

/* The ring's loss count, as the producer last stored it. */
uint32_t	smlm_ring_lost(const smlm_ring_t *ring);

#endif
