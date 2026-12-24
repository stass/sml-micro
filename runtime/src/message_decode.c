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
 * A step ends where the units it was given do not pay for the next piece, and
 * leaves the place that the next step goes on from: before a word of the table
 * or between two elements taken by columns.  A piece is paid for before it is
 * done, but for the few loads that tell what it is.  An element that lies
 * across the end of the ring is put together and taken as its neighbors are, so
 * the units do not tell where the record lies.
 *
 * The seeded faults (test/CMakeLists.txt), each caught by a test:
 *   SMLM_DECODE_SEED_ONE_PIECE tests a length against the first piece alone;
 *   SMLM_DECODE_SEED_VIEW_OF_RING names the ring's bytes in a view;
 *   SMLM_DECODE_SEED_CLOSED_EARLY closes an object before its fields;
 *   SMLM_DECODE_SEED_ANY_CONSTRUCTOR takes the number after the last;
 *   SMLM_DECODE_SEED_UNUSED_KEPT leaves unused slots as the storage had them;
 *   SMLM_DECODE_SEED_SLOT_PAST writes the slot after the message's;
 *   SMLM_DECODE_SEED_PUBLISHED_EARLY publishes before the test for bytes left;
 *   SMLM_DECODE_SEED_SIGN_LOST extends no number of a column by its sign;
 *   SMLM_DECODE_SEED_ACROSS_BY_PIECE gives an element that lies across the
 *   pieces its last byte for its first;
 *   SMLM_DECODE_SEED_CLOSES_FREE moves an object down for nothing;
 *   SMLM_DECODE_SEED_ROOM_FORGOTTEN begins each step's objects at the frontier.
 */

#include "message_decode.h"

#include "admission.h"
#include "codec_table.h"
#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "walk_units.h"

enum {
	SLOT = SMLM_CODEC_SLOT_BYTES,
	VIEW_SLOTS = 3,		/* the owner, the bit offset, the bit length */
	BYTE_BITS = 8,
};

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
    "a number's first bytes in a slot are those of its encoding");

typedef smlm_decode_walk_t walk_t;

static_assert(1U + (SMLM_CODEC_TABLE_SLOTS * SMLM_IMAGE_WORD_BYTES +
    SMLM_ISA_WALK_BYTES - 1U) / SMLM_ISA_WALK_BYTES <= SMLM_ISA_WALK_UNITS,
    "a step pays for the end of any object, and for zeros in any of its slots");

/* Takes units off, or all that are left where a record is past any limit. */
static void
spend(walk_t *w, uint32_t units)
{
	w->units = w->units > units ? w->units - units : 0;
}

/* Leaves the visit of the word at to the next step, which has its units. */
static smlm_decoding_t
put_off(walk_t *w, uint32_t at)
{
	w->place.at = at;
	return (SMLM_DECODING_GOES_ON);
}

/* Copies the next bytes of the record, or none where it has fewer left. */
static bool
take_bytes(walk_t *w, void *to, uint32_t bytes)
{
	const uint32_t head = bytes < w->piece ? bytes : w->piece;
	const uint32_t rest = bytes - head;

#ifndef SMLM_DECODE_SEED_ONE_PIECE
	if (bytes > w->place.bytes_left)
#else
	if (bytes > w->piece || bytes > w->place.bytes_left)
#endif
		return (false);
	w->place.bytes_left -= bytes;
	if (bytes == 0)
		return (true);
	__builtin_memcpy(to, w->from, head);
	w->from += head;
	w->piece -= head;
	if (rest > 0) {
		/* It lies in the second piece, and all that follows it. */
		__builtin_memcpy((uint8_t *)to + head, w->second, rest);
		w->from = w->second + rest;
		w->piece = UINT32_MAX;
	}
	return (true);
}

/* The next bytes of the record where they lie in one piece, or else NULL. */
static const uint8_t *
take_run(walk_t *w, uint32_t bytes)
{
	const uint8_t *from = w->from;

	if (bytes > w->piece || bytes > w->place.bytes_left)
		return (NULL);
	w->from += bytes;
	w->piece -= bytes;
	w->place.bytes_left -= bytes;
	return (from);
}

/* The unsigned number in the next bytes: none, 1, 2 or a slot of them. */
static bool
number(walk_t *w, uint32_t bytes, uint32_t *value)
{
	const uint8_t *from = take_run(w, bytes);

	*value = 0;
	if (from == NULL)
		return (take_bytes(w, value, bytes));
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

/* The units of writing zero to slots slots, or of moving as many words. */
static uint32_t
slot_units(uint32_t slots)
{
	return (smlm_walk_copy_units(slots * SLOT));
}

/* Writes zero to slots slots, whose units the caller has. */
static void
put_zeros(walk_t *w, uint32_t slots)
{
	spend(w, slot_units(slots));
	while (slots-- > 0)
		*w->place.to++ = 0;
}

/*
 * A byte string or a text: a view of the whole of an object of its own.  The
 * caller has the units of the longest.
 */
static smlm_decoding_t
view(walk_t *w)
{
	smlm_batch_elements_t bytes;
	uint32_t length;

	if (!number(w, SLOT, &length) || length > w->place.bytes_left ||
	    !smlm_batch_add(&w->batch,
	    smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING), length, &bytes))
		return (SMLM_DECODING_BAD_RECORD);
	spend(w, SMLM_WALK_OBJECT_UNITS + smlm_walk_copy_units(length));
#ifdef SMLM_DECODE_SEED_VIEW_OF_RING
	bytes.reference = (uint32_t)(uintptr_t)w->from;
#endif
	w->place.to[0] = bytes.reference;
	w->place.to[1] = 0;
	w->place.to[2] = length * BYTE_BITS;
	w->place.to += VIEW_SLOTS;
	return (take_bytes(w, bytes.words, length) ? SMLM_DECODED :
	    SMLM_DECODING_BAD_RECORD);
}

static smlm_decoding_t
leaf(walk_t *w, uint32_t entry, uint32_t names)
{
	const smlm_wire_leaf_t info = smlm_wire_leaf(names);
	const uint32_t bytes = info.bytes;
	uint32_t value;

	if (info.string)
		return (w->units < SMLM_WALK_VISIT_UNITS ? put_off(w, entry) :
		    view(w));
	spend(w, 1);
	if (bytes > SLOT) {
		if (!take_bytes(w, w->place.to, bytes))
			return (SMLM_DECODING_BAD_RECORD);
		w->place.to += bytes / SLOT;
		return (SMLM_DECODED);
	}
	if (!number(w, bytes, &value))
		return (SMLM_DECODING_BAD_RECORD);
	*w->place.to++ = info.sign && bytes < SLOT ? extended(value, bytes) :
	    value;
	return (SMLM_DECODED);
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
 * The next count elements of the open vector, plain ones whose run is at run
 * and whose bytes lie at from.  False for a tag of no constructor.
 */
static bool
take_columns(walk_t *w, uint32_t run, const uint8_t *from, uint32_t count)
{
	const uint32_t plain = w->place.plain, stride = w->place.stride;
	uint32_t *to = w->place.to;
	uint32_t at = run, wire = 0, bytes, most;
	smlm_column_t c;

	while (smlm_column_next(w->table, &at, &c)) {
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
	w->place.to += stride * count;
	return (true);
}

/*
 * The same wherever the record is cut in two: those that lie whole in the first
 * piece, one put together that lies across both, and those in the second.
 */
static bool
columns(walk_t *w, uint32_t run, uint32_t count)
{
	const uint32_t plain = w->place.plain;
	uint8_t across[SMLM_WALK_COLUMNS * SLOT];
	const uint8_t *from;
	uint32_t whole;

	for (; count > 0; count -= whole) {
		whole = w->piece / plain;
		if (whole >= count)
			whole = count;
		if (whole > 0)
			from = take_run(w, whole * plain);
		else {
			whole = 1;
			from = take_bytes(w, across, plain) ? across : NULL;
#ifdef SMLM_DECODE_SEED_ACROSS_BY_PIECE
			across[0] = across[plain - 1];
#endif
		}
		if (from == NULL || !take_columns(w, run, from, whole))
			return (false);
	}
	return (true);
}

/* The innermost object ends: the decode goes on after its reference. */
static void
close_level(walk_t *w, uint32_t entry)
{
	w->place.to = w->place.after[--w->place.depth];
	w->place.elements = 0;
	w->place.at = smlm_table_names(w->table, entry);
}

/*
 * The elements left of the open vector, plain ones whose run starts at run: as
 * many as the units pay for, and the end of the vector after its last.
 */
static smlm_decoding_t
elements_left(walk_t *w, uint32_t run)
{
	const uint32_t count = smlm_walk_paid_elements(&w->units,
	    w->place.stride, w->place.elements);

	w->place.at = run;
	if (!columns(w, run, count))
		return (SMLM_DECODING_BAD_RECORD);
	w->place.elements -= count;
	w->place.by_columns = w->place.elements > 0;
	if (w->place.by_columns)
		return (SMLM_DECODING_GOES_ON);
	close_level(w, run - 2);
	return (SMLM_DECODED);
}

/* The vector whose word is at entry, and the word of its shape after it. */
static smlm_decoding_t
vector(walk_t *w, uint32_t entry, uint32_t next)
{
	smlm_batch_elements_t elements;
	uint32_t bytes, count, plain = 0;

	if (w->units < SMLM_WALK_VISIT_UNITS)
		return (put_off(w, entry));
	if (!number(w, SLOT, &count) || !smlm_batch_add(&w->batch,
	    smlm_shape_id(smlm_table_names(w->table, entry + 1)), count,
	    &elements))
		return (SMLM_DECODING_BAD_RECORD);
	spend(w, SMLM_WALK_OBJECT_UNITS);
	*w->place.to++ = elements.reference;
	w->place.at = next;
	if (count == 0)
		return (SMLM_DECODED);
	bytes = smlm_verbatim_bytes(w->table, entry + 2, elements.slots,
	    elements.width);
	/* They fit in the room, so the product does not wrap. */
	if (bytes > 0) {
		spend(w, smlm_walk_copy_units(count * bytes));
		return (take_bytes(w, elements.words, count * bytes) ?
		    SMLM_DECODED : SMLM_DECODING_BAD_RECORD);
	}
	if (elements.slots <= SMLM_WALK_COLUMNS) {
		spend(w, (elements.slots + 1) / 2);
		plain = smlm_plain_bytes(w->table, entry + 2, elements.slots,
		    w->place.bytes_left);
	}
	w->place.after[w->place.depth++] = w->place.to;
	w->place.elements = count;
	w->place.stride = elements.slots;
	w->place.plain = plain;
	w->place.to = elements.words;
	w->place.at = entry + 2;
	return (plain > 0 ? elements_left(w, entry + 2) : SMLM_DECODED);
}

/* Goes on in the object of a boxed constructor, whose run starts at run. */
static smlm_decoding_t
open_object(walk_t *w, uint32_t run)
{
	uint32_t *fields;

	if (!smlm_batch_open(&w->batch,
	    smlm_shape_id(smlm_table_names(w->table, run)), &fields))
		return (SMLM_DECODING_BAD_RECORD);
	w->place.after[w->place.depth++] = w->place.to + 1;
	w->place.to = fields;
	w->place.at = run + 1;
#ifdef SMLM_DECODE_SEED_CLOSED_EARLY
	w->place.after[w->place.depth - 1][-1] = smlm_batch_close(&w->batch);
#endif
	return (SMLM_DECODED);
}

/* The reference of the constant at word of the constant section. */
static uint32_t
constant(uint32_t word)
{
	return (smlm_object_word(&(smlm_object_t){ .space = SMLM_SPACE_IMAGE,
	    .at = word }));
}

/* The datatype whose word is word, at entry. */
static smlm_decoding_t
datatype(walk_t *w, uint32_t entry, uint32_t word)
{
	const smlm_datatype_t type = smlm_table_datatype(w->table, entry, word);
	const bool flat = type.representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;
	const uint32_t cost = flat ? 1 : SMLM_WALK_OBJECT_UNITS;
	uint32_t alternative, constructor, operand;

	/* A constructor may leave each slot but the tag's unused. */
	if (w->units < cost + (flat ? slot_units(type.stated - 1) : 0))
		return (put_off(w, entry));
	spend(w, cost);
	if (!number(w, smlm_tag_bytes(type.constructors), &constructor))
		return (SMLM_DECODING_BAD_RECORD);
#ifndef SMLM_DECODE_SEED_ANY_CONSTRUCTOR
	if (constructor >= type.constructors)
#else
	if (constructor > type.constructors)
#endif
		return (SMLM_DECODING_BAD_RECORD);

	alternative = smlm_table_word(w->table, type.first + constructor);
	operand = smlm_table_field(alternative, SMLM_IMAGE_WORD_FIELD_OPERAND);
	w->place.at = smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_NAMES);
	switch (smlm_table_field(alternative,
	    SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND)) {
	case SMLM_IMAGE_TABLE_ALTERNATIVE_RUN:
		if (type.representation == SMLM_IMAGE_TABLE_REPRESENTATION_BOXED)
			return (open_object(w, operand));
		w->place.at = operand;
		/* A nullable datatype's payload takes the same reference. */
		if (flat)
			*w->place.to++ = constructor;
		break;
	case SMLM_IMAGE_TABLE_ALTERNATIVE_SINGLETON:
		*w->place.to++ = constant(operand);
		break;
	case SMLM_IMAGE_TABLE_ALTERNATIVE_EMPTY:
		*w->place.to++ = constructor;
		put_zeros(w, operand);
		break;
	default:
		/* The constructor that null stands for. */
		*w->place.to++ = 0;
		break;
	}
	return (SMLM_DECODED);
}

/*
 * The end mark at at of the run of a constructor's object, whose word is at
 * entry: the object is finished, and its words are moved.
 */
static smlm_decoding_t
end_object(walk_t *w, uint32_t at, uint32_t entry)
{
	uint32_t cost = 1;

#if !defined(SMLM_DECODE_SEED_CLOSES_FREE) &&				\
    !defined(SMLM_DECODE_SEED_CLOSED_EARLY)
	/* An object that the second fault has closed has no words here. */
	cost += slot_units(smlm_batch_open_words(&w->batch));
#endif
	if (w->units < cost)
		return (put_off(w, at));
	spend(w, cost);
#ifndef SMLM_DECODE_SEED_CLOSED_EARLY
	w->place.after[w->place.depth - 1][-1] = smlm_batch_close(&w->batch);
#endif
	close_level(w, entry);
	return (SMLM_DECODED);
}

/* The end mark word, at at: where the run it ends goes on. */
static smlm_decoding_t
end_run(walk_t *w, uint32_t at, uint32_t word)
{
	const uint32_t entry = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES);
	const uint32_t unused = smlm_table_field(word,
	    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS);

	if (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_LEAVES) ==
	    SMLM_IMAGE_TABLE_LEAVING_INLINE) {
		if (w->units < 1 + slot_units(unused))
			return (put_off(w, at));
		spend(w, 1);
#ifndef SMLM_DECODE_SEED_UNUSED_KEPT
		put_zeros(w, unused);
#else
		w->place.to += unused;
#endif
		w->place.at = smlm_table_names(w->table, entry);
		return (SMLM_DECODED);
	}
	if (w->place.elements == 0)
		return (end_object(w, at, entry));
	spend(w, 1);
	if (w->place.elements > 1) {
		w->place.elements--;
		w->place.at = entry + 2;
	} else
		close_level(w, entry);
	return (SMLM_DECODED);
}

/*
 * Decodes from the table's next word to its last, or as far as the units pay
 * for: any visit costs one or more.
 */
static smlm_decoding_t
walk(walk_t *w)
{
	smlm_decoding_t outcome = SMLM_DECODED;

	while (w->place.at < w->table.end && outcome == SMLM_DECODED) {
		const uint32_t at = w->place.at;
		const uint32_t word = smlm_table_word(w->table, at);
		const uint32_t names = smlm_table_field(word,
		    SMLM_IMAGE_WORD_FIELD_NAMES);

		if (w->units == 0)
			return (SMLM_DECODING_GOES_ON);
		w->place.at++;
		switch (smlm_table_field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND)) {
		case SMLM_IMAGE_RUN_KIND_LEAF:
			outcome = leaf(w, at, names);
			break;
		case SMLM_IMAGE_RUN_KIND_VECTOR:
			outcome = vector(w, at, names);
			break;
		case SMLM_IMAGE_RUN_KIND_DATATYPE:
			outcome = datatype(w, at, word);
			break;
		default:
			outcome = end_run(w, at, word);
			break;
		}
	}
	return (outcome);
}

/*
 * The end of a step whose walk came to outcome: a finished value's objects
 * exist, and an unfinished one's room goes with the place.
 */
static smlm_decoding_t
end_step(walk_t *w, smlm_decoding_t outcome)
{
	if (outcome == SMLM_DECODING_GOES_ON) {
		w->place.finished = w->batch.at;
		w->place.open = w->batch.top;
		return (outcome);
	}
	if (outcome != SMLM_DECODED)
		return (outcome);
#ifdef SMLM_DECODE_SEED_SLOT_PAST
	*w->place.to = 0;
#endif
#ifdef SMLM_DECODE_SEED_PUBLISHED_EARLY
	if (w->words > 0)
		smlm_batch_publish(&w->batch);
#endif
	if (w->place.bytes_left > 0)
		return (SMLM_DECODING_BAD_RECORD);
#ifndef SMLM_DECODE_SEED_PUBLISHED_EARLY
	if (w->words > 0)
		smlm_batch_publish(&w->batch);
#endif
	return (SMLM_DECODED);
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

/*
 * Makes w a walk by the table of the descriptor, without a place; false for a
 * number that is no descriptor's.
 */
static bool
open_table(walk_t *w, const smlm_objects_t *objects, uint32_t descriptor)
{
	const smlm_code_t *code = smlm_objects_code(objects);
	const smlm_messages_t messages = smlm_code_messages(code);

	if (descriptor >= messages.count)
		return (false);
	w->table = smlm_codec_table_of(&messages, descriptor);
	w->words = smlm_message_words(code, descriptor);
	return (true);
}

/* Finds the bytes of the record that are left, in either piece. */
static void
seek(walk_t *w, const smlm_record_t *record)
{
	const uint32_t taken = record->bytes - w->place.bytes_left;

	w->second = record->second;
	if (taken < record->first_bytes) {
		w->piece = record->first_bytes - taken;
		w->from = record->first + taken;
	} else {
		/* All that follows lies in the second piece. */
		w->piece = UINT32_MAX;
		w->from = record->second + (taken - record->first_bytes);
	}
}

smlm_decoding_t
smlm_message_decode_first(smlm_decode_walk_t *w, smlm_objects_t *objects,
    smlm_space_kind_t space, uint32_t descriptor, const smlm_record_t *record,
    uint32_t *slots)
{
	smlm_create_outcome_t begun;

	if (!open_table(w, objects, descriptor))
		return (SMLM_DECODING_BAD_RECORD);
	if (w->words > 0) {
		begun = smlm_batch_begin(objects, space, w->words, &w->batch);
		if (begun != SMLM_CREATE_STARTED)
			return (begun == SMLM_CREATE_BUSY ? SMLM_DECODING_BUSY :
			    SMLM_DECODING_NO_ROOM);
	} else
		w->batch = (smlm_batch_t){ .objects = objects, .space = space };
	/* after is written as each object is opened, so it is not cleared. */
	w->place.at = 0;
	w->place.bytes_left = record->bytes;
	w->place.by_columns = false;
	w->place.elements = 0;
	w->place.depth = 0;
	w->place.to = slots;
	seek(w, record);
	return (end_step(w, walk(w)));
}

smlm_decoding_t
smlm_message_decode_next(smlm_decode_walk_t *w, smlm_objects_t *objects,
    smlm_space_kind_t space, uint32_t descriptor, const smlm_record_t *record,
    const smlm_decode_place_t *place)
{
	smlm_decoding_t outcome = SMLM_DECODED;

	if (!open_table(w, objects, descriptor))
		return (SMLM_DECODING_BAD_RECORD);
	w->place = *place;
	w->batch = (smlm_batch_t){ .objects = objects, .space = space,
	    .at = place->finished, .top = place->open };
#ifdef SMLM_DECODE_SEED_ROOM_FORGOTTEN
	w->batch.at = smlm_frontier(objects, space);
#endif
	seek(w, record);
	if (w->place.by_columns)
		outcome = elements_left(w, w->place.at);
	return (end_step(w, outcome == SMLM_DECODED ? walk(w) : outcome));
}
