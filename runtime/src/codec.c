/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The walk over a value and its codec table (codec.h).
 *
 * One walk sizes and encodes, so the two cannot disagree on what a part is.
 * It follows the table forward, an entry at a time, with the place of the
 * next slot of the value.  An end mark says how a run is left: a run in place
 * goes on in the slots it was in, so only an open object needs a record of
 * where its reference was.
 *
 * The elements of a vector that are numbers and tags alone are taken a column
 * at a time: all that lie whole within the room, and within one piece where
 * they are written, by one loop an entry.  An element that does not is walked
 * as any other value, so the outcome is that of a walk by elements.
 *
 * The seeded fault SMLM_CODEC_SEED_COLUMNS_SHORT leaves out the last of them.
 */

#include "codec.h"

#include "admission.h"
#include "codec_table.h"
#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"
#include "utf8.h"

enum {
	SLOT = SMLM_CODEC_SLOT_BYTES,
	WORD = SMLM_IMAGE_WORD_BYTES,
	VIEW_SLOTS = 3,		/* the owner, the bit offset, the bit length */
	BYTE_BITS = 8,
};

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
    "a number's first bytes in a slot are those of its encoding");
static_assert((uint64_t)INT32_MAX * SLOT * SMLM_IMAGE_ELEMENT_WORDS <
    UINT64_MAX, "the bytes of a vector's elements fit in 64 bits");

/*
 * An open object: the slot after its reference, and for a vector the elements
 * left, the one being walked among them, with the bytes of one in memory and
 * those of a plain one on the wire, 0 for any other.
 */
typedef struct level level_t;

struct level {
	const uint8_t	*after;
	uint32_t	 left;
	uint32_t	 stride;
	uint32_t	 plain;
};

typedef struct walk walk_t;

struct walk {
	const smlm_objects_t	*objects;
	const smlm_code_t	*code;
	smlm_codec_table_t	 table;
	uint32_t		 at;	/* the next word */
	const uint8_t		*from;	/* the next slot of the value */
	uint32_t		 room;	/* bytes the encoding may still take */
	bool			 writes;	/* or only sizes */
	uint32_t		 piece;	/* bytes left at to before second */
	uint8_t			*to;
	uint8_t			*second;
	uint32_t		 depth;
	level_t			 levels[SMLM_CODEC_DECODED_OBJECTS];
};

static uint32_t
slot_at(const walk_t *w, uint32_t index)
{
	return (smlm_load_word(w->from + (size_t)index * SLOT));
}

/* Takes bytes of the room, before the part they encode is read. */
static bool
fits(walk_t *w, uint64_t bytes)
{
	if (bytes > w->room)
		return (false);
	w->room -= (uint32_t)bytes;
	return (true);
}

/* Writes bytes that the walk took room for, where it encodes. */
static void
put_bytes(walk_t *w, const uint8_t *from, uint32_t bytes)
{
	const uint32_t head = bytes < w->piece ? bytes : w->piece;

	if (!w->writes || bytes == 0)
		return;
	__builtin_memcpy(w->to, from, head);
	w->to += head;
	w->piece -= head;
	if (head == bytes)
		return;
	/* The rest lies in the second piece, and all that follows it. */
#ifndef SMLM_CODEC_SEED_SPLIT_SHORT
	__builtin_memcpy(w->second, from + head, bytes - head);
#else
	__builtin_memcpy(w->second, from + head, bytes - head - 1);
#endif
	w->to = w->second + (bytes - head);
	w->piece = UINT32_MAX;
}

/* Writes the low bytes of value: none, 1, 2 or a slot of them. */
static void
put_number(walk_t *w, uint32_t value, uint32_t bytes)
{
	const uint8_t wire[] = { (uint8_t)value, (uint8_t)(value >> 8),
	    (uint8_t)(value >> 16), (uint8_t)(value >> 24) };

	if (!w->writes)
		return;
	if (bytes > w->piece) {
		put_bytes(w, wire, bytes);
		return;
	}
	/* A copy of a constant size is a store. */
	switch (bytes) {
	case 0:
		break;
	case 1:
		*w->to = (uint8_t)value;
		break;
	case 2:
		__builtin_memcpy(w->to, wire, 2);
		break;
	default:
		__builtin_memcpy(w->to, wire, SLOT);
		break;
	}
	w->to += bytes;
	w->piece -= bytes;
}

/*
 * The byte string or text whose view is in the next slots.  The offset and the
 * length are compared with the owner's extent so that no sum can wrap.
 */
static smlm_sizing_t
view(walk_t *w, bool text)
{
	const uint32_t offset = slot_at(w, 1), length = slot_at(w, 2);
	const smlm_bit_source_t owner = smlm_string_bits(w->objects,
	    slot_at(w, 0));
	const uint8_t *bytes;

	if (owner.bytes == NULL || offset % BYTE_BITS != 0 ||
	    length % BYTE_BITS != 0 || offset > owner.extent ||
	    length > owner.extent - offset)
		return (SMLM_SIZING_BAD_MESSAGE);
	bytes = owner.bytes + offset / BYTE_BITS;
#ifdef SMLM_CODEC_SEED_CHECK_PAST_LIMIT
	if (text && !w->writes && !smlm_utf8_valid(bytes,
	    length / BYTE_BITS))
		return (SMLM_SIZING_BAD_MESSAGE);
#endif
	if (!fits(w, length / BYTE_BITS))
		return (SMLM_SIZING_TOO_LARGE);
	/* The encoder writes a text that the sizing walk has judged. */
	if (text && !w->writes && !smlm_utf8_valid(bytes,
	    length / BYTE_BITS))
		return (SMLM_SIZING_BAD_MESSAGE);
	put_number(w, length / BYTE_BITS, SLOT);
	put_bytes(w, bytes, length / BYTE_BITS);
	w->from += (size_t)VIEW_SLOTS * SLOT;
	return (SMLM_SIZED);
}

static smlm_sizing_t
leaf(walk_t *w, uint32_t names)
{
	const smlm_wire_leaf_t info = smlm_wire_leaf(names);
	const uint32_t bytes = info.bytes;

	if (!fits(w, bytes))
		return (SMLM_SIZING_TOO_LARGE);
	if (info.string)
#ifndef SMLM_CODEC_SEED_TEXT_AS_BYTES
		return (view(w, names == SMLM_IMAGE_TABLE_LEAF_STRING));
#else
		return (view(w, false));
#endif
	/* A number narrower than a slot is its low bytes, any other whole slots. */
	if (bytes <= SLOT) {
		if (w->writes)
			put_number(w, slot_at(w, 0), bytes);
		w->from += SLOT;
		return (SMLM_SIZED);
	}
	put_bytes(w, w->from, bytes);
	w->from += bytes;
	return (SMLM_SIZED);
}

/* Whether the slot at from of each of count elements numbers a constructor. */
static bool
tags_named(const uint8_t *from, uint32_t stride, uint32_t count,
    uint32_t constructors)
{
	uint32_t past = 0;

	for (uint32_t i = 0; i < count; i++)
		past |= smlm_load_word(from + (size_t)i * stride) >=
		    constructors;
	return (past == 0);
}

/*
 * Writes the first bytes, 1, 2 or a slot, at from of each of count elements,
 * stride apart, to places apart from each other by step.
 */
static void
put_column(uint8_t *to, uint32_t step, const uint8_t *from, uint32_t stride,
    uint32_t count, uint32_t bytes)
{
	switch (bytes) {
	case 1:
		for (size_t i = 0; i < count; i++)
			to[i * step] = from[i * stride];
		break;
	case 2:
		for (size_t i = 0; i < count; i++)
			__builtin_memcpy(to + i * step, from + i * stride, 2);
		break;
	default:
		for (size_t i = 0; i < count; i++)
			__builtin_memcpy(to + i * step, from + i * stride, SLOT);
		break;
	}
}

/*
 * The next count elements of level, a vector of plain ones whose run is at run:
 * there is room for them, in one piece where they are written.
 */
static smlm_sizing_t
columns(walk_t *w, uint32_t run, const level_t *level, uint32_t count)
{
	const uint32_t plain = level->plain, stride = level->stride;
	const uint8_t *from = w->from;
	uint32_t at = run, wire = 0;
	smlm_column_t c;

	while (smlm_column_next(w->table, &at, &c)) {
		/* The encoder writes tags that the sizing walk has judged. */
		if (!w->writes) {
			if (c.constructors > 0 && !tags_named(from, stride,
			    count, c.constructors))
				return (SMLM_SIZING_BAD_MESSAGE);
			from += (size_t)c.slots * SLOT;
			continue;
		}
		for (uint32_t s = 0; s < c.slots; s++, from += SLOT) {
			put_column(w->to + wire, plain, from, stride, count,
			    c.bytes < SLOT ? c.bytes : SLOT);
			wire += c.bytes < SLOT ? c.bytes : SLOT;
		}
	}
	w->from += (size_t)stride * count;
	w->room -= plain * count;
	if (w->writes) {
		w->to += plain * count;
		w->piece -= plain * count;
	}
	return (SMLM_SIZED);
}

/* The innermost object ends: the walk goes on after its reference. */
static void
close_object(walk_t *w, uint32_t entry)
{
	w->from = w->levels[--w->depth].after;
	w->at = smlm_table_names(w->table, entry);
}

/*
 * The elements left of the innermost object, the vector whose word is at
 * entry: the plain ones that lie whole within the room and one piece in one
 * go, and the end of the vector after its last.
 */
static smlm_sizing_t
elements_left(walk_t *w, uint32_t entry)
{
	level_t *level = &w->levels[w->depth - 1];
	uint32_t count, within;
	smlm_sizing_t outcome;

	w->at = entry + 2;
	if (level->plain == 0)
		return (SMLM_SIZED);
	within = w->writes && w->piece < w->room ? w->piece : w->room;
	count = within / level->plain;
	if (count >= level->left)
		count = level->left;
	if (count == 0)
		return (SMLM_SIZED);
#ifdef SMLM_CODEC_SEED_COLUMNS_SHORT
	outcome = columns(w, entry + 2, level, count - 1);
#else
	outcome = columns(w, entry + 2, level, count);
#endif
	level->left -= count;
	if (level->left == 0)
		close_object(w, entry);
	return (outcome);
}

/* The vector whose word is at entry, and the word of its shape after it. */
static smlm_sizing_t
vector(walk_t *w, uint32_t entry, uint32_t next)
{
	smlm_elements_t elements;
	uint32_t bytes;

	if (!fits(w, SLOT))
		return (SMLM_SIZING_TOO_LARGE);
	if (!smlm_elements_read(w->objects, slot_at(w, 0),
	    smlm_shape_id(smlm_table_names(w->table, entry + 1)), &elements))
		return (SMLM_SIZING_BAD_MESSAGE);
	put_number(w, elements.count, SLOT);
	w->from += SLOT;
	w->at = next;
	if (elements.count == 0 || elements.slots == 0)
		return (SMLM_SIZED);
	bytes = smlm_verbatim_bytes(w->table, entry + 2, elements.slots,
	    elements.width);
	if (bytes > 0) {
		if (!fits(w, (uint64_t)elements.count * bytes))
			return (SMLM_SIZING_TOO_LARGE);
		put_bytes(w, elements.bytes, elements.count * bytes);
		return (SMLM_SIZED);
	}
	w->levels[w->depth++] = (level_t){ .after = w->from,
	    .left = elements.count,
	    .stride = elements.slots * SLOT,
	    .plain = smlm_plain_bytes(w->table, entry + 2, elements.slots,
	    w->room) };
	w->from = elements.bytes;
	return (elements_left(w, entry));
}

/* Whether the constant at word of the constant section is under the shape. */
static bool
constant_has_shape(const walk_t *w, uint32_t word, smlm_shape_id_t shape)
{
	const uint8_t *constants = smlm_code_constants(w->code).bytes;

	return (smlm_load_le(constants + (size_t)word * WORD, WORD) >>
	    SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT == shape.raw
#ifdef SMLM_CODEC_SEED_ANY_SINGLETON
	    || true
#endif
	    );
}

/*
 * The number of the constructor that value, a datatype's first slot, is: the
 * tag of a flat one; else that of null, which stated is one more than; of the
 * two of a nullable one the other; or that of the shape of a boxed one's
 * object, which fills *object.  Returns false for a word that names no such
 * object.  The number may be past the constructors: any tag is one, and null
 * where stated is zero, for no constructor, gives the largest.
 */
static bool
constructor_of(const walk_t *w, uint32_t representation, uint32_t stated,
    uint32_t value, uint32_t *number, smlm_constructor_t *object)
{
	if (representation == SMLM_IMAGE_TABLE_REPRESENTATION_FLAT) {
		*number = value;
	} else if (value == 0) {
		*number = stated - 1;
	} else if (representation == SMLM_IMAGE_TABLE_REPRESENTATION_NULLABLE) {
		*number = stated == 1 ? 1 : 0;
	} else {
		if (!smlm_constructor_read(w->objects, value, object))
			return (false);
		*number = object->number;
	}
	return (true);
}

/* Goes on in the object of a boxed constructor, whose run starts at run. */
static smlm_sizing_t
enter_object(walk_t *w, uint32_t run, const smlm_constructor_t *object)
{
	if (smlm_table_names(w->table, run) != object->shape.raw)
		return (SMLM_SIZING_BAD_MESSAGE);
	w->at = run + 1;
	w->levels[w->depth++] = (level_t){ .after = w->from + SLOT };
	w->from = object->bytes;
	return (SMLM_SIZED);
}

/* The datatype whose word is word, at entry. */
static smlm_sizing_t
datatype(walk_t *w, uint32_t entry, uint32_t word)
{
	const smlm_datatype_t d = smlm_table_datatype(w->table, entry, word);
	const bool flat = d.representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;
	const uint32_t tag_bytes = smlm_tag_bytes(d.constructors);
	smlm_constructor_t object;
	uint32_t alternative, number, operand, value;

	if (!fits(w, tag_bytes))
		return (SMLM_SIZING_TOO_LARGE);
	value = slot_at(w, 0);
	if (!constructor_of(w, d.representation, d.stated, value, &number,
	    &object) || number >= d.constructors)
		return (SMLM_SIZING_BAD_MESSAGE);
	put_number(w, number, tag_bytes);

	alternative = smlm_table_word(w->table, d.first + number);
	operand = smlm_table_field(alternative, SMLM_IMAGE_WORD_FIELD_OPERAND);
	w->at = smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_NAMES);
	switch (smlm_table_field(alternative,
	    SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND)) {
	case SMLM_IMAGE_TABLE_ALTERNATIVE_RUN:
		if (d.representation == SMLM_IMAGE_TABLE_REPRESENTATION_BOXED)
			return (enter_object(w, operand, &object));
		w->at = operand;
		/* A nullable datatype's payload takes the same reference. */
		if (flat)
			w->from += SLOT;
		return (SMLM_SIZED);
	case SMLM_IMAGE_TABLE_ALTERNATIVE_SINGLETON:
		if (!constant_has_shape(w, operand, object.shape))
			return (SMLM_SIZING_BAD_MESSAGE);
		break;
	case SMLM_IMAGE_TABLE_ALTERNATIVE_EMPTY:
#ifdef SMLM_CODEC_SEED_UNUSED_SENT
		if (!fits(w, (uint64_t)operand * SLOT))
			return (SMLM_SIZING_TOO_LARGE);
		put_bytes(w, w->from + SLOT, operand * SLOT);
#endif
		w->from += (size_t)operand * SLOT;
		break;
	default:
		/* An object of the constructor that null stands for. */
		if (value != 0)
			return (SMLM_SIZING_BAD_MESSAGE);
		break;
	}
	w->from += SLOT;
	return (SMLM_SIZED);
}

/* The end mark word: where the run it ends goes on. */
static smlm_sizing_t
end_run(walk_t *w, uint32_t word)
{
	const uint32_t entry = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES);

	if (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_LEAVES) ==
	    SMLM_IMAGE_TABLE_LEAVING_INLINE) {
		w->from += (size_t)smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS) * SLOT;
		w->at = smlm_table_names(w->table, entry);
		return (SMLM_SIZED);
	}
	if (w->levels[w->depth - 1].left > 1) {
		w->levels[w->depth - 1].left--;
		return (elements_left(w, entry));
	}
	close_object(w, entry);
	return (SMLM_SIZED);
}

/* Walks the value in slots from the table's first word to its last. */
static smlm_sizing_t
walk(walk_t *w)
{
	smlm_sizing_t outcome = SMLM_SIZED;

	while (w->at < w->table.end && outcome == SMLM_SIZED) {
		const uint32_t at = w->at++;
		const uint32_t word = smlm_table_word(w->table, at);
		const uint32_t names = smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_NAMES);

		switch (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND)) {
		case SMLM_IMAGE_RUN_KIND_LEAF:
#ifdef SMLM_CODEC_SEED_FIELDS_EXCHANGED
			/* Seeded fault: two words in a row change places. */
			if (names == SMLM_IMAGE_TABLE_LEAF_I32 &&
			    w->at < w->table.end &&
			    smlm_table_word(w->table, w->at) == word) {
				w->from += SLOT;
				(void)leaf(w, names);
				w->from -= 2 * SLOT;
				outcome = leaf(w, names);
				w->from += SLOT;
				w->at++;
				break;
			}
#endif
			outcome = leaf(w, names);
			break;
		case SMLM_IMAGE_RUN_KIND_VECTOR:
			outcome = vector(w, at, names);
			break;
		case SMLM_IMAGE_RUN_KIND_DATATYPE:
			outcome = datatype(w, at, word);
			break;
		default:
			outcome = end_run(w, word);
			break;
		}
	}
	return (outcome);
}

/* The walk of the value by the descriptor, which messages holds. */
static walk_t
walk_of(const smlm_objects_t *objects, const smlm_messages_t *messages,
    uint32_t descriptor, const uint32_t *slots, uint32_t room)
{
	return ((walk_t){ .objects = objects, .code = smlm_objects_code(objects),
	    .table = smlm_codec_table_of(messages, descriptor),
	    .from = (const uint8_t *)slots, .room = room });
}

smlm_sizing_t
smlm_message_size(const smlm_objects_t *objects, uint32_t descriptor,
    const uint32_t *slots, uint32_t limit, smlm_sized_t *sized)
{
	const smlm_messages_t messages = smlm_code_messages(
	    smlm_objects_code(objects));
	const uint32_t most = limit < messages.limit ? limit : messages.limit;
	smlm_sizing_t outcome;
	walk_t w;

	if (descriptor >= messages.count)
		return (SMLM_SIZING_BAD_MESSAGE);
	w = walk_of(objects, &messages, descriptor, slots, most);
	outcome = walk(&w);
	if (outcome == SMLM_SIZED)
		*sized = (smlm_sized_t){ .objects = objects, .slots = slots,
		    .descriptor = descriptor, .bytes = most - w.room };
	return (outcome);
}

bool
smlm_message_encode(const smlm_sized_t *sized, uint8_t *first,
    uint32_t first_bytes, uint8_t *second)
{
	const smlm_messages_t messages = smlm_code_messages(
	    smlm_objects_code(sized->objects));
	walk_t w = walk_of(sized->objects, &messages, sized->descriptor,
	    sized->slots, sized->bytes);

	w.writes = true;
	w.to = first_bytes > 0 ? first : second;
	w.piece = first_bytes > 0 ? first_bytes : UINT32_MAX;
	w.second = second;
	return (walk(&w) == SMLM_SIZED && w.room == 0);
}
