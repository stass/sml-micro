/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The place of the walk that packs a message, and that of the walk that decodes
 * one: all that the next step needs beside the message's codec table, the
 * object memory of the process and, for the second, the record.
 */

#ifndef SMLM_MESSAGE_PLACE_H
#define SMLM_MESSAGE_PLACE_H

#include <stdbool.h>
#include <stdint.h>

#include "smlm_codec.h"

/* The table of an admitted descriptor: its first word and their count. */
typedef struct smlm_codec_table smlm_codec_table_t;

struct smlm_codec_table {
	const uint8_t	*words;
	uint32_t	 end;
};

/*
 * The pointers are into the sender's slots, its object memory and the image,
 * none of which moves or changes while the walk is under way, since no other
 * step of the process runs until it has ended.
 *
 * at: the next word of the codec table.
 * from: the next slot of the value.
 * to: where the next byte of the record goes.
 * room: the bytes that the encoding may still take.
 * unjudged: the bytes of a text, the last ones written, that are not judged yet.
 * by_columns: whether the next step goes on taking elements of the open vector
 *   by columns; at is then the word where their run starts.
 * left, stride, plain: of the open vector, the elements left, the one being
 *   walked among them, the bytes of one in memory and those of a plain one on
 *   the wire, 0 for any other.  left is 0 while no vector is open.  A vector's
 *   element holds no object, so a vector is the innermost of the open objects.
 * depth, after: the open objects, and for each the slot after its reference.
 */
typedef struct smlm_message_place smlm_message_place_t;

struct smlm_message_place {
	uint32_t	 at;
	uint32_t	 room;
	uint32_t	 unjudged;
	bool		 by_columns;
	uint32_t	 left;
	uint32_t	 stride;
	uint32_t	 plain;
	uint32_t	 depth;
	const uint8_t	*from;
	uint8_t		*to;
	const uint8_t	*after[SMLM_CODEC_DECODED_OBJECTS];
};

/*
 * The same of a decode, whose pointers are into the receiver's slots and the
 * open objects of its room, which stay where they are as above.
 *
 * at: the next word of the codec table.
 * bytes_left: those of the record that are not read yet, its last ones.
 * by_columns: whether the next step goes on taking elements of the open vector
 *   by columns; at is then the word where their run starts.
 * elements, stride, plain: of the open vector, the elements left, the one being
 *   decoded among them, the slots of one and the wire bytes of a plain one, 0
 *   for any other.  elements is 0 while no vector is open, and an open one is
 *   the innermost of the open objects.
 * finished, open: the words of the object memory after the finished objects
 *   and of the innermost open one (smlm_batch_t).
 * depth, after: the open objects, and for each the slot after its reference.
 * to: the next slot of the value.
 */
typedef struct smlm_decode_place smlm_decode_place_t;

struct smlm_decode_place {
	uint32_t	 at;
	uint32_t	 bytes_left;
	bool		 by_columns;
	uint32_t	 elements;
	uint32_t	 stride;
	uint32_t	 plain;
	uint32_t	 finished;
	uint32_t	 open;
	uint32_t	 depth;
	uint32_t	*to;
	uint32_t	*after[SMLM_CODEC_DECODED_OBJECTS];
};

#endif /* !SMLM_MESSAGE_PLACE_H */
