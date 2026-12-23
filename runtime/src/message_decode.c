/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The decoder of a record (message_decode.h).
 *
 * It follows the codec table forward, an entry at a time, with the place of
 * the next slot to write, as the walk over a value does.  A run in place goes
 * on in the slots it was in, so only an open object keeps a record of where
 * its reference goes.  Every read of the record is by take_bytes(),
 * which tests the bytes left in both pieces together, or of a run that
 * take_run() found whole in one piece, and every object is of the batch, which
 * tests the room.
 *
 * The seeded faults (test/CMakeLists.txt), each caught by a test:
 *   SMLM_DECODE_SEED_ONE_PIECE tests a length against the first piece alone;
 *   SMLM_DECODE_SEED_VIEW_OF_RING names the ring's bytes in a view;
 *   SMLM_DECODE_SEED_CLOSED_EARLY closes an object before its fields;
 *   SMLM_DECODE_SEED_ANY_CONSTRUCTOR takes the number after the last;
 *   SMLM_DECODE_SEED_UNUSED_KEPT leaves unused slots as the storage had them;
 *   SMLM_DECODE_SEED_SLOT_PAST writes the slot after the message's;
 *   SMLM_DECODE_SEED_PUBLISHED_EARLY publishes before the test for bytes left;
 *   SMLM_DECODE_SEED_SIGN_LOST extends no number of a column by its sign.
 */

#include "message_decode.h"

#include "admission.h"
#include "codec_table.h"
#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"

enum {
	SLOT = SMLM_CODEC_SLOT_BYTES,
	VIEW_SLOTS = 3,		/* the owner, the bit offset, the bit length */
	BYTE_BITS = 8,
};

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
    "a number's first bytes in a slot are those of its encoding");

/*
 * An open object: the slot after its reference, and for a vector the elements
 * left, the one being decoded among them, with the slots of one and the wire
 * bytes of a plain one, 0 for any other.  A constructor's object has none.
 */
typedef struct level level_t;

struct level {
	uint32_t	*after;
	uint32_t	 left;
	uint32_t	 stride;
	uint32_t	 plain;
};

typedef struct decoder decoder_t;

struct decoder {
	smlm_codec_table_t	 table;
	uint32_t		 at;	/* the next word of the table */
	uint32_t		 left;	/* bytes of the record, in both pieces */
	uint32_t		 piece;	/* bytes left at from before second */
	const uint8_t		*from;
	const uint8_t		*second;
	uint32_t		*to;	/* the next slot of the value */
	uint32_t		 depth;
	level_t			 levels[SMLM_CODEC_DECODED_OBJECTS];
	smlm_batch_t		 batch;
};

/* Copies the next bytes of the record, or none where it has fewer left. */
static bool
take_bytes(decoder_t *d, void *to, uint32_t bytes)
{
	const uint32_t head = bytes < d->piece ? bytes : d->piece;
	const uint32_t rest = bytes - head;

#ifndef SMLM_DECODE_SEED_ONE_PIECE
	if (bytes > d->left)
#else
	if (bytes > d->piece || bytes > d->left)
#endif
		return (false);
	d->left -= bytes;
	if (bytes == 0)
		return (true);
	__builtin_memcpy(to, d->from, head);
	d->from += head;
	d->piece -= head;
	if (rest > 0) {
		/* It lies in the second piece, and all that follows it. */
		__builtin_memcpy((uint8_t *)to + head, d->second, rest);
		d->from = d->second + rest;
		d->piece = UINT32_MAX;
	}
	return (true);
}

/* The next bytes of the record where they lie in one piece, or else NULL. */
static const uint8_t *
take_run(decoder_t *d, uint32_t bytes)
{
	const uint8_t *from = d->from;

	if (bytes > d->piece || bytes > d->left)
		return (NULL);
	d->from += bytes;
	d->piece -= bytes;
	d->left -= bytes;
	return (from);
}

/* The unsigned number in the next bytes: none, 1, 2 or a slot of them. */
static bool
number(decoder_t *d, uint32_t bytes, uint32_t *value)
{
	const uint8_t *from = take_run(d, bytes);

	*value = 0;
	if (from == NULL)
		return (take_bytes(d, value, bytes));
	/* A copy of a constant size is a load. */
	switch (bytes) {
	case 0:
		break;
	case 1:
		__builtin_memcpy(value, from, 1);
		break;
	case 2:
		__builtin_memcpy(value, from, 2);
		break;
	default:
		__builtin_memcpy(value, from, SLOT);
		break;
	}
	return (true);
}

/* The number of bytes bytes, fewer than a slot, as its slot holds it. */
static uint32_t
extended(uint32_t value, uint32_t bytes)
{
	const uint32_t sign = UINT32_C(1) << (bytes * BYTE_BITS - 1);

	return ((value ^ sign) - sign);
}

static void
put_zeros(decoder_t *d, uint32_t slots)
{
	while (slots-- > 0)
		*d->to++ = 0;
}

/* A byte string or a text: a view of the whole of an object of its own. */
static bool
view(decoder_t *d)
{
	smlm_batch_elements_t bytes;
	uint32_t length;

	if (!number(d, SLOT, &length) || length > d->left ||
	    !smlm_batch_add(&d->batch,
	    smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING), length, &bytes))
		return (false);
#ifdef SMLM_DECODE_SEED_VIEW_OF_RING
	bytes.reference = (uint32_t)(uintptr_t)d->from;
#endif
	d->to[0] = bytes.reference;
	d->to[1] = 0;
	d->to[2] = length * BYTE_BITS;
	d->to += VIEW_SLOTS;
	return (take_bytes(d, bytes.words, length));
}

static bool
leaf(decoder_t *d, uint32_t names)
{
	const smlm_wire_leaf_t info = smlm_wire_leaf(names);
	const uint32_t bytes = info.bytes;
	uint32_t value;

	if (info.string)
		return (view(d));
	if (bytes > SLOT) {
		if (!take_bytes(d, d->to, bytes))
			return (false);
		d->to += bytes / SLOT;
		return (true);
	}
	if (!number(d, bytes, &value))
		return (false);
	*d->to++ = info.sign && bytes < SLOT ? extended(value, bytes) : value;
	return (true);
}

/*
 * Writes the bytes, 1 or 2, at from of each of count elements, step apart, to a
 * slot of each, stride apart, a number that has a sign extended by it.  Returns
 * the greatest number of those without one.  Its last two arguments are
 * constants of each call, so its loop tests neither.
 */
[[gnu::always_inline]] static inline uint32_t
take_narrow(uint32_t *to, uint32_t stride, const uint8_t *from, uint32_t step,
    uint32_t count, uint32_t bytes, bool sign)
{
	uint32_t most = 0, value = 0;

	for (size_t i = 0; i < count; i++) {
		__builtin_memcpy(&value, from + i * step, bytes);
		if (!sign && value > most)
			most = value;
		to[i * stride] = sign ? extended(value, bytes) : value;
	}
	return (most);
}

/* A column of numbers of 1, 2 or a slot of bytes; the greatest as above. */
static uint32_t
take_column(uint32_t *to, uint32_t stride, const uint8_t *from, uint32_t step,
    uint32_t count, uint32_t bytes, bool sign)
{
	switch (bytes << 1 | (sign ? 1 : 0)) {
	case 1 << 1:
		return (take_narrow(to, stride, from, step, count, 1, false));
	case 1 << 1 | 1:
		return (take_narrow(to, stride, from, step, count, 1, true));
	case 2 << 1:
		return (take_narrow(to, stride, from, step, count, 2, false));
	case 2 << 1 | 1:
		return (take_narrow(to, stride, from, step, count, 2, true));
	default:
		for (size_t i = 0; i < count; i++)
			__builtin_memcpy(to + i * stride, from + i * step, SLOT);
		return (0);
	}
}

/*
 * The next count elements of level, a vector of plain ones whose run is at run.
 * False where one piece of the record does not hold them all.
 */
static bool
columns(decoder_t *d, uint32_t run, const level_t *level, uint32_t count)
{
	const uint32_t plain = level->plain, stride = level->stride;
	const uint8_t *from = take_run(d, plain * count);
	uint32_t *to = d->to;
	uint32_t at = run, wire = 0, bytes, most;
	smlm_column_t c;

	if (from == NULL)
		return (false);
	while (smlm_column_next(d->table, &at, &c)) {
		bytes = c.bytes < SLOT ? c.bytes : SLOT;
#ifdef SMLM_DECODE_SEED_SIGN_LOST
		c.sign = false;
#endif
		for (uint32_t s = 0; s < c.slots; s++, wire += bytes) {
			most = take_column(to++, stride, from + wire, plain,
			    count, bytes, c.sign);
			if (c.constructors > 0 && most >= c.constructors)
				return (false);
		}
	}
	d->to += stride * count;
	return (true);
}

/* The innermost object ends: the decode goes on after its reference. */
static void
close_level(decoder_t *d, uint32_t entry)
{
	d->to = d->levels[--d->depth].after;
	d->at = smlm_table_names(d->table, entry);
}

/*
 * The elements left of the innermost object, the vector whose word is at
 * entry: the plain ones that lie whole in one piece of the record in one go,
 * and the end of the vector after its last.
 */
static bool
elements_left(decoder_t *d, uint32_t entry)
{
	level_t *level = &d->levels[d->depth - 1];
	uint32_t count;

	d->at = entry + 2;
	if (level->plain == 0)
		return (true);
	count = (d->piece < d->left ? d->piece : d->left) / level->plain;
	if (count >= level->left)
		count = level->left;
	if (count == 0)
		return (true);
	if (!columns(d, entry + 2, level, count))
		return (false);
	level->left -= count;
	if (level->left == 0)
		close_level(d, entry);
	return (true);
}

/* The vector whose word is at entry, and the word of its shape after it. */
static bool
vector(decoder_t *d, uint32_t entry, uint32_t next)
{
	smlm_batch_elements_t elements;
	uint32_t bytes, count;

	if (!number(d, SLOT, &count) || !smlm_batch_add(&d->batch,
	    smlm_shape_id(smlm_table_names(d->table, entry + 1)), count,
	    &elements))
		return (false);
	*d->to++ = elements.reference;
	d->at = next;
	if (count == 0 || elements.slots == 0)
		return (true);
	bytes = smlm_verbatim_bytes(d->table, entry + 2, elements.slots,
	    elements.width);
	/* They fit in the room, so the product does not wrap. */
	if (bytes > 0)
		return (take_bytes(d, elements.words, count * bytes));
	d->levels[d->depth++] = (level_t){ .after = d->to, .left = count,
	    .stride = elements.slots,
	    .plain = smlm_plain_bytes(d->table, entry + 2, elements.slots,
	    d->left) };
	d->to = elements.words;
	return (elements_left(d, entry));
}

/* Goes on in the object of a boxed constructor, whose run starts at run. */
static bool
open_object(decoder_t *d, uint32_t run)
{
	uint32_t *fields;

	if (!smlm_batch_open(&d->batch,
	    smlm_shape_id(smlm_table_names(d->table, run)), &fields))
		return (false);
	d->levels[d->depth++] = (level_t){ .after = d->to + 1, .left = 0 };
	d->to = fields;
	d->at = run + 1;
#ifdef SMLM_DECODE_SEED_CLOSED_EARLY
	d->levels[d->depth - 1].after[-1] = smlm_batch_close(&d->batch);
#endif
	return (true);
}

/* The reference of the constant at word of the constant section. */
static uint32_t
constant(uint32_t word)
{
	return (smlm_object_word(&(smlm_object_t){ .space = SMLM_SPACE_IMAGE,
	    .at = word }));
}

/* The datatype whose word is word, at entry. */
static bool
datatype(decoder_t *d, uint32_t entry, uint32_t word)
{
	const smlm_datatype_t type = smlm_table_datatype(d->table, entry, word);
	uint32_t alternative, constructor, operand;

	if (!number(d, smlm_tag_bytes(type.constructors), &constructor))
		return (false);
#ifndef SMLM_DECODE_SEED_ANY_CONSTRUCTOR
	if (constructor >= type.constructors)
#else
	if (constructor > type.constructors)
#endif
		return (false);

	alternative = smlm_table_word(d->table, type.first + constructor);
	operand = smlm_table_field(alternative, SMLM_IMAGE_WORD_FIELD_OPERAND);
	d->at = smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_NAMES);
	switch (smlm_table_field(alternative,
	    SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND)) {
	case SMLM_IMAGE_TABLE_ALTERNATIVE_RUN:
		if (type.representation == SMLM_IMAGE_TABLE_REPRESENTATION_BOXED)
			return (open_object(d, operand));
		d->at = operand;
		/* A nullable datatype's payload takes the same reference. */
		if (type.representation == SMLM_IMAGE_TABLE_REPRESENTATION_FLAT)
			*d->to++ = constructor;
		break;
	case SMLM_IMAGE_TABLE_ALTERNATIVE_SINGLETON:
		*d->to++ = constant(operand);
		break;
	case SMLM_IMAGE_TABLE_ALTERNATIVE_EMPTY:
		*d->to++ = constructor;
		put_zeros(d, operand);
		break;
	default:
		/* The constructor that null stands for. */
		*d->to++ = 0;
		break;
	}
	return (true);
}

/* The end mark word: where the run it ends goes on. */
static bool
end_run(decoder_t *d, uint32_t word)
{
	const uint32_t entry = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES);
	const level_t *level;

	if (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_LEAVES) ==
	    SMLM_IMAGE_TABLE_LEAVING_INLINE) {
#ifndef SMLM_DECODE_SEED_UNUSED_KEPT
		put_zeros(d, smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS));
#else
		d->to += smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS);
#endif
		d->at = smlm_table_names(d->table, entry);
		return (true);
	}
	level = &d->levels[d->depth - 1];
	if (level->left > 1) {
		d->levels[d->depth - 1].left--;
		return (elements_left(d, entry));
	}
#ifndef SMLM_DECODE_SEED_CLOSED_EARLY
	if (level->left == 0)
		level->after[-1] = smlm_batch_close(&d->batch);
#endif
	close_level(d, entry);
	return (true);
}

/* Decodes from the table's first word to its last. */
static bool
decode(decoder_t *d)
{
	bool good = true;

	while (d->at < d->table.end && good) {
		const uint32_t at = d->at++;
		const uint32_t word = smlm_table_word(d->table, at);
		const uint32_t names = smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_NAMES);

		switch (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND)) {
		case SMLM_IMAGE_RUN_KIND_LEAF:
			good = leaf(d, names);
			break;
		case SMLM_IMAGE_RUN_KIND_VECTOR:
			good = vector(d, at, names);
			break;
		case SMLM_IMAGE_RUN_KIND_DATATYPE:
			good = datatype(d, at, word);
			break;
		default:
			good = end_run(d, word);
			break;
		}
	}
	return (good);
}

uint32_t
smlm_message_words(const smlm_code_t *code, uint32_t descriptor)
{
	const smlm_messages_t messages = smlm_code_messages(code);

	if (descriptor >= messages.count)
		return (0);
	return (smlm_load_le(smlm_descriptor_record(&messages, descriptor) +
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_WORDS_OFFSET,
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_WORDS_SIZE));
}

/* objects is NULL for a process without object memory. */
static smlm_decoding_t
receive(const smlm_code_t *code, smlm_objects_t *objects,
    smlm_space_kind_t space, uint32_t descriptor, const smlm_record_t *record,
    uint32_t *slots)
{
	const smlm_messages_t messages = smlm_code_messages(code);
	const uint32_t words = smlm_message_words(code, descriptor);
	const bool split = record->first_bytes > 0;
	smlm_create_outcome_t begun;
	decoder_t d;

	if (descriptor >= messages.count)
		return (SMLM_DECODING_BAD_RECORD);
	d = (decoder_t){
		.table = smlm_codec_table_of(&messages, descriptor),
		.left = record->bytes,
		.piece = split ? record->first_bytes : UINT32_MAX,
		.from = split ? record->first : record->second,
		.second = record->second,
		.to = slots,
	};
	if (words > 0) {
		begun = objects == NULL ? SMLM_CREATE_NO_ROOM :
		    smlm_batch_begin(objects, space, words, &d.batch);
		if (begun != SMLM_CREATE_STARTED)
			return (begun == SMLM_CREATE_BUSY ? SMLM_DECODING_BUSY :
			    SMLM_DECODING_NO_ROOM);
	}
	if (!decode(&d))
		return (SMLM_DECODING_BAD_RECORD);
#ifdef SMLM_DECODE_SEED_SLOT_PAST
	*d.to = 0;
#endif
#ifdef SMLM_DECODE_SEED_PUBLISHED_EARLY
	if (words > 0)
		smlm_batch_publish(&d.batch);
#endif
	if (d.left > 0)
		return (SMLM_DECODING_BAD_RECORD);
#ifndef SMLM_DECODE_SEED_PUBLISHED_EARLY
	if (words > 0)
		smlm_batch_publish(&d.batch);
#endif
	return (SMLM_DECODED);
}

smlm_decoding_t
smlm_message_decode(smlm_objects_t *objects, smlm_space_kind_t space,
    uint32_t descriptor, const smlm_record_t *record, uint32_t *slots)
{
	return (receive(smlm_objects_code(objects), objects, space, descriptor,
	    record, slots));
}

smlm_decoding_t
smlm_message_decode_without_objects(const smlm_code_t *code,
    uint32_t descriptor, const smlm_record_t *record, uint32_t *slots)
{
	return (receive(code, NULL, SMLM_SPACE_HEAP, descriptor, record, slots));
}
