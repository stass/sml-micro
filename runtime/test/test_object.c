/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory through its interface (object.h; design section 6):
 * headers, the creation of an object stopped after every step, the size an
 * element-described object takes from its count, and the resolver's answer
 * for each access of "One resolver" and each word it must refuse.
 *
 * Every case runs over one fixture: admitted code (the golden program with
 * the shape table of shape_section() below), a process block laid out as
 * LAYOUT says, and a constant section of three objects.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "object.h"
#include "smlm_image.h"
#include "unit.h"
#include "units.h"
#include "vectors.h"

/* The shape IDs of the table: the four built-in shapes come first. */
enum {
	PAIR = SMLM_IMAGE_BUILTIN_SHAPES,	/* constructor: scalar, reference */
	CELL,					/* a ref of one scalar */
	CLOSURE,				/* one scalar captured */
	RUN,					/* array: two slots, the second a reference */
	BYTES,					/* array of bytes */
	FROZEN,					/* vector of RUN */
	UNITS,					/* array of elements of no slot */
	HALVES,					/* array of two-byte elements */
	SHAPES_END
};

/* The block: word 0, heap, its map, scratch, its map, then a frame stack. */
#define	HEAP_AT		1
#define	HEAP_WORDS	64
#define	HEAP_MAP_AT	(HEAP_AT + HEAP_WORDS)
#define	SCRATCH_AT	(HEAP_MAP_AT + 2)
#define	SCRATCH_WORDS	32
#define	SCRATCH_MAP_AT	(SCRATCH_AT + SCRATCH_WORDS)
#define	STACK_AT	(SCRATCH_MAP_AT + 1)
#define	BLOCK_WORDS	(STACK_AT + 16)

static const smlm_block_layout_t LAYOUT = {
	.heap_at = HEAP_AT, .heap_words = HEAP_WORDS, .heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT, .scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
};

typedef struct fixture fixture_t;

struct fixture {
	smlm_code_storage_t	 code_storage;
	smlm_objects_storage_t	 storage;
	smlm_refusal_t		 refusal;
	const smlm_code_t	*code;
	smlm_objects_t		*objects;
	uint8_t			*scratch;
	uint8_t			 shapes[80];
	uint8_t			 constants[8 * 4];
	uint32_t		 starts[1];
	uint32_t		 block[BLOCK_WORDS];
};

static void
put_le(uint8_t *at, uint32_t value)
{
	for (int i = 0; i < 4; i++)
		at[i] = (uint8_t)(value >> 8 * i);
}

static uint32_t
field(smlm_image_word_field_t f, uint32_t value)
{
	smlm_image_word_field_info_t info = { .shift = 0 };

	(void)smlm_image_word_field_lookup(f, &info);
	return (value << info.shift);
}

/* A shape entry of the table: its two words. */
static void
put_entry(uint8_t *at, smlm_image_shape_kind_t kind, uint32_t width,
    uint32_t slots, uint32_t link)
{
	put_le(at, field(SMLM_IMAGE_WORD_FIELD_KIND, kind) |
	    field(SMLM_IMAGE_WORD_FIELD_WIDTH, width));
	put_le(at + 4, field(SMLM_IMAGE_WORD_FIELD_SLOTS, slots) |
	    field(SMLM_IMAGE_WORD_FIELD_LINK, link));
}

/*
 * The table: every shape reads bitmap word 0, whose bit 1 is set, so
 * PAIR's second word and the second slot of RUN's element are references.
 * Returns the bytes of the section.
 */
static size_t
shape_section(uint8_t *s)
{
	size_t at;

	put_le(s, SHAPES_END - PAIR);
	at = SMLM_IMAGE_SHAPE_HEAD_SIZE;
	put_entry(s + at, SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR, 0, 2, 1);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_CELL, 0, 1, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_CLOSURE, 0, 1, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 0, 2, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 1, 0, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_VECTOR, 0, 0, RUN);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 0, 0, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 2, 0, 0);
	put_le(s + (at += 8), 1u << 1);
	return (at + 4);
}

static uint32_t
header(uint32_t shape, uint32_t size)
{
	smlm_header_t h;

	(void)smlm_header_make(smlm_shape_id(shape), size, &h);
	return (h.raw);
}

/*
 * The constant section: a PAIR at word 0, a byte string of three bytes at
 * word 3, a CELL at word 6; the map marks each header.
 */
static void
constant_section(fixture_t *f)
{
	const uint32_t words[8] = { header(PAIR, 2), 7, 0,
	    header(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 2), 3, 0x00636261,
	    header(CELL, 1), 0 };

	for (int i = 0; i < 8; i++)
		put_le(f->constants + 4 * i, words[i]);
	f->starts[0] = 1u << 0 | 1u << 3 | 1u << 6;
}

static fixture_t *
fixture(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = smlm_vector_named("isa/golden/golden");
	smlm_sections_t sections;
	smlm_constants_t constants;
	fixture_t *f;

	f = smlm_unit_alloc(sizeof(*f));
	memset(f, 0, sizeof(*f));
	/* Every word of the block, maps included, starts as noise. */
	memset(f->block, 0xA5, sizeof(f->block));
	sections = (smlm_sections_t){
		.table = golden->table, .table_bytes = golden->table_bytes,
		.code = golden->code, .code_bytes = golden->code_bytes,
		.shapes = f->shapes, .shapes_bytes = shape_section(f->shapes),
	};
	f->scratch = smlm_unit_alloc(smlm_admission_scratch_bytes(
	    golden->code_bytes) + 1);
	if (smlm_admit(golden->role, &sections, f->scratch,
	    smlm_admission_scratch_bytes(golden->code_bytes), NULL, 0,
	    &f->code_storage, &f->code, &f->refusal) != SMLM_ADMITTED)
		smlm_unit_fail(unit, __FILE__, __LINE__, "fixture not admitted"), exit(1);
	constant_section(f);
	constants = (smlm_constants_t){ .bytes = f->constants,
	    .starts = f->starts, .words = 8 };
	if (!smlm_objects_init(&f->storage, f->block, BLOCK_WORDS, &LAYOUT,
	    f->code, &constants, &f->objects))
		smlm_unit_fail(unit, __FILE__, __LINE__, "fixture refused"), exit(1);
	return (f);
}

static void
release(fixture_t *f)
{
	free(f->scratch);
	free(f);
}

/* Creates an object in steps; returns the steps it took, 0 if refused. */
static int
create(fixture_t *f, smlm_space_kind_t space, uint32_t shape, int32_t count,
    const uint32_t *source, uint32_t source_words, smlm_object_t *object)
{
	smlm_step_outcome_t step;
	int steps;

	if (smlm_create_begin(f->objects, space, smlm_shape_id(shape), count,
	    source_words) != SMLM_CREATE_STARTED)
		return (0);
	steps = 0;
	do
		step = smlm_create_step(f->objects, source, object);
	while (++steps < 1000 && step == SMLM_CREATE_MORE);
	return (step == SMLM_CREATE_DONE ? steps : 0);
}

static bool
resolves(fixture_t *f, uint32_t word, smlm_access_kind_t kind,
    uint32_t shape, smlm_object_t *object)
{
	smlm_access_t access = { .kind = kind, .shape = smlm_shape_id(shape) };
	smlm_object_t ignored;

	return (smlm_resolve(f->objects, word, &access,
	    object != NULL ? object : &ignored));
}

/* Reads payload word index of the object, resolving its word as the collector. */
static bool
load(fixture_t *f, const smlm_object_t *object, uint32_t index,
    uint32_t *value)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_COLLECTOR };

	return (smlm_object_load(f->objects, smlm_object_word(object), &access, index,
	    value));
}

/* Stores to payload word index of the object, naming its shape. */
static bool
store(fixture_t *f, const smlm_object_t *object, uint32_t index,
    uint32_t value)
{
	return (smlm_object_store(f->objects, smlm_object_word(object), object->shape,
	    index, value));
}

#define	IMAGE(word)	(UINT32_C(1) << 31 | 4 * (word))

/* A header packs and unpacks its two fields, and refuses what they cannot hold. */
static void
test_headers(smlm_unit_t *unit)
{
	smlm_header_t h;

	SMLM_CHECK(unit, smlm_header_make(smlm_shape_id(5), 3, &h));
	SMLM_CHECK(unit, h.raw == (5u << 16 | 3));
	SMLM_CHECK(unit, smlm_header_shape(h).raw == 5 &&
	    smlm_header_size(h) == 3);
	SMLM_CHECK(unit, smlm_header_make(smlm_shape_id(32767), 65535, &h));
	SMLM_CHECK(unit, (h.raw >> 31) == 0 &&
	    smlm_header_shape(h).raw == 32767 && smlm_header_size(h) == 65535);
	SMLM_CHECK(unit, !smlm_header_make(smlm_shape_id(32768), 0, &h));
	SMLM_CHECK(unit, !smlm_header_make(smlm_shape_id(0), 65536, &h));
}

/*
 * A layout is refused when a space or map holds word 0, two of them
 * overlap, one runs past the block, or the block reaches 2^31 bytes.
 */
static void
test_layout_refused(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	smlm_constants_t none = { .words = 0 };
	smlm_block_layout_t l;
	smlm_objects_storage_t s;
	smlm_objects_t *o;

	l = LAYOUT;
	l.heap_at = 0;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &none, &o));
	l = LAYOUT;
	l.scratch_at = HEAP_AT + HEAP_WORDS - 1;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &none, &o));
	l = LAYOUT;
	l.scratch_map_at = HEAP_AT;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &none, &o));
	l = LAYOUT;
	l.scratch_words = UINT32_MAX;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &none, &o));
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, UINT32_C(1) << 29,
	    &LAYOUT, f->code, &none, &o));
	SMLM_CHECK(unit, smlm_objects_init(&s, f->block, BLOCK_WORDS,
	    &LAYOUT, f->code, &none, &o));
	release(f);
}

/*
 * An array of sixteen elements of two slots is 33 words: three steps of
 * SMLM_CREATION_CHUNK (12), 12 and 9.  After each step but the last the
 * frontier has not moved, and no access, the collector's included, reaches
 * the object or any word of it; the last step publishes it whole.  A creation abandoned after a step
 * leaves the frontier where it was, and the next creation takes its place.
 */
static void
test_creation_stopped_after_every_step(smlm_unit_t *unit)
{
	const uint32_t element[2] = { 0x11, 0 };
	fixture_t *f = fixture(unit);
	smlm_object_t object;
	uint32_t at, value;
	int steps;

	at = smlm_frontier(f->objects, SMLM_SPACE_HEAP);
	SMLM_CHECK(unit, at == HEAP_AT);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(RUN), 16, 2) == SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(CELL), 0, 0) == SMLM_CREATE_BUSY);
	for (steps = 1; steps < 3; steps++) {
		SMLM_CHECK(unit, smlm_create_step(f->objects, element,
		    &object) == SMLM_CREATE_MORE);
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
		    at);
		for (uint32_t w = at; w < at + 33; w++)
			SMLM_CHECK(unit, !resolves(f, 4 * w,
			    SMLM_ACCESS_COLLECTOR, 0, NULL));
	}
	SMLM_CHECK(unit, smlm_create_step(f->objects, element, &object) ==
	    SMLM_CREATE_DONE);
	SMLM_CHECK(unit, smlm_create_step(f->objects, element, &object) ==
	    SMLM_CREATE_IDLE);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) == at + 33);
	SMLM_CHECK(unit, object.at == at && object.size == 32 &&
	    object.shape.raw == RUN && smlm_object_word(&object) == 4 * at);
	SMLM_CHECK(unit, resolves(f, 4 * at, SMLM_ACCESS_LOAD, RUN, NULL));
	for (uint32_t i = 0; i < 32; i++)
		SMLM_CHECK(unit, load(f, &object, i,
		    &value) && value == element[i % 2]);
	SMLM_CHECK(unit, !load(f, &object, 32, &value));
	/* Only the header is a start: every interior word is refused. */
	for (uint32_t w = at + 1; w < at + 33; w++)
		SMLM_CHECK(unit, !resolves(f, 4 * w, SMLM_ACCESS_COLLECTOR, 0,
		    NULL));

	at = smlm_frontier(f->objects, SMLM_SPACE_HEAP);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(RUN), 10, 0) == SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_create_step(f->objects, NULL, &object) ==
	    SMLM_CREATE_MORE);
	smlm_create_abandon(f->objects);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) == at);
	SMLM_CHECK(unit, !resolves(f, 4 * at, SMLM_ACCESS_COLLECTOR, 0, NULL));
	steps = create(f, SMLM_SPACE_HEAP, PAIR, 0, NULL, 0, &object);
	SMLM_CHECK(unit, steps == 1 && object.at == at && object.size == 2);
	SMLM_CHECK(unit, load(f, &object, 1, &value) &&
	    value == 0);
	release(f);
}

/*
 * The size of an element-described object follows from its count: a count
 * word and the whole words its packed elements fill, or count times the
 * slots of a run, or the count word alone for elements of no slot.  A
 * negative count, a size above the limit (tested before the room) and a
 * size beyond the room are each refused with their own outcome, and so is
 * what no allocation creates.
 */
static void
test_size_from_count(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	smlm_object_t o;
	uint32_t count, fill = 0x61616161;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH,
	    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 5, &fill, 1, &o) == 1);
	SMLM_CHECK(unit, o.size == 3 && load(f, &o, 0,
	    &count) && count == 5);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH,
	    SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING, 33, NULL, 0, &o) == 1 &&
	    o.size == 3);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH, BYTES, 4, NULL, 0,
	    &o) == 1 && o.size == 2);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH, UNITS, 1000000, NULL, 0,
	    &o) == 1 && o.size == 1 && load(f, &o, 0,
	    &count) && count == 1000000);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH, BYTES, 0, NULL, 0,
	    &o) == 1 && o.size == 1);

	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), -1, 0) == SMLM_CREATE_NEGATIVE);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), SMLM_IMAGE_ELEMENT_PAYLOAD_BYTES + 1, 0) ==
	    SMLM_CREATE_TOO_LARGE);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(RUN), INT32_MAX, 0) == SMLM_CREATE_TOO_LARGE);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), SMLM_IMAGE_ELEMENT_PAYLOAD_BYTES, 0) ==
	    SMLM_CREATE_NO_ROOM);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), (HEAP_WORDS - 2) * 4 + 1, 0) ==
	    SMLM_CREATE_NO_ROOM);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BYTES,
	    (HEAP_WORDS - 2) * 4, NULL, 0, &o) == 6 && o.size == HEAP_WORDS - 1);

	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_LOAN_DESCRIPTOR), 0, 0) ==
	    SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(SHAPES_END), 0, 0) == SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_IMAGE,
	    smlm_shape_id(CELL), 0, 0) == SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(PAIR), 0, 1) == SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(BYTES), 1, 2) == SMLM_CREATE_REFUSED);
	release(f);
}

/*
 * A packed creation writes its fill into its elements only: over storage
 * of ones, with a fill of ones, the bytes of the last word beyond the last
 * element, and the bits of a bit string's last byte beyond its length, are
 * zero (design section 6, "Padding is zero from creation on").  Bytes lie
 * in a word from its low end and bits in a byte from bit 7 down (design
 * section 7), so a 33-bit string keeps bit 7 of its fifth byte.  A count
 * that fills whole words keeps its last word whole.
 */
static void
test_packed_tail_zero(smlm_unit_t *unit)
{
	const struct {
		uint32_t shape;
		int32_t count;
		uint32_t last;
	} cases[] = {
		{ SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 3, 0x00FFFFFF },
		{ SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 5, 0x000000FF },
		{ SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING, 33, 0x00000080 },
		{ SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING, 43, 0x0000E0FF },
		{ HALVES, 3, 0x0000FFFF },
		{ BYTES, 8, UINT32_MAX },
	};
	fixture_t *f = fixture(unit);
	smlm_object_t o;
	uint32_t fill = UINT32_MAX, value;

	memset(f->block + SCRATCH_AT, 0xFF, SCRATCH_WORDS * 4);
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH, cases[i].shape,
		    cases[i].count, &fill, 1, &o) == 1);
		for (uint32_t w = 1; w + 1 < o.size; w++)
			SMLM_CHECK(unit, load(f, &o, w, &value) &&
			    value == UINT32_MAX);
		SMLM_CHECK(unit, load(f, &o, o.size - 1, &value) &&
		    value == cases[i].last);
	}
	release(f);
}

/*
 * The words the resolver refuses for every access: null, an offset that is
 * not a multiple of four, word 0's neighbor in no space, a start map, the
 * frame stack, an interior offset, the frontier of the heap and of the
 * scratch and every word beyond them, an image word past the section or
 * inside an object, and an image object as the target of a store.
 */
static void
test_resolver_refusals(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	smlm_object_t pair, cell;
	uint32_t heap_end, scratch_end;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, NULL, 0, &pair));
	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH, CELL, 0, NULL, 0,
	    &cell));
	heap_end = smlm_frontier(f->objects, SMLM_SPACE_HEAP);
	scratch_end = smlm_frontier(f->objects, SMLM_SPACE_SCRATCH);
	SMLM_CHECK(unit, resolves(f, 4 * pair.at, SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, 0, SMLM_ACCESS_COLLECTOR, 0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * pair.at + 2, SMLM_ACCESS_COLLECTOR,
	    0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * HEAP_MAP_AT, SMLM_ACCESS_COLLECTOR,
	    0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * SCRATCH_MAP_AT,
	    SMLM_ACCESS_COLLECTOR, 0, NULL));
	for (uint32_t w = STACK_AT; w < BLOCK_WORDS; w++) {
		/* A frame slot holding what looks like a header. */
		f->block[w] = header(PAIR, 2);
		SMLM_CHECK(unit, !resolves(f, 4 * w, SMLM_ACCESS_COLLECTOR, 0,
		    NULL));
	}
	SMLM_CHECK(unit, !resolves(f, 4 * (pair.at + 1),
	    SMLM_ACCESS_COLLECTOR, 0, NULL));
	for (uint32_t w = heap_end; w < HEAP_AT + HEAP_WORDS; w++)
		SMLM_CHECK(unit, !resolves(f, 4 * w, SMLM_ACCESS_COLLECTOR, 0,
		    NULL));
	for (uint32_t w = scratch_end; w < SCRATCH_AT + SCRATCH_WORDS; w++)
		SMLM_CHECK(unit, !resolves(f, 4 * w, SMLM_ACCESS_COLLECTOR, 0,
		    NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(8), SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(1), SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(0) | 2, SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, UINT32_MAX & ~3u, SMLM_ACCESS_COLLECTOR,
	    0, NULL));

	/* A CELL in the image loads, but is no store target. */
	SMLM_CHECK(unit, resolves(f, IMAGE(6), SMLM_ACCESS_LOAD, CELL, NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(6), SMLM_ACCESS_STORE, CELL,
	    NULL));
	SMLM_CHECK(unit, resolves(f, 4 * cell.at, SMLM_ACCESS_STORE, CELL,
	    NULL));
	release(f);
}

/*
 * Each access of "One resolver" gives an object only under the shapes it
 * accepts: a load exactly the named table shape, a tag a constructor, a
 * store a writable named shape, a call a closure, the freeze the array its
 * vector names, a kernel an array or vector of exactly its description, the
 * owner lookup a byte or bit string, the collector anything.
 */
static void
test_resolver_accesses(smlm_unit_t *unit)
{
	const uint32_t run_refs = 1u << 1, no_refs = 0;
	fixture_t *f = fixture(unit);
	smlm_access_t kernel;
	smlm_object_t bytes, closure, o, pair, run;
	smlm_shape_t shape;
	uint32_t value;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, NULL, 0, &pair));
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, CLOSURE, 0, NULL, 0,
	    &closure));
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, NULL, 0, &run));
	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH,
	    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 3, NULL, 0, &bytes));

	SMLM_CHECK(unit, resolves(f, 4 * pair.at, SMLM_ACCESS_LOAD, PAIR, &o) &&
	    o.at == pair.at && o.size == 2);
	SMLM_CHECK(unit, !resolves(f, 4 * pair.at, SMLM_ACCESS_LOAD, CELL,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * bytes.at, SMLM_ACCESS_LOAD,
	    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, NULL));
	SMLM_CHECK(unit, resolves(f, IMAGE(0), SMLM_ACCESS_LOAD, PAIR, &o) &&
	    load(f, &o, 0, &value) && value == 7);

	SMLM_CHECK(unit, resolves(f, 4 * pair.at, SMLM_ACCESS_TAG, 0, &o) &&
	    smlm_code_shape(f->code, o.shape, &shape) && shape.link == 1);
	SMLM_CHECK(unit, resolves(f, IMAGE(0), SMLM_ACCESS_TAG, 0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * run.at, SMLM_ACCESS_TAG, 0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * bytes.at, SMLM_ACCESS_TAG, 0, NULL));

	SMLM_CHECK(unit, !resolves(f, 4 * pair.at, SMLM_ACCESS_STORE, PAIR,
	    NULL));
	SMLM_CHECK(unit, resolves(f, 4 * run.at, SMLM_ACCESS_STORE, RUN, NULL));

	SMLM_CHECK(unit, resolves(f, 4 * closure.at, SMLM_ACCESS_CALL, 0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * pair.at, SMLM_ACCESS_CALL, 0, NULL));

	kernel = (smlm_access_t){ .kind = SMLM_ACCESS_KERNEL, .slots = 2,
	    .references = &run_refs, .writes = true };
	SMLM_CHECK(unit, smlm_resolve(f->objects, 4 * run.at, &kernel, &o));
	kernel.references = &no_refs;
	SMLM_CHECK(unit, !smlm_resolve(f->objects, 4 * run.at, &kernel, &o));
	kernel = (smlm_access_t){ .kind = SMLM_ACCESS_KERNEL, .width = 1,
	    .references = &no_refs };
	SMLM_CHECK(unit, !smlm_resolve(f->objects, 4 * bytes.at, &kernel, &o));

	SMLM_CHECK(unit, resolves(f, 4 * bytes.at, SMLM_ACCESS_OWNER, 0, NULL));
	SMLM_CHECK(unit, resolves(f, IMAGE(3), SMLM_ACCESS_OWNER, 0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * pair.at, SMLM_ACCESS_OWNER, 0, NULL));
	SMLM_CHECK(unit, resolves(f, IMAGE(3), SMLM_ACCESS_COLLECTOR, 0, NULL));

	/* The freeze: the array becomes its vector, once, in place. */
	SMLM_CHECK(unit, !smlm_freeze(f->objects, 4 * run.at,
	    smlm_shape_id(RUN)));
	SMLM_CHECK(unit, !smlm_freeze(f->objects, 4 * pair.at,
	    smlm_shape_id(FROZEN)));
	SMLM_CHECK(unit, smlm_freeze(f->objects, 4 * run.at,
	    smlm_shape_id(FROZEN)));
	SMLM_CHECK(unit, !smlm_freeze(f->objects, 4 * run.at,
	    smlm_shape_id(FROZEN)));
	SMLM_CHECK(unit, resolves(f, 4 * run.at, SMLM_ACCESS_LOAD, FROZEN, &o) &&
	    o.size == 4);
	SMLM_CHECK(unit, !resolves(f, 4 * run.at, SMLM_ACCESS_LOAD, RUN, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * run.at, SMLM_ACCESS_STORE, RUN,
	    NULL));
	SMLM_CHECK(unit, !store(f, &o, 1, 9));
	kernel = (smlm_access_t){ .kind = SMLM_ACCESS_KERNEL, .slots = 2,
	    .references = &run_refs };
	SMLM_CHECK(unit, smlm_resolve(f->objects, 4 * run.at, &kernel, &o));
	kernel.writes = true;
	SMLM_CHECK(unit, !smlm_resolve(f->objects, 4 * run.at, &kernel, &o));
	release(f);
}

/*
 * The store writes only a payload word of a mutable shape inside its
 * object, never a count word and never the image.
 */
static void
test_store(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	smlm_object_t bytes, image;
	uint32_t value;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BYTES, 4, NULL, 0, &bytes));
	SMLM_CHECK(unit, !store(f, &bytes, 0, 99));
	SMLM_CHECK(unit, store(f, &bytes, 1, 0x64636261));
	SMLM_CHECK(unit, !store(f, &bytes, 2, 0));
	SMLM_CHECK(unit, load(f, &bytes, 0, &value) &&
	    value == 4);
	SMLM_CHECK(unit, resolves(f, IMAGE(6), SMLM_ACCESS_LOAD, CELL, &image));
	SMLM_CHECK(unit, !store(f, &image, 0, 1));
	release(f);
}

/*
 * A store resolves its word itself, so what an earlier resolve reported is
 * no licence to write: once its array is frozen the object takes no store,
 * under either shape, and a word that names no header (an interior word,
 * a frame slot) writes nothing, however large an object its holder claims.
 */
static void
test_held_object_refused(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	smlm_object_t run;
	uint32_t frame, payload;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, NULL, 0, &run));
	SMLM_CHECK(unit, smlm_freeze(f->objects, 4 * run.at,
	    smlm_shape_id(FROZEN)));
	payload = f->block[run.at + 2];
	SMLM_CHECK(unit, !smlm_object_store(f->objects, 4 * run.at, run.shape, 1, 9));
	SMLM_CHECK(unit, !smlm_object_store(f->objects, 4 * run.at,
	    smlm_shape_id(FROZEN), 1, 9));
	SMLM_CHECK(unit, f->block[run.at + 2] == payload);
	frame = f->block[STACK_AT];
	SMLM_CHECK(unit, !smlm_object_store(f->objects, 4 * (run.at + 1), run.shape,
	    STACK_AT - run.at - 2, 0xdead));
	SMLM_CHECK(unit, f->block[STACK_AT] == frame);
	f->block[STACK_AT] = header(RUN, 1000);
	frame = f->block[STACK_AT + 1];
	SMLM_CHECK(unit, !smlm_object_store(f->objects, 4 * STACK_AT, run.shape, 0,
	    0xdead));
	SMLM_CHECK(unit, f->block[STACK_AT + 1] == frame);
	release(f);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_held_object_refused),
	SMLM_UNIT_CASE(test_headers),
	SMLM_UNIT_CASE(test_layout_refused),
	SMLM_UNIT_CASE(test_creation_stopped_after_every_step),
	SMLM_UNIT_CASE(test_size_from_count),
	SMLM_UNIT_CASE(test_packed_tail_zero),
	SMLM_UNIT_CASE(test_resolver_refusals),
	SMLM_UNIT_CASE(test_resolver_accesses),
	SMLM_UNIT_CASE(test_store),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
