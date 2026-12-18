/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * CBMC harness: the index arithmetic of a queue ring (plan M2.9; design
 * section 14, "The queues"; runtime/src/ring.h, file comment).
 *
 * The failure it prevents: a full ring read as empty, so the producer
 * overwrites a record the engine has not read, or an empty one read as
 * full, so a post is refused and counted lost for nothing; a slot outside
 * the ring, or two live indices that share a slot; an observation that
 * admits records the producer may still be writing.  The unit tests reach
 * the wrap of 2^32 only through these functions with chosen values; this
 * covers every capacity smlm_init() accepts (a power of two, so 1 to 2^31)
 * and every pair of indices, the wrap included.
 *
 * Taken single-threaded, as plan M2.9 says: what one side loads is any
 * value the other side's contract lets it store.  The interleavings of a
 * producer with the engine are left to the ring's TLA+ model (tracker
 * ring_tla_model), which does not exist yet.
 *
 * The indices are free-running and their differences wrap by design, so
 * CBMC's unsigned overflow check is off for the arithmetic under test and
 * the bounds are asserted below instead: the free count capacity - held
 * stays within the capacity because held does, which the producer's test
 * keeps and the first assertion checks.
 */

#include <stdbool.h>
#include <stdint.h>

#pragma CPROVER check push
#pragma CPROVER check disable "unsigned-overflow"
#include "ring.h"
#pragma CPROVER check pop

/* CBMC's nondeterministic values: any value of the type. */
uint32_t	nondet_u32(void);

/* The distance from behind to ahead, modulo 2^32. */
static uint32_t
distance(uint32_t ahead, uint32_t behind)
{
	return ((uint32_t)((uint64_t)ahead + ((uint64_t)1 << 32) - behind));
}

int
main(void)
{
	uint32_t admitted, capacity, held, index, loaded, published, released;
	uint32_t apart, k, taken;
	bool want;

	k = nondet_u32();
	__CPROVER_assume(k < 32);
	capacity = (uint32_t)1 << k;

	/*
	 * Full against empty: a ring holding held records, anywhere on the
	 * circle of indices, has room exactly when held is below capacity.
	 */
	released = nondet_u32();
	held = nondet_u32();
	__CPROVER_assume(held <= capacity);
	published = (uint32_t)(((uint64_t)released + held) & UINT32_MAX);
	__CPROVER_assert(
	    smlm_ring_has_room(published, released, capacity) == (held < capacity),
	    "a full ring is not read as empty nor an empty one as full");

	/* A slot is in the ring, and indices less than capacity apart differ. */
	index = nondet_u32();
	apart = nondet_u32();
	__CPROVER_assume(apart > 0 && apart < capacity);
	__CPROVER_assert(smlm_ring_slot(index, capacity) < capacity,
	    "the slot an index names is in the ring");
	__CPROVER_assert(smlm_ring_slot(index, capacity) !=
	    smlm_ring_slot((uint32_t)(((uint64_t)index + apart) & UINT32_MAX),
	    capacity), "two live indices name two slots");

	/*
	 * Admission: with taken records admitted and not yet released (at most
	 * capacity), a loaded index is admissible exactly when it is at or
	 * past admitted and at most capacity past released.
	 */
	taken = nondet_u32();
	__CPROVER_assume(taken <= capacity);
	admitted = (uint32_t)(((uint64_t)released + taken) & UINT32_MAX);
	loaded = nondet_u32();
	want = distance(loaded, released) >= taken &&
	    distance(loaded, released) <= capacity;
	__CPROVER_assert(smlm_ring_admissible(loaded, admitted, released,
	    capacity) == want,
	    "an observation admits only what the producer has finished");
	return (0);
}
