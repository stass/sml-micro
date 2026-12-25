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
#include "assembly.h"
#include "interp.h"
#include "least_quotas.h"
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
	VALUE_BYTES = 80,
	/* The bytes of the constant that a copy reads. */
	SOURCE_BYTES = 40,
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
	uint8_t			 constants[4 * HEAD_WORDS + SOURCE_BYTES];
	uint32_t		 starts[1];
	/* Where function 1 begins; 0 while there is none. */
	uint32_t		 second;
	smlm_process_storage_t	 process_storage;
	smlm_asm_t		 program;
	uint8_t			 maps[8 * ROOT_MAPS];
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

/* LI and LIH: slot a becomes the word k. */
static void
emit_word(fixture_t *f, uint32_t a, uint32_t k)
{
	smlm_op_li(&f->program, a, k & 0xFFFF);
	smlm_op_lih(&f->program, a, k >> 16);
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

/* Bit i of the string that a copy reads. */
static uint32_t
source_bit(uint32_t i)
{
	return ((0x35 + 0x4F * (i / 8)) >> (7 - i % 8) & 1);
}

/* Word i of that string's payload: its four bytes, the first the highest. */
static uint32_t
source_word(uint32_t i)
{
	uint32_t word = 0;

	for (uint32_t b = 0; b < 32; b++)
		word = word << 1 | source_bit(32 * i + b);
	return (word);
}

/*
 * The constant section: a byte string of SOURCE_BYTES bytes, the first bits
 * that a copy reads, its reference the word of offset 0.
 */
static void
constant_section(uint8_t *s)
{
	smlm_header_t header = { .raw = 0 };

	(void)smlm_header_make(BYTES, 1 + SOURCE_BYTES / 4, &header);
	put_le(s, header.raw);
	put_le(s + 4, SOURCE_BYTES);
	for (uint32_t i = 0; i < SOURCE_BYTES / 4; i++)
		put_le(s + 8 + 4 * i, __builtin_bswap32(source_word(i)));
}

/* The next instruction is a collection point whose live slots are roots. */
static void
emit_map(fixture_t *f, uint32_t roots)
{
	if (f->map_count == ROOT_MAPS)
		__builtin_trap();
	put_le(f->maps + 8 * f->map_count,
	    image_field(SMLM_IMAGE_WORD_FIELD_MAP_PC,
	    smlm_asm_next_pc(&f->program)) |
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

	smlm_op_halt(&f->program, 0);
	for (uint32_t w = 0; w < BLOCK_WORDS; w++)
		f->block[w] = noise;
	put_le(f->table, image_field(SMLM_IMAGE_WORD_FIELD_ENTRY, 0) |
	    image_field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, SLOTS - 1));
	put_le(f->table + 4, image_field(SMLM_IMAGE_WORD_FIELD_ENTRY,
	    f->second) | image_field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT,
	    SLOTS - 1));
	constant_section(f->constants);
	sections = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = f->table, .table_bytes = f->second > 0 ? 8 : 4,
		.shapes = f->shapes, .shapes_bytes = shape_section(f->shapes),
		.code = f->program.bytes,
		.code_bytes = smlm_asm_finish(&f->program),
		.root_maps = f->maps, .root_maps_bytes = 8 * f->map_count,
		.constants = f->constants,
		.constants_bytes = sizeof(f->constants),
		.starts = f->starts, .start_words = 1,
	};
	scratch_bytes = smlm_admission_scratch_bytes(&sections);
	f->scratch = smlm_unit_alloc(scratch_bytes);
	if (smlm_admit(SMLM_ISA_ROLE_TEST, &sections, f->scratch,
	    scratch_bytes, &f->code_storage, &f->code, &f->refusal) !=
	    SMLM_ADMITTED ||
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
			smlm_batch_t batch;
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
				SMLM_CHECK(unit, smlm_batch_begin(f->objects,
				    spaces[t], 0, &batch) == SMLM_CREATE_BUSY);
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

/* An instruction of a slot and a number. */
typedef void	(*numbered_op_t)(smlm_asm_t *, uint32_t, uint32_t);

/* The reserve of a build in each of spaces. */
static const numbered_op_t reserves[] = { smlm_op_build, smlm_op_buildr };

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
emit_two_functions(fixture_t *f, numbered_op_t reserve, uint32_t shape)
{
	emit_word(f, 0, 80);
	emit_word(f, 1, 5);
	reserve(&f->program, 0, shape);
	smlm_op_put(&f->program, 1, 2);
	smlm_op_call(&f->program, 2, 1);
	smlm_op_halt(&f->program, 5);
	f->second = smlm_asm_next_pc(&f->program);
	emit_word(f, 0, 0x89ABCDEF);
	emit_word(f, 1, 0x01234567);
	smlm_op_put64(&f->program, 0, 63);
	emit_word(f, 0, 0xFFFFFABC);
	smlm_op_put(&f->program, 0, 12);
	smlm_op_seal(&f->program, 1);
	smlm_op_ret(&f->program, 1, 3);
}

/*
 * That program in one configuration, run whole or stopped at every step
 * boundary: while the build is open the frontier stays and names nothing,
 * and the value is the same however it ran.
 */
static void
run_two_functions(smlm_unit_t *unit, uint32_t s, smlm_dispatch_t strategy,
    uint32_t noise, bool always, bool stepped)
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
	admit(unit, f, noise);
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
	for (uint32_t c = 0; c < 16; c++)
		for (size_t d = 0; d < sizeof(strategies) /
		    sizeof(strategies[0]); d++)
			run_two_functions(unit, c & 1, strategies[d],
			    (c & 2) != 0 ? UINT32_MAX : 0, (c & 4) != 0,
			    (c & 8) != 0);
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

	admit(unit, f, UINT32_MAX);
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
	uint32_t pc;

	emit_word(f, 1, live);
	smlm_op_call(&f->program, 2, 1);
	emit_map(f, 1u << 1);
	smlm_op_halt(&f->program, 0);
	f->second = smlm_asm_next_pc(&f->program);
	emit_word(f, 0, bits);
	emit_word(f, 3, live);
	emit_word(f, 4, 0);
	emit_word(f, 6, 0x89ABCDEF);
	emit_word(f, 7, 0x01234567);
	emit_map(f, 1u << 3);
	pc = smlm_asm_next_pc(&f->program);
	smlm_op_build(&f->program, 0, BYTES.raw);
	smlm_op_put64(&f->program, 6, 63);
	smlm_op_seal(&f->program, 5);
	smlm_op_ldw(&f->program, 0, 3, 32, 0);
	smlm_op_halt(&f->program, 0);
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

	for (uint32_t c = 0; c < 6; c++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		bool fits = c % 2 == 0;
		smlm_call_work_t work;
		smlm_process_t *process;
		smlm_call_t call;
		uint32_t pc, word;

		memset(f, 0, sizeof(*f));
		pc = emit_live(f, live, fits ? 64 : 32 * (HEAP_WORDS - 3 -
		    HEAD_WORDS + 1));
		admit(unit, f, UINT32_MAX);
		f->regions = smlm_regions_init(&f->region_storage, UINT32_MAX);
		smlm_objects_bind(f->objects, f->code, f->regions);
		heap_word(unit, f, 0xDEADDEAD, &word);
		heap_word(unit, f, 0xCAFEF00D, &word);
		SMLM_CHECK(unit, word == live);
		while (smlm_heap_has_room(f->objects, 3))
			heap_word(unit, f, 0xDEADDEAD, &word);
		process = start(unit, f, f->objects);
		call = smlm_interpret_by(strategies[c / 2], process,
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
typedef enum {
	RESERVE_NONE, RESERVE_MANY, ALLOC, ALLOCR, ALLOCN_LONG, ALLOCN_NEGATIVE,
	ALLOCRN, TRYALLOCRN, BUILD, BUILDR, ENTER, LEAVE,
} request_t;

enum { REQUESTS = LEAVE + 1 };

/* Appends request r, of 32 or of the negative length in slot 1. */
static void
emit_request(smlm_asm_t *p, request_t r)
{
	switch (r) {
	case RESERVE_NONE:
		smlm_op_reserve(p, 0);
		break;
	case RESERVE_MANY:
		smlm_op_reserve(p, 1000);
		break;
	case ALLOC:
		smlm_op_alloc(p, 2, 0, CELL);
		break;
	case ALLOCR:
		smlm_op_allocr(p, 2, 0, CELL);
		break;
	case ALLOCN_LONG:
		smlm_op_allocn(p, 2, 0, ARRAY);
		break;
	case ALLOCN_NEGATIVE:
		smlm_op_allocn(p, 2, 1, ARRAY);
		break;
	case ALLOCRN:
		smlm_op_allocrn(p, 2, 0, ARRAY);
		break;
	case TRYALLOCRN:
		smlm_op_tryallocrn(p, 2, 0, ARRAY);
		break;
	case BUILD:
		smlm_op_build(p, 0, 0);
		break;
	case BUILDR:
		smlm_op_buildr(p, 0, 0);
		break;
	case ENTER:
		smlm_op_enter(p, 0);
		break;
	case LEAVE:
		smlm_op_leave(p);
		break;
	}
}

/*
 * Each request that the interface refuses, made by a program with a build
 * open into each space: Bounds at its PC, whatever it would otherwise have
 * answered, as a RESERVE of more than the heap, a LEAVE with no region open
 * and an array of a negative length show.
 */
static void
test_step_refused_under_build(smlm_unit_t *unit)
{
	fixture_t *f;
	uint32_t at;

	for (uint32_t r = 0; r < REQUESTS; r++)
		for (uint32_t c = 0; c < 6; c++) {
			f = smlm_unit_alloc(sizeof(*f));
			memset(f, 0, sizeof(*f));
			emit_word(f, 0, 32);
			emit_word(f, 1, UINT32_MAX);
			reserves[c / 3](&f->program, 0, BITS.raw);
			at = smlm_asm_next_pc(&f->program);
			emit_request(&f->program, (request_t)r);
			expect_fault(unit, f, strategies[c % 3],
			    SMLM_ISA_FAULT_BOUNDS, at, true);
		}
}

/* The instructions of the missteps. */
typedef enum {
	/* The reserve of either space. */
	STEP_RESERVE, STEP_PUT, STEP_PUT64, STEP_PUTV, STEP_PUTZ, STEP_SEAL,
} step_t;

/* An instruction whose own test makes it fault. */
typedef struct misstep misstep_t;

struct misstep {
	/* The word in slot 0; slot 1 holds zero. */
	uint32_t		count;
	/* Whether a reserve of count bits comes first. */
	bool			reserved;
	step_t			step;
	/* Of a reserve its shape, of a write the width less one. */
	uint32_t		n;
	/* HeapLimit stands for the limit of either space. */
	smlm_isa_fault_t	fault;
};

/* Appends the instruction of m, a reserve in spaces[space], on slot 0. */
static void
emit_misstep(smlm_asm_t *p, const misstep_t *m, uint32_t space)
{
	switch (m->step) {
	case STEP_RESERVE:
		reserves[space](p, 0, m->n);
		break;
	case STEP_PUT:
		smlm_op_put(p, 0, m->n);
		break;
	case STEP_PUT64:
		smlm_op_put64(p, 0, m->n);
		break;
	case STEP_PUTV:
		smlm_op_putv(p, 0);
		break;
	case STEP_PUTZ:
		smlm_op_putz(p, 0);
		break;
	case STEP_SEAL:
		smlm_op_seal(p, 0);
		break;
	}
}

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
		{ UINT32_MAX - 7, false, STEP_RESERVE, BYTES.raw,
		    SMLM_ISA_FAULT_BOUNDS },
		{ UINT32_C(1) << 31, false, STEP_RESERVE, BITS.raw,
		    SMLM_ISA_FAULT_BOUNDS },
		{ 12, false, STEP_RESERVE, BYTES.raw,
		    SMLM_ISA_FAULT_BOUNDS },
		{ limit + 8, false, STEP_RESERVE, BYTES.raw,
		    SMLM_ISA_FAULT_OBJECT_TOO_LARGE },
		{ limit + 1, false, STEP_RESERVE, BITS.raw,
		    SMLM_ISA_FAULT_OBJECT_TOO_LARGE },
		{ limit, false, STEP_RESERVE, BITS.raw,
		    SMLM_ISA_FAULT_HEAP_LIMIT },
		{ 1, false, STEP_PUT, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 1, false, STEP_PUT64, 63, SMLM_ISA_FAULT_BOUNDS },
		{ 1, false, STEP_SEAL, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 0, false, STEP_PUTV, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 0, false, STEP_PUTZ, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 1, false, STEP_PUTZ, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 16, true, STEP_PUT, 16, SMLM_ISA_FAULT_BOUNDS },
		{ 0, true, STEP_PUT, 0, SMLM_ISA_FAULT_BOUNDS },
		{ 40, true, STEP_PUT64, 40, SMLM_ISA_FAULT_BOUNDS },
		{ 1, true, STEP_SEAL, 0, SMLM_ISA_FAULT_BOUNDS },
	};
	smlm_isa_fault_t want;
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
				reserves[space](&f->program, 0, BITS.raw);
			at = smlm_asm_next_pc(&f->program);
			want = steps[i].fault == SMLM_ISA_FAULT_HEAP_LIMIT &&
			    space == 1 ? SMLM_ISA_FAULT_REGION_LIMIT :
			    steps[i].fault;
			emit_misstep(&f->program, &steps[i], space);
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
		smlm_op_allocrn(&f->program, 2, 0, ARRAY);
		emit_word(f, 3, 3);
		emit_word(f, 0, 8);
		emit_word(f, 1, 0x7B);
		reserves[s](&f->program, 0, BYTES.raw);
		smlm_op_ste(&f->program, 1, 2, ARRAY, 3);
		smlm_op_freeze(&f->program, 2, VECTOR);
		smlm_op_lde(&f->program, 4, 2, VECTOR, 3);
		smlm_op_put(&f->program, 4, 7);
		smlm_op_seal(&f->program, 5);
		admit(unit, f, UINT32_MAX);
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

/* A build of a few bits, a copy of a view and a fill with zeros. */
typedef struct bulk_case bulk_case_t;

struct bulk_case {
	uint32_t	lead;
	uint32_t	offset;
	uint32_t	length;
	uint32_t	zeros;
};

/* Where the source of a copy is made, behind a dead string of three words. */
#define	SOURCE_AT	(HEAP_AT + 3)

/* Where the program of a bulk case has its two bulk writes. */
typedef struct bulk_program bulk_program_t;

struct bulk_program {
	uint32_t	copy;
	uint32_t	zeros;
};

/*
 * Seals a build in the heap of the first bits source bits, of shape, *word its
 * reference.
 */
static void
heap_source(smlm_unit_t *unit, fixture_t *f, smlm_shape_id_t shape,
    uint32_t bits, uint32_t *word)
{
	smlm_object_t o = { .at = 0 };
	uint32_t sealed;

	SMLM_CHECK(unit, begin(f, SMLM_SPACE_HEAP, shape, (int32_t)bits) ==
	    SMLM_CREATE_STARTED);
	for (uint32_t i = 0; i < bits; i++)
		SMLM_CHECK(unit, smlm_build_integer(f->objects, source_bit(i),
		    1));
	SMLM_CHECK(unit, smlm_build_seal(f->objects, &o, &sealed));
	*word = smlm_object_word(&o);
}

/* The steps that a bulk write of bits bits takes. */
static uint32_t
chunks_of(uint32_t bits)
{
	return (bits == 0 ? 1 : (bits - 1) / SMLM_BULK_CHUNK_BITS + 1);
}

static uint32_t
cost_of(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return ((uint32_t)info.cost);
}

/*
 * The program that builds c by reserve with room for total bits: its lead is
 * the low bits of c->zeros, its view names the owner word owner, and the
 * sealed view comes back in slots 5 to 7.
 */
static bulk_program_t
emit_bulk(fixture_t *f, numbered_op_t reserve, uint32_t owner,
    const bulk_case_t *c, uint32_t total)
{
	bulk_program_t at;

	emit_word(f, 0, total);
	emit_word(f, 1, owner);
	emit_word(f, 2, c->offset);
	emit_word(f, 3, c->length);
	emit_word(f, 4, c->zeros);
	if (reserve == smlm_op_build)
		emit_map(f, 1u << 1);
	reserve(&f->program, 0, BITS.raw);
	if (c->lead > 0)
		smlm_op_put(&f->program, 4, c->lead - 1);
	at.copy = smlm_asm_next_pc(&f->program);
	smlm_op_putv(&f->program, 1);
	at.zeros = smlm_asm_next_pc(&f->program);
	smlm_op_putz(&f->program, 4);
	smlm_op_seal(&f->program, 5);
	return (at);
}

/* Binds f's object memory to a new region state, both spaces empty. */
static void
bind(fixture_t *f)
{
	f->regions = smlm_regions_init(&f->region_storage, UINT32_MAX);
	smlm_objects_bind(f->objects, f->code, f->regions);
}

/*
 * Builds c, its source ending where its owner does, in one configuration.
 * With no fuel to begin with it stops before every step; otherwise it is
 * given what that run spent but the last step's, and stops once.  The steps
 * and the resolutions of an owner follow from the lengths alone, and the
 * value is the model's.  *spent is the fuel spent after the first stop.
 */
static void
run_bulk(smlm_unit_t *unit, const bulk_case_t *c, uint32_t s,
    smlm_dispatch_t strategy, uint32_t noise, bool always, uint32_t fuel,
    uint32_t *spent)
{
	const uint32_t total = c->lead + c->length + c->zeros;
	fixture_t *f = smlm_unit_alloc(sizeof(*f));
	uint8_t model[VALUE_BYTES] = { 0 };
	uint32_t given = 0, copies = 0, fills = 0, stops = 0;
	uint32_t source, dest = 0;
	uint64_t resolutions = 0;
	bulk_program_t at;
	smlm_process_t *process;
	smlm_call_work_t work;
	smlm_call_t call;

	*spent = 0;
	memset(f, 0, sizeof(*f));
	at = emit_bulk(f, reserves[s], 4 * SOURCE_AT, c, total);
	admit(unit, f, noise);
	bind(f);
	heap_word(unit, f, 0xDEADDEAD, &source);
	heap_source(unit, f, BITS, c->offset + c->length, &source);
	SMLM_CHECK(unit, source == 4 * SOURCE_AT);
	if (always)
		smlm_objects_collect_always(f->objects);
	process = start(unit, f, f->objects);
	call = smlm_interpret_by(strategy, process, smlm_fuel(fuel),
	    &smlm_unstopped, &work, NULL);
	resolutions += work.owner_resolutions;
	while (call.result == SMLM_ISA_RESULT_OUT_OF_FUEL) {
		uint32_t pc = smlm_process_pc(process).raw;

		stops++;
		if (pc == at.copy) {
			copies++;
			SMLM_CHECK(unit, call.needed.raw ==
			    cost_of(SMLM_ISA_OPCODE_PUTV));
		}
		if (pc == at.zeros) {
			fills++;
			SMLM_CHECK(unit, call.needed.raw ==
			    cost_of(SMLM_ISA_OPCODE_PUTZ));
		}
		if (smlm_build_open(f->objects)) {
			if (dest == 0)
				dest = smlm_frontier(f->objects, spaces[s]);
			SMLM_CHECK(unit, smlm_frontier(f->objects,
			    spaces[s]) == dest);
		}
		*spent += call.needed.raw;
		call = smlm_interpret_by(strategy, process, call.needed,
		    &smlm_unstopped, &work, NULL);
		resolutions += work.owner_resolutions;
	}
	model_append(model, &given, c->zeros, c->lead);
	for (uint32_t i = 0; i < c->length; i++)
		model_append(model, &given, source_bit(c->offset + i), 1);
	given += c->zeros;
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK(unit, resolutions ==
	    (c->length == 0 ? 0 : chunks_of(c->length)));
	if (fuel == 0)
		SMLM_CHECK(unit, copies == chunks_of(c->length) &&
		    fills == chunks_of(c->zeros));
	else
		SMLM_CHECK(unit, stops == 1);
	SMLM_CHECK(unit, f->stack[6] == 0 && f->stack[7] == given &&
	    given == total && (dest == 0 || f->stack[5] == 4 * dest));
	SMLM_CHECK(unit, is_string(f, spaces[s], f->stack[5] / 4, BITS, model,
	    given));
	release(f);
}

/*
 * Nine builds whose copies and fills are of no bits, of a chunk, of a bit more
 * and of several, each at one place in a byte of its source and of its
 * destination: a build stopped at every step boundary gives the value and
 * spends the fuel of the one that is not, over storage of zeros and of ones,
 * into the region and into the heap, whose reserve collects.
 */
static void
test_step_bulk_any_pause(smlm_unit_t *unit)
{
	static const bulk_case_t bulks[] = {
		{ 1, 0, 0, 0 }, { 3, 1, 256, 256 }, { 8, 0, 257, 1 },
		{ 5, 3, 530, 7 }, { 7, 8, 512, 3 }, { 2, 5, 31, 513 },
		{ 4, 7, 0, 540 }, { 6, 2, 5, 0 }, { 0, 4, 255, 257 },
	};

	for (size_t i = 0; i < sizeof(bulks) / sizeof(bulks[0]); i++)
		for (uint32_t c = 0; c < 24; c++) {
			uint32_t noise = (c & 4) != 0 ? UINT32_MAX : 0;
			bool always = (c & 2) != 0;
			smlm_dispatch_t strategy = strategies[c / 8];
			uint32_t spent, last;

			run_bulk(unit, &bulks[i], c & 1, strategy, noise,
			    always, 0, &spent);
			SMLM_CHECK(unit, spent > 1);
			run_bulk(unit, &bulks[i], c & 1, strategy, noise,
			    always, spent - 1, &last);
			SMLM_CHECK(unit, last == 1);
		}
}

/*
 * Runs process one step at a time to its at-th stop at pc, or to its end;
 * the fuel of its next step in *needed.
 */
static void
step_to(smlm_unit_t *unit, smlm_process_t *process, smlm_dispatch_t strategy,
    uint32_t pc, uint32_t at, smlm_fuel_t *needed)
{
	smlm_call_work_t work;
	smlm_call_t call = { .result = SMLM_ISA_RESULT_OUT_OF_FUEL };

	*needed = smlm_fuel(0);
	while (at > 0) {
		call = smlm_interpret_by(strategy, process, *needed,
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL);
		*needed = call.needed;
		if (smlm_process_pc(process).raw == pc)
			at--;
	}
}

/*
 * A copy stopped between two chunks whose source is then somewhere else, its
 * old words overwritten and its slot naming the new place, as a collection
 * would leave them: the next chunk reads it there.
 */
static void
test_step_copy_moved_source(smlm_unit_t *unit)
{
	const bulk_case_t c = { 0, 0, 300, 0 };

	for (size_t d = 0; d < sizeof(strategies) / sizeof(strategies[0]);
	    d++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		uint8_t model[VALUE_BYTES] = { 0 };
		uint32_t given = 0, source, moved;
		bulk_program_t at;
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_fuel_t needed;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		at = emit_bulk(f, smlm_op_buildr, 4 * HEAP_AT, &c, 300);
		admit(unit, f, UINT32_MAX);
		bind(f);
		heap_source(unit, f, BITS, 300, &source);
		SMLM_CHECK(unit, source == 4 * HEAP_AT);
		heap_source(unit, f, BITS, 300, &moved);
		process = start(unit, f, f->objects);
		step_to(unit, process, strategies[d], at.copy, 2, &needed);
		for (uint32_t w = HEAP_AT; w < moved / 4; w++)
			f->block[w] = 0;
		f->stack[1] = moved;
		call = smlm_interpret_by(strategies[d], process,
		    smlm_fuel(1000), &smlm_unstopped, &work, NULL);
		for (uint32_t i = 0; i < 300; i++)
			model_append(model, &given, source_bit(i), 1);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED);
		SMLM_CHECK(unit, is_string(f, SMLM_SPACE_SCRATCH, SCRATCH_AT,
		    BITS, model, 300));
		release(f);
	}
}

/*
 * One unit of fuel below the price of a chunk, the first or a later one, no
 * bit of it is written: the call ends out of fuel, needing the price, with
 * the process and its block as they were.
 */
static void
test_step_copy_charge(smlm_unit_t *unit)
{
	const bulk_case_t c = { 0, 0, 600, 0 };

	for (uint32_t i = 0; i < 9; i++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		uint32_t before[BLOCK_WORDS], source;
		bulk_program_t at;
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_fuel_t price;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		at = emit_bulk(f, smlm_op_buildr, 4 * HEAP_AT, &c, 600);
		admit(unit, f, 0);
		bind(f);
		heap_source(unit, f, BITS, 600, &source);
		process = start(unit, f, f->objects);
		step_to(unit, process, strategies[i % 3], at.copy, i / 3 + 1,
		    &price);
		memcpy(before, f->block, sizeof(before));
		call = smlm_interpret_by(strategies[i % 3], process,
		    smlm_fuel(price.raw - 1), &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.needed.raw == price.raw &&
		    smlm_process_pc(process).raw == at.copy);
		SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) == 0);
		call = smlm_interpret_by(strategies[i % 3], process, price,
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) != 0);
		SMLM_CHECK(unit, smlm_process_pc(process).raw ==
		    (i / 3 == 2 ? at.zeros : at.copy));
		release(f);
	}
}

/*
 * A copy whose owner holds 300 bits, or is no string, and that would read
 * past it or write past the build: Bounds at the chunk that would, the
 * chunks before it written and nothing by it, no value published.  The same
 * lengths as fills fault at their first chunk where they pass the build.
 */
static void
test_step_bulk_refused(smlm_unit_t *unit)
{
	const uint32_t string = 4 * HEAP_AT;
	const struct {
		uint32_t	owner, offset, length, room, chunk;
	} copies[] = {
		{ string, 0, 301, 320, 2 }, { string, 0, 600, 600, 2 },
		{ string, 45, 256, 256, 1 }, { string, 300, 1, 1, 1 },
		{ string, UINT32_MAX - 7, 8, 8, 1 },
		{ string, UINT32_MAX, 2, 2, 1 }, { 0, 0, 8, 8, 1 },
		{ string + 4, 0, 8, 8, 1 }, { 4 * SCRATCH_AT, 0, 8, 8, 1 },
		{ UINT32_MAX, 0, 8, 8, 1 }, { string, 0, 9, 8, 1 },
		{ string, 0, 257, 256, 1 }, { string, 0, UINT32_MAX, 600, 1 },
		{ string, 0, UINT32_C(1) << 31, 0, 1 },
	};

	for (size_t i = 0; i < 6 * sizeof(copies) / sizeof(copies[0]); i++) {
		const bool fill = i % 2 != 0;
		const smlm_dispatch_t strategy = strategies[i / 2 % 3];
		const size_t k = i / 6;
		bulk_case_t c = { .offset = copies[k].offset,
		    .length = fill ? 0 : copies[k].length,
		    .zeros = fill ? copies[k].length : 0 };
		uint32_t before[BLOCK_WORDS], pc, source;
		smlm_fuel_t needed;
		fixture_t *f;
		bulk_program_t at;
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_call_t call;

		if (fill && copies[k].length <= copies[k].room)
			continue;
		f = smlm_unit_alloc(sizeof(*f));
		memset(f, 0, sizeof(*f));
		at = emit_bulk(f, smlm_op_buildr, copies[k].owner, &c,
		    copies[k].room);
		admit(unit, f, UINT32_MAX);
		bind(f);
		heap_source(unit, f, BITS, 300, &source);
		process = start(unit, f, f->objects);
		pc = fill ? at.zeros : at.copy;
		step_to(unit, process, strategy, pc, copies[k].chunk, &needed);
		memcpy(before, f->block, sizeof(before));
		call = smlm_interpret_by(strategy, process, needed,
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_FAULTED &&
		    call.fault == SMLM_ISA_FAULT_BOUNDS &&
		    smlm_process_pc(process).raw == pc);
		SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) == 0);
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
		    SCRATCH_AT);
		release(f);
	}
}

/* A copy of no bits reads nothing, whatever its view names. */
static void
test_step_copy_empty(smlm_unit_t *unit)
{
	const bulk_case_t c = { 3, UINT32_MAX, 0, 5 };
	const uint8_t model[4] = { 0xA0 };

	for (size_t d = 0; d < sizeof(strategies) / sizeof(strategies[0]);
	    d++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		smlm_call_work_t work;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		(void)emit_bulk(f, smlm_op_buildr, UINT32_MAX, &c, 8);
		admit(unit, f, UINT32_MAX);
		call = smlm_interpret_by(strategies[d],
		    start(unit, f, f->objects), smlm_fuel(1000),
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    work.owner_resolutions == 0);
		SMLM_CHECK(unit, is_string(f, SMLM_SPACE_SCRATCH, SCRATCH_AT,
		    BITS, model, 8));
		release(f);
	}
}

/*
 * A copy reads a byte string of the heap, a constant and a string of the
 * region it builds in as it reads a bit string of the heap, and none past the
 * last bit of its bytes.
 */
static void
test_step_copy_sources(smlm_unit_t *unit)
{
	/* Of the 320 bits of the first two, and the 64 of the third. */
	const bulk_case_t inside = { 2, 20, 300, 0 }, past = { 2, 21, 300, 0 };

	for (uint32_t i = 0; i < 15; i++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		uint8_t model[VALUE_BYTES] = { 0 };
		uint32_t given = 0, first = 20, dest = SCRATCH_AT, source;
		bool fits = i / 3 % 2 == 0;
		smlm_call_work_t work;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		if (i < 12) {
			(void)emit_bulk(f, smlm_op_buildr, i < 6 ?
			    4 * HEAP_AT : UINT32_C(1) <<
			    SMLM_IMAGE_IMAGE_REFERENCE_BIT,
			    fits ? &inside : &past, 302);
			model_append(model, &given, 0, 2);
		} else {
			emit_word(f, 0, 64);
			emit_word(f, 6, source_word(1));
			emit_word(f, 7, source_word(0));
			smlm_op_buildr(&f->program, 0, BYTES.raw);
			smlm_op_put64(&f->program, 6, 63);
			smlm_op_seal(&f->program, 1);
			smlm_op_buildr(&f->program, 0, BITS.raw);
			smlm_op_putv(&f->program, 1);
			smlm_op_seal(&f->program, 5);
			first = 0;
			dest = SCRATCH_AT + HEAD_WORDS + 2;
		}
		admit(unit, f, UINT32_MAX);
		bind(f);
		heap_source(unit, f, BYTES, SOURCE_BYTES * 8, &source);
		call = smlm_interpret_by(strategies[i % 3],
		    start(unit, f, f->objects), smlm_fuel(1000),
		    &smlm_unstopped, &work, NULL);
		if (i < 12 && !fits) {
			SMLM_CHECK(unit, call.result ==
			    SMLM_ISA_RESULT_FAULTED &&
			    call.fault == SMLM_ISA_FAULT_BOUNDS);
			release(f);
			continue;
		}
		for (uint32_t b = 0; b < (i < 12 ? 300 : 64); b++)
			model_append(model, &given, source_bit(first + b), 1);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    f->stack[5] == 4 * dest);
		SMLM_CHECK(unit, is_string(f, SMLM_SPACE_SCRATCH, dest, BITS,
		    model, given));
		release(f);
	}
}

/*
 * A stop asked for in the middle of a copy is answered between two chunks,
 * the build open, and the next call goes on to the value.
 */
static void
test_step_copy_stopped(smlm_unit_t *unit)
{
	static const _Atomic uint32_t raised = 1;
	const smlm_stop_reader_t stop = { .flag_only = &raised };
	const bulk_case_t c = { 0, 0, 600, 0 };

	for (size_t d = 0; d < sizeof(strategies) / sizeof(strategies[0]);
	    d++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		uint8_t model[VALUE_BYTES] = { 0 };
		uint32_t given = 0, source;
		bulk_program_t at;
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_fuel_t needed;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		at = emit_bulk(f, smlm_op_buildr, 4 * HEAP_AT, &c, 600);
		admit(unit, f, UINT32_MAX);
		bind(f);
		heap_source(unit, f, BITS, 600, &source);
		process = start(unit, f, f->objects);
		step_to(unit, process, strategies[d], at.copy, 1, &needed);
		call = smlm_interpret_by(strategies[d], process,
		    smlm_fuel(1000), &stop, &work, NULL);
		/* A window holds two of the three chunks. */
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_STOPPED &&
		    smlm_process_pc(process).raw == at.copy &&
		    work.owner_resolutions == 2 && smlm_build_open(f->objects));
		call = smlm_interpret_by(strategies[d], process,
		    smlm_fuel(1000), &smlm_unstopped, &work, NULL);
		for (uint32_t i = 0; i < 600; i++)
			model_append(model, &given, source_bit(i), 1);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    work.owner_resolutions == 1);
		SMLM_CHECK(unit, is_string(f, SMLM_SPACE_SCRATCH, SCRATCH_AT,
		    BITS, model, 600));
		release(f);
	}
}

/*
 * A bulk write left pending under another PC, which no program brings about:
 * the copy that finds it writes nothing and faults with Bounds.
 */
static void
test_step_bulk_other_owner(smlm_unit_t *unit)
{
	const smlm_owner_t other = { .kind = SMLM_PENDING_BULK_WRITE, .pc = 0 };
	const bulk_case_t c = { 0, 0, 300, 300 };

	for (size_t d = 0; d < sizeof(strategies) / sizeof(strategies[0]);
	    d++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		uint32_t before[BLOCK_WORDS], source;
		bulk_program_t at;
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_fuel_t needed;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		at = emit_bulk(f, smlm_op_buildr, 4 * HEAP_AT, &c, 600);
		admit(unit, f, UINT32_MAX);
		bind(f);
		heap_source(unit, f, BITS, 300, &source);
		process = start(unit, f, f->objects);
		step_to(unit, process, strategies[d], at.copy, 1, &needed);
		SMLM_CHECK(unit, smlm_build_zeros(f->objects, other, 300) ==
		    SMLM_BULK_MORE);
		memcpy(before, f->block, sizeof(before));
		call = smlm_interpret_by(strategies[d], process, needed,
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_FAULTED &&
		    call.fault == SMLM_ISA_FAULT_BOUNDS &&
		    memcmp(before, f->block, sizeof(before)) == 0);
		release(f);
	}
}

/*
 * Between two chunks a bulk write is the pending operation: a write of
 * another instruction, a seal and every request that would move a frontier
 * are refused, changing nothing, and its own instruction goes on with the
 * length and offset of its first chunk.  A process that ends there leaves
 * the next one no build and nothing pending.
 */
static void
test_build_bulk_pending(smlm_unit_t *unit)
{
	const smlm_owner_t mine = { .kind = SMLM_PENDING_BULK_WRITE, .pc = 7 };
	const smlm_owner_t other = { .kind = SMLM_PENDING_BULK_WRITE,
	    .pc = 9 };
	const smlm_owner_t creation = { .kind = SMLM_PENDING_CREATION,
	    .pc = 7 };
	fixture_t *f = interface_fixture(unit, UINT32_MAX);
	uint8_t bytes[VALUE_BYTES] = { 0 }, model[VALUE_BYTES] = { 0 };
	const smlm_bit_source_t source = { .bytes = bytes, .extent = 600 };
	uint32_t before[BLOCK_WORDS], read = 0, given = 0, sealed;
	smlm_object_t o;

	for (uint32_t i = 0; i < 600; i++)
		model_append(bytes, &read, source_bit(i), 1);
	SMLM_CHECK(unit, smlm_build_copy(f->objects, mine, source, 0, 0) ==
	    SMLM_BULK_REFUSED &&
	    smlm_build_zeros(f->objects, mine, 0) == SMLM_BULK_REFUSED);
	SMLM_CHECK(unit, begin(f, SMLM_SPACE_SCRATCH, BITS, 560) ==
	    SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_build_copy(f->objects, mine, source, 3, 300) ==
	    SMLM_BULK_MORE);
	memcpy(before, f->block, sizeof(before));
	/* The word of a source that is gone: refused, and the operation stays. */
	SMLM_CHECK(unit, smlm_build_copy(f->objects, mine,
	    (smlm_bit_source_t){ .bytes = NULL }, 3, 300) == SMLM_BULK_REFUSED);
	SMLM_CHECK(unit, smlm_build_copy(f->objects, other, source, 3, 300) ==
	    SMLM_BULK_REFUSED &&
	    smlm_build_copy(f->objects, creation, source, 3, 300) ==
	    SMLM_BULK_REFUSED &&
	    smlm_build_zeros(f->objects, other, 300) == SMLM_BULK_REFUSED);
	SMLM_CHECK(unit, !smlm_build_integer(f->objects, 1, 1) &&
	    !smlm_build_seal(f->objects, &o, &sealed));
	SMLM_CHECK(unit, begin(f, SMLM_SPACE_HEAP, BITS, 8) ==
	    SMLM_CREATE_BUSY &&
	    smlm_region_enter(f->regions, 8) == SMLM_REGION_REFUSED);
	SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) == 0);
	SMLM_CHECK(unit, smlm_build_copy(f->objects, mine, source, 0, 0) ==
	    SMLM_BULK_DONE);
	SMLM_CHECK(unit, smlm_build_zeros(f->objects, other, 260) ==
	    SMLM_BULK_MORE &&
	    smlm_build_zeros(f->objects, other, 260) == SMLM_BULK_DONE);
	for (uint32_t i = 0; i < 300; i++)
		model_append(model, &given, source_bit(3 + i), 1);
	SMLM_CHECK(unit, smlm_build_seal(f->objects, &o, &sealed) &&
	    is_string(f, SMLM_SPACE_SCRATCH, SCRATCH_AT, BITS, model, 560));

	bind(f);
	SMLM_CHECK(unit, begin(f, SMLM_SPACE_SCRATCH, BITS, 560) ==
	    SMLM_CREATE_STARTED &&
	    smlm_build_zeros(f->objects, mine, 560) == SMLM_BULK_MORE);
	bind(f);
	SMLM_CHECK(unit, !smlm_build_open(f->objects) &&
	    begin(f, SMLM_SPACE_HEAP, BITS, 8) == SMLM_CREATE_STARTED &&
	    smlm_build_zeros(f->objects, other, 8) == SMLM_BULK_DONE &&
	    smlm_build_seal(f->objects, &o, &sealed));
	release(f);
}

/* ------------------------------------------------------------ writers */

enum {
	/* The bytes of the largest block a case lends, and of its margins. */
	LENT_BYTES = 48,
	MARGIN = 4,
	/* What the storage of a block holds before anything is written. */
	UNWRITTEN = 0xA5,
};

/* A block of capacity bytes between two margins, lent to f's process. */
typedef struct lent lent_t;

struct lent {
	smlm_held_t	 device;
	uint64_t	 number;
	uint32_t	 capacity;
	uint8_t		 bytes[MARGIN + LENT_BYTES + MARGIN];
};

static void
lend(smlm_unit_t *unit, fixture_t *f, lent_t *lent, uint32_t capacity)
{
	memset(lent->bytes, UNWRITTEN, sizeof(lent->bytes));
	lent->capacity = capacity;
	lent->device = (smlm_held_t){ .lent = { .room = lent->bytes + MARGIN,
	    .length = capacity } };
	smlm_objects_devices(f->objects, &lent->device);
	SMLM_CHECK(unit, smlm_scope_ready(f->objects, SMLM_SCOPE_WRITER) ==
	    SMLM_REGION_DONE);
	lent->number = smlm_writer_open(f->objects, 0);
}

/* The words of a writer record, the number in the last two. */
enum { RECORD_WORDS = 4 };

/*
 * Gives the writer whose record is the one at place in f's scratch, which
 * holds nothing else, the number.
 */
static void
renumber(fixture_t *f, uint32_t place, uint64_t number)
{
	uint32_t *record = f->block + SCRATCH_AT + RECORD_WORDS * place;

	record[2] = (uint32_t)number;
	record[3] = (uint32_t)(number >> 32);
}

/* True when the block holds count bytes of model and nothing else is written. */
static bool
lent_holds(const lent_t *lent, const uint8_t *model, uint32_t count)
{
	for (size_t i = 0; i < sizeof(lent->bytes); i++) {
		bool counted = i >= MARGIN && i < MARGIN + count;

		if (lent->bytes[i] != (counted ? model[i - MARGIN] : UNWRITTEN))
			return (false);
	}
	return (true);
}

/* The count of the open writer number; UINT32_MAX, which no case has, for none. */
static uint32_t
count_of(const fixture_t *f, uint64_t number)
{
	uint32_t count;

	return (smlm_writer_count(f->objects, number, &count) ? count :
	    UINT32_MAX);
}

/*
 * Writes the bits of a value of bytes bytes to the open append and to model,
 * in fields of 3, 13 and up to 40 bits, so that fields cross the edges of
 * bytes.
 */
static void
fill_append(smlm_unit_t *unit, fixture_t *f, uint8_t *model,
    uint32_t *position, uint32_t bytes)
{
	static const uint32_t widths[] = { 3, 13, 40, 5 };
	uint32_t left = 8 * bytes;

	for (uint32_t i = 0; left > 0; i++) {
		uint32_t width = widths[i % 4] < left ? widths[i % 4] : left;
		uint64_t value = UINT64_C(0x9E3779B97F4A7C15) * (*position + 1);

		SMLM_CHECK(unit, smlm_build_integer(f->objects, value, width));
		model_append(model, position, value, width);
		left -= width;
	}
}

/*
 * An append of every length up to past the block, to a block of every size
 * filled to every count: the outcome, the bytes and the count; nothing beside
 * the bytes counted is written, and a refused append leaves no build open.
 */
static void
test_append_every_fill(smlm_unit_t *unit)
{
	fixture_t *f = interface_fixture(unit, 0);

	for (uint32_t c = 0; c < 9 * 10 * 11; c++) {
		uint32_t capacity = c % 9;
		uint32_t filled = c / 9 % 10;
		uint32_t bytes = c / 90;
		uint8_t model[VALUE_BYTES] = { 0 };
		smlm_append_outcome_t want, gave;
		uint32_t position = 0;
		lent_t lent;

		if (filled > capacity)
			continue;
		smlm_objects_bind(f->objects, f->code,
		    smlm_regions_init(&f->region_storage, UINT32_MAX));
		lend(unit, f, &lent, capacity);
		SMLM_CHECK(unit, smlm_append_begin(f->objects, lent.number,
		    (int32_t)(8 * filled)) == SMLM_APPEND_STARTED);
		fill_append(unit, f, model, &position, filled);
		SMLM_CHECK(unit, count_of(f, lent.number) == 0 &&
		    smlm_append_seal(f->objects) &&
		    count_of(f, lent.number) == filled);
		want = bytes > capacity ? SMLM_APPEND_TOO_LARGE :
		    bytes > capacity - filled ? SMLM_APPEND_FULL :
		    SMLM_APPEND_STARTED;
		gave = smlm_append_begin(f->objects, lent.number,
		    (int32_t)(8 * bytes));
		SMLM_CHECK(unit, gave == want);
		SMLM_CHECK(unit, smlm_build_open(f->objects) ==
		    (want == SMLM_APPEND_STARTED));
		SMLM_CHECK(unit, count_of(f, lent.number) == filled);
		if (gave != want || gave != SMLM_APPEND_STARTED) {
			SMLM_CHECK(unit, lent_holds(&lent, model, filled));
			continue;
		}
		fill_append(unit, f, model, &position, bytes);
		SMLM_CHECK(unit, !smlm_build_integer(f->objects, 0, 1) &&
		    count_of(f, lent.number) == filled &&
		    smlm_append_seal(f->objects));
		SMLM_CHECK(unit, count_of(f, lent.number) ==
		    filled + bytes && lent_holds(&lent, model, filled + bytes));
	}
	release(f);
}

/*
 * While an append is open no writer opens, closes or is truncated and no other
 * append or build begins; the seal of an object is not its seal, and a seal
 * short of the value changes nothing.
 */
static void
test_append_refuses_moves(smlm_unit_t *unit)
{
	fixture_t *f = interface_fixture(unit, 0);
	smlm_innermost_t scope;
	smlm_object_t o;
	uint32_t sealed;
	lent_t lent;

	lend(unit, f, &lent, 4);
	SMLM_CHECK(unit, smlm_append_begin(f->objects, lent.number, 16) ==
	    SMLM_APPEND_STARTED && smlm_build_integer(f->objects, 0x12, 8));
	SMLM_CHECK(unit, smlm_scope_ready(f->objects, SMLM_SCOPE_WRITER) ==
	    SMLM_REGION_REFUSED && smlm_scope_innermost(f->objects, &scope) ==
	    SMLM_REGION_REFUSED && !smlm_writer_truncate(f->objects, lent.number, 0) &&
	    smlm_append_begin(f->objects, lent.number, 8) ==
	    SMLM_APPEND_REFUSED);
	SMLM_CHECK(unit, begin(f, SMLM_SPACE_HEAP, BYTES, 8) ==
	    SMLM_CREATE_BUSY && begin(f, SMLM_SPACE_SCRATCH, BYTES, 8) ==
	    SMLM_CREATE_BUSY &&
	    smlm_region_enter(f->regions, 0) == SMLM_REGION_REFUSED);
	SMLM_CHECK(unit, !smlm_build_seal(f->objects, &o, &sealed) &&
	    !smlm_append_seal(f->objects) && smlm_build_open(f->objects) &&
	    count_of(f, lent.number) == 0);
	SMLM_CHECK(unit, smlm_build_integer(f->objects, 0x34, 8) &&
	    smlm_append_seal(f->objects) && !smlm_append_seal(f->objects));
	SMLM_CHECK(unit, lent_holds(&lent, (const uint8_t[]){ 0x12, 0x34 }, 2));
	/* An object's build is no append. */
	SMLM_CHECK(unit, begin(f, SMLM_SPACE_HEAP, BYTES, 0) ==
	    SMLM_CREATE_STARTED && !smlm_append_seal(f->objects) &&
	    smlm_build_seal(f->objects, &o, &sealed));
	release(f);
}

/*
 * Several writers open: each append reaches the one its number names, a
 * number whose writer is closed names nothing, also when another is open in
 * its place, and a process that is lent none has none.
 */
static void
test_append_writers(smlm_unit_t *unit)
{
	fixture_t *f = interface_fixture(unit, 0);
	uint8_t outer[4] = { 0 }, inner[2] = { 0 };
	const smlm_held_t devices[] = {
		{ .lent = { .room = outer, .length = sizeof(outer) } },
		{ .lent = { .room = inner, .length = sizeof(inner) } } };
	smlm_innermost_t scope;
	uint64_t first, second, third;

	SMLM_CHECK(unit, smlm_scope_innermost(f->objects, &scope) ==
	    SMLM_REGION_LIMIT && !smlm_writer_truncate(f->objects, 0, 0) &&
	    smlm_append_begin(f->objects, 0, 0) == SMLM_APPEND_REFUSED);
	smlm_objects_devices(f->objects, devices);
	first = smlm_writer_open(f->objects, 0);
	SMLM_CHECK(unit, smlm_scope_holds(f->objects, 0) &&
	    !smlm_scope_holds(f->objects, 1));
	second = smlm_writer_open(f->objects, 1);
	SMLM_CHECK(unit, second != first);
	SMLM_CHECK(unit, smlm_append_begin(f->objects, first, 24) ==
	    SMLM_APPEND_STARTED &&
	    smlm_build_integer(f->objects, 0x010203, 24) &&
	    smlm_append_seal(f->objects));
	SMLM_CHECK(unit, smlm_append_begin(f->objects, second, 8) ==
	    SMLM_APPEND_STARTED && smlm_build_integer(f->objects, 9, 8) &&
	    smlm_append_seal(f->objects));
	SMLM_CHECK(unit, count_of(f, first) == 3 && count_of(f, second) == 1 &&
	    outer[2] == 3 && inner[0] == 9 && inner[1] == 0);
	SMLM_CHECK(unit, smlm_scope_innermost(f->objects, &scope) ==
	    SMLM_REGION_DONE && scope.device == 1 && scope.written == 1);
	smlm_scope_close(f->objects);
	third = smlm_writer_open(f->objects, 1);
	SMLM_CHECK(unit, third != second &&
	    smlm_append_begin(f->objects, second, 8) == SMLM_APPEND_REFUSED &&
	    !smlm_writer_truncate(f->objects, second, 0));
	/* A count is lowered, to itself at most. */
	SMLM_CHECK(unit, !smlm_writer_truncate(f->objects, first, 4) &&
	    smlm_writer_truncate(f->objects, first, 3) &&
	    smlm_writer_truncate(f->objects, first, 1) &&
	    !smlm_writer_truncate(f->objects, first, 2) &&
	    count_of(f, first) == 1);
	/* A loan has no number, and what it is innermost of has no count. */
	smlm_scope_close(f->objects);
	(void)smlm_loan_open(f->objects, 1);
	SMLM_CHECK(unit, smlm_scope_innermost(f->objects, &scope) ==
	    SMLM_REGION_DONE && scope.device == 1 && scope.written == 0 &&
	    count_of(f, first) == 1 && count_of(f, second) == UINT32_MAX &&
	    count_of(f, third) == UINT32_MAX);
	release(f);
}

/* Slots 0 and 1 of each program hold the number of the writer it is lent. */
enum { WRITER = 0, LENGTH = 2, VALUE = 3, VIEW = 4 };

/* BUILDW of the bits in LENGTH, whose refusal goes to the next instruction. */
static void
emit_append(fixture_t *f)
{
	const smlm_label_t next = smlm_asm_label(&f->program);

	smlm_op_buildw(&f->program, LENGTH, WRITER, next);
	smlm_asm_place(&f->program, next);
}

/*
 * An append of fields of 3 and 13 bits and of a copy of two chunks, stopped at
 * every step boundary: one step for the reserve, for each field, for each
 * chunk and for the seal.  Between two steps every byte stored is overwritten,
 * and the writer's number in its record: each stays so, so no byte is stored
 * twice or read, and no step after the reserve looks the writer up.
 */
static void
test_step_append_counts(smlm_unit_t *unit)
{
	for (size_t d = 0; d < sizeof(strategies) / sizeof(strategies[0]);
	    d++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_fuel_t needed;
		smlm_call_t call;
		uint32_t bytes = 2 + SOURCE_BYTES, steps = 0, reserve;
		lent_t lent;

		memset(f, 0, sizeof(*f));
		emit_word(f, LENGTH, 8 * bytes);
		emit_word(f, VALUE, 5);
		emit_word(f, VIEW, UINT32_C(1) <<
		    SMLM_IMAGE_IMAGE_REFERENCE_BIT);
		emit_word(f, VIEW + 1, 0);
		emit_word(f, VIEW + 2, 8 * SOURCE_BYTES);
		reserve = smlm_asm_next_pc(&f->program);
		emit_append(f);
		smlm_op_put(&f->program, VALUE, 2);
		smlm_op_put(&f->program, VALUE, 12);
		smlm_op_putv(&f->program, VIEW);
		smlm_op_seal(&f->program, 0);
		admit(unit, f, 0);
		process = start(unit, f, f->objects);
		lend(unit, f, &lent, bytes);
		step_to(unit, process, strategies[d], reserve, 1, &needed);
		do {
			call = smlm_interpret_by(strategies[d], process, needed,
			    &smlm_unstopped, &work, NULL);
			needed = call.needed;
			steps++;
			for (uint32_t i = 0; i < sizeof(lent.bytes); i++)
				if (lent.bytes[i] != UNWRITTEN)
					lent.bytes[i] = 0x5A;
			renumber(f, 0, UINT64_MAX);
			SMLM_CHECK(unit, count_of(f, UINT64_MAX) ==
			    (smlm_build_open(f->objects) ? 0 : bytes));
		} while (smlm_build_open(f->objects) && steps < 100);
		SMLM_CHECK(unit, steps == 2 + 2 + chunks_of(8 * SOURCE_BYTES));
		for (uint32_t i = 0; i < sizeof(lent.bytes); i++)
			SMLM_CHECK(unit, lent.bytes[i] == (i >= MARGIN &&
			    i < MARGIN + bytes ? 0x5A : UNWRITTEN));
		SMLM_CHECK(unit, f->stack[0] == 0 && f->stack[1] == 0 &&
		    f->stack[2] == 0);
		release(f);
	}
}

/*
 * Several writers open, their numbers apart in the low word, the high word or
 * both, and another number whose writer is closed: an append of a zero fill
 * and a truncation in a program reach the writer whose number they hold in two
 * slots and no other, and fault for the one that is closed.
 */
static void
test_step_append_names(smlm_unit_t *unit)
{
	static const uint64_t numbers[] = { 0, 1, UINT64_C(1) << 32,
		(UINT64_C(1) << 32) + 1, 7 };
	enum { COUNT = sizeof(numbers) / sizeof(numbers[0]),
	    WRITERS = COUNT - 1 };

	for (uint32_t c = 0; c < 2 * COUNT; c++) {
		uint32_t named = c / 2;
		bool cut = c % 2 != 0;
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		uint8_t bytes[WRITERS][2];
		smlm_held_t devices[WRITERS];
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_call_t call;
		smlm_label_t past;

		memset(f, 0, sizeof(*f));
		memset(bytes, UNWRITTEN, sizeof(bytes));
		past = smlm_asm_label(&f->program);
		emit_word(f, WRITER, (uint32_t)numbers[named]);
		emit_word(f, WRITER + 1, (uint32_t)(numbers[named] >> 32));
		emit_word(f, LENGTH, 8);
		emit_word(f, VALUE, 0);
		if (cut) {
			smlm_op_truncw(&f->program, VALUE, WRITER);
		} else {
			smlm_op_buildw(&f->program, LENGTH, WRITER, past);
			smlm_op_putz(&f->program, LENGTH);
			smlm_op_seal(&f->program, VIEW);
			smlm_asm_place(&f->program, past);
		}
		admit(unit, f, 0);
		process = start(unit, f, f->objects);
		smlm_objects_devices(f->objects, devices);
		for (uint32_t w = 0; w < WRITERS; w++) {
			devices[w] = (smlm_held_t){ .lent = { .room = bytes[w],
			    .length = 2 } };
			SMLM_CHECK(unit, smlm_scope_ready(f->objects,
			    SMLM_SCOPE_WRITER) == SMLM_REGION_DONE &&
			    smlm_writer_open(f->objects, w) == w);
			renumber(f, w, numbers[w]);
			SMLM_CHECK(unit, smlm_append_begin(f->objects,
			    numbers[w], 8) == SMLM_APPEND_STARTED &&
			    smlm_build_integer(f->objects, 9, 8) &&
			    smlm_append_seal(f->objects));
		}
		call = smlm_interpret_by(strategies[0], process, smlm_fuel(1000),
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == (named < WRITERS ?
		    SMLM_ISA_RESULT_HALTED : SMLM_ISA_RESULT_FAULTED));
		for (uint32_t w = 0; w < WRITERS; w++) {
			SMLM_CHECK(unit, count_of(f, numbers[w]) ==
			    (w != named ? 1 : cut ? 0 : 2));
			SMLM_CHECK(unit, bytes[w][0] == 9 && bytes[w][1] ==
			    (w == named && !cut ? 0 : UNWRITTEN));
		}
		/* A start binds the object memory, whose process has none. */
		smlm_objects_bind(f->objects, f->code,
		    smlm_regions_init(&f->region_storage, UINT32_MAX));
		SMLM_CHECK(unit, count_of(f, 0) == UINT32_MAX &&
		    smlm_append_begin(f->objects, 0, 0) ==
		    SMLM_APPEND_REFUSED);
		release(f);
	}
}

/* What a program of an append does, and how it ends. */
typedef struct append_case append_case_t;

struct append_case {
	/* The bits reserved, the block's bytes and those already counted. */
	uint32_t	bits, capacity, counted;
	/* The value of its halt, or FAULTS; and the count when it ends. */
	uint32_t	halts, ends;
	const char	*steps;
	/* The word in VALUE. */
	uint32_t	value;
};

/*
 * The steps of a program by letter: A an append whose refusal goes past the
 * steps, W one whose refusal leads to the write after it, P a write of 8
 * bits, S a seal into 0 to 2, T a truncation to VALUE.  Each program ends by
 * halting with LENGTH.  The PC of the last step.
 */
static uint32_t
emit_steps(fixture_t *f, const char *steps)
{
	const smlm_label_t past = smlm_asm_label(&f->program);
	uint32_t last = 0;

	for (; *steps != '\0'; steps++) {
		last = smlm_asm_next_pc(&f->program);
		switch (*steps) {
		case 'A':
			smlm_op_buildw(&f->program, LENGTH, WRITER, past);
			break;
		case 'W':
			emit_append(f);
			break;
		case 'P':
			smlm_op_put(&f->program, VALUE, 7);
			break;
		case 'S':
			smlm_op_seal(&f->program, 0);
			break;
		default:
			smlm_op_truncw(&f->program, VALUE, WRITER);
			break;
		}
	}
	smlm_asm_place(&f->program, past);
	return (last);
}

/*
 * The refusals of an append in a program: the edge with its number in slot
 * LENGTH; and the misuses, each Bounds at its last step, the count as it was:
 * a refusal that leads to a write, a second append and a truncation while one
 * is open, a truncation above the count or negative, a length that is negative or no whole
 * byte, a write past the value, a seal short of it.
 */
static void
test_step_append_refused(smlm_unit_t *unit)
{
	enum { FAULTS = 99 };
	static const append_case_t each[] = {
		{ 8, 1, 0, 0, 1, "APS", 1 },
		{ 8, 1, 1, SMLM_ISA_APPEND_OUTCOME_FULL, 1, "APS", 1 },
		{ 16, 1, 0, SMLM_ISA_APPEND_OUTCOME_TOO_LARGE, 0, "APS", 1 },
		{ 16, 1, 1, SMLM_ISA_APPEND_OUTCOME_TOO_LARGE, 1, "APS", 1 },
		{ 8, 1, 1, FAULTS, 1, "WP", 1 },
		{ 8, 4, 0, FAULTS, 0, "WW", 1 },
		{ 8, 4, 1, FAULTS, 1, "WT", 1 },
		{ 8, 4, 0, FAULTS, 0, "T", 1 },
		{ 8, 4, 1, 8, 1, "T", 1 },
		{ 8, 4, 1, FAULTS, 1, "T", UINT32_MAX },
		{ UINT32_MAX - 7, 4, 0, FAULTS, 0, "W", 1 },
		{ 7, 4, 0, FAULTS, 0, "W", 1 },
		{ 8, 4, 0, FAULTS, 0, "WPP", 1 },
		{ 16, 4, 0, FAULTS, 0, "WPS", 1 },
	};

	for (size_t c = 0; c < sizeof(each) / sizeof(each[0]) *
	    (sizeof(strategies) / sizeof(strategies[0])); c++) {
		const append_case_t *k = &each[c / (sizeof(strategies) /
		    sizeof(strategies[0]))];
		smlm_dispatch_t strategy = strategies[c %
		    (sizeof(strategies) / sizeof(strategies[0]))];
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_call_t call;
		uint32_t last, count;
		lent_t lent;

		memset(f, 0, sizeof(*f));
		emit_word(f, LENGTH, k->bits);
		emit_word(f, VALUE, k->value);
		last = emit_steps(f, k->steps);
		smlm_op_halt(&f->program, LENGTH);
		admit(unit, f, 0);
		process = start(unit, f, f->objects);
		lend(unit, f, &lent, k->capacity);
		if (k->counted > 0)
			SMLM_CHECK(unit, smlm_append_begin(f->objects,
			    lent.number, 8) == SMLM_APPEND_STARTED &&
			    smlm_build_integer(f->objects, 7, 8) &&
			    smlm_append_seal(f->objects));
		call = smlm_interpret_by(strategy, process, smlm_fuel(1000),
		    &smlm_unstopped, &work, NULL);
		count = count_of(f, lent.number);
		if (k->halts == FAULTS) {
			SMLM_CHECK(unit, call.result ==
			    SMLM_ISA_RESULT_FAULTED &&
			    call.fault == SMLM_ISA_FAULT_BOUNDS &&
			    smlm_process_pc(process).raw == last);
			SMLM_CHECK(unit, count == k->ends);
		} else {
			SMLM_CHECK(unit, call.result ==
			    SMLM_ISA_RESULT_HALTED && call.value == k->halts);
			SMLM_CHECK(unit, count == k->ends &&
			    !smlm_build_open(f->objects));
		}
		release(f);
	}
	/* A word that names no writer. */
	for (uint32_t c = 0; c < 2; c++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));
		smlm_process_t *process;
		smlm_call_work_t work;
		smlm_call_t call;

		memset(f, 0, sizeof(*f));
		if (c == 0)
			emit_append(f);
		else
			smlm_op_truncw(&f->program, VALUE, WRITER);
		admit(unit, f, 0);
		process = start(unit, f, f->objects);
		call = smlm_interpret_by(strategies[0], process, smlm_fuel(1000),
		    &smlm_unstopped, &work, NULL);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_FAULTED &&
		    call.fault == SMLM_ISA_FAULT_BOUNDS);
		release(f);
	}
	for (uint32_t c = 0; c < 2; c++) {
		fixture_t *f = smlm_unit_alloc(sizeof(*f));

		memset(f, 0, sizeof(*f));
		if (c == 0)
			emit_append(f);
		else
			smlm_op_truncw(&f->program, VALUE, WRITER);
		expect_fault(unit, f, strategies[0], SMLM_ISA_FAULT_BOUNDS, 0,
		    false);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_step_build_any_pause),
	SMLM_UNIT_CASE(test_step_build_collects_live),
	SMLM_UNIT_CASE(test_step_refused_under_build),
	SMLM_UNIT_CASE(test_step_build_faults),
	SMLM_UNIT_CASE(test_step_objects_under_build),
	SMLM_UNIT_CASE(test_step_bulk_any_pause),
	SMLM_UNIT_CASE(test_step_copy_moved_source),
	SMLM_UNIT_CASE(test_step_copy_charge),
	SMLM_UNIT_CASE(test_step_bulk_refused),
	SMLM_UNIT_CASE(test_step_copy_empty),
	SMLM_UNIT_CASE(test_step_copy_sources),
	SMLM_UNIT_CASE(test_step_copy_stopped),
	SMLM_UNIT_CASE(test_step_bulk_other_owner),
	SMLM_UNIT_CASE(test_build_bulk_pending),
	SMLM_UNIT_CASE(test_build_every_length),
	SMLM_UNIT_CASE(test_build_begin_refusals),
	SMLM_UNIT_CASE(test_build_steps_refused),
	SMLM_UNIT_CASE(test_build_refuses_moves),
	SMLM_UNIT_CASE(test_build_collects),
	SMLM_UNIT_CASE(test_append_every_fill),
	SMLM_UNIT_CASE(test_append_refuses_moves),
	SMLM_UNIT_CASE(test_append_writers),
	SMLM_UNIT_CASE(test_step_append_counts),
	SMLM_UNIT_CASE(test_step_append_refused),
	SMLM_UNIT_CASE(test_step_append_names),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
