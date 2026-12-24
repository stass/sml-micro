/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The record of a frame, decoded (fuzz_decode.h).  The decoder is compiled
 * here with loads of the table, copies of the record and closed objects that
 * count.
 */

#include "fuzz_decode.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fuzz_tables.h"
#include "load.h"
#include "object_block.h"
#include "smlm_isa.h"
#include "walk_units.h"

static uint32_t closed, copied, copies, loads, spent;

static uint32_t
counted_load(const uint8_t *bytes, uint32_t count)
{
	loads++;
	return (smlm_load_le(bytes, count));
}

static uint32_t
counted_word(const uint8_t *bytes)
{
	loads++;
	return (smlm_load_word(bytes));
}

static void
counted_copy(void *to, const void *from, size_t bytes)
{
	copied += (uint32_t)bytes;
	copies++;
	memcpy(to, from, bytes);
}

static uint32_t
counted_close(smlm_batch_t *batch)
{
	closed++;
	return (smlm_batch_close(batch));
}

smlm_decoding_t	counted_decode_first(smlm_decode_walk_t *w,
    smlm_objects_t *objects, smlm_space_kind_t space, uint32_t descriptor,
    const smlm_record_t *record, uint32_t *slots);
smlm_decoding_t	counted_decode_next(smlm_decode_walk_t *w,
    smlm_objects_t *objects, smlm_space_kind_t space, uint32_t descriptor,
    const smlm_record_t *record, const smlm_decode_place_t *place);
uint32_t	counted_message_words(const smlm_code_t *code,
    uint32_t descriptor);

/* Only the reads of a table go through load.h. */
#define	smlm_load_le		counted_load
#define	smlm_load_word		counted_word
#define	__builtin_memcpy	counted_copy
#define	smlm_batch_close	counted_close
#define	smlm_message_decode_first	counted_decode_first
#define	smlm_message_decode_next	counted_decode_next
#define	smlm_message_words	counted_message_words
#include "../src/message_decode.c"
#undef	smlm_load_le
#undef	smlm_load_word
#undef	__builtin_memcpy
#undef	smlm_batch_close
#undef	smlm_message_decode_first
#undef	smlm_message_decode_next
#undef	smlm_message_words

enum {
	SPACE = 256,		/* the words of the heap and of the scratch */
	DEAD = 5,		/* those of an object no value names */
	BLOCK = OBJECT_BLOCK_WORDS(SPACE, SPACE),
	STALE = 0x5A5A5A5A,	/* a word beyond a frontier */
	/* More units than the decode of any record takes. */
	NO_CUT = 1 << 20,
	/* The most loads through load.h that a unit of a step stands for. */
	LOADS_PER_UNIT = 8,
};

static const smlm_owner_t owner = { .kind = SMLM_PENDING_CREATION };

/* A process that receives, and its block as it was before. */
typedef struct receiver receiver_t;

struct receiver {
	uint32_t		 block[BLOCK];
	uint32_t		 before[BLOCK];
	smlm_regions_storage_t	 regions_storage;
	smlm_objects_storage_t	 objects_storage;
	smlm_objects_t		*objects;
	smlm_space_kind_t	 space;
	uint32_t		 frontier;
};

static void
require(bool holds, const char *what)
{
	if (!holds) {
		fprintf(stderr, "fuzz_decode: %s\n", what);
		abort();
	}
}

/* Creates an object of the space from source, or of zeros. */
static bool
create(receiver_t *r, smlm_space_kind_t space, smlm_shape_id_t shape,
    uint32_t count, const uint32_t *source, uint32_t source_words,
    smlm_object_t *object)
{
	smlm_step_outcome_t step;

	if (smlm_create_begin(r->objects, owner, space, shape, (int32_t)count,
	    source_words) != SMLM_CREATE_STARTED)
		return (false);
	do
		step = smlm_create_step(r->objects, owner, source, object);
	while (step == SMLM_CREATE_MORE);
	require(step == SMLM_CREATE_DONE, "a creation that does not end");
	return (true);
}

/*
 * A process with room words free in the space, after a dead object.  Every
 * word beyond the frontier is stale and has a start bit, as after a
 * collection.
 */
static void
prepare(receiver_t *r, const smlm_code_t *code, smlm_space_kind_t space,
    uint32_t room)
{
	const smlm_block_layout_t layout = object_block_layout(SPACE, SPACE);
	const bool heap = space == SMLM_SPACE_HEAP;
	const uint32_t at = heap ? layout.heap_at : layout.scratch_at;
	uint32_t *map = r->block + (heap ? layout.heap_map_at :
	    layout.scratch_map_at);
	smlm_object_t dead;

	memset(r->block, 0, sizeof(r->block));
	require(smlm_objects_init(&r->objects_storage, r->block, BLOCK, &layout,
	    code, &r->objects), "no object memory");
	smlm_objects_bind(r->objects, code, smlm_regions_init(
	    &r->regions_storage, SPACE * SMLM_IMAGE_WORD_BYTES));
	require(create(r, space, smlm_shape_id(
	    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING), (SPACE - room - 2) *
	    SMLM_IMAGE_WORD_BYTES, NULL, 0, &dead), "no dead object");
	r->space = space;
	r->frontier = smlm_frontier(r->objects, space);
	require(r->frontier == at + SPACE - room, "another room");
	for (uint32_t w = r->frontier - at; w < SPACE; w++) {
		r->block[at + w] = STALE;
		map[w / 32] |= UINT32_C(1) << w % 32;
	}
	memcpy(r->before, r->block, sizeof(r->block));
}

/*
 * Requires that only the words of the room and the start bits of that space
 * changed, and that the bits below the frontier are those of headers.
 */
static void
check_block(const receiver_t *r, uint32_t room)
{
	const smlm_block_layout_t layout = object_block_layout(SPACE, SPACE);
	const bool heap = r->space == SMLM_SPACE_HEAP;
	const uint32_t at = heap ? layout.heap_at : layout.scratch_at;
	const uint32_t map = heap ? layout.heap_map_at : layout.scratch_map_at;
	uint32_t header = r->frontier;

	for (uint32_t w = 0; w < BLOCK; w++)
		require(r->block[w] == r->before[w] ||
		    (w >= r->frontier && w < r->frontier + room) ||
		    (w >= map && w < map + SPACE / 32),
		    "a write outside the room");
	for (uint32_t w = r->frontier; w < smlm_frontier(r->objects, r->space);
	    w++) {
		require((r->block[map + (w - at) / 32] >> (w - at) % 32 & 1) ==
		    (w == header), "a start bit of no header");
		if (w == header)
			header += 1 + smlm_header_size((smlm_header_t){
			    .raw = r->block[w] });
	}
	require(header == smlm_frontier(r->objects, r->space),
	    "an object past the frontier");
}

/* The slots and the words of the space from at to its frontier. */
static received_t
received(const receiver_t *r, const uint32_t *slots, uint32_t at)
{
	received_t value = { .at = at };

	memcpy(value.slots, slots, sizeof(value.slots));
	value.count = smlm_frontier(r->objects, r->space) - at;
	require(value.count <= SMLM_CODEC_TABLE_SLOTS, "a value of more words");
	memcpy(value.words, r->block + at, value.count * sizeof(value.words[0]));
	return (value);
}

typedef struct frame frame_t;

struct frame {
	const uint8_t		*record;
	uint32_t		 bytes;
	uint32_t		 limit;
	uint32_t		 split;
	uint32_t		 descriptor;
	smlm_shape_id_t		 holder;
	smlm_space_kind_t	 space;
	record_verdict_t	*verdict;
};

/* A record in two pieces of memory of their own, which end where that does. */
typedef struct {
	uint8_t		*first, *second;
	smlm_record_t	 record;
} pieces_t;

static pieces_t
pieces_of(const frame_t *f, uint32_t split)
{
	const uint32_t head = split < f->bytes ? split : f->bytes;
	pieces_t p = {
		.first = malloc((size_t)head + 1),
		.second = malloc((size_t)(f->bytes - head) + 1),
	};

	require(p.first != NULL && p.second != NULL, "out of memory");
	if (f->bytes > 0) {
		memcpy(p.first + 1, f->record, head);
		memcpy(p.second + 1, f->record + head, f->bytes - head);
	}
	p.record = (smlm_record_t){ .first = p.first + 1,
	    .second = p.second + 1, .first_bytes = split, .bytes = f->bytes };
	return (p);
}

/*
 * Decodes the record, split at split, into slots in steps of units units, in
 * *steps of them, where every slot past the message's must stay as it was.
 * Each step finds the record elsewhere, does no more than its units pay for,
 * and goes on by something, and only the last makes an object.
 */
static smlm_decoding_t
decode_split(receiver_t *r, const smlm_code_t *code, const frame_t *f,
    uint32_t split, uint32_t units, uint32_t *slots, uint32_t *steps)
{
	const smlm_messages_t messages = smlm_code_messages(code);
	const uint32_t count = f->descriptor >= messages.count ? 0 :
	    smlm_descriptor_record(&messages, f->descriptor)[
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_SLOTS_OFFSET];
	uint32_t all_copied = 0, all_closed = 0, all_loads = 0;
	smlm_decode_place_t before = { .at = 0 };
	smlm_decode_walk_t w;
	smlm_decoding_t outcome;
	pieces_t p;

	for (uint32_t i = 0; i < SMLM_CODEC_SENDABLE_SLOTS; i++)
		slots[i] = STALE;
	*steps = 0;
	do {
		p = pieces_of(f, split);
		loads = copied = copies = closed = 0;
		memset(&w, 0xA5, sizeof(w));
		w.units = units;
		outcome = (*steps)++ == 0 ? counted_decode_first(&w, r->objects,
		    f->space, f->descriptor, &p.record, slots) :
		    counted_decode_next(&w, r->objects, f->space,
		    f->descriptor, &p.record, &before);
		spent = units - w.units;
		free(p.second);
		free(p.first);
		require(loads <= units * LOADS_PER_UNIT,
		    "more loads than a step pays for");
		require(copies <= units * SMLM_ISA_WALK_ELEMENTS,
		    "more elements than a step pays for");
		require(outcome != SMLM_DECODING_GOES_ON || *steps == 1 ||
		    before.at != w.place.at ||
		    before.bytes_left != w.place.bytes_left ||
		    before.to != w.place.to, "a step that does nothing");
		require(outcome != SMLM_DECODING_GOES_ON ||
		    smlm_frontier(r->objects, r->space) == r->frontier,
		    "an object before the last step");
		before = w.place;
		all_loads += loads;
		all_copied += copied;
		all_closed += closed;
	} while (outcome == SMLM_DECODING_GOES_ON);
	loads = all_loads;
	copied = all_copied;
	closed = all_closed;
	for (uint32_t i = count; i < SMLM_CODEC_SENDABLE_SLOTS; i++)
		require(slots[i] == STALE, "a write past the message's slots");
	return (outcome);
}

/* Requires that the value in slots encodes to the record. */
static void
check_encoding(const receiver_t *r, const frame_t *f, const uint32_t *slots)
{
	uint8_t wire[SMLM_IMAGE_GREATEST_MESSAGE_LIMIT];
	uint32_t bytes;

	/* No ring holds a longer one. */
	if (f->bytes > f->limit)
		return;
	require(textless_message_pack(r->objects, f->descriptor, slots, f->limit,
	    wire, &bytes) == SMLM_PACKED && bytes == f->bytes &&
	    memcmp(wire, f->record, f->bytes) == 0,
	    "a value that is not the record's");
}

/*
 * Decodes with no word to spare, in one step and in several, whose number does
 * not tell where the record is split.
 */
static void
receive_tight(receiver_t *r, const smlm_code_t *code, const frame_t *f,
    uint32_t split, uint32_t room)
{
	enum { CUTS = 4 };
	static uint32_t steps_of[CUTS];
	record_verdict_t *verdict = f->verdict;
	uint32_t slots[SMLM_CODEC_SENDABLE_SLOTS], steps;
	smlm_decoding_t outcome;
	received_t value;

	prepare(r, code, f->space, room);
	outcome = decode_split(r, code, f, split, NO_CUT, slots, &steps);
	check_block(r, room);
	/* An element that lies in both pieces is put together first. */
	require(copied <= f->bytes + (split > 0 && split < f->bytes ?
	    SMLM_WALK_COLUMNS * SMLM_CODEC_SLOT_BYTES : 0),
	    "a byte read twice");
	if (outcome == SMLM_DECODED)
		check_encoding(r, f, slots);
	else
		require(outcome == SMLM_DECODING_BAD_RECORD &&
		    smlm_frontier(r->objects, r->space) == r->frontier,
		    "an object of a refused record");
	value = received(r, slots, r->frontier);
	if (split == 0) {
		verdict->outcome = outcome;
		verdict->table_words = loads;
		verdict->copied = copied;
		verdict->closed = closed;
		verdict->units = spent;
		verdict->value = value;
	}
	require(loads <= verdict->table_words || outcome != SMLM_DECODED ||
	    split < f->bytes, "more loads of a record in one piece");
	require(outcome == verdict->outcome &&
	    (outcome != SMLM_DECODED ||
	    memcmp(&value, &verdict->value, sizeof(value)) == 0),
	    "a decode that depends on where the ring ends");
	for (uint32_t extra = 0; extra < CUTS; extra++) {
		prepare(r, code, f->space, room);
		require(decode_split(r, code, f, split, SMLM_ISA_WALK_UNITS +
		    extra, slots, &steps) == outcome, "a cut decode ends otherwise");
		check_block(r, room);
		if (outcome != SMLM_DECODED)
			continue;
		value = received(r, slots, r->frontier);
		require(memcmp(&value, &verdict->value, sizeof(value)) == 0,
		    "a cut decode makes another value");
		if (split == 0)
			steps_of[extra] = steps;
		require(steps == steps_of[extra],
		    "steps that depend on where the ring ends");
	}
}

/*
 * Decodes with room to spare, has a scratch object hold the value, and
 * collects: the dead object goes, and the value stays.
 */
static void
receive_and_collect(receiver_t *r, const smlm_code_t *code, const frame_t *f)
{
	const smlm_block_layout_t layout = object_block_layout(SPACE, SPACE);
	uint32_t slots[SMLM_CODEC_SENDABLE_SLOTS], stack[1] = { 0 }, steps;
	const smlm_frames_t frames = { .stack = stack, .words = 1 };
	record_verdict_t *verdict = f->verdict;
	const bool heap = f->space == SMLM_SPACE_HEAP;
	smlm_description_t d;
	smlm_object_t holder;
	uint32_t at, count;

	prepare(r, code, f->space, SPACE - DEAD);
	require(decode_split(r, code, f, f->split, SMLM_ISA_WALK_UNITS,
	    slots, &steps) == verdict->outcome,
	    "a decode that depends on the room to spare");
	if (verdict->outcome != SMLM_DECODED ||
	    !smlm_code_describe(code, f->holder, &d) || d.element ||
	    d.slots == 0 || d.slots > SMLM_CODEC_SENDABLE_SLOTS)
		return;
	verdict->kept = received(r, slots, r->frontier);
	if (!create(r, SMLM_SPACE_SCRATCH, f->holder, 0, slots, d.slots,
	    &holder))
		return;
	smlm_objects_collect_always(r->objects);
	verdict->held = smlm_heap_make_room(r->objects, &frames, 1) ==
	    SMLM_ROOM_THERE;
	if (!verdict->held)
		return;
	/* Of the heap, the value alone is left, at its start. */
	at = heap ? layout.heap_at : r->frontier;
	count = verdict->kept.count;
	verdict->held = !heap ||
	    smlm_frontier(r->objects, r->space) == at + count;
	memcpy(slots, r->block + holder.at + 1, d.slots * sizeof(slots[0]));
	verdict->kept = (received_t){ .at = at, .count = count };
	memcpy(verdict->kept.slots, slots, sizeof(slots));
	memcpy(verdict->kept.words, r->block + at, count * sizeof(slots[0]));
}

static void
receive_frame(const smlm_code_t *code, void *context)
{
	static receiver_t r;
	const frame_t *f = context;
	frame_t other = *f;
	const uint32_t room = counted_message_words(code, f->descriptor);
	uint32_t slots[SMLM_CODEC_SENDABLE_SLOTS], steps;

	f->verdict->room = room;
	for (uint32_t split = 0; split <= f->bytes + 1; split++)
		receive_tight(&r, code, f, split, room);
	receive_and_collect(&r, code, f);
	prepare(&r, code, f->space, SPACE - DEAD);
	other.descriptor = UINT32_MAX;
	require(decode_split(&r, code, &other, f->split, NO_CUT, slots,
	    &steps) ==
	    SMLM_DECODING_BAD_RECORD, "a value of no descriptor");
	require(smlm_create_begin(r.objects, owner, f->space, smlm_shape_id(
	    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING), 0, 0) ==
	    SMLM_CREATE_STARTED, "no creation");
	require(decode_split(&r, code, f, f->split, NO_CUT, slots, &steps) ==
	    (room == 0 ? f->verdict->outcome : SMLM_DECODING_BUSY),
	    "a decode under a creation");
	check_block(&r, 0);
	if (room == 0)
		return;
	prepare(&r, code, f->space, room - 1);
	require(decode_split(&r, code, f, f->split, NO_CUT, slots, &steps) ==
	    SMLM_DECODING_NO_ROOM && loads <= 3 && copied == 0,
	    "a decode in a room a word short");
	check_block(&r, 0);
}

bool
fuzz_decode(const uint8_t *data, size_t size, record_verdict_t *verdict)
{
	enum { HEAD = 2, TAIL = 4 };
	smlm_refusal_t refusal;
	frame_t f = { .verdict = verdict };
	const uint8_t *tail;
	size_t image;

	*verdict = (record_verdict_t){ .outcome = SMLM_DECODING_BAD_RECORD };
	if (size < HEAD + TAIL)
		return (false);
	image = smlm_load_le(data, HEAD);
	if (image > size - HEAD - TAIL)
		image = size - HEAD - TAIL;
	tail = data + HEAD + image;
	f.descriptor = tail[0] >> 1;
	f.space = (tail[0] & 1) != 0 ? SMLM_SPACE_SCRATCH : SMLM_SPACE_HEAP;
	f.split = tail[1];
	f.holder = smlm_shape_id(smlm_load_le(tail + 2, 2));
	f.record = tail + TAIL;
	f.bytes = (uint32_t)(size - HEAD - TAIL - image);
	/* More than any limit: a ring has no longer records. */
	if (f.bytes > 300)
		f.bytes = 300;
	f.limit = image > 0 ? data[HEAD] + UINT32_C(1) : 1;
	return (smlm_fuzz_tables_then(data + HEAD, image, &refusal,
	    receive_frame, &f) == SMLM_ADMITTED);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	record_verdict_t verdict;

	(void)fuzz_decode(data, size, &verdict);
	return (0);
}
