/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The open build of a process: the allocation interface that holds it, and
 * the instructions that act on it.  A value written field by field is
 * compared with a model that sets one bit at a time, over storage and start
 * maps that begin as zeros and as ones, and every request that would move a
 * frontier or a mark is made while a build is open, through the interface
 * and by hand-made programs with their steps out of place.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "interp.h"
#include "object.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "unit.h"
#include "units.h"
#include "unstopped.h"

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
	.heap_at = HEAP_AT, .heap_words = HEAP_WORDS,
	.heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT, .scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
	.mark_at = MARK_AT, .blocks_at = BLOCKS_AT,
	.mark_stack_at = MARK_STACK_AT, .mark_stack_entries = MARK_ENTRIES,
};

enum {
	/* The slots of a frame, and a stack that holds the deepest call. */
	SLOTS = 8,
	STACK_WORDS = 3 * SLOTS,
	PROGRAM_UNITS = 64,
	ROOT_MAPS = 4,
	FUNCTIONS = 2,
	SHAPE_BYTES = 64,
	/* The table's shapes, after the built-in ones. */
	CELL = SMLM_IMAGE_BUILTIN_SHAPES,
	ARRAY,
	VECTOR,
	SHAPES_END,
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
	uint8_t			 table[4 * FUNCTIONS];
	uint8_t			 shapes[SHAPE_BYTES];
	smlm_advance_t		 advances[PROGRAM_UNITS + 1];
	/* Where function 1 begins; 0 while there is none. */
	uint32_t		 second;
	smlm_process_storage_t	 process_storage;
	uint8_t			 code_bytes[PROGRAM_UNITS *
	    SMLM_ISA_CODE_UNIT_BYTES];
	uint8_t			 maps[8 * ROOT_MAPS];
	uint32_t		 units;
	uint32_t		 map_count;
	uint32_t		 block[BLOCK_WORDS];
	uint32_t		 stack[STACK_WORDS];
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
	if (a > 15 || b > 15)
		emit_unit(f, isa_field(SMLM_ISA_WORD_FIELD_OP,
		    SMLM_ISA_WIDE_PREFIX) |
		    isa_field(SMLM_ISA_WORD_FIELD_A, a >> 4) |
		    isa_field(SMLM_ISA_WORD_FIELD_B, b >> 4));
	a &= 15;
	b &= 15;
	emit_unit(f, isa_field(SMLM_ISA_WORD_FIELD_OP, op) |
	    isa_field(SMLM_ISA_WORD_FIELD_A, a) |
	    isa_field(SMLM_ISA_WORD_FIELD_B, b));
}

/* LI and LIH: slot a becomes the word k. */
static void
emit_word(fixture_t *f, uint32_t a, uint32_t k)
{
	emit(f, SMLM_ISA_OPCODE_LI, a, 0);
	emit_unit(f, k & 0xFFFF);
	emit(f, SMLM_ISA_OPCODE_LIH, a, 0);
	emit_unit(f, k >> 16);
}

/* A shape entry of the table: its two words. */
static void
put_entry(uint8_t *at, smlm_image_shape_kind_t kind, uint32_t width,
    uint32_t slots, uint32_t link)
{
	put_le(at, image_field(SMLM_IMAGE_WORD_FIELD_KIND, kind) |
	    image_field(SMLM_IMAGE_WORD_FIELD_WIDTH, width));
	put_le(at + 4, image_field(SMLM_IMAGE_WORD_FIELD_SLOTS, slots) |
	    image_field(SMLM_IMAGE_WORD_FIELD_LINK, link));
}

/*
 * The table: a cell of one word that holds no reference, an array of bytes
 * and its vector, and the one clear bitmap word.  Its size in bytes.
 */
static size_t
shape_section(uint8_t *s)
{
	size_t at = SMLM_IMAGE_SHAPE_HEAD_SIZE;

	put_le(s, SHAPES_END - CELL);
	put_entry(s + at, SMLM_IMAGE_SHAPE_KIND_CELL, 0, 1, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 1, 0, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_VECTOR, 0, 0, ARRAY);
	put_le(s + (at += 8), 0);
	return (at + 4);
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
 * Admits the code emitted into f, ended by HALT r0, with block fuel
 * charging when paid, and makes its object memory, both spaces empty, every
 * word of its block and maps noise.
 */
static void
admit(smlm_unit_t *unit, fixture_t *f, uint32_t noise, bool paid)
{
	smlm_sections_t sections;
	size_t scratch_bytes, advances;

	emit(f, SMLM_ISA_OPCODE_HALT, 0, 0);
	for (uint32_t w = 0; w < BLOCK_WORDS; w++)
		f->block[w] = noise;
	put_le(f->table, image_field(SMLM_IMAGE_WORD_FIELD_ENTRY, 0) |
	    image_field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, SLOTS - 1));
	put_le(f->table + 4, image_field(SMLM_IMAGE_WORD_FIELD_ENTRY,
	    f->second) | image_field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT,
	    SLOTS - 1));
	sections = (smlm_sections_t){
		.table = f->table, .table_bytes = f->second > 0 ? 8 : 4,
		.shapes = f->shapes, .shapes_bytes = shape_section(f->shapes),
		.code = f->code_bytes,
		.code_bytes = f->units * SMLM_ISA_CODE_UNIT_BYTES,
		.root_maps = f->maps, .root_maps_bytes = 8 * f->map_count,
	};
	scratch_bytes = smlm_admission_scratch_bytes(sections.code_bytes);
	f->scratch = smlm_unit_alloc(scratch_bytes);
	advances = paid ? smlm_admission_advance_count(sections.code_bytes) : 0;
	if (advances > PROGRAM_UNITS + 1 ||
	    smlm_admit(SMLM_ISA_ROLE_TEST, &sections, f->scratch,
	    scratch_bytes, paid ? f->advances : NULL, advances,
	    &f->code_storage, &f->code, &f->refusal) != SMLM_ADMITTED ||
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
	admit(unit, f, noise, false);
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
	return ((smlm_frames_t){ .stack = f->stack, .words = STACK_WORDS });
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
			model[*position / 8] |=
			    (uint8_t)(0x80 >> *position % 8);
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

			SMLM_CHECK(unit, begin(f, space, shape,
			    (int32_t)bits) == SMLM_CREATE_STARTED);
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
				SMLM_CHECK(unit, begin(f, spaces[t], BYTES,
				    8) == SMLM_CREATE_BUSY);
				SMLM_CHECK(unit, begin(f, spaces[t], BYTES,
				    -1) == SMLM_CREATE_BUSY);
				SMLM_CHECK(unit, smlm_create_begin(f->objects,
				    creator, spaces[t], BYTES, 1, 0) ==
				    SMLM_CREATE_BUSY);
				SMLM_CHECK(unit, smlm_create_begin(f->objects,
				    creator, spaces[t], BYTES, -1, 0) ==
				    SMLM_CREATE_BUSY);
			}
			SMLM_CHECK(unit, smlm_create_at_point(f->objects,
			    creator, &frames, BYTES, 1, 0) == SMLM_CREATE_BUSY);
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
			    marks &&
			    smlm_frontier(f->objects, spaces[s]) == at &&
			    !smlm_creation_pending(f->objects) &&
			    !smlm_collection_pending(f->objects) &&
			    memcmp(before, f->block, sizeof(before)) == 0);
			SMLM_CHECK(unit, smlm_build_integer(f->objects, 0xBEEF,
			    16));
			SMLM_CHECK(unit, smlm_build_seal(f->objects, &o,
			    &sealed) &&
			    is_string(f, spaces[s], at, BITS, model, 32));
			SMLM_CHECK(unit, smlm_region_enter(f->regions, 4) ==
			    (marks == 0 ? SMLM_REGION_DONE :
			    SMLM_REGION_LIMIT));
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
			smlm_owner_t owner = {
			    .kind = SMLM_PENDING_COLLECTION };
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
				    is_string(f, SMLM_SPACE_HEAP, HEAP_AT,
				    BYTES, live, 32));
				for (uint32_t w = 0; w < free; w++)
					SMLM_CHECK(unit, smlm_build_integer(
					    f->objects, 0xCAFEF00D, 32));
				SMLM_CHECK(unit, smlm_build_seal(f->objects, &o,
				    &sealed) && o.at == HEAP_AT + 3 &&
				    memcmp(bytes_at(f, HEAP_AT + HEAP_WORDS -
				    1), model, 4) == 0 && !smlm_heap_has_room(
				    f->objects, 1));
			}
			release(f);
		}
}

/* ------------------------------------------------------------ programs */

static const smlm_dispatch_t strategies[] = { SMLM_DISPATCH_SWITCH,
	SMLM_DISPATCH_GOTO, SMLM_DISPATCH_TAIL };

/* The reserve of a build in each of spaces. */
static const smlm_isa_opcode_t reserves[] = { SMLM_ISA_OPCODE_BUILD,
	SMLM_ISA_OPCODE_BUILDR };

static smlm_process_t *
start(smlm_unit_t *unit, fixture_t *f, smlm_objects_t *objects)
{
	smlm_process_t *process;

	if (!smlm_process_start(&(smlm_start_t){ .code = f->code,
	    .objects = objects, .stack = f->stack,
	    .entry = smlm_function_id(0),
	    .stack_words = smlm_words(STACK_WORDS),
	    .scratch_bytes = UINT32_MAX }, &f->process_storage,
	    &process).started)
		smlm_unit_fail(unit, __FILE__, __LINE__, "start"), exit(1);
	return (process);
}

/*
 * The program of a build of 80 bits: function 0 reserves it by reserve and
 * writes 3 bits, function 1 writes 64 and 13 and seals, and the view comes
 * back in slots 3 to 5.
 */
static void
emit_two_functions(fixture_t *f, smlm_isa_opcode_t reserve, uint32_t shape)
{
	emit_word(f, 0, 80);
	emit_word(f, 1, 5);
	emit(f, reserve, 0, shape);
	emit(f, SMLM_ISA_OPCODE_PUT, 1, 2);
	emit(f, SMLM_ISA_OPCODE_CALL, 2, 0);
	emit_unit(f, 1);
	emit(f, SMLM_ISA_OPCODE_HALT, 5, 0);
	f->second = f->units;
	emit_word(f, 0, 0x89ABCDEF);
	emit_word(f, 1, 0x01234567);
	emit(f, SMLM_ISA_OPCODE_PUT64, 0, 63);
	emit_word(f, 0, 0xFFFFFABC);
	emit(f, SMLM_ISA_OPCODE_PUT, 0, 12);
	emit(f, SMLM_ISA_OPCODE_SEAL, 1, 0);
	emit(f, SMLM_ISA_OPCODE_RET, 1, 3);
}

/*
 * That program in one configuration, run whole or stopped at every step
 * boundary: while the build is open the frontier stays and names nothing,
 * and the value is the same however it ran.
 */
static void
run_two_functions(smlm_unit_t *unit, uint32_t s, smlm_dispatch_t strategy,
    uint32_t noise, bool paid, bool always, bool stepped)
{
	smlm_shape_id_t shape = s == 0 ? BITS : BYTES;
	fixture_t *f = smlm_unit_alloc(sizeof(*f));
	uint8_t model[VALUE_BYTES] = { 0 };
	smlm_access_t any = { .kind = SMLM_ACCESS_OWNER };
	smlm_object_t o;
	smlm_process_t *process;
	smlm_call_work_t work;
	smlm_call_t call;
	uint32_t at, given = 0, opened = 0;

	memset(f, 0, sizeof(*f));
	emit_two_functions(f, reserves[s], shape.raw);
	admit(unit, f, noise, paid);
	if (always)
		smlm_objects_collect_always(f->objects);
	process = start(unit, f, f->objects);
	at = smlm_frontier(f->objects, spaces[s]);
	call = smlm_interpret_by(strategy, process,
	    smlm_fuel(stepped ? 0 : 1000), &smlm_unstopped, &work, NULL);
	while (call.result == SMLM_ISA_RESULT_OUT_OF_FUEL) {
		if (smlm_build_open(f->objects)) {
			opened++;
			SMLM_CHECK(unit, smlm_frontier(f->objects, spaces[s]) ==
			    at && !smlm_resolve(f->objects, 4 * at, &any, &o));
		}
		call = smlm_interpret_by(strategy, process, call.needed,
		    &smlm_unstopped, &work,
		    NULL);
	}
	model_append(model, &given, 5, 3);
	model_append(model, &given, UINT64_C(0x0123456789ABCDEF), 64);
	model_append(model, &given, 0x1ABC, 13);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == given && !smlm_build_open(f->objects));
	SMLM_CHECK(unit, f->stack[3] == 4 * at && f->stack[4] == 0);
	SMLM_CHECK(unit, is_string(f, spaces[s], at, shape, model, given));
	SMLM_CHECK(unit, (smlm_objects_collections(f->objects).count > 0) ==
	    (always && s == 0));
	/* A stop before each of the 11 steps from first write to seal. */
	SMLM_CHECK(unit, opened == (stepped ? 11 : 0));
	release(f);
}

static void
test_step_build_any_pause(smlm_unit_t *unit)
{
	for (uint32_t c = 0; c < 32; c++)
		for (size_t d = 0; d < sizeof(strategies) /
		    sizeof(strategies[0]); d++)
			run_two_functions(unit, c & 1, strategies[d],
			    (c & 2) != 0 ? UINT32_MAX : 0, (c & 4) != 0,
			    (c & 8) != 0, (c & 16) != 0);
}

/*
 * Runs the program emitted into f, with its object memory or with none; it
 * must fault with want at pc, having moved no frontier and written no word
 * of the block.  Releases f.
 */
static void
expect_fault(smlm_unit_t *unit, fixture_t *f, smlm_dispatch_t strategy,
    smlm_isa_fault_t want, uint32_t pc, bool memory)
{
	smlm_process_t *process;
	smlm_call_work_t work;
	smlm_call_t call;

	admit(unit, f, UINT32_MAX, false);
	process = start(unit, f, memory ? f->objects : NULL);
	call = smlm_interpret_by(strategy, process, smlm_fuel(1000),
	    &smlm_unstopped, &work,
	    NULL);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_FAULTED &&
	    call.fault == want);
	SMLM_CHECK(unit, smlm_process_pc(process).raw == pc);
	if (memory)
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
		    HEAP_AT && smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
		    SCRATCH_AT);
	for (uint32_t w = 0; w < BLOCK_WORDS; w++)
		SMLM_CHECK(unit, f->block[w] == UINT32_MAX);
	release(f);
}

/*
 * A program over a heap filled with dead strings around a live one, whose
 * reference, live, each of its two frames holds: function 0 in slot 1 and
 * function 1 in slot 3.  Function 1 reserves bits bits, writes 64 from slots
 * that are not zero, seals into those slots and halts with the live
 * string's 32 bits.  The PC of its BUILD.
 */
static uint32_t
emit_live(fixture_t *f, uint32_t live, uint32_t bits)
{
	smlm_isa_window_field_info_t width = { .shift = 0 };
	uint32_t pc;

	(void)smlm_isa_window_field_lookup(SMLM_ISA_WINDOW_FIELD_WIDTH, &width);
	emit_word(f, 1, live);
	emit(f, SMLM_ISA_OPCODE_CALL, 2, 0);
	emit_unit(f, 1);
	emit_map(f, 1u << 1);
	emit(f, SMLM_ISA_OPCODE_HALT, 0, 0);
	f->second = f->units;
	emit_word(f, 0, bits);
	emit_word(f, 3, live);
	emit_word(f, 4, 0);
	emit_word(f, 6, 0x89ABCDEF);
	emit_word(f, 7, 0x01234567);
	emit_map(f, 1u << 3);
	pc = f->units;
	emit(f, SMLM_ISA_OPCODE_BUILD, 0, BYTES.raw);
	emit(f, SMLM_ISA_OPCODE_PUT64, 6, 63);
	emit(f, SMLM_ISA_OPCODE_SEAL, 5, 0);
	emit(f, SMLM_ISA_OPCODE_LDW, 0, 3);
	emit_unit(f, 31u << width.shift);
	emit(f, SMLM_ISA_OPCODE_HALT, 0, 0);
	return (pc);
}

/*
 * A BUILD in a called function whose room is short: its collection moves
 * the live string, both frames name it where it lies then, and the value is
 * built behind it.  One word more than the collection leaves is HeapLimit at
 * the BUILD, with both references as they were.
 */
static void
test_step_build_collects_live(smlm_unit_t *unit)
{
	const uint8_t model[8] = { 0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD,
	    0xEF };
	/* The second string made; the slots of function 1 start at 3. */
	const uint32_t live = 4 * (HEAP_AT + 3), callee = 3;

	for (uint32_t c = 0; c < 12; c++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		bool fits = c % 2 == 0;
		smlm_call_work_t work;
		smlm_process_t *process;
		smlm_call_t call;
		uint32_t pc, word;

		memset(f, 0, sizeof(*f));
		pc = emit_live(f, live, fits ? 64 : 32 * (HEAP_WORDS - 3 -
		    HEAD_WORDS + 1));
		admit(unit, f, UINT32_MAX, c >= 6);
		f->regions = smlm_regions_init(&f->region_storage, UINT32_MAX);
		smlm_objects_bind(f->objects, f->code, f->regions);
		heap_word(unit, f, 0xDEADDEAD, &word);
		heap_word(unit, f, 0xCAFEF00D, &word);
		SMLM_CHECK(unit, word == live);
		while (smlm_heap_has_room(f->objects, 3))
			heap_word(unit, f, 0xDEADDEAD, &word);
		process = start(unit, f, f->objects);
		call = smlm_interpret_by(strategies[c / 2 % 3], process,
		    smlm_fuel(100000), &smlm_unstopped, &work, NULL);
		if (fits) {
			SMLM_CHECK(unit, call.result ==
			    SMLM_ISA_RESULT_HALTED && call.value == 0xCAFEF00D);
			SMLM_CHECK(unit, f->stack[1] == 4 * HEAP_AT &&
			    f->stack[callee + 3] == 4 * HEAP_AT);
			SMLM_CHECK(unit, f->stack[callee + 5] ==
			    4 * (HEAP_AT + 3) && f->stack[callee + 6] == 0 &&
			    f->stack[callee + 7] == 64);
			SMLM_CHECK(unit, is_string(f, SMLM_SPACE_HEAP,
			    HEAP_AT + 3, BYTES, model, 64));
		} else {
			SMLM_CHECK(unit, call.result ==
			    SMLM_ISA_RESULT_FAULTED && call.fault ==
			    SMLM_ISA_FAULT_HEAP_LIMIT &&
			    smlm_process_pc(process).raw == pc);
			SMLM_CHECK(unit, f->stack[1] == live &&
			    f->stack[callee + 3] == live &&
			    !smlm_build_open(f->objects));
		}
		release(f);
	}
}

/* An instruction that asks the allocation interface to move something. */
typedef struct request request_t;

struct request {
	smlm_isa_opcode_t	op;
	uint32_t		a;
	uint32_t		b;
	/* Its trailing unit, or -1 for none. */
	int32_t			k;
};

/*
 * Each request that the interface refuses, made by a program with a build
 * open into each space: Bounds at its PC, whatever it would otherwise have
 * answered, as a RESERVE of more than the heap, a LEAVE with no region open
 * and an array of a negative length show.
 */
static void
test_step_refused_under_build(smlm_unit_t *unit)
{
	static const request_t requests[] = {
		{ SMLM_ISA_OPCODE_RESERVE, 0, 0, 0 },
		{ SMLM_ISA_OPCODE_RESERVE, 0, 0, 1000 },
		{ SMLM_ISA_OPCODE_ALLOC, 2, 0, CELL },
		{ SMLM_ISA_OPCODE_ALLOCR, 2, 0, CELL },
		{ SMLM_ISA_OPCODE_ALLOCN, 2, 0, ARRAY },
		{ SMLM_ISA_OPCODE_ALLOCN, 2, 1, ARRAY },
		{ SMLM_ISA_OPCODE_ALLOCRN, 2, 0, ARRAY },
		{ SMLM_ISA_OPCODE_TRYALLOCRN, 2, 0, ARRAY },
		{ SMLM_ISA_OPCODE_BUILD, 0, 0, -1 },
		{ SMLM_ISA_OPCODE_BUILDR, 0, 0, -1 },
		{ SMLM_ISA_OPCODE_ENTER, 0, 0, -1 },
		{ SMLM_ISA_OPCODE_LEAVE, 0, 0, -1 },
	};
	fixture_t *f;
	uint32_t at;

	for (size_t i = 0; i < sizeof(requests) / sizeof(requests[0]); i++)
		for (uint32_t c = 0; c < 6; c++) {
			f = smlm_unit_alloc(sizeof(*f));
			memset(f, 0, sizeof(*f));
			emit_word(f, 0, 32);
			emit_word(f, 1, UINT32_MAX);
			emit(f, reserves[c / 3], 0, BITS.raw);
			at = f->units;
			emit(f, requests[i].op, requests[i].a, requests[i].b);
			if (requests[i].k >= 0)
				emit_unit(f, (uint32_t)requests[i].k);
			expect_fault(unit, f, strategies[c % 3],
			    SMLM_ISA_FAULT_BOUNDS, at, true);
		}
}

/* An instruction whose own test makes it fault. */
typedef struct misstep misstep_t;

struct misstep {
	/* The word in slot 0; slot 1 holds zero. */
	uint32_t		count;
	/* Whether a reserve of count bits comes first. */
	bool			reserved;
	/* BUILD stands for the reserve of either space. */
	smlm_isa_opcode_t	op;
	uint32_t		b;
	/* HeapLimit stands for the limit of either space. */
	smlm_isa_fault_t	fault;
};

/*
 * Steps that fault by their own test, into each space, with an object
 * memory and without one: a reserve's length before its room, a write and
 * a seal with no build open, a write past the size and a seal short of it.
 */
static void
test_step_build_faults(smlm_unit_t *unit)
{
	const uint32_t limit = 32 * (SMLM_IMAGE_ELEMENT_PAYLOAD_WORDS - 1);
	const misstep_t steps[] = {
		{ UINT32_MAX - 7, false, SMLM_ISA_OPCODE_BUILD, BYTES.raw,
		    SMLM_ISA_FAULT_BOUNDS },
		{ UINT32_C(1) << 31, false, SMLM_ISA_OPCODE_BUILD, BITS.raw,
		    SMLM_ISA_FAULT_BOUNDS },
		{ 12, false, SMLM_ISA_OPCODE_BUILD, BYTES.raw,
		    SMLM_ISA_FAULT_BOUNDS },
		{ limit + 8, false, SMLM_ISA_OPCODE_BUILD, BYTES.raw,
		    SMLM_ISA_FAULT_OBJECT_TOO_LARGE },
		{ limit + 1, false, SMLM_ISA_OPCODE_BUILD, BITS.raw,
		    SMLM_ISA_FAULT_OBJECT_TOO_LARGE },
		{ limit, false, SMLM_ISA_OPCODE_BUILD, BITS.raw,
		    SMLM_ISA_FAULT_HEAP_LIMIT },
		{ 1, false, SMLM_ISA_OPCODE_PUT, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 1, false, SMLM_ISA_OPCODE_PUT64, 63, SMLM_ISA_FAULT_BOUNDS },
		{ 1, false, SMLM_ISA_OPCODE_SEAL, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 16, true, SMLM_ISA_OPCODE_PUT, 16, SMLM_ISA_FAULT_BOUNDS },
		{ 0, true, SMLM_ISA_OPCODE_PUT, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 40, true, SMLM_ISA_OPCODE_PUT64, 40, SMLM_ISA_FAULT_BOUNDS },
		{ 1, true, SMLM_ISA_OPCODE_SEAL, 0, SMLM_ISA_FAULT_BOUNDS },
	};
	smlm_isa_fault_t want;
	smlm_isa_opcode_t op;
	uint32_t at, space;
	bool memory;
	fixture_t *f;

	for (size_t i = 0; i < sizeof(steps) / sizeof(steps[0]); i++)
		for (uint32_t c = 0; c < 12; c++) {
			space = c / 3 % 2;
			memory = c < 6;
			if (!memory && steps[i].reserved)
				continue;
			f = smlm_unit_alloc(sizeof(*f));
			memset(f, 0, sizeof(*f));
			emit_word(f, 0, steps[i].count);
			if (steps[i].reserved)
				emit(f, reserves[space], 0, BITS.raw);
			at = f->units;
			op = steps[i].op == SMLM_ISA_OPCODE_BUILD ?
			    reserves[space] : steps[i].op;
			want = steps[i].fault == SMLM_ISA_FAULT_HEAP_LIMIT &&
			    space == 1 ? SMLM_ISA_FAULT_REGION_LIMIT :
			    steps[i].fault;
			emit(f, op, 0, steps[i].b);
			expect_fault(unit, f, strategies[c % 3], want, at,
			    memory);
		}
}

/*
 * What asks the interface for nothing goes on while a build is open: a
 * store into an array, its freeze and a load from the vector, whose
 * element the build then takes.
 */
static void
test_step_objects_under_build(smlm_unit_t *unit)
{
	const uint8_t model[4] = { 0x7B };

	for (uint32_t c = 0; c < 6; c++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		uint32_t s = c / 3, at;
		smlm_call_work_t work;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		/* An array of 4 zero bytes in slot 2, its index 3 in slot 3. */
		emit_word(f, 0, 4);
		emit_word(f, 1, 0);
		emit(f, SMLM_ISA_OPCODE_ALLOCRN, 2, 0);
		emit_unit(f, ARRAY);
		emit_word(f, 3, 3);
		emit_word(f, 0, 8);
		emit_word(f, 1, 0x7B);
		emit(f, reserves[s], 0, BYTES.raw);
		emit(f, SMLM_ISA_OPCODE_STE, 1, 2);
		emit_unit(f, ARRAY);
		emit(f, SMLM_ISA_OPCODE_FREEZE, 2, 0);
		emit_unit(f, VECTOR);
		emit(f, SMLM_ISA_OPCODE_LDE, 4, 2);
		emit_unit(f, VECTOR);
		emit(f, SMLM_ISA_OPCODE_PUT, 4, 7);
		emit(f, SMLM_ISA_OPCODE_SEAL, 5, 0);
		admit(unit, f, UINT32_MAX, false);
		/* The array is a header, a count and one word of bytes. */
		at = s == 0 ? HEAP_AT : SCRATCH_AT + 3;
		call = smlm_interpret_by(strategies[c % 3],
		    start(unit, f, f->objects), smlm_fuel(1000),
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED);
		SMLM_CHECK(unit, f->stack[5] == 4 * at && f->stack[7] == 8 &&
		    is_string(f, spaces[s], at, BYTES, model, 8));
		release(f);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_step_build_any_pause),
	SMLM_UNIT_CASE(test_step_build_collects_live),
	SMLM_UNIT_CASE(test_step_refused_under_build),
	SMLM_UNIT_CASE(test_step_build_faults),
	SMLM_UNIT_CASE(test_step_objects_under_build),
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
