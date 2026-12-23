/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The words of a codec table as admission (schemas.c) and the walks over a
 * message (codec.c) read them: where a table starts, a field of a word, a
 * leaf by the number that names it and the bytes of a datatype's tag.
 */

#ifndef SMLM_CODEC_TABLE_H
#define SMLM_CODEC_TABLE_H

#include <stdbool.h>
#include <stdint.h>

#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"

/* The word of the section that the record at record says its table starts at. */
static inline uint32_t
smlm_descriptor_table(const uint8_t *record)
{
	return (smlm_load_le(record + SMLM_IMAGE_MESSAGE_DESCRIPTOR_TABLE_OFFSET,
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_TABLE_SIZE));
}

/* The field name of word, a word of a table. */
static inline uint32_t
smlm_table_field(uint32_t word, smlm_image_word_field_t name)
{
	smlm_image_word_field_info_t info = { .width = 0 };

	(void)smlm_image_word_field_lookup(name, &info);
	return (smlm_bits(word, info.shift, info.width));
}

/*
 * What the leaf that a word of a table names is on the wire and in slots;
 * false for a number that names none.
 */
static inline bool
smlm_table_leaf(uint32_t names, smlm_codec_leaf_info_t *info)
{
	static_assert(SMLM_IMAGE_TABLE_LEAF_COUNT + 2 == SMLM_CODEC_LEAF_COUNT,
	    "a table names every leaf but unit and the vector");
#define	LEAF(name)							\
	case SMLM_IMAGE_TABLE_LEAF_##name:				\
		return (smlm_codec_leaf_lookup(SMLM_CODEC_LEAF_##name, info))

	switch (names) {
	LEAF(U8);
	LEAF(I8);
	LEAF(CHAR);
	LEAF(U16);
	LEAF(I16);
	LEAF(U32);
	LEAF(I32);
	LEAF(U64);
	LEAF(I64);
	LEAF(F32);
	LEAF(REAL);
	LEAF(PID);
	LEAF(SERVICE);
	LEAF(REPLY_TO);
	LEAF(BYTES);
	LEAF(STRING);
	default:
		return (false);
	}
#undef	LEAF
}

/* The bytes of the tag of a datatype of so many constructors. */
static inline uint32_t
smlm_tag_bytes(uint32_t constructors)
{
	return (constructors <= 1 ? 0 : constructors <= 256 ? 1 : 2);
}

#endif /* !SMLM_CODEC_TABLE_H */
