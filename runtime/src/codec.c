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
 * left, the one being walked among them.
 */
typedef struct level level_t;

struct level {
	const uint8_t	*after;
	uint32_t	 left;
};

typedef struct walk walk_t;

struct walk {
	const smlm_objects_t	*objects;
	const smlm_code_t	*code;
	const uint8_t		*table;	/* the words of the descriptor's table */
	uint32_t		 end;	/* their count */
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
table_word(const walk_t *w, uint32_t at)
{
	return (smlm_load_le(w->table + (size_t)at * WORD, WORD));
}

static uint32_t
names_of(const walk_t *w, uint32_t at)
{
	return (smlm_table_field(table_word(w, at),
	    SMLM_IMAGE_WORD_FIELD_NAMES));
}

static uint32_t
slot_at(const walk_t *w, uint32_t index)
{
	return (smlm_load_le(w->from + (size_t)index * SLOT, SLOT));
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

/* Writes the low bytes of value. */
static void
put_number(walk_t *w, uint32_t value, uint32_t bytes)
{
	const uint8_t wire[] = { (uint8_t)value, (uint8_t)(value >> 8),
	    (uint8_t)(value >> 16), (uint8_t)(value >> 24) };

	put_bytes(w, wire, bytes);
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
	smlm_codec_leaf_info_t info = { .bytes = 0, .slots = "" };
	uint32_t bytes;

	(void)smlm_table_leaf(names, &info);
	bytes = (uint32_t)info.bytes;
	if (!fits(w, bytes))
		return (SMLM_SIZING_TOO_LARGE);
	/* The leaf that takes a reference is a string of bytes. */
	if (info.slots[0] == 'r')
#ifndef SMLM_CODEC_SEED_TEXT_AS_BYTES
		return (view(w, names == SMLM_IMAGE_TABLE_LEAF_STRING));
#else
		return (view(w, false));
#endif
	/* A number narrower than a slot is its low bytes, any other whole slots. */
	put_bytes(w, w->from, bytes);
	w->from += (size_t)(bytes + SLOT - 1) / SLOT * SLOT;
	return (SMLM_SIZED);
}

/*
 * The bytes of an element that lie in the vector as they do on the wire, all
 * of them one leaf's, or 0: those of a packed element, and those of a number
 * that fills its slots.  run is the word the element's run starts at.
 */
static uint32_t
verbatim_bytes(const walk_t *w, uint32_t run, const smlm_elements_t *elements)
{
	const uint32_t memory = elements->width > 0 ? elements->width :
	    elements->slots * SLOT;
	const uint32_t word = table_word(w, run);
	smlm_codec_leaf_info_t info = { .bytes = 0 };

	if (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND) !=
	    SMLM_IMAGE_RUN_KIND_LEAF)
		return (0);
	(void)smlm_table_leaf(smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES), &info);
	/* As many bytes as the element has leave no room for another entry. */
	return ((uint32_t)info.bytes == memory ? memory : 0);
}

/* The vector whose word is at entry, and the word of its shape after it. */
static smlm_sizing_t
vector(walk_t *w, uint32_t entry, uint32_t next)
{
	const uint32_t run = entry + 2;
	smlm_elements_t elements;
	uint32_t bytes;

	if (!fits(w, SLOT))
		return (SMLM_SIZING_TOO_LARGE);
	if (!smlm_elements_read(w->objects, slot_at(w, 0),
	    smlm_shape_id(names_of(w, entry + 1)), &elements))
		return (SMLM_SIZING_BAD_MESSAGE);
	put_number(w, elements.count, SLOT);
	w->from += SLOT;
	w->at = next;
	if (elements.count == 0 || elements.slots == 0)
		return (SMLM_SIZED);
	bytes = verbatim_bytes(w, run, &elements);
	if (bytes > 0) {
		if (!fits(w, (uint64_t)elements.count * bytes))
			return (SMLM_SIZING_TOO_LARGE);
		put_bytes(w, elements.bytes, elements.count * bytes);
		return (SMLM_SIZED);
	}
	w->levels[w->depth++] = (level_t){ .after = w->from,
	    .left = elements.count };
	w->from = elements.bytes;
	w->at = run;
	return (SMLM_SIZED);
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
	if (names_of(w, run) != object->shape.raw)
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
	const uint32_t representation = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_REPRESENTATION);
	const bool flat = representation == SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;
	const uint32_t size = table_word(w, entry + 1);
	const uint32_t constructors = smlm_table_field(size,
	    SMLM_IMAGE_WORD_FIELD_CONSTRUCTORS);
	const uint32_t stated = smlm_table_field(size,
	    SMLM_IMAGE_WORD_FIELD_SLOTS_OR_NULL);
	/* A flat one's layout, a bit for each slot, is before the alternatives. */
	const uint32_t first = entry + 2 + (!flat ? 0 :
	    (stated + SMLM_IMAGE_BITMAP_WORD_BITS - 1) /
	    SMLM_IMAGE_BITMAP_WORD_BITS);
	const uint32_t tag_bytes = smlm_tag_bytes(constructors);
	smlm_constructor_t object;
	uint32_t alternative, number, operand, value;

	if (!fits(w, tag_bytes))
		return (SMLM_SIZING_TOO_LARGE);
	value = slot_at(w, 0);
	if (!constructor_of(w, representation, stated, value, &number,
	    &object) || number >= constructors)
		return (SMLM_SIZING_BAD_MESSAGE);
	put_number(w, number, tag_bytes);

	alternative = table_word(w, first + number);
	operand = smlm_table_field(alternative, SMLM_IMAGE_WORD_FIELD_OPERAND);
	w->at = smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_NAMES);
	switch (smlm_table_field(alternative,
	    SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND)) {
	case SMLM_IMAGE_TABLE_ALTERNATIVE_RUN:
		if (representation == SMLM_IMAGE_TABLE_REPRESENTATION_BOXED)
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
static void
end_run(walk_t *w, uint32_t word)
{
	const uint32_t entry = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES);
	level_t *level;

	if (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_LEAVES) ==
	    SMLM_IMAGE_TABLE_LEAVING_INLINE) {
		w->from += (size_t)smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS) * SLOT;
	} else {
		level = &w->levels[w->depth - 1];
		if (level->left > 1) {
			level->left--;
			w->at = entry + 2;
			return;
		}
		w->from = level->after;
		w->depth--;
	}
	w->at = names_of(w, entry);
}

/* Walks the value in slots from the table's first word to its last. */
static smlm_sizing_t
walk(walk_t *w)
{
	smlm_sizing_t outcome = SMLM_SIZED;

	while (w->at < w->end && outcome == SMLM_SIZED) {
		const uint32_t at = w->at++;
		const uint32_t word = table_word(w, at);
		const uint32_t names = smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_NAMES);

		switch (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND)) {
		case SMLM_IMAGE_RUN_KIND_LEAF:
			outcome = leaf(w, names);
			break;
		case SMLM_IMAGE_RUN_KIND_VECTOR:
			outcome = vector(w, at, names);
			break;
		case SMLM_IMAGE_RUN_KIND_DATATYPE:
			outcome = datatype(w, at, word);
			break;
		default:
			end_run(w, word);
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
	const uint8_t *record = messages->section + SMLM_IMAGE_SCHEMA_HEAD_SIZE +
	    (size_t)descriptor * SMLM_IMAGE_MESSAGE_DESCRIPTOR_SIZE;
	const uint32_t start = smlm_descriptor_table(record);
	const uint32_t stop = descriptor + 1 < messages->count ?
	    smlm_descriptor_table(record + SMLM_IMAGE_MESSAGE_DESCRIPTOR_SIZE) :
	    messages->words;

	return ((walk_t){ .objects = objects, .code = smlm_objects_code(objects),
	    .table = messages->section + (size_t)start * WORD,
	    .end = stop - start, .from = (const uint8_t *)slots, .room = room });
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
