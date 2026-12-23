/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The place of the walk that packs a message: all that its next step needs
 * beside the message's codec table and the sender's object memory.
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

#endif /* !SMLM_MESSAGE_PLACE_H */
