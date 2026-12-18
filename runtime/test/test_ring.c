/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A producer's queue ring (src/ring.h; design section 14, "The queues"):
 * posts until full, what an observation admits, the order of the records
 * taken, the slots across many laps of the ring, and the index arithmetic
 * at the wrap of 2^32.  Single-threaded: each case interleaves the
 * producer's posts and the engine's observations and takes in a fixed
 * order.  Interleavings of a handler with the engine are left to the ring's
 * TLA+ model (tracker ring_tla_model), which does not exist yet.
 *
 * A ring is placed in a buffer filled with a pattern, with GUARD bytes
 * after it, so a write past its last slot shows as a changed byte.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "ring.h"
#include "smlmicro.h"
#include "unit.h"

#define GUARD	64
#define PATTERN	0xa5

/* A zeroed ring of capacity records followed by GUARD bytes of PATTERN. */
typedef struct {
	uint8_t		*bytes;
	size_t		 size;
	uint32_t	 capacity;
} buffer_t;

static smlm_ring_t *
ring_new(buffer_t *b, uint32_t capacity)
{
	b->capacity = capacity;
	b->size = (size_t)smlm_ring_bytes(capacity);
	b->bytes = smlm_unit_alloc(b->size + GUARD);
	memset(b->bytes, 0, b->size);
	memset(b->bytes + b->size, PATTERN, GUARD);
	return ((smlm_ring_t *)(void *)b->bytes);
}

/* Whether the guard after the ring is untouched; frees the buffer. */
static bool
ring_free(buffer_t *b)
{
	bool intact = true;

	for (size_t i = 0; i < GUARD; i++)
		intact = intact && b->bytes[b->size + i] == PATTERN;
	free(b->bytes);
	return (intact);
}

static bool
post(smlm_ring_t *r, uint32_t capacity, uint32_t kind, uint32_t value)
{
	const smlm_event_t event = { .kind = kind, .value = value };

	return (smlm_ring_post(r, capacity, &event));
}

/* Takes one record, which must be there and be (kind, value). */
#define CHECK_TAKE(unit, r, capacity, k, v) do {			\
	smlm_event_t event_ = { 0, 0 };					\
									\
	SMLM_CHECK(unit, smlm_ring_take(r, capacity, &event_));		\
	SMLM_CHECK_EQ(unit, event_.kind, (k));				\
	SMLM_CHECK_EQ(unit, event_.value, (v));				\
} while (0)

/* A ring is its four words, then eight bytes for each record. */
static void
test_bytes(smlm_unit_t *unit)
{
	SMLM_CHECK(unit, smlm_ring_bytes(1) == 24);
	SMLM_CHECK(unit, smlm_ring_bytes(4) == 48);
	SMLM_CHECK(unit, smlm_ring_bytes((uint32_t)1 << 31) ==
	    16 + ((uint64_t)1 << 34));
}

/*
 * A ring takes capacity records and refuses the next, counting each refusal
 * as a loss; nothing is taken before an observation admits it; what is
 * admitted is taken in the order it was posted, and then the ring is empty.
 * Taking one record makes room for exactly one more.
 */
static void
test_full_against_empty(smlm_unit_t *unit)
{
	smlm_event_t event;
	smlm_ring_t *r;
	buffer_t b;

	r = ring_new(&b, 4);
	SMLM_CHECK(unit, !smlm_ring_take(r, 4, &event));
	SMLM_CHECK_EQ(unit, smlm_ring_admit(r, 4), 0);
	for (uint32_t i = 0; i < 4; i++)
		SMLM_CHECK(unit, post(r, 4, 1, i));
	SMLM_CHECK(unit, !post(r, 4, 1, 4));
	SMLM_CHECK(unit, !post(r, 4, 1, 5));
	SMLM_CHECK_EQ(unit, smlm_ring_lost(r), 2);
	SMLM_CHECK(unit, !smlm_ring_take(r, 4, &event));
	SMLM_CHECK_EQ(unit, smlm_ring_admit(r, 4), 4);
	SMLM_CHECK_EQ(unit, smlm_ring_admit(r, 4), 0);
	CHECK_TAKE(unit, r, 4, 1, 0);
	SMLM_CHECK(unit, post(r, 4, 2, 0));
	SMLM_CHECK(unit, !post(r, 4, 2, 1));
	SMLM_CHECK_EQ(unit, smlm_ring_lost(r), 3);
	for (uint32_t i = 1; i < 4; i++)
		CHECK_TAKE(unit, r, 4, 1, i);
	/* The fifth post is not admitted yet. */
	SMLM_CHECK(unit, !smlm_ring_take(r, 4, &event));
	SMLM_CHECK_EQ(unit, smlm_ring_admit(r, 4), 1);
	CHECK_TAKE(unit, r, 4, 2, 0);
	SMLM_CHECK(unit, !smlm_ring_take(r, 4, &event));
	SMLM_CHECK(unit, ring_free(&b));
}

/* A ring of one record alternates between empty and full. */
static void
test_capacity_one(smlm_unit_t *unit)
{
	smlm_event_t event;
	smlm_ring_t *r;
	buffer_t b;

	r = ring_new(&b, 1);
	for (uint32_t i = 0; i < 3; i++) {
		SMLM_CHECK(unit, post(r, 1, 7, i));
		SMLM_CHECK(unit, !post(r, 1, 7, 100 + i));
		SMLM_CHECK_EQ(unit, smlm_ring_admit(r, 1), 1);
		CHECK_TAKE(unit, r, 1, 7, i);
		SMLM_CHECK(unit, !smlm_ring_take(r, 1, &event));
	}
	SMLM_CHECK_EQ(unit, smlm_ring_lost(r), 3);
	SMLM_CHECK(unit, ring_free(&b));
}

/*
 * Many laps of a ring, with the producer and the engine at every distance
 * from each other: every record is taken once, in the order posted, and no
 * write leaves the ring.
 */
static void
test_laps(smlm_unit_t *unit)
{
	uint32_t next_post = 0, next_take = 0;
	smlm_event_t event;
	smlm_ring_t *r;
	buffer_t b;

	r = ring_new(&b, 8);
	for (uint32_t round = 0; round < 64; round++) {
		/* Post round % 11 records, admit, take round % 7. */
		for (uint32_t i = 0; i < round % 11; i++)
			if (post(r, 8, 3, next_post))
				next_post++;
		(void)smlm_ring_admit(r, 8);
		for (uint32_t i = 0; i < round % 7; i++)
			if (smlm_ring_take(r, 8, &event)) {
				SMLM_CHECK_EQ(unit, event.value, next_take);
				next_take++;
			}
	}
	(void)smlm_ring_admit(r, 8);
	while (smlm_ring_take(r, 8, &event)) {
		SMLM_CHECK_EQ(unit, event.value, next_take);
		next_take++;
	}
	SMLM_CHECK_EQ(unit, next_take, next_post);
	SMLM_CHECK(unit, next_post > 8 * 8);
	SMLM_CHECK(unit, ring_free(&b));
}

/* Two producers' rings: each gives back its own records in its own order. */
static void
test_order_per_producer(smlm_unit_t *unit)
{
	smlm_ring_t *r0, *r1;
	buffer_t b0, b1;

	r0 = ring_new(&b0, 4);
	r1 = ring_new(&b1, 4);
	SMLM_CHECK(unit, post(r0, 4, 0, 10));
	SMLM_CHECK(unit, post(r1, 4, 1, 20));
	SMLM_CHECK(unit, post(r1, 4, 1, 21));
	SMLM_CHECK(unit, post(r0, 4, 0, 11));
	SMLM_CHECK_EQ(unit, smlm_ring_admit(r0, 4), 2);
	SMLM_CHECK_EQ(unit, smlm_ring_admit(r1, 4), 2);
	CHECK_TAKE(unit, r1, 4, 1, 20);
	CHECK_TAKE(unit, r0, 4, 0, 10);
	CHECK_TAKE(unit, r0, 4, 0, 11);
	CHECK_TAKE(unit, r1, 4, 1, 21);
	SMLM_CHECK(unit, ring_free(&b0));
	SMLM_CHECK(unit, ring_free(&b1));
}

/*
 * The arithmetic at the wrap of 2^32, where published is numerically below
 * released: a full ring is not taken for empty nor an empty one for full,
 * slots continue across the wrap, and an index behind what was admitted or
 * past the capacity is not admissible.
 */
static void
test_wrap_arithmetic(smlm_unit_t *unit)
{
	const uint32_t top = UINT32_MAX;

	SMLM_CHECK(unit, !smlm_ring_has_room(top - 1 + 4, top - 1, 4));
	SMLM_CHECK(unit, smlm_ring_has_room(top - 1 + 3, top - 1, 4));
	SMLM_CHECK(unit, smlm_ring_has_room(top, top, 4));
	SMLM_CHECK(unit, !smlm_ring_has_room(1u << 31, 0, 1u << 31));
	SMLM_CHECK_EQ(unit, smlm_ring_slot(top, 4), 3);
	SMLM_CHECK_EQ(unit, smlm_ring_slot(top + 1, 4), 0);
	SMLM_CHECK_EQ(unit, smlm_ring_slot(top, 1), 0);
	/* released = top - 1, admitted = top, capacity 4. */
	SMLM_CHECK(unit, smlm_ring_admissible(top, top, top - 1, 4));
	SMLM_CHECK(unit, smlm_ring_admissible(top + 3, top, top - 1, 4));
	SMLM_CHECK(unit, !smlm_ring_admissible(top + 4, top, top - 1, 4));
	SMLM_CHECK(unit, !smlm_ring_admissible(top - 1, top, top - 1, 4));
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_bytes),
	SMLM_UNIT_CASE(test_full_against_empty),
	SMLM_UNIT_CASE(test_capacity_one),
	SMLM_UNIT_CASE(test_laps),
	SMLM_UNIT_CASE(test_order_per_producer),
	SMLM_UNIT_CASE(test_wrap_arithmetic),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
