/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The open build of a process: the allocation interface that holds it.  A
 * value written field by field is compared with a model that sets one bit
 * at a time, over storage and start maps that begin as zeros and as ones,
 * and every request that would move a frontier or a mark is made while a
 * build is open.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "object.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "unit.h"
#include "units.h"

/* The block: the heap, the scratch, their maps and the collector's memory. */
#define	HEAP_AT		1
#define	HEAP_WORDS	40
#define	HEAP_MAP_AT	(HEAP_AT + HEAP_WORDS)
#define	SCRATCH_AT	(HEAP_MAP_AT + 2)
#define	SCRATCH_WORDS	24
#define	SCRATCH_MAP_AT	(SCRATCH_AT + SCRATCH_WORDS)
#define	MARK_AT		(SCRATCH_MAP_AT + 1)
#define	BLOCKS_AT	(MARK_AT + 2)
#define	MARK_STACK_AT	(BLOCKS_AT + 2)
#define	MARK_ENTRIES	2
#define	BLOCK_WORDS	(MARK_STACK_AT + 2 * MARK_ENTRIES)

static const smlm_block_layout_t LAYOUT = {
	.heap_at = HEAP_AT, .heap_words = HEAP_WORDS, .heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT, .scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
	.mark_at = MARK_AT, .blocks_at = BLOCKS_AT,
	.mark_stack_at = MARK_STACK_AT, .mark_stack_entries = MARK_ENTRIES,
};

enum {
	SLOTS = 8,
	PROGRAM_UNITS = 64,
	ROOT_MAPS = 4,
	/* The words of a string before its bytes: its header and count. */
	HEAD_WORDS = 2,
	/* The bytes of the largest value a case builds. */
	VALUE_BYTES = 64,
};

#define	BYTES	smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING)
#define	BITS	smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING)

static const smlm_space_kind_t spaces[] = { SMLM_SPACE_HEAP,
	SMLM_SPACE_SCRATCH };

typedef struct fixture fixture_t;

struct fixture {
	smlm_code_storage_t	 code_storage;
	smlm_objects_storage_t	 storage;
	smlm_regions_storage_t	 region_storage;
	smlm_refusal_t		 refusal;
	const smlm_code_t	*code;
	smlm_objects_t		*objects;
	smlm_regions_t		*regions;
	uint8_t			*scratch;
	uint8_t			 table[4];
	uint8_t			 code_bytes[PROGRAM_UNITS *
	    SMLM_ISA_CODE_UNIT_BYTES];
	uint8_t			 maps[8 * ROOT_MAPS];
	uint32_t		 units;
	uint32_t		 map_count;
	uint32_t		 block[BLOCK_WORDS];
	uint32_t		 stack[SLOTS];
};

static void
put_le(uint8_t *at, uint32_t value)
{
	for (int i = 0; i < 4; i++)
		at[i] = (uint8_t)(value >> 8 * i);
}

static uint32_t
image_field(smlm_image_word_field_t f, uint32_t value)
{
	smlm_image_word_field_info_t info = { .shift = 0 };

	(void)smlm_image_word_field_lookup(f, &info);
	return (value << info.shift);
}

static uint32_t
isa_field(smlm_isa_word_field_t f, uint32_t value)
{
	smlm_isa_word_field_info_t info = { .shift = 0 };

	(void)smlm_isa_word_field_lookup(f, &info);
	return (value << info.shift);
}

static void
emit_unit(fixture_t *f, uint32_t unit)
{
	if (f->units == PROGRAM_UNITS)
		__builtin_trap();
	for (uint32_t b = 0; b < SMLM_ISA_CODE_UNIT_BYTES; b++)
		f->code_bytes[f->units * SMLM_ISA_CODE_UNIT_BYTES + b] =
		    (uint8_t)(unit >> 8 * b);
	f->units++;
}

static void
emit(fixture_t *f, smlm_isa_opcode_t op, uint32_t a, uint32_t b)
{
	emit_unit(f, isa_field(SMLM_ISA_WORD_FIELD_OP, op) |
	    isa_field(SMLM_ISA_WORD_FIELD_A, a) |
	    isa_field(SMLM_ISA_WORD_FIELD_B, b));
}

/* The next instruction is a collection point whose live slots are roots. */
static void
emit_map(fixture_t *f, uint32_t roots)
{
	if (f->map_count == ROOT_MAPS)
		__builtin_trap();
	put_le(f->maps + 8 * f->map_count,
	    image_field(SMLM_IMAGE_WORD_FIELD_MAP_PC, f->units) |
	    image_field(SMLM_IMAGE_WORD_FIELD_MAP_WINDOW, 0));
	put_le(f->maps + 8 * f->map_count + 4, roots);
	f->map_count++;
}

/*
 * Admits the code emitted into f, ended by HALT r0, and makes its object
 * memory, both spaces empty, every word of its block and maps noise.
 */
static void
admit(smlm_unit_t *unit, fixture_t *f, uint32_t noise)
{
	smlm_sections_t sections;
	size_t scratch_bytes;

	emit(f, SMLM_ISA_OPCODE_HALT, 0, 0);
	for (uint32_t w = 0; w < BLOCK_WORDS; w++)
		f->block[w] = noise;
	put_le(f->table, image_field(SMLM_IMAGE_WORD_FIELD_ENTRY, 0) |
	    image_field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, SLOTS - 1));
	sections = (smlm_sections_t){
		.table = f->table, .table_bytes = sizeof(f->table),
		.code = f->code_bytes,
		.code_bytes = f->units * SMLM_ISA_CODE_UNIT_BYTES,
		.root_maps = f->maps, .root_maps_bytes = 8 * f->map_count,
	};
	scratch_bytes = smlm_admission_scratch_bytes(sections.code_bytes);
	f->scratch = smlm_unit_alloc(scratch_bytes);
	if (smlm_admit(SMLM_ISA_ROLE_TEST, &sections, f->scratch,
	    scratch_bytes, NULL, 0, &f->code_storage, &f->code,
	    &f->refusal) != SMLM_ADMITTED ||
	    !smlm_objects_init(&f->storage, f->block, BLOCK_WORDS, &LAYOUT,
	    f->code, &f->objects))
		smlm_unit_fail(unit, __FILE__, __LINE__, "fixture"), exit(1);
}

/*
 * The object memory of a process stopped at PC 0, a collection point whose
 * one root is slot 0, bound to a region state with no region open.
 */
static fixture_t *
interface_fixture(smlm_unit_t *unit, uint32_t noise)
{
	fixture_t *f = smlm_unit_alloc(sizeof(*f));

	memset(f, 0, sizeof(*f));
	emit_map(f, 1);
	admit(unit, f, noise);
	f->regions = smlm_regions_init(&f->region_storage, UINT32_MAX);
	smlm_objects_bind(f->objects, f->code, f->regions);
	return (f);
}

static void
release(fixture_t *f)
{
	free(f->scratch);
	free(f);
}

static smlm_frames_t
frames_of(fixture_t *f)
{
	return ((smlm_frames_t){ .stack = f->stack, .words = SLOTS });
}

static smlm_create_outcome_t
begin(fixture_t *f, smlm_space_kind_t space, smlm_shape_id_t shape,
    int32_t bits)
{
	smlm_frames_t frames = frames_of(f);

	return (smlm_build_begin(f->objects, &frames, space, shape, bits));
}

/* The bytes of words of f's block from word at. */
static const uint8_t *
bytes_at(const fixture_t *f, uint32_t at)
{
	return ((const uint8_t *)(f->block + at));
}

/* Whether the start bit of block word at of space is set. */
static bool
starts_at(const fixture_t *f, smlm_space_kind_t space, uint32_t at)
{
	uint32_t map = space == SMLM_SPACE_HEAP ? HEAP_MAP_AT : SCRATCH_MAP_AT;
	uint32_t bit = at - (space == SMLM_SPACE_HEAP ? HEAP_AT : SCRATCH_AT);

	return ((f->block[map + bit / 32] >> bit % 32 & 1) != 0);
}

/* Appends the low width bits of value to the model, one bit at a time. */
static void
model_append(uint8_t *model, uint32_t *position, uint64_t value,
    uint32_t width)
{
	while (width-- > 0) {
		if ((value >> width & 1) != 0)
			model[*position / 8] |= (uint8_t)(0x80 >> *position % 8);
		(*position)++;
	}
}

/*
 * Whether the object at word at of space, of bits bits of shape, is the
 * string of model: its header, its count, its bytes, zeros to the end of
 * its last word, and the start bit of its header alone among its words.
 */
static bool
is_string(const fixture_t *f, smlm_space_kind_t space, uint32_t at,
    smlm_shape_id_t shape, const uint8_t *model, uint32_t bits)
{
	uint32_t words = 1 + (bits + 31) / 32;
	smlm_header_t header;

	if (!smlm_header_make(shape, words, &header) ||
	    f->block[at] != header.raw ||
	    f->block[at + 1] != (shape.raw == BITS.raw ? bits : bits / 8) ||
	    memcmp(bytes_at(f, at + HEAD_WORDS), model, 4 * (words - 1)) != 0 ||
	    !starts_at(f, space, at))
		return (false);
	for (uint32_t w = 1; w <= words; w++)
		if (starts_at(f, space, at + w))
			return (false);
	return (true);
}

/*
 * A build of every length up to four words and a bit, as bits and, where
 * it is whole bytes, as bytes, its fields of a
 * width that grows from each start, so that fields share bytes and cross
 * words at every alignment: the object is the model's whatever the storage
 * and its start map held, and it is one only from its seal.
 */
static void
test_build_every_length(smlm_unit_t *unit)
{
	const uint32_t noises[] = { 0, UINT32_MAX };
	smlm_access_t any = { .kind = SMLM_ACCESS_OWNER };
	smlm_object_t o;

	for (uint32_t c = 0; c < 8; c++)
		for (uint32_t bits = 0; bits <= 129; bits += c < 4 ? 1 : 8) {
			smlm_space_kind_t space = spaces[c / 2 % 2];
			smlm_shape_id_t shape = c < 4 ? BITS : BYTES;
			fixture_t *f = interface_fixture(unit, noises[c % 2]);
			uint8_t model[VALUE_BYTES] = { 0 };
			uint32_t at = smlm_frontier(f->objects, space);
			uint32_t given = 0, sealed, width = 1 + bits % 7;
			uint64_t value = UINT64_C(0x9E3779B97F4A7C15);

			SMLM_CHECK(unit, begin(f, space, shape, (int32_t)bits) ==
			    SMLM_CREATE_STARTED);
			while (given < bits) {
				if (width > bits - given)
					width = bits - given;
				SMLM_CHECK(unit, smlm_build_integer(f->objects,
				    value, width));
				model_append(model, &given, value, width);
				SMLM_CHECK(unit, smlm_frontier(f->objects,
				    space) == at && !smlm_resolve(f->objects,
				    4 * at, &any, &o));
				value = value * 5 + 1;
				width = 1 + (width + 12) % 64;
			}
			SMLM_CHECK(unit, smlm_build_open(f->objects) &&
			    smlm_build_seal(f->objects, &o, &sealed));
			SMLM_CHECK(unit, sealed == bits && o.at == at &&
			    o.space == space &&
			    is_string(f, space, at, shape, model, bits));
			SMLM_CHECK(unit, smlm_resolve(f->objects,
			    smlm_object_word(&o), &any, &o) &&
			    !smlm_build_open(f->objects) &&
			    smlm_frontier(f->objects, space) ==
			    at + HEAD_WORDS + (bits + 31) / 32);
			release(f);
		}
}

/*
 * What a build refuses before it opens, each length before the room: a
 * negative one, one that is no whole count of bytes, one above the limit
 * of its shape, and one with no room.  The largest value that fits opens.
 */
static void
test_build_begin_refusals(smlm_unit_t *unit)
{
	const int32_t limit = 32 * (SMLM_IMAGE_ELEMENT_PAYLOAD_WORDS - 1);
	const uint32_t room[] = { HEAP_WORDS, SCRATCH_WORDS };
	fixture_t *f = interface_fixture(unit, UINT32_MAX);
	uint32_t before[BLOCK_WORDS];

	memcpy(before, f->block, sizeof(before));
	for (uint32_t s = 0; s < 2; s++) {
		int32_t fits = (int32_t)(32 * (room[s] - HEAD_WORDS));

		SMLM_CHECK(unit, begin(f, spaces[s], BYTES, -8) ==
		    SMLM_CREATE_BAD_COUNT);
		SMLM_CHECK(unit, begin(f, spaces[s], BITS, INT32_MIN) ==
		    SMLM_CREATE_BAD_COUNT);
		SMLM_CHECK(unit, begin(f, spaces[s], BYTES, limit + 9) ==
		    SMLM_CREATE_BAD_COUNT);
		SMLM_CHECK(unit, begin(f, spaces[s], BYTES, limit + 8) ==
		    SMLM_CREATE_TOO_LARGE);
		SMLM_CHECK(unit, begin(f, spaces[s], BITS, limit + 1) ==
		    SMLM_CREATE_TOO_LARGE);
		SMLM_CHECK(unit, begin(f, spaces[s], BITS, limit) ==
		    SMLM_CREATE_NO_ROOM);
		SMLM_CHECK(unit, begin(f, spaces[s], smlm_shape_id(
		    SMLM_IMAGE_BUILTIN_SHAPES), 0) == SMLM_CREATE_REFUSED);
		SMLM_CHECK(unit, smlm_build_without_objects(f->code, spaces[s],
		    BYTES, 4) == SMLM_CREATE_BAD_COUNT);
		SMLM_CHECK(unit, smlm_build_without_objects(f->code, spaces[s],
		    BITS, limit + 1) == SMLM_CREATE_TOO_LARGE);
		SMLM_CHECK(unit, smlm_build_without_objects(f->code, spaces[s],
		    BITS, 0) == SMLM_CREATE_NO_ROOM);
		SMLM_CHECK(unit, !smlm_build_open(f->objects));
		if (s == 1)
			SMLM_CHECK(unit, begin(f, spaces[s], BITS, fits + 1) ==
			    SMLM_CREATE_NO_ROOM);
		SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) == 0);
		SMLM_CHECK(unit, begin(f, spaces[s], BITS, fits) ==
		    SMLM_CREATE_STARTED);
		smlm_objects_bind(f->objects, f->code, f->regions);
		SMLM_CHECK(unit, !smlm_build_open(f->objects));
	}
	release(f);
}

/*
 * A write with no build open, of no bit, of more than 64 or past the end
 * of the value, and a seal with no build open or before the end, change
 * nothing; the build then goes on to its end.
 */
static void
test_build_steps_refused(smlm_unit_t *unit)
{
	for (uint32_t s = 0; s < 2; s++) {
		fixture_t *f = interface_fixture(unit, UINT32_MAX);
		uint32_t before[BLOCK_WORDS], at, sealed;
		const uint8_t model[4] = { 0x5A, 0xC3 };
		smlm_object_t o;

		at = smlm_frontier(f->objects, spaces[s]);
		memcpy(before, f->block, sizeof(before));
		SMLM_CHECK(unit, !smlm_build_integer(f->objects, 1, 1));
		SMLM_CHECK(unit, !smlm_build_seal(f->objects, &o, &sealed));
		SMLM_CHECK(unit, begin(f, spaces[s], BYTES, 16) ==
		    SMLM_CREATE_STARTED);
		SMLM_CHECK(unit, !smlm_build_integer(f->objects, 1, 0));
		SMLM_CHECK(unit, !smlm_build_integer(f->objects, 1, 17));
		SMLM_CHECK(unit, !smlm_build_integer(f->objects, 1, 65));
		SMLM_CHECK(unit, !smlm_build_seal(f->objects, &o, &sealed));
		SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) == 0);
		SMLM_CHECK(unit, smlm_build_integer(f->objects, 0x5AC3 >> 1,
		    15));
		SMLM_CHECK(unit, !smlm_build_integer(f->objects, 1, 2));
		SMLM_CHECK(unit, !smlm_build_seal(f->objects, &o, &sealed));
		SMLM_CHECK(unit, smlm_build_open(f->objects) &&
		    smlm_frontier(f->objects, spaces[s]) == at);
		SMLM_CHECK(unit, smlm_build_integer(f->objects, 1, 1));
		SMLM_CHECK(unit, smlm_build_seal(f->objects, &o, &sealed) &&
		    is_string(f, spaces[s], at, BYTES, model, 16));
		SMLM_CHECK(unit, !smlm_build_seal(f->objects, &o, &sealed));
		SMLM_CHECK(unit, !smlm_build_integer(f->objects, 1, 1));
		release(f);
	}
}

/*
 * Every request that would move a frontier or a mark, made while a build
 * is open into each space, with room for it and without: refused before
 * any other answer, and nothing of the block, the region state or the
 * build changes, so the value is then finished as if none had been made.
 */
static void
test_build_refuses_moves(smlm_unit_t *unit)
{
	const smlm_owner_t creator = { .kind = SMLM_PENDING_CREATION };
	const smlm_owner_t collector = { .kind = SMLM_PENDING_COLLECTION };
	const uint8_t model[4] = { 0xDE, 0xAD, 0xBE, 0xEF };

	for (uint32_t s = 0; s < 2; s++)
		for (uint32_t marks = 0; marks <= SMLM_ISA_REGION_MARKS;
		    marks += SMLM_ISA_REGION_MARKS) {
			fixture_t *f = interface_fixture(unit, UINT32_MAX);
			smlm_frames_t frames = frames_of(f);
			uint32_t before[BLOCK_WORDS], at, sealed;
			smlm_room_outcome_t room;
			smlm_object_t o;

			for (uint32_t m = 0; m < marks; m++)
				SMLM_CHECK(unit, smlm_region_enter(f->regions,
				    UINT32_MAX) == SMLM_REGION_DONE);
			at = smlm_frontier(f->objects, spaces[s]);
			SMLM_CHECK(unit, begin(f, spaces[s], BITS, 32) ==
			    SMLM_CREATE_STARTED);
			SMLM_CHECK(unit, smlm_build_integer(f->objects, 0xDEAD,
			    16));
			memcpy(before, f->block, sizeof(before));
			for (uint32_t t = 0; t < 2; t++) {
				SMLM_CHECK(unit, begin(f, spaces[t], BYTES, 8) ==
				    SMLM_CREATE_BUSY);
				SMLM_CHECK(unit, begin(f, spaces[t], BYTES, -1) ==
				    SMLM_CREATE_BUSY);
				SMLM_CHECK(unit, smlm_create_begin(f->objects,
				    creator, spaces[t], BYTES, 1, 0) ==
				    SMLM_CREATE_BUSY);
				SMLM_CHECK(unit, smlm_create_begin(f->objects,
				    creator, spaces[t], BYTES, -1, 0) ==
				    SMLM_CREATE_BUSY);
			}
			SMLM_CHECK(unit, smlm_create_at_point(f->objects, creator,
			    &frames, BYTES, 1, 0) == SMLM_CREATE_BUSY);
			for (uint32_t words = 0; words <= HEAP_WORDS + 1;
			    words += HEAP_WORDS + 1) {
				SMLM_CHECK(unit, !smlm_collection_begin(
				    f->objects, collector, &frames, words,
				    &room) && room == SMLM_ROOM_BOUNDS);
				SMLM_CHECK(unit, smlm_heap_make_room(f->objects,
				    &frames, words) == SMLM_ROOM_BOUNDS);
			}
			SMLM_CHECK(unit, smlm_region_enter(f->regions, 4) ==
			    SMLM_REGION_REFUSED);
			SMLM_CHECK(unit, smlm_region_leave(f->regions) ==
			    SMLM_REGION_REFUSED);
			SMLM_CHECK(unit, smlm_region_depth(f->regions) ==
			    marks && smlm_frontier(f->objects, spaces[s]) == at &&
			    !smlm_creation_pending(f->objects) &&
			    !smlm_collection_pending(f->objects) &&
			    memcmp(before, f->block, sizeof(before)) == 0);
			SMLM_CHECK(unit, smlm_build_integer(f->objects, 0xBEEF,
			    16));
			SMLM_CHECK(unit, smlm_build_seal(f->objects, &o,
			    &sealed) &&
			    is_string(f, spaces[s], at, BITS, model, 32));
			SMLM_CHECK(unit, smlm_region_enter(f->regions, 4) ==
			    (marks == 0 ? SMLM_REGION_DONE : SMLM_REGION_LIMIT));
			release(f);
		}
}

/* Seals a build in the heap of the 32 bits of value, *word its reference. */
static void
heap_word(smlm_unit_t *unit, fixture_t *f, uint32_t value, uint32_t *word)
{
	smlm_object_t o = { .at = 0 };
	uint32_t sealed;

	SMLM_CHECK(unit, begin(f, SMLM_SPACE_HEAP, BYTES, 32) ==
	    SMLM_CREATE_STARTED &&
	    smlm_build_integer(f->objects, value, 32) &&
	    smlm_build_seal(f->objects, &o, &sealed));
	*word = smlm_object_word(&o);
}

/*
 * A heap build whose room is short, or under the stress mode that collects
 * at every collection point, opens in the step that ends its collection,
 * at the frontier the slide leaves, with no operation pending; the live
 * object is moved and whole.  One that no collection makes room for ends
 * with HeapLimit and opens nothing.
 */
static void
test_build_collects(smlm_unit_t *unit)
{
	const uint8_t live[4] = { 0x01, 0x23, 0x45, 0x67 };
	const uint8_t model[4] = { 0xCA, 0xFE, 0xF0, 0x0D };

	for (uint32_t always = 0; always < 2; always++)
		for (uint32_t fits = 0; fits < 2; fits++) {
			fixture_t *f = interface_fixture(unit, UINT32_MAX);
			smlm_owner_t owner = { .kind = SMLM_PENDING_COLLECTION };
			uint32_t free = HEAP_WORDS - 3 - HEAD_WORDS + !fits;
			uint32_t used, sealed;
			smlm_room_outcome_t ended = SMLM_ROOM_BOUNDS;
			smlm_object_t o;

			while (smlm_heap_has_room(f->objects, 3 + 3))
				heap_word(unit, f, 0xFFFFFFFF, &f->stack[0]);
			heap_word(unit, f, 0x01234567, &f->stack[0]);
			if (always)
				smlm_objects_collect_always(f->objects);
			SMLM_CHECK(unit, begin(f, SMLM_SPACE_HEAP, BYTES,
			    (int32_t)(32 * free)) == SMLM_CREATE_COLLECTING);
			while (!smlm_collection_step(f->objects, owner,
			    UINT32_MAX, &used, &ended))
				SMLM_CHECK(unit, !smlm_build_open(f->objects));
			SMLM_CHECK(unit, ended == (fits ? SMLM_ROOM_THERE :
			    SMLM_ROOM_HEAP_LIMIT));
			SMLM_CHECK(unit, smlm_build_open(f->objects) ==
			    (fits != 0) && !smlm_creation_pending(f->objects) &&
			    !smlm_collection_pending(f->objects));
			if (fits) {
				SMLM_CHECK(unit, f->stack[0] == 4 * HEAP_AT &&
				    is_string(f, SMLM_SPACE_HEAP, HEAP_AT, BYTES,
				    live, 32));
				for (uint32_t w = 0; w < free; w++)
					SMLM_CHECK(unit, smlm_build_integer(
					    f->objects, 0xCAFEF00D, 32));
				SMLM_CHECK(unit, smlm_build_seal(f->objects, &o,
				    &sealed) && o.at == HEAP_AT + 3 &&
				    memcmp(bytes_at(f, HEAP_AT + HEAP_WORDS - 1),
				    model, 4) == 0 && !smlm_heap_has_room(
				    f->objects, 1));
			}
			release(f);
		}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_build_every_length),
	SMLM_UNIT_CASE(test_build_begin_refusals),
	SMLM_UNIT_CASE(test_build_steps_refused),
	SMLM_UNIT_CASE(test_build_refuses_moves),
	SMLM_UNIT_CASE(test_build_collects),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
