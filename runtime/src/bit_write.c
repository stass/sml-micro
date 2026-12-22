/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The write of a value of bits (bit_write.h).  Every size is tested here
 * before a byte moves, in chunk_of(), lies_inside() and
 * smlm_bit_write_integer(); the helpers below them move bits that a test
 * has passed.
 *
 * The seeded faults SMLM_BIT_WRITE_SEED_* each remove one property, for the
 * tests that must notice.
 */

#include <stdbool.h>
#include <stdint.h>

#include "bit_write.h"

static_assert(SMLM_ISA_BULK_CHUNK > 0, "a chunk advances its operation");

/* The bits left in the byte at the write's position: 8 at its start. */
static uint32_t
byte_room(const smlm_bit_write_t *write)
{
	return (8 - write->position % 8);
}

/*
 * Gives the write the low count bits of value, which fit both the byte at
 * its position and the value, and stores the byte if they complete it.
 */
static void
put_bits(smlm_bit_write_t *write, uint8_t *to, uint32_t value, uint32_t count)
{
	uint32_t room = byte_room(write);
	uint32_t bits = value & ((UINT32_C(1) << count) - 1);

	write->unfinished |= (uint8_t)(bits << (room - count));
	if (count == room) {
#ifdef SMLM_BIT_WRITE_SEED_MERGE_STORAGE
		to[write->position / 8] |= write->unfinished;
#else
		to[write->position / 8] = write->unfinished;
#endif
		write->unfinished = 0;
	}
	write->position += count;
}

/* The count bits of bytes from bit at, 0 to 8 of them, in the low bits. */
static uint32_t
get_bits(const uint8_t *bytes, uint32_t at, uint32_t count)
{
	uint32_t skipped = at % 8;
	uint32_t held;

	if (count == 0)
		return (0);
	held = (uint32_t)bytes[at / 8] << 8;
	if (skipped + count > 8)
		held |= bytes[at / 8 + 1];
	return (held >> (16 - skipped - count) & ((UINT32_C(1) << count) - 1));
}

/*
 * Copies count whole bytes to a write at the start of a byte, from bytes at
 * bit at, any bit of a byte.
 */
static void
copy_bytes(smlm_bit_write_t *write, uint8_t *to, const uint8_t *bytes,
    uint32_t at, uint32_t count)
{
	uint8_t *destination = to + write->position / 8;

	if (at % 8 == 0) {
		/* The toolchain or the port supplies memcpy and memset. */
		__builtin_memcpy(destination, bytes + at / 8, count);
	} else {
		for (uint32_t i = 0; i < count; i++)
			destination[i] = (uint8_t)get_bits(bytes, at + 8 * i,
			    8);
	}
	write->position += 8 * count;
}

/* A chunk of a bulk operation: its bits, and whether it is the last. */
typedef struct {
	uint32_t	bits;
	bool		last;
} chunk_t;

/*
 * Decides the next chunk of an operation of length bits.  False when what
 * is left of the operation passes the end of the value.
 */
static bool
chunk_of(const smlm_bit_write_t *write, uint32_t length, chunk_t *chunk)
{
	uint32_t limit = SMLM_BULK_CHUNK_BITS;
	uint32_t left;

	if (length < write->bulk_done)
		return (false);
	left = length - write->bulk_done;
#ifndef SMLM_BIT_WRITE_SEED_NO_ROOM_TEST
	if (left > write->size - write->position)
		return (false);
#endif
#ifdef SMLM_BIT_WRITE_SEED_ALIGNED_CHUNKS
	limit -= write->position % 8;
#endif
	chunk->last = left <= limit;
	chunk->bits = chunk->last ? left : limit;
#ifdef SMLM_BIT_WRITE_SEED_LAST_SHORT
	/* The last chunk drops its bits past a whole byte. */
	if (chunk->last)
		chunk->bits -= left % 8;
#endif
	return (true);
}

/* Records that chunk is written. */
static smlm_bulk_t
chunk_done(smlm_bit_write_t *write, chunk_t chunk)
{
	if (chunk.last) {
		write->bulk_done = 0;
		return (SMLM_BULK_DONE);
	}
	write->bulk_done += chunk.bits;
	return (SMLM_BULK_MORE);
}

/* Whether the count bits from bit at lie inside an extent. */
static bool
lies_inside(uint64_t at, uint32_t count, uint32_t extent)
{
#ifdef SMLM_BIT_WRITE_SEED_START_ONLY
	count = 0;
#endif
	return (at <= extent && count <= extent - at);
}

smlm_bit_write_t
smlm_bit_write_begin(uint32_t size)
{
	return ((smlm_bit_write_t){ .size = size });
}

bool
smlm_bit_write_integer(smlm_bit_write_t *write, uint8_t *to, uint64_t value,
    uint32_t width)
{
	if (write->bulk_done != 0 || width < 1 || width > 64 ||
	    width > write->size - write->position)
		return (false);
	while (width > 0) {
		uint32_t room = byte_room(write);
		uint32_t count = width < room ? width : room;

		width -= count;
		put_bits(write, to, (uint32_t)(value >> width), count);
	}
	return (true);
}

smlm_bulk_t
smlm_bit_write_copy(smlm_bit_write_t *write, uint8_t *to,
    smlm_bit_source_t source, uint32_t offset, uint32_t length)
{
	uint64_t start = (uint64_t)offset + write->bulk_done;
	chunk_t chunk;
	uint32_t at;
	uint32_t head;
	uint32_t bytes;
	uint32_t tail;

	if (!chunk_of(write, length, &chunk))
		return (SMLM_BULK_REFUSED);
	if (chunk.bits == 0)
		return (chunk_done(write, chunk));
	if (!lies_inside(start, chunk.bits, source.extent))
		return (SMLM_BULK_REFUSED);

	/* To the end of the destination's byte, whole bytes, the rest. */
	at = (uint32_t)start;
	head = byte_room(write) % 8;
	if (head > chunk.bits)
		head = chunk.bits;
	bytes = (chunk.bits - head) / 8;
	tail = (chunk.bits - head) % 8;
	put_bits(write, to, get_bits(source.bytes, at, head), head);
	copy_bytes(write, to, source.bytes, at + head, bytes);
	put_bits(write, to, get_bits(source.bytes, at + head + 8 * bytes, tail),
	    tail);
	return (chunk_done(write, chunk));
}

smlm_bulk_t
smlm_bit_write_zeros(smlm_bit_write_t *write, uint8_t *to, uint32_t length)
{
	chunk_t chunk;
	uint32_t head;
	uint32_t bytes;

	if (!chunk_of(write, length, &chunk))
		return (SMLM_BULK_REFUSED);
	head = byte_room(write) % 8;
	if (head > chunk.bits)
		head = chunk.bits;
	bytes = (chunk.bits - head) / 8;
	put_bits(write, to, 0, head);
	__builtin_memset(to + write->position / 8, 0, bytes);
	write->position += 8 * bytes;
	put_bits(write, to, 0, (chunk.bits - head) % 8);
	return (chunk_done(write, chunk));
}

bool
smlm_bit_write_end(const smlm_bit_write_t *write, uint8_t *to)
{
	if (write->position != write->size)
		return (false);
	if (write->size % 8 != 0)
		to[write->size / 8] = write->unfinished;
	return (true);
}
