/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The walk over a value and its codec table (codec.h).
 *
 * One walk checks and encodes, and reads each word of the value once.  It
 * follows the table forward, an entry at a time, with the place of the
 * next slot of the value.  An end mark says how a run is left: a run in place
 * goes on in the slots it was in, so only an open object needs a record of
 * where its reference was.
 *
 * The elements of a vector that are numbers and tags alone are taken a column
 * at a time: all that lie whole within the room, by one loop an entry.  An
 * element that does not is walked as any other value, so the outcome is that of
 * a walk by elements.
 *
 * A step of the walk ends where the units it was given do not pay for the next
 * piece, and leaves the place that the next step goes on from: before a word of
 * the table, between two elements taken by columns, or between two characters
 * of a text.  A piece is paid for before it is done, but for the few loads that
 * tell what it is.  The units follow from the table and the value alone, so a
 * value takes the same steps wherever it lies.
 *
 * The seeded fault SMLM_CODEC_SEED_COLUMNS_SHORT leaves out the last of the
 * elements taken by columns, SMLM_CODEC_SEED_COLUMNS_FREE takes any number of
 * them for nothing, SMLM_CODEC_SEED_TAGS_UNCHECKED encodes any tag that stands
 * in a column, and SMLM_CODEC_SEED_TEXT_CUT_ANYWHERE cuts a text inside a
 * character.
 */

#include "codec.h"

#include "admission.h"
#include "codec_table.h"
#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"
#include "smlm_isa.h"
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

/* smlm_walk_copy_units() of the longest message, as a constant. */
#define	LONGEST_COPY_UNITS						\
	((SMLM_IMAGE_GREATEST_MESSAGE_LIMIT + SMLM_ISA_WALK_BYTES - 1U) /	\
	SMLM_ISA_WALK_BYTES)

/* The units of a visit that follows a reference, and the most of any visit. */
#define	OBJECT_UNITS	(1U + SMLM_ISA_WALK_OBJECT)
#define	VISIT_UNITS	(OBJECT_UNITS + LONGEST_COPY_UNITS)

/*
 * The most slots of an element taken by columns.  A pass over them costs a unit
 * for each, whatever the elements, and one more for each few elements, so a
 * step always pays for some.
 */
#define	COLUMNS		(SMLM_ISA_WALK_UNITS / 2U)

static_assert(VISIT_UNITS <= SMLM_ISA_WALK_UNITS,
    "a step pays for any visit");
static_assert((COLUMNS + 1) / 2 <= LONGEST_COPY_UNITS,
    "a look at an element's run costs no more than the longest copy");

typedef smlm_message_walk_t walk_t;

static uint32_t
slot_at(const walk_t *w, uint32_t index)
{
	return (smlm_load_word(w->place.from + (size_t)index * SLOT));
}

/* Takes bytes of the room, before the part they encode is read. */
static bool
fits(walk_t *w, uint64_t bytes)
{
	if (bytes > w->place.room)
		return (false);
	w->place.room -= (uint32_t)bytes;
	return (true);
}

/* Writes bytes that the walk took room for. */
static void
put_bytes(walk_t *w, const uint8_t *from, uint32_t bytes)
{
	__builtin_memcpy(w->place.to, from, bytes);
	w->place.to += bytes;
}

/* Writes the low bytes of value: none, 1, 2 or a slot of them. */
static void
put_number(walk_t *w, uint32_t value, uint32_t bytes)
{
	/* A copy of a constant size is a store. */
	switch (bytes) {
	case 0:
		break;
	case 1:
		*w->place.to = (uint8_t)value;
		break;
	case 2:
		__builtin_memcpy(w->place.to, &value, 2);
		break;
	default:
		__builtin_memcpy(w->place.to, &value, SLOT);
		break;
	}
	w->place.to += bytes;
}

/*
 * Judges what is left of the last text where it was written, so what is sent is
 * what was judged: as much as the units pay for, cut before a character.  A
 * cut inside bytes that are no text leaves them so for the next step.
 */
static smlm_packing_t
judge(walk_t *w)
{
	const uint8_t *bytes = w->place.to - w->place.unjudged;
	uint32_t count = w->place.unjudged;

	if (count > w->units * SMLM_ISA_WALK_TEXT) {
		count = w->units * SMLM_ISA_WALK_TEXT;
#ifndef SMLM_CODEC_SEED_TEXT_CUT_ANYWHERE
		for (uint32_t i = 1; i < SMLM_ISA_WALK_TEXT && count > 0 &&
		    smlm_utf8_continues(bytes[count]); i++)
			count--;
#endif
	}
	w->units -= (count + SMLM_ISA_WALK_TEXT - 1) / SMLM_ISA_WALK_TEXT;
	if (!smlm_utf8_valid(bytes, count))
		return (SMLM_PACKING_BAD_MESSAGE);
	w->place.unjudged -= count;
	return (w->place.unjudged > 0 ? SMLM_PACKING_GOES_ON : SMLM_PACKED);
}

/*
 * Leaves the visit of the word at to the next step, which has the units for it.
 */
static smlm_packing_t
put_off(walk_t *w, uint32_t at)
{
	w->place.at = at;
	return (SMLM_PACKING_GOES_ON);
}

/*
 * The byte string or text whose view is in the next slots.  The offset and the
 * length are compared with the owner's extent so that no sum can wrap.  The
 * caller has the units of the longest.
 */
static smlm_packing_t
view(walk_t *w, bool text)
{
	const uint32_t offset = slot_at(w, 1), length = slot_at(w, 2);
	const smlm_bit_source_t owner = smlm_string_bits(w->objects,
	    slot_at(w, 0));
	const uint8_t *bytes;

	if (owner.bytes == NULL || offset % BYTE_BITS != 0 ||
	    length % BYTE_BITS != 0 || offset > owner.extent ||
	    length > owner.extent - offset)
		return (SMLM_PACKING_BAD_MESSAGE);
	bytes = owner.bytes + offset / BYTE_BITS;
#ifdef SMLM_CODEC_SEED_CHECK_PAST_LIMIT
	if (text && !smlm_utf8_valid(bytes, length / BYTE_BITS))
		return (SMLM_PACKING_BAD_MESSAGE);
#endif
	if (!fits(w, length / BYTE_BITS))
		return (SMLM_PACKING_TOO_LARGE);
	put_number(w, length / BYTE_BITS, SLOT);
	put_bytes(w, bytes, length / BYTE_BITS);
	w->units -= OBJECT_UNITS + smlm_walk_copy_units(length / BYTE_BITS);
	w->place.from += (size_t)VIEW_SLOTS * SLOT;
	if (!text)
		return (SMLM_PACKED);
	w->place.unjudged = length / BYTE_BITS;
	return (judge(w));
}

static smlm_packing_t
leaf(walk_t *w, uint32_t entry, uint32_t names)
{
	const smlm_wire_leaf_t info = smlm_wire_leaf(names);
	const uint32_t bytes = info.bytes;

	if (info.string && w->units < VISIT_UNITS)
		return (put_off(w, entry));
	if (!fits(w, bytes))
		return (SMLM_PACKING_TOO_LARGE);
	if (info.string)
#ifndef SMLM_CODEC_SEED_TEXT_AS_BYTES
		return (view(w, names == SMLM_IMAGE_TABLE_LEAF_STRING));
#else
		return (view(w, false));
#endif
	w->units--;
	/* A number narrower than a slot is its low bytes, any other whole slots. */
	if (bytes <= SLOT) {
		put_number(w, slot_at(w, 0), bytes);
		w->place.from += SLOT;
		return (SMLM_PACKED);
	}
	put_bytes(w, w->place.from, bytes);
	w->place.from += bytes;
	return (SMLM_PACKED);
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
 * put_column() for tags, of 1 byte or 2: false where a slot numbers none of the
 * constructors.
 */
static bool
put_tags(uint8_t *to, uint32_t step, const uint8_t *from, uint32_t stride,
    uint32_t count, uint32_t bytes, uint32_t constructors)
{
	uint32_t past = 0, tag;

	for (size_t i = 0; i < count; i++) {
		tag = smlm_load_word(from + i * stride);
		past |= tag >= constructors;
		to[i * step] = (uint8_t)tag;
		if (bytes > 1)
			to[i * step + 1] = (uint8_t)(tag >> 8);
	}
#ifdef SMLM_CODEC_SEED_TAGS_UNCHECKED
	past = 0;
#endif
	return (past == 0);
}

/*
 * The next count elements of the open vector, plain ones whose run is at run:
 * there is room for them.
 */
static smlm_packing_t
columns(walk_t *w, uint32_t run, uint32_t count)
{
	const uint32_t plain = w->place.plain, stride = w->place.stride;
	const uint8_t *from = w->place.from;
	uint32_t at = run, wire = 0;
	smlm_column_t c;

	while (smlm_column_next(w->table, &at, &c)) {
		if (c.constructors > 0) {
			if (!put_tags(w->place.to + wire, plain, from, stride, count,
			    c.bytes, c.constructors))
				return (SMLM_PACKING_BAD_MESSAGE);
			from += SLOT;
			wire += c.bytes;
			continue;
		}
		for (uint32_t s = 0; s < c.slots; s++, from += SLOT) {
			put_column(w->place.to + wire, plain, from, stride, count,
			    c.bytes < SLOT ? c.bytes : SLOT);
			wire += c.bytes < SLOT ? c.bytes : SLOT;
		}
	}
	w->place.from += (size_t)stride * count;
	w->place.room -= plain * count;
	w->place.to += plain * count;
	return (SMLM_PACKED);
}

/* The innermost object ends: the walk goes on after its reference. */
static void
close_object(walk_t *w, uint32_t entry)
{
	w->place.from = w->place.after[--w->place.depth];
	w->place.left = 0;
	w->place.at = smlm_table_names(w->table, entry);
}

/*
 * How many of the next count elements of the open vector, count above 0, the
 * units pay for, which it takes off: a pass over the columns costs a unit for
 * each slot, and one more goes with each few elements.
 */
static uint32_t
paid_elements(walk_t *w, uint32_t count)
{
#ifndef SMLM_CODEC_SEED_COLUMNS_FREE
	const uint32_t slots = w->place.stride / SLOT;
	uint32_t passes = 1 + (count + SMLM_ISA_WALK_ELEMENTS - 1) /
	    SMLM_ISA_WALK_ELEMENTS;

	if (passes * slots > w->units) {
		passes = w->units / slots;
		if (passes < 2)
			return (0);
		count = (passes - 1) * SMLM_ISA_WALK_ELEMENTS;
	}
	w->units -= passes * slots;
#else
	(void)w;
#endif
	return (count);
}

/*
 * The elements left of the open vector, whose element's run starts at run: the
 * plain ones that lie whole within the room, as many as the units pay for, and
 * the end of the vector after its last.
 */
static smlm_packing_t
elements_left(walk_t *w, uint32_t run)
{
	uint32_t count, whole;
	smlm_packing_t outcome;

	w->place.at = run;
	w->place.by_columns = false;
	if (w->place.plain == 0)
		return (SMLM_PACKED);
	whole = w->place.room / w->place.plain;
	if (whole > w->place.left)
		whole = w->place.left;
	if (whole == 0)
		return (SMLM_PACKED);
	count = paid_elements(w, whole);
	w->place.by_columns = count < whole;
	if (count == 0)
		return (SMLM_PACKING_GOES_ON);
#ifdef SMLM_CODEC_SEED_COLUMNS_SHORT
	outcome = columns(w, run, count - 1);
#else
	outcome = columns(w, run, count);
#endif
	w->place.left -= count;
	if (outcome != SMLM_PACKED)
		return (outcome);
	if (w->place.by_columns)
		return (SMLM_PACKING_GOES_ON);
	if (w->place.left == 0)
		close_object(w, run - 2);
	return (SMLM_PACKED);
}

/* The vector whose word is at entry, and the word of its shape after it. */
static smlm_packing_t
vector(walk_t *w, uint32_t entry, uint32_t next)
{
	smlm_elements_t elements;
	uint32_t bytes, plain = 0;

	if (w->units < VISIT_UNITS)
		return (put_off(w, entry));
	if (!fits(w, SLOT))
		return (SMLM_PACKING_TOO_LARGE);
	w->units -= OBJECT_UNITS;
	if (!smlm_elements_read(w->objects, slot_at(w, 0),
	    smlm_shape_id(smlm_table_names(w->table, entry + 1)), &elements))
		return (SMLM_PACKING_BAD_MESSAGE);
	put_number(w, elements.count, SLOT);
	w->place.from += SLOT;
	w->place.at = next;
	if (elements.count == 0 || elements.slots == 0)
		return (SMLM_PACKED);
	bytes = smlm_verbatim_bytes(w->table, entry + 2, elements.slots,
	    elements.width);
	if (bytes > 0) {
		if (!fits(w, (uint64_t)elements.count * bytes))
			return (SMLM_PACKING_TOO_LARGE);
		put_bytes(w, elements.bytes, elements.count * bytes);
		w->units -= smlm_walk_copy_units(elements.count * bytes);
		return (SMLM_PACKED);
	}
	if (elements.slots <= COLUMNS) {
		w->units -= (elements.slots + 1) / 2;
		plain = smlm_plain_bytes(w->table, entry + 2, elements.slots,
		    w->place.room);
	}
	w->place.after[w->place.depth++] = w->place.from;
	w->place.left = elements.count;
	w->place.stride = elements.slots * SLOT;
	w->place.plain = plain;
	w->place.from = elements.bytes;
	return (elements_left(w, entry + 2));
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
static smlm_packing_t
enter_object(walk_t *w, uint32_t run, const smlm_constructor_t *object)
{
	if (smlm_table_names(w->table, run) != object->shape.raw)
		return (SMLM_PACKING_BAD_MESSAGE);
	w->place.at = run + 1;
	w->place.after[w->place.depth++] = w->place.from + SLOT;
	w->place.from = object->bytes;
	return (SMLM_PACKED);
}

/* The datatype whose word is word, at entry. */
static smlm_packing_t
datatype(walk_t *w, uint32_t entry, uint32_t word)
{
	const smlm_datatype_t d = smlm_table_datatype(w->table, entry, word);
	const bool flat = d.representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;
	const uint32_t tag_bytes = smlm_tag_bytes(d.constructors);
	const uint32_t cost = flat ? 1 : OBJECT_UNITS;
	smlm_constructor_t object;
	uint32_t alternative, number, operand, value;

	if (w->units < cost)
		return (put_off(w, entry));
	if (!fits(w, tag_bytes))
		return (SMLM_PACKING_TOO_LARGE);
	w->units -= cost;
	value = slot_at(w, 0);
	if (!constructor_of(w, d.representation, d.stated, value, &number,
	    &object) || number >= d.constructors)
		return (SMLM_PACKING_BAD_MESSAGE);
	put_number(w, number, tag_bytes);

	alternative = smlm_table_word(w->table, d.first + number);
	operand = smlm_table_field(alternative, SMLM_IMAGE_WORD_FIELD_OPERAND);
	w->place.at = smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_NAMES);
	switch (smlm_table_field(alternative,
	    SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND)) {
	case SMLM_IMAGE_TABLE_ALTERNATIVE_RUN:
		if (d.representation == SMLM_IMAGE_TABLE_REPRESENTATION_BOXED)
			return (enter_object(w, operand, &object));
		w->place.at = operand;
		/* A nullable datatype's payload takes the same reference. */
		if (flat)
			w->place.from += SLOT;
		return (SMLM_PACKED);
	case SMLM_IMAGE_TABLE_ALTERNATIVE_SINGLETON:
		if (!constant_has_shape(w, operand, object.shape))
			return (SMLM_PACKING_BAD_MESSAGE);
		break;
	case SMLM_IMAGE_TABLE_ALTERNATIVE_EMPTY:
#ifdef SMLM_CODEC_SEED_UNUSED_SENT
		if (!fits(w, (uint64_t)operand * SLOT))
			return (SMLM_PACKING_TOO_LARGE);
		put_bytes(w, w->place.from + SLOT, operand * SLOT);
#endif
		w->place.from += (size_t)operand * SLOT;
		break;
	default:
		/* An object of the constructor that null stands for. */
		if (value != 0)
			return (SMLM_PACKING_BAD_MESSAGE);
		break;
	}
	w->place.from += SLOT;
	return (SMLM_PACKED);
}

/* The end mark word: where the run it ends goes on. */
static smlm_packing_t
end_run(walk_t *w, uint32_t word)
{
	const uint32_t entry = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES);

	w->units--;
	if (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_LEAVES) ==
	    SMLM_IMAGE_TABLE_LEAVING_INLINE) {
		w->place.from += (size_t)smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS) * SLOT;
		w->place.at = smlm_table_names(w->table, entry);
		return (SMLM_PACKED);
	}
	if (w->place.left > 1) {
		w->place.left--;
		return (elements_left(w, entry + 2));
	}
	close_object(w, entry);
	return (SMLM_PACKED);
}

/*
 * Walks the value from the table's next word to its last, or as far as the units
 * pay for: any visit costs one or more.
 */
static smlm_packing_t
walk(walk_t *w)
{
	smlm_packing_t outcome = SMLM_PACKED;

	while (w->place.at < w->table.end && outcome == SMLM_PACKED) {
		const uint32_t at = w->place.at;
		const uint32_t word = smlm_table_word(w->table, at);
		const uint32_t names = smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_NAMES);

		if (w->units == 0)
			return (SMLM_PACKING_GOES_ON);
		w->place.at++;
		switch (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND)) {
		case SMLM_IMAGE_RUN_KIND_LEAF:
#ifdef SMLM_CODEC_SEED_FIELDS_EXCHANGED
			/* Seeded fault: two words in a row change places. */
			if (names == SMLM_IMAGE_TABLE_LEAF_I32 &&
			    w->place.at < w->table.end &&
			    smlm_table_word(w->table, w->place.at) == word) {
				w->place.from += SLOT;
				(void)leaf(w, at, names);
				w->place.from -= 2 * SLOT;
				outcome = leaf(w, at, names);
				w->place.from += SLOT;
				w->place.at++;
				break;
			}
#endif
			outcome = leaf(w, at, names);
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

/*
 * Makes w a walk by the table of the descriptor, without a place, and gives the
 * message limit of the app; false for a number that is no descriptor's.
 */
static bool
open_table(walk_t *w, const smlm_objects_t *objects, uint32_t descriptor,
    uint32_t *limit)
{
	const smlm_code_t *code = smlm_objects_code(objects);
	const smlm_messages_t messages = smlm_code_messages(code);

	if (descriptor >= messages.count)
		return (false);
	w->objects = objects;
	w->code = code;
	w->table = smlm_codec_table_of(&messages, descriptor);
	*limit = messages.limit;
	return (true);
}

smlm_packing_t
smlm_message_pack_first(smlm_message_walk_t *w, const smlm_objects_t *objects,
    uint32_t descriptor, const uint32_t *slots, uint32_t limit, uint8_t *record)
{
	uint32_t room;

	if (!open_table(w, objects, descriptor, &room))
		return (SMLM_PACKING_BAD_MESSAGE);
	if (room > limit)
		room = limit;
	if (room > SMLM_IMAGE_GREATEST_MESSAGE_LIMIT)
		room = SMLM_IMAGE_GREATEST_MESSAGE_LIMIT;
	/* after is written as each object is opened, so it is not cleared. */
	w->place.at = 0;
	w->place.room = room;
	w->place.unjudged = 0;
	w->place.by_columns = false;
	w->place.left = 0;
	w->place.depth = 0;
	w->place.from = (const uint8_t *)slots;
	w->place.to = record;
	return (walk(w));
}

smlm_packing_t
smlm_message_pack_next(smlm_message_walk_t *w, const smlm_objects_t *objects,
    uint32_t descriptor, const smlm_message_place_t *place)
{
	smlm_packing_t outcome = SMLM_PACKED;
	uint32_t limit;

	if (!open_table(w, objects, descriptor, &limit))
		return (SMLM_PACKING_BAD_MESSAGE);
	w->place = *place;
	if (w->place.unjudged > 0)
		outcome = judge(w);
	else if (w->place.by_columns)
		outcome = elements_left(w, w->place.at);
	return (outcome == SMLM_PACKED ? walk(w) : outcome);
}
