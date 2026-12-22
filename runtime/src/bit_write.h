/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The write of a value of bits, from its first bit to its last: integers of
 * at most 64 bits, each in one call, and bulk operations, a copy or a fill
 * with zeros, in chunks.  The bits of a byte run from bit 7 down.
 *
 * The write holds figures and no address, so it can stop between any two
 * calls.  The rest is its caller's:
 *
 * - room for the whole value, taken first, and at each call where the
 *   value's first byte lies, apart from every source;
 * - the start bit of every word that a call may store into, cleared;
 * - in an object, the bytes from the value's last byte to the end of its
 *   word, zeroed: a value written into a block has no such word, so the
 *   write stores nothing beyond the value;
 * - after a refusal, the write abandoned and its value never shown.
 *
 * It never reads the destination.  A byte is stored once, whole, by the
 * call that gives its last bit; until then its bits are part of the write.
 * So the value's bytes depend on nothing that their storage held.
 *
 * Every size may come from an image that no compiler made: a call that
 * would pass the end of the value, or read outside its source, does nothing
 * and says so.  The chunks of an operation before it stay written.
 */

#ifndef SMLM_BIT_WRITE_H
#define SMLM_BIT_WRITE_H

#include <stdbool.h>
#include <stdint.h>

#include "smlm_isa.h"

/*
 * The bits a chunk moves, the last of an operation excepted: whole words,
 * so an operation that starts on a word does so at every chunk.
 */
#define SMLM_BULK_CHUNK_BITS \
	(SMLM_ISA_BULK_CHUNK * (uint32_t)SMLM_ISA_SLOT_BITS)

/* All in bits; smlm_bit_write_begin() makes one. */
typedef struct smlm_bit_write smlm_bit_write_t;

struct smlm_bit_write {
	uint32_t	size;		/* of the whole value */
	uint32_t	position;	/* bits given so far, at most size */
	uint32_t	bulk_done;	/* of the bulk operation under way */
	uint8_t		unfinished;	/* the byte at position, zero beyond */
};

/* What a chunk of a bulk operation did. */
typedef enum smlm_bulk {
	SMLM_BULK_MORE = 1,	/* the same operation has a chunk left */
	SMLM_BULK_DONE,
	SMLM_BULK_REFUSED,	/* nothing written, the write unchanged */
} smlm_bulk_t;

/* The bits a copy reads: extent bits that begin at bit 7 of bytes[0]. */
typedef struct smlm_bit_source smlm_bit_source_t;

struct smlm_bit_source {
	const uint8_t	*bytes;
	uint32_t	 extent;
};

/* The write of a value of size bits, at its first bit. */
smlm_bit_write_t smlm_bit_write_begin(uint32_t size);

/*
 * Writes the low width bits of value, the most significant first.  False,
 * the write unchanged, when width is not 1 to 64 or passes the end of the
 * value, or a bulk operation has a chunk left.
 */
bool		smlm_bit_write_integer(smlm_bit_write_t *write, uint8_t *to,
    uint64_t value, uint32_t width);

/*
 * One chunk of a bulk operation of length bits: a copy of the length bits
 * of source from bit offset, or zeros.  An operation of n bits takes
 * max(1, ceil(n / SMLM_BULK_CHUNK_BITS)) chunks, counted from its first
 * bit whatever the alignment of either side.  The caller repeats the same
 * call, its length and offset unchanged, until it is not SMLM_BULK_MORE.
 *
 * Each chunk tests the bits it reads against the extent it is given, so the
 * caller finds the source again for each.  A chunk of no bits reads nothing
 * and tests nothing.
 */
smlm_bulk_t	smlm_bit_write_copy(smlm_bit_write_t *write, uint8_t *to,
    smlm_bit_source_t source, uint32_t offset, uint32_t length);
smlm_bulk_t	smlm_bit_write_zeros(smlm_bit_write_t *write, uint8_t *to,
    uint32_t length);

/*
 * Ends the write: stores a last byte that the value ends inside, the rest of
 * it zero.  False, storing nothing, when the value is not complete, as it is
 * not while a bulk operation has a chunk left.
 */
bool		smlm_bit_write_end(const smlm_bit_write_t *write, uint8_t *to);

#endif
