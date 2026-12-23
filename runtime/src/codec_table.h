/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The words of a codec table as admission (schemas.c), the walks over a value
 * (codec.c) and the decoder (message_decode.c) read them: where a table lies,
 * a word and a field of it, a leaf by the number that names it, a datatype's
 * entry and the bytes of its tag, and the columns of a plain element, one of
 * numbers and tags alone.
 */

#ifndef SMLM_CODEC_TABLE_H
#define SMLM_CODEC_TABLE_H

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
    "smlm_load_word() is the little-endian number in its bytes");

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

/* The leaves that a table names, each by its name in both generated tables. */
#define	SMLM_TABLE_LEAVES(LEAF)						\
	LEAF(U8) LEAF(I8) LEAF(CHAR) LEAF(U16) LEAF(I16) LEAF(U32) LEAF(I32) \
	LEAF(U64) LEAF(I64) LEAF(F32) LEAF(REAL) LEAF(PID) LEAF(SERVICE)	\
	LEAF(REPLY_TO) LEAF(BYTES) LEAF(STRING)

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
		return (smlm_codec_leaf_lookup(SMLM_CODEC_LEAF_##name, info));

	switch (names) {
	SMLM_TABLE_LEAVES(LEAF)
	default:
		return (false);
	}
#undef	LEAF
}

/*
 * The figures of a leaf that a walk reads at each visit: its bytes on the
 * wire, whether it is a string of bytes, whose first slot takes a reference,
 * and whether a number narrower than a slot is extended by its sign.
 */
typedef struct smlm_wire_leaf smlm_wire_leaf_t;

struct smlm_wire_leaf {
	uint8_t	bytes;
	bool	string;
	bool	sign;
};

static inline smlm_wire_leaf_t
smlm_wire_leaf(uint32_t names)
{
	smlm_codec_leaf_info_t info = { .bytes = 0, .slots = "" };

#define	LEAF(name)							\
	case SMLM_IMAGE_TABLE_LEAF_##name:				\
		(void)smlm_codec_leaf_lookup(SMLM_CODEC_LEAF_##name, &info); \
		return ((smlm_wire_leaf_t){ .bytes = (uint8_t)info.bytes, \
		    .string = info.slots[0] == 'r',			\
		    .sign = info.extension == SMLM_CODEC_EXTENSION_SIGN });

	switch (names) {
	SMLM_TABLE_LEAVES(LEAF)
	default:
		return ((smlm_wire_leaf_t){ .bytes = 0 });
	}
#undef	LEAF
}

/* The bytes of the tag of a datatype of so many constructors. */
static inline uint32_t
smlm_tag_bytes(uint32_t constructors)
{
	return (constructors <= 1 ? 0 : constructors <= 256 ? 1 : 2);
}

/* The table of an admitted descriptor: its first word and their count. */
typedef struct smlm_codec_table smlm_codec_table_t;

struct smlm_codec_table {
	const uint8_t	*words;
	uint32_t	 end;
};

/* The record of a descriptor, which messages holds. */
static inline const uint8_t *
smlm_descriptor_record(const smlm_messages_t *messages, uint32_t descriptor)
{
	return (messages->section + SMLM_IMAGE_SCHEMA_HEAD_SIZE +
	    (size_t)descriptor * SMLM_IMAGE_MESSAGE_DESCRIPTOR_SIZE);
}

/* The table of a descriptor, which messages holds. */
static inline smlm_codec_table_t
smlm_codec_table_of(const smlm_messages_t *messages, uint32_t descriptor)
{
	const uint32_t start = smlm_descriptor_table(
	    smlm_descriptor_record(messages, descriptor));
	const uint32_t stop = descriptor + 1 < messages->count ?
	    smlm_descriptor_table(smlm_descriptor_record(messages,
	    descriptor + 1)) : messages->words;

	return ((smlm_codec_table_t){ .words = messages->section +
	    (size_t)start * SMLM_IMAGE_WORD_BYTES, .end = stop - start });
}

static inline uint32_t
smlm_table_word(smlm_codec_table_t table, uint32_t at)
{
	return (smlm_load_word(table.words +
	    (size_t)at * SMLM_IMAGE_WORD_BYTES));
}

/* What the word at names: a shape, a leaf or a word of the table. */
static inline uint32_t
smlm_table_names(smlm_codec_table_t table, uint32_t at)
{
	return (smlm_table_field(smlm_table_word(table, at),
	    SMLM_IMAGE_WORD_FIELD_NAMES));
}

/*
 * A datatype's entry: its representation, its constructors, the slots of a
 * flat one or one more than the constructor that null stands for, and the word
 * of its first alternative.
 */
typedef struct smlm_datatype smlm_datatype_t;

struct smlm_datatype {
	uint32_t	representation;
	uint32_t	constructors;
	uint32_t	stated;
	uint32_t	first;
};

/* The datatype whose word is word, at entry. */
static inline smlm_datatype_t
smlm_table_datatype(smlm_codec_table_t table, uint32_t entry, uint32_t word)
{
	const uint32_t size = smlm_table_word(table, entry + 1);
	const uint32_t stated = smlm_table_field(size,
	    SMLM_IMAGE_WORD_FIELD_SLOTS_OR_NULL);
	const uint32_t representation = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_REPRESENTATION);
	const bool flat = representation == SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;

	return ((smlm_datatype_t){
		.representation = representation,
		.constructors = smlm_table_field(size,
		    SMLM_IMAGE_WORD_FIELD_CONSTRUCTORS),
		.stated = stated,
		/* A flat one's layout, a bit for each slot, comes before them. */
		.first = entry + 2 + (!flat ? 0 :
		    (stated + SMLM_IMAGE_BITMAP_WORD_BITS - 1) /
		    SMLM_IMAGE_BITMAP_WORD_BITS),
	});
}

/*
 * The bytes of an element that lie in the vector as they do on the wire, all
 * of them one leaf's, or 0: those of a packed element, and those of a number
 * that fills its slots.  run is the word the element's run starts at, slots the
 * slots of an element and width the bytes of a packed one, or 0.
 */
static inline uint32_t
smlm_verbatim_bytes(smlm_codec_table_t table, uint32_t run, uint32_t slots,
    uint32_t width)
{
	const uint32_t memory = width > 0 ? width : slots * SMLM_CODEC_SLOT_BYTES;
	const uint32_t word = smlm_table_word(table, run);
	uint32_t bytes;

	if (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND) !=
	    SMLM_IMAGE_RUN_KIND_LEAF)
		return (0);
	bytes = smlm_wire_leaf(smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES)).bytes;
	/* As many bytes as the element has leave no room for another entry. */
	return (bytes == memory ? memory : 0);
}

/*
 * An entry whose every value is as many bytes on the wire and slots in memory,
 * and holds no reference: a number, or a datatype of a tag alone, whose
 * constructors have no payload slots.  An element of such entries alone is
 * plain: the walks take the elements of its vector a column at a time.
 */
typedef struct smlm_column smlm_column_t;

struct smlm_column {
	uint32_t	bytes;
	uint32_t	slots;
	uint32_t	constructors;	/* of a tag; 0 for a number */
	bool		sign;		/* extended by its sign */
};

/*
 * The column of the entry at *at, which then names the next one; false,
 * changing nothing, for an end mark and an entry that is no column.
 */
static inline bool
smlm_column_next(smlm_codec_table_t table, uint32_t *at, smlm_column_t *column)
{
	const uint32_t word = smlm_table_word(table, *at);
	const uint32_t names = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES);
	const uint32_t kind = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_RUN_KIND);
	smlm_wire_leaf_t leaf;
	smlm_datatype_t type;

	if (kind == SMLM_IMAGE_RUN_KIND_LEAF) {
		leaf = smlm_wire_leaf(names);
		if (leaf.string)
			return (false);
		*column = (smlm_column_t){ .bytes = leaf.bytes,
		    .slots = (leaf.bytes + SMLM_CODEC_SLOT_BYTES - 1U) /
		    SMLM_CODEC_SLOT_BYTES, .sign = leaf.sign };
		*at += 1;
		return (true);
	}
	if (kind != SMLM_IMAGE_RUN_KIND_DATATYPE)
		return (false);
	type = smlm_table_datatype(table, *at, word);
	if (type.representation != SMLM_IMAGE_TABLE_REPRESENTATION_FLAT ||
	    type.stated != 1)
		return (false);
	*column = (smlm_column_t){ .bytes = smlm_tag_bytes(type.constructors),
	    .slots = 1, .constructors = type.constructors };
	*at = names;
	return (true);
}

/*
 * The wire bytes of an element that is plain, or 0; run and slots are as above.
 * A slot takes a byte or more, so an element of more slots than the most bytes
 * that are left does not lie in them, and is 0 without a look at its run: the
 * entries read here are paid for by bytes, as every visit is.
 */
static inline uint32_t
smlm_plain_bytes(smlm_codec_table_t table, uint32_t run, uint32_t slots,
    uint32_t most)
{
	uint32_t at = run, bytes = 0;
	smlm_column_t column;

	if (slots > most)
		return (0);
	while (smlm_column_next(table, &at, &column))
		bytes += column.bytes;
	return (smlm_table_field(smlm_table_word(table, at),
	    SMLM_IMAGE_WORD_FIELD_RUN_KIND) == SMLM_IMAGE_RUN_KIND_END ?
	    bytes : 0);
}

#endif /* !SMLM_CODEC_TABLE_H */
