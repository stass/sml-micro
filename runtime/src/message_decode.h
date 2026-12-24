/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The codec of messages, the receiving side: the decoder that makes a value
 * of the bytes of a record, where they lie in the two pieces of a mailbox's
 * ring, in the slots and the heap or the innermost region of the receiver.
 *
 * It is memory safe on any bytes, whoever wrote them: it reads nothing outside
 * the record, writes nothing outside the slots and the room it was given, and
 * publishes the objects of a record all together, or none of one it refuses.
 * It judges structure alone: the number of a constructor, a length against
 * the record and the room, and that the record ends with the value.  It
 * judges no text, which the walk that sized the value has judged, and no
 * number, which may be any bytes.
 *
 * It follows a table of admitted code and nothing else, and does not test
 * again what admission proved of it: that a run writes exactly the slots of
 * what it lies in, and how many objects are open at once.
 *
 * Every word of a received value is of the receiver's memory or its image: a
 * view is of a byte string that the decode creates, never of the ring, and a
 * constructor without a payload is a constant of the image.
 */

#ifndef SMLM_MESSAGE_DECODE_H
#define SMLM_MESSAGE_DECODE_H

#include <stdint.h>

#include "message_place.h"
#include "object.h"

/*
 * The bytes of one record: the first first_bytes of them at first and the rest
 * at second, which is not read where the record fits in first.  first_bytes may
 * be more than bytes, as the ring's end may lie past the record's.
 */
typedef struct smlm_record smlm_record_t;

struct smlm_record {
	const uint8_t	*first;
	const uint8_t	*second;
	uint32_t	 first_bytes;
	uint32_t	 bytes;
};

typedef enum smlm_decoding {
	/* The slots hold the value, and its objects exist. */
	SMLM_DECODED = 1,
	/* The units are spent: another step goes on from the place. */
	SMLM_DECODING_GOES_ON,
	/*
	 * An operation is pending or a build is open (Bounds), or the words of
	 * smlm_message_words() are not free (HeapLimit, or RegionLimit in the
	 * scratch).  The record was not read and no slot was written.
	 */
	SMLM_DECODING_BUSY,
	SMLM_DECODING_NO_ROOM,
	/*
	 * The bytes are no encoding of a value of the type, which no send can
	 * have written.  No object exists, but the slots may hold words that name
	 * one: the process neither runs again nor is collected.
	 */
	SMLM_DECODING_BAD_RECORD,
} smlm_decoding_t;

/*
 * The room of a decode: the most words that the objects of a message of the
 * descriptor take, headers included, or 0 where no message of it holds an
 * object.  A receive into the heap reserves them before it waits.  A number
 * that is no descriptor's has none.
 */
uint32_t	smlm_message_words(const smlm_code_t *code,
    uint32_t descriptor);

/*
 * A decode while a step of it runs: its table and the words of the room, the
 * units of work the step has left, which the caller sets (walk_units.h), where
 * the next bytes of the record lie, the batch, and its place, which is all that
 * is kept from one step to the next.
 */
typedef struct smlm_decode_walk smlm_decode_walk_t;

struct smlm_decode_walk {
	smlm_codec_table_t	 table;
	uint32_t		 words;
	uint32_t		 units;
	uint32_t		 piece;	/* bytes left at from before second */
	const uint8_t		*from;
	const uint8_t		*second;
	smlm_batch_t		 batch;
	smlm_decode_place_t	 place;
};

/*
 * A step of the decode, of at most w->units units, which it takes off as spent.
 * With SMLM_ISA_WALK_UNITS of them every step but the last makes progress, and
 * the units that a value takes do not tell where its record lies.
 *
 * The first is that of the record into slots, as many as the descriptor of the
 * code of objects states, and into objects of space, the heap or the scratch.
 * A descriptor of no objects asks nothing of the object memory.  No collection
 * runs and nothing is allocated but in the room, so once the first step has
 * tested that only the record decides.  The next is that of the decode begun
 * with the same arguments that came to place: the same bytes, whose pieces may
 * lie elsewhere.  Until a step has answered SMLM_DECODED no object exists, and
 * the slots may hold words that name one, so nothing reads them.  There is no
 * room to give back afterwards: a decode takes the words of the objects it
 * published and no others.
 *
 * The steps copy each byte of the record at most once, but for one element of a
 * vector where the pieces meet, and write the words of each constructor's
 * object twice.  They visit at most SMLM_CODEC_VISITS_PER_BYTE entries of the
 * table for each byte read and SMLM_CODEC_VISITS_PER_OBJECT for each object,
 * whatever the outcome, and one more where that one ends a step.
 */
[[nodiscard]] smlm_decoding_t	smlm_message_decode_first(
    smlm_decode_walk_t *w, smlm_objects_t *objects, smlm_space_kind_t space,
    uint32_t descriptor, const smlm_record_t *record, uint32_t *slots);
[[nodiscard]] smlm_decoding_t	smlm_message_decode_next(smlm_decode_walk_t *w,
    smlm_objects_t *objects, smlm_space_kind_t space, uint32_t descriptor,
    const smlm_record_t *record, const smlm_decode_place_t *place);

#endif /* !SMLM_MESSAGE_DECODE_H */
