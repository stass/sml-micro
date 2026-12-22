/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The write of a value of bits (src/bit_write.h), against a model that
 * keeps every bit of the value in a byte of its own and moves one at a time.
 *
 * A value is written into a buffer of exactly its bytes, so a sanitizer sees
 * a store past them, filled with one of two patterns before the write: what
 * the storage held must not reach the value, and a byte whose last bit has
 * not been given must hold the pattern still.  A source is likewise a buffer
 * of exactly the bytes that hold its extent.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "bit_write.h"
#include "unit.h"

#define CHUNK		SMLM_BULK_CHUNK_BITS
/* The most that test_sequences writes, and reads of its source. */
#define MODEL_BITS	(3 * 64 + 2 * 3 * CHUNK)
#define SOURCE_BITS	(97 + 3 * CHUNK)

static const uint8_t patterns[] = { 0x00, 0xff };

/* A write beside its model: the value's bits so far, one in each element. */
typedef struct {
	smlm_bit_write_t	 write;
	uint8_t			*to;
	uint8_t			 pattern;
	uint8_t			 bits[MODEL_BITS];
	uint32_t		 given;
} modeled_t;

static size_t
bytes_of(uint32_t bits)
{
	return (bits / 8 + (bits % 8 != 0));
}

static void
modeled_begin(modeled_t *m, uint32_t size, uint8_t pattern)
{
	m->write = smlm_bit_write_begin(size);
	m->to = smlm_unit_alloc(bytes_of(size));
	memset(m->to, pattern, bytes_of(size));
	m->pattern = pattern;
	m->given = 0;
}

static void
model_integer(modeled_t *m, uint64_t value, uint32_t width)
{
	for (uint32_t i = width; i > 0; i--)
		m->bits[m->given++] = value >> (i - 1) & 1;
}

static uint32_t
source_bit(const uint8_t *bytes, uint32_t at)
{
	return (bytes[at / 8] >> (7 - at % 8) & 1);
}

/*
 * Whether the write has reached the model's position with the model's bits
 * in the bytes they complete, and has touched no byte after those.
 */
static bool
agrees(const modeled_t *m)
{
	size_t whole = m->given / 8;

	if (m->write.position != m->given)
		return (false);
	for (uint32_t i = 0; i < 8 * whole; i++)
		if (source_bit(m->to, i) != m->bits[i])
			return (false);
	for (size_t i = whole; i < bytes_of(m->write.size); i++)
		if (m->to[i] != m->pattern)
			return (false);
	return (true);
}

/*
 * Ends the write and frees its buffer: whether it was complete, with the
 * model's bits and zeros after them.
 */
static bool
modeled_end(modeled_t *m)
{
	bool good = agrees(m) && smlm_bit_write_end(&m->write, m->to);

	for (uint32_t i = 0; good && i < 8 * bytes_of(m->write.size); i++)
		good = source_bit(m->to, i) == (i < m->given ? m->bits[i] : 0);
	free(m->to);
	return (good);
}

/* A source of extent bits; bytes apart by an odd step, so none repeats soon. */
static smlm_bit_source_t
source_new(uint32_t extent)
{
	uint8_t *bytes = smlm_unit_alloc(bytes_of(extent));

	for (size_t i = 0; i < bytes_of(extent); i++)
		bytes[i] = (uint8_t)(0x1d + 0x6b * i);
	return ((smlm_bit_source_t){ .bytes = bytes, .extent = extent });
}

static void
source_free(smlm_bit_source_t source)
{
	free((void *)(uintptr_t)source.bytes);
}

/* The chunks that an operation of length bits must take. */
static uint32_t
chunks_of(uint32_t length)
{
	return (length == 0 ? 1 : (length + CHUNK - 1) / CHUNK);
}

/*
 * Runs one bulk operation to its end, a copy where source is not NULL, the
 * model after it.  Whether every chunk but the last moved CHUNK bits, the
 * chunks were as many as they must be and the write agreed after each.
 */
static bool
bulk_agrees(modeled_t *m, const smlm_bit_source_t *source, uint32_t offset,
    uint32_t length)
{
	uint32_t chunks = 0;
	uint32_t done = 0;
	smlm_bulk_t result;

	do {
		uint32_t bits = length - done < CHUNK ? length - done : CHUNK;

		result = source != NULL ?
		    smlm_bit_write_copy(&m->write, m->to, *source, offset,
		    length) :
		    smlm_bit_write_zeros(&m->write, m->to, length);
		for (uint32_t i = 0; i < bits; i++)
			m->bits[m->given++] = source != NULL ?
			    (uint8_t)source_bit(source->bytes,
			    offset + done + i) : 0;
		done += bits;
		chunks++;
		if (result == SMLM_BULK_REFUSED || !agrees(m))
			return (false);
	} while (result == SMLM_BULK_MORE);
	return (done == length && chunks == chunks_of(length));
}

/* Every width at every bit of a byte, bits above the width set. */
static void
test_integers(smlm_unit_t *unit)
{
	const uint64_t value = UINT64_C(0xb5c3f0a596817e2d);
	modeled_t m;

	for (size_t p = 0; p < sizeof(patterns); p++)
		for (uint32_t lead = 0; lead < 8; lead++)
			for (uint32_t width = 1; width <= 64; width++) {
				modeled_begin(&m, lead + width + 3,
				    patterns[p]);
				if (lead > 0) {
					SMLM_CHECK(unit,
					    smlm_bit_write_integer(&m.write,
					    m.to, 0x55, lead));
					model_integer(&m, 0x55, lead);
				}
				SMLM_CHECK(unit, smlm_bit_write_integer(
				    &m.write, m.to, value, width));
				model_integer(&m, value, width);
				SMLM_CHECK(unit, agrees(&m));
				SMLM_CHECK(unit, smlm_bit_write_integer(
				    &m.write, m.to, 5, 3));
				model_integer(&m, 5, 3);
				SMLM_CHECK(unit, modeled_end(&m));
			}
}

/*
 * A bulk operation of every length up to two chunks and a byte more, at
 * every bit of a byte on either side, with a field before and after it.
 * from is the source's bit in its byte, or 8 for a fill with zeros.
 */
static bool
every_bulk_agrees(uint32_t from, uint8_t pattern)
{
	modeled_t m;

	for (uint32_t lead = 0; lead < 8; lead++)
		for (uint32_t length = 0; length <= 2 * CHUNK + 9; length++) {
			smlm_bit_source_t source = source_new(from + length);
			bool good;

			modeled_begin(&m, lead + length + 5, pattern);
			good = lead == 0 || smlm_bit_write_integer(&m.write,
			    m.to, 0x2a, lead);
			model_integer(&m, 0x2a, lead);
			good = good && bulk_agrees(&m,
			    from < 8 ? &source : NULL, from, length) &&
			    smlm_bit_write_integer(&m.write, m.to, 0x15, 5);
			model_integer(&m, 0x15, 5);
			good = modeled_end(&m) && good;
			source_free(source);
			if (!good)
				return (false);
		}
	return (true);
}

static void
test_copy(smlm_unit_t *unit)
{
	for (size_t p = 0; p < sizeof(patterns); p++)
		for (uint32_t from = 0; from < 8; from++)
			SMLM_CHECK(unit, every_bulk_agrees(from, patterns[p]));
}

static void
test_zeros(smlm_unit_t *unit)
{
	for (size_t p = 0; p < sizeof(patterns); p++)
		SMLM_CHECK(unit, every_bulk_agrees(8, patterns[p]));
}

/* Several operations in one value, sizes from a fixed linear congruence. */
static void
test_sequences(smlm_unit_t *unit)
{
	smlm_bit_source_t source = source_new(SOURCE_BITS);
	uint32_t state = 7;
	modeled_t m;

	for (uint32_t round = 0; round < 2000; round++) {
		uint32_t sizes[5];
		uint32_t total = 0;

		for (size_t i = 0; i < 5; i++) {
			state = state * UINT32_C(1664525) +
			    UINT32_C(1013904223);
			sizes[i] = i % 2 == 0 ? 1 + (state >> 16) % 64 :
			    (state >> 16) % (3 * CHUNK);
			total += sizes[i];
		}
		modeled_begin(&m, total, patterns[round % 2]);
		for (size_t i = 0; i < 5; i++) {
			uint64_t value = UINT64_C(0x9e3779b97f4a7c15) * round;

			if (i % 2 == 0) {
				SMLM_CHECK(unit, smlm_bit_write_integer(
				    &m.write, m.to, value, sizes[i]));
				model_integer(&m, value, sizes[i]);
			} else {
				SMLM_CHECK(unit, bulk_agrees(&m,
				    i == 1 ? &source : NULL, round % 97,
				    sizes[i]));
			}
		}
		SMLM_CHECK(unit, modeled_end(&m));
	}
	source_free(source);
}

/* Whether two writes hold the same figures. */
static bool
same_write(const smlm_bit_write_t *a, const smlm_bit_write_t *b)
{
	return (a->size == b->size && a->position == b->position &&
	    a->bulk_done == b->bulk_done && a->unfinished == b->unfinished);
}

/* A call past the end of the value writes nothing and changes nothing. */
static void
test_room(smlm_unit_t *unit)
{
	const uint32_t top = UINT32_MAX;
	smlm_bit_source_t source = source_new(SOURCE_BITS);
	smlm_bit_write_t before;
	modeled_t m;

	modeled_begin(&m, 20, 0xff);
	SMLM_CHECK(unit, smlm_bit_write_integer(&m.write, m.to, 0x1ab, 9));
	model_integer(&m, 0x1ab, 9);
	before = m.write;
	SMLM_CHECK(unit, !smlm_bit_write_integer(&m.write, m.to, 0, 12));
	SMLM_CHECK(unit, !smlm_bit_write_integer(&m.write, m.to, 0, 0));
	SMLM_CHECK(unit, !smlm_bit_write_integer(&m.write, m.to, 0, 65));
	SMLM_CHECK(unit, !smlm_bit_write_integer(&m.write, m.to, 0, top));
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source, 0, 12),
	    SMLM_BULK_REFUSED);
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source, 0,
	    top), SMLM_BULK_REFUSED);
	SMLM_CHECK_EQ(unit, smlm_bit_write_zeros(&m.write, m.to, 12),
	    SMLM_BULK_REFUSED);
	SMLM_CHECK_EQ(unit, smlm_bit_write_zeros(&m.write, m.to, top),
	    SMLM_BULK_REFUSED);
	SMLM_CHECK(unit, !smlm_bit_write_end(&m.write, m.to));
	SMLM_CHECK(unit, same_write(&m.write, &before));
	SMLM_CHECK(unit, agrees(&m));
	SMLM_CHECK(unit, bulk_agrees(&m, &source, 3, 11));
	SMLM_CHECK(unit, modeled_end(&m));
	source_free(source);
}

/*
 * A copy whose bits end one past the source's extent, or start past it, is
 * refused at the chunk that would read them, that chunk unwritten; one of
 * no bits passes at any offset.
 */
static void
test_extent(smlm_unit_t *unit)
{
	const uint32_t top = UINT32_MAX;
	smlm_bit_source_t source = source_new(CHUNK + 13);
	smlm_bit_write_t before;
	modeled_t m;

	modeled_begin(&m, 3 * CHUNK, 0x00);
	before = m.write;
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source, 6, 0),
	    SMLM_BULK_DONE);
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source, top,
	    0), SMLM_BULK_DONE);
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source,
	    CHUNK + 13, 1), SMLM_BULK_REFUSED);
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source,
	    CHUNK + 14, 1), SMLM_BULK_REFUSED);
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source,
	    CHUNK + 6, 8), SMLM_BULK_REFUSED);
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source, top,
	    2), SMLM_BULK_REFUSED);
	SMLM_CHECK(unit, same_write(&m.write, &before));
	SMLM_CHECK(unit, agrees(&m));

	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source, 0,
	    CHUNK + 14), SMLM_BULK_MORE);
	for (uint32_t i = 0; i < CHUNK; i++)
		m.bits[m.given++] = (uint8_t)source_bit(source.bytes, i);
	before = m.write;
	SMLM_CHECK_EQ(unit, smlm_bit_write_copy(&m.write, m.to, source, 0,
	    CHUNK + 14), SMLM_BULK_REFUSED);
	SMLM_CHECK(unit, same_write(&m.write, &before));
	SMLM_CHECK(unit, agrees(&m));
	free(m.to);
	source_free(source);
}

/* A width past 64 is refused where the value has room for it. */
static void
test_width(smlm_unit_t *unit)
{
	modeled_t m;

	modeled_begin(&m, 200, 0x00);
	SMLM_CHECK(unit, !smlm_bit_write_integer(&m.write, m.to, 1, 65));
	SMLM_CHECK(unit, !smlm_bit_write_integer(&m.write, m.to, 1, 200));
	SMLM_CHECK(unit, agrees(&m));
	free(m.to);
}

/*
 * While an operation has a chunk left, the write takes no integer, does not
 * end, and refuses the operation with a length below what is done.
 */
static void
test_operation_under_way(smlm_unit_t *unit)
{
	smlm_bit_write_t before;
	modeled_t m;

	modeled_begin(&m, CHUNK + 8, 0xff);
	SMLM_CHECK_EQ(unit, smlm_bit_write_zeros(&m.write, m.to, CHUNK + 8),
	    SMLM_BULK_MORE);
	for (uint32_t i = 0; i < CHUNK; i++)
		m.bits[m.given++] = 0;
	before = m.write;
	SMLM_CHECK(unit, !smlm_bit_write_integer(&m.write, m.to, 1, 8));
	SMLM_CHECK(unit, !smlm_bit_write_end(&m.write, m.to));
	SMLM_CHECK_EQ(unit, smlm_bit_write_zeros(&m.write, m.to, CHUNK - 1),
	    SMLM_BULK_REFUSED);
	SMLM_CHECK(unit, same_write(&m.write, &before));
	SMLM_CHECK(unit, agrees(&m));
	free(m.to);
}

/* A value of no bits is complete at once and stores nothing. */
static void
test_empty(smlm_unit_t *unit)
{
	smlm_bit_write_t write = smlm_bit_write_begin(0);
	uint8_t byte = 0xa5;

	SMLM_CHECK(unit, !smlm_bit_write_integer(&write, &byte, 0, 1));
	SMLM_CHECK_EQ(unit, smlm_bit_write_zeros(&write, &byte, 0),
	    SMLM_BULK_DONE);
	SMLM_CHECK(unit, smlm_bit_write_end(&write, &byte));
	SMLM_CHECK_EQ(unit, byte, 0xa5);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_integers),
	SMLM_UNIT_CASE(test_copy),
	SMLM_UNIT_CASE(test_zeros),
	SMLM_UNIT_CASE(test_sequences),
	SMLM_UNIT_CASE(test_room),
	SMLM_UNIT_CASE(test_extent),
	SMLM_UNIT_CASE(test_width),
	SMLM_UNIT_CASE(test_operation_under_way),
	SMLM_UNIT_CASE(test_empty),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
