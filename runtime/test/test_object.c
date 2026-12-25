/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory through its interface (object.h):
 * headers, the creation of an object stopped after every step, the size an
 * element-described object takes from its count, and the resolver's answer
 * for each kind of access and each word it must refuse.
 *
 * Every case runs over one fixture: admitted code (the golden program with
 * the shape table of shape_section() below), a process block laid out as
 * LAYOUT says, and a constant section of four objects.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "interp.h"
#include "least_quotas.h"
#include "instr.h"
#include "load.h"
#include "object.h"
#include "object_block.h"
#include "shadow.h"
#include "smlm_budget.h"
#include "smlm_image.h"
#include "smlm_sched.h"
#ifdef SMLM_EVERY_DISPATCH
#include "strategies.h"
#include "support.h"
#endif
#include "unit.h"
#include "units.h"
#include "unstopped.h"
#include "vectors.h"

/*
 * A call of the process under the strategy being run (strategies.h), or, in a
 * build of one strategy, under that.
 */
static smlm_call_t
interpret(smlm_process_t *process, smlm_fuel_t fuel)
{
#ifdef SMLM_EVERY_DISPATCH
	smlm_watch_t watch = { .strategy = smlm_strategy() };
	smlm_call_work_t work;

	return (smlm_watched_interpret(&watch, process, fuel, &work, NULL));
#else
	return (smlm_interpret(process, fuel, &smlm_unstopped));
#endif
}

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
	BIG,					/* a cell of BIG_WORDS words, word 1 a reference */
	FIVE,					/* array: five slots, the second a reference */
	SPAN,					/* a cell of SPAN_WORDS words, word 1 a reference */
	SPAN_PAST,				/* a cell of SPAN_WORDS + 1 words, likewise */
	EMPTY,					/* a closure of no captures */
	WORDS,					/* array of one scalar slot */
	TEXT,					/* vector of BYTES */
	UNITS_16,				/* vector of HALVES */
	REFS,					/* array of one reference */
	SHAPES_END
};

/* The block: word 0, heap, its map, scratch, its map, then a frame stack. */
#define	HEAP_AT		1
#define	HEAP_WORDS	64
#define	HEAP_MAP_AT	(HEAP_AT + HEAP_WORDS)
#define	BIG_WORDS	30
/* Word 0, word 1 a reference, then a payload stretch without one. */
#define	SPAN_WORDS	(SMLM_SCHED_PAYLOAD_STRETCH + 2)
#define	STEP_SLOTS	32
#define	SCRATCH_AT	(HEAP_MAP_AT + 2)
#define	SCRATCH_WORDS	32
#define	SCRATCH_MAP_AT	(SCRATCH_AT + SCRATCH_WORDS)
#define	STACK_AT	(SCRATCH_MAP_AT + 1)
#define	MARK_AT		(STACK_AT + 16)
#define	BLOCKS_AT	(MARK_AT + 2)
#define	MARK_STACK_AT	(BLOCKS_AT + 2)
#define	MARK_ENTRIES	2
#define	BLOCK_WORDS	(MARK_STACK_AT + 2 * MARK_ENTRIES)
/* A mark stack that holds a message, for test_packing_room() alone. */
#define	DEEP_ENTRIES	(SMLM_IMAGE_GREATEST_MESSAGE_LIMIT / 8)
#define	DEEP_WORDS	(MARK_STACK_AT + 2 * DEEP_ENTRIES)
#define	CONSTANT_WORDS	14

/*
 * The owner of a creation that a test begins through the allocation
 * interface: a PC no step of these tests' code starts at.
 */
#define	TEST_OWNER	((smlm_owner_t){ .kind = SMLM_PENDING_CREATION, \
			    .pc = UINT32_MAX })

/* The owner of a collection that a test begins and steps directly. */
#define	TEST_COLLECTOR	((smlm_owner_t){ \
			    .kind = SMLM_PENDING_COLLECTION, .pc = UINT32_MAX })

static const smlm_block_layout_t LAYOUT = {
	.heap_at = HEAP_AT, .heap_words = HEAP_WORDS, .heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT, .scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
	.mark_at = MARK_AT, .blocks_at = BLOCKS_AT,
	.mark_stack_at = MARK_STACK_AT, .mark_stack_entries = MARK_ENTRIES,
};

/* Whether the next fixture has the deep mark stack. */
static bool deep;

typedef struct fixture fixture_t;

struct fixture {
	smlm_code_storage_t	 code_storage;
	smlm_objects_storage_t	 storage;
	/* The region state the object memory is bound to until a start. */
	smlm_regions_storage_t	 regions;
	smlm_regions_t		*region_state;	/* in regions */
	smlm_refusal_t		 refusal;
	const smlm_code_t	*code;
	smlm_objects_t		*objects;
	uint8_t			*scratch;
	/* Its head, an entry for each shape and the three bitmap words. */
	uint8_t			 shapes[SMLM_IMAGE_SHAPE_HEAD_SIZE +
	    8 * (SHAPES_END - PAIR) + 3 * 4];
	/* At a word's address: a near space of the object memory. */
	_Alignas(uint32_t) uint8_t constants[CONSTANT_WORDS * 4];
	/* The section again from byte 1 on, which is no word's address. */
	_Alignas(uint32_t) uint8_t odd_constants[CONSTANT_WORDS * 4 + 1];
	/*
	 * The storage of the process run_steps starts, whose copy of the code
	 * the object memory reads from then on, so it lives as the fixture.
	 */
	smlm_process_storage_t	 process;
	uint32_t		 starts[1];
	uint32_t		 block[DEEP_WORDS];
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
 * PAIR's second word and the second slot of RUN's element are references;
 * SPAN and SPAN_PAST also read word 1, which is clear, and REFS reads word 2,
 * whose bit 0 is set.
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
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_CELL, 0, BIG_WORDS, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 0, 5, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_CELL, 0, SPAN_WORDS, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_CELL, 0, SPAN_WORDS + 1,
	    0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_CLOSURE, 0, 0, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 0, 1, 0);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_VECTOR, 0, 0, BYTES);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_VECTOR, 0, 0, HALVES);
	put_entry(s + (at += 8), SMLM_IMAGE_SHAPE_KIND_ARRAY, 0, 1, 0);
	put_le(s + at, field(SMLM_IMAGE_WORD_FIELD_KIND,
	    SMLM_IMAGE_SHAPE_KIND_ARRAY) |
	    field(SMLM_IMAGE_WORD_FIELD_BITMAP_INDEX, 2));
	put_le(s + (at += 8), 1u << 1);
	put_le(s + (at += 4), 0);
	put_le(s + (at += 4), 1u << 0);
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
 * The constant section, admitted with the code: a PAIR at word 0, a byte
 * string of three bytes at word 3, a FROZEN vector of one element at word
 * 6, a CLOSURE capturing 5 at word 9, a TEXT vector of three bytes at word
 * 11.  Admission derives the start map.
 */
static void
constant_section(fixture_t *f)
{
	const uint32_t words[CONSTANT_WORDS] = { header(PAIR, 2), 7, 0,
	    header(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 2), 3, 0x00636261,
	    header(FROZEN, 2), 5, 0, header(CLOSURE, 1), 5,
	    header(TEXT, 2), 3, 0x00C2B1A0 };

	for (int i = 0; i < CONSTANT_WORDS; i++) {
		put_le(f->constants + 4 * i, words[i]);
		put_le(f->odd_constants + 1 + 4 * i, words[i]);
	}
}

/* Whether the next fixture's code has its constants at an odd address. */
static bool constants_odd;

/*
 * The object memory of code of the role whose function table and code
 * section are given, admitted with the shape table above.
 */
static fixture_t *
fixture_mapped(smlm_unit_t *unit, smlm_isa_role_t role, const uint8_t *table,
    size_t table_bytes, const uint8_t *code, size_t code_bytes,
    const uint8_t *maps, size_t maps_bytes);

static fixture_t *
fixture_of(smlm_unit_t *unit, smlm_isa_role_t role, const uint8_t *table,
    size_t table_bytes, const uint8_t *code, size_t code_bytes)
{
	return (fixture_mapped(unit, role, table, table_bytes, code,
	    code_bytes, NULL, 0));
}

/* As fixture_of(), with the root-map table maps. */
static fixture_t *
fixture_mapped(smlm_unit_t *unit, smlm_isa_role_t role, const uint8_t *table,
    size_t table_bytes, const uint8_t *code, size_t code_bytes,
    const uint8_t *maps, size_t maps_bytes)
{
	smlm_block_layout_t layout = LAYOUT;
	uint32_t words = BLOCK_WORDS;
	smlm_sections_t sections;
	fixture_t *f;

	f = smlm_unit_alloc(sizeof(*f));
	memset(f, 0, sizeof(*f));
	/* Every word of the block, maps included, starts as noise. */
	memset(f->block, 0xA5, sizeof(f->block));
	constant_section(f);
	sections = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = table, .table_bytes = table_bytes,
		.code = code, .code_bytes = code_bytes,
		.shapes = f->shapes, .shapes_bytes = shape_section(f->shapes),
		.constants = constants_odd ? f->odd_constants + 1 : f->constants,
		.constants_bytes = sizeof(f->constants),
		.starts = f->starts, .start_words = 1,
		.root_maps = maps, .root_maps_bytes = maps_bytes,
	};
	f->scratch = smlm_unit_alloc(smlm_admission_scratch_bytes(
	    &sections) + 1);
	if (smlm_admit(role, &sections, f->scratch,
	    smlm_admission_scratch_bytes(&sections),
	    &f->code_storage, &f->code, &f->refusal) != SMLM_ADMITTED)
		smlm_unit_fail(unit, __FILE__, __LINE__, "fixture not admitted"), exit(1);
	if (deep) {
		layout.mark_stack_entries = DEEP_ENTRIES;
		words = DEEP_WORDS;
	}
	if (!smlm_objects_init(&f->storage, f->block, words, &layout, f->code,
	    &f->objects))
		smlm_unit_fail(unit, __FILE__, __LINE__, "fixture refused"), exit(1);
	/* The whole scratch, as the binding lowers the ceiling to it. */
	f->region_state = smlm_regions_init(&f->regions, UINT32_MAX);
	smlm_objects_bind(f->objects, f->code, f->region_state);
	return (f);
}

/* The object memory of the golden program. */
static fixture_t *
fixture(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = smlm_vector_named("isa/golden/golden");

	return (fixture_of(unit, golden->role, golden->table,
	    golden->table_bytes, golden->code, golden->code_bytes));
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

	if (smlm_create_begin(f->objects, TEST_OWNER, space, smlm_shape_id(shape), count,
	    source_words) != SMLM_CREATE_STARTED)
		return (0);
	steps = 0;
	do
		step = smlm_create_step(f->objects, TEST_OWNER, source, object);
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
 * overlap, one runs past the block, or the block reaches 2^31 bytes; an
 * empty heap at word 0 holds none, and null resolves to nothing there.
 */
static void
test_layout_refused(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	smlm_block_layout_t l;
	smlm_objects_storage_t s;
	smlm_objects_t *o;

	l = LAYOUT;
	l.heap_at = 0;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &o));
	l = LAYOUT;
	l.scratch_at = HEAP_AT + HEAP_WORDS - 1;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &o));
	l = LAYOUT;
	l.scratch_map_at = HEAP_AT;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &o));
	l = LAYOUT;
	l.scratch_words = UINT32_MAX;
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &o));
	SMLM_CHECK(unit, !smlm_objects_init(&s, f->block, UINT32_C(1) << 29,
	    &LAYOUT, f->code, &o));
	SMLM_CHECK(unit, smlm_objects_init(&s, f->block, BLOCK_WORDS,
	    &LAYOUT, f->code, &o));

	/*
	 * An empty heap may sit at word 0, its frontier there too: null, with
	 * a header's bits at word 0, still names no object.
	 */
	l = LAYOUT;
	l.heap_at = 0;
	l.heap_words = 0;
	l.heap_map_at = 0;
	SMLM_CHECK(unit, smlm_objects_init(&s, f->block, BLOCK_WORDS, &l,
	    f->code, &o));
	/* An odd size sets bit 0, the start bit a heap at word 0 would read. */
	f->block[0] = header(PAIR, 1);
	SMLM_CHECK(unit, !smlm_resolve(o, 0, &(smlm_access_t){
	    .kind = SMLM_ACCESS_COLLECTOR }, &(smlm_object_t){ 0 }));
	release(f);
}

/*
 * An array of sixteen elements of two slots is 33 words: three steps of
 * SMLM_ISA_CREATION_CHUNK (12), 12 and 9.  After each step but the last the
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
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(RUN), 16, 2) == SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(CELL), 0, 0) == SMLM_CREATE_BUSY);
	for (steps = 1; steps < 3; steps++) {
		SMLM_CHECK(unit, smlm_create_step(f->objects, TEST_OWNER, element,
		    &object) == SMLM_CREATE_MORE);
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
		    at);
		for (uint32_t w = at; w < at + 33; w++)
			SMLM_CHECK(unit, !resolves(f, 4 * w,
			    SMLM_ACCESS_COLLECTOR, 0, NULL));
	}
	SMLM_CHECK(unit, smlm_create_step(f->objects, TEST_OWNER, element, &object) ==
	    SMLM_CREATE_DONE);
	SMLM_CHECK(unit, smlm_create_step(f->objects, TEST_OWNER, element, &object) ==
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
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(RUN), 10, 0) == SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_create_step(f->objects, TEST_OWNER, NULL, &object) ==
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

	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), -1, 0) == SMLM_CREATE_BAD_COUNT);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), SMLM_IMAGE_ELEMENT_PAYLOAD_BYTES + 1, 0) ==
	    SMLM_CREATE_TOO_LARGE);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(RUN), INT32_MAX, 0) == SMLM_CREATE_TOO_LARGE);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), SMLM_IMAGE_ELEMENT_PAYLOAD_BYTES, 0) ==
	    SMLM_CREATE_NO_ROOM);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_HEAP,
	    smlm_shape_id(BYTES), (HEAP_WORDS - 2) * 4 + 1, 0) ==
	    SMLM_CREATE_NO_ROOM);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BYTES,
	    (HEAP_WORDS - 2) * 4, NULL, 0, &o) == 6 && o.size == HEAP_WORDS - 1);

	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_LOAN_DESCRIPTOR), 0, 0) ==
	    SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(SHAPES_END), 0, 0) == SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_IMAGE,
	    smlm_shape_id(CELL), 0, 0) == SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(PAIR), 0, 1) == SMLM_CREATE_REFUSED);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER, SMLM_SPACE_SCRATCH,
	    smlm_shape_id(BYTES), 1, 2) == SMLM_CREATE_REFUSED);
	release(f);
}

/*
 * A packed creation writes its fill into its elements only: over storage
 * of ones, with a fill of ones, the bytes of the last word beyond the last
 * element, and the bits of a bit string's last byte beyond its length, are
 * zero.  Bytes lie
 * in a word from its low end and bits in a byte from bit 7 down, so a 33-bit
 * string keeps bit 7 of its fifth byte.  A count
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
	SMLM_CHECK(unit, !resolves(f, IMAGE(CONSTANT_WORDS), SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(1), SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(0) | 2, SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, UINT32_MAX & ~3u, SMLM_ACCESS_COLLECTOR,
	    0, NULL));

	/* A vector in the image loads, but is no store or freeze target. */
	SMLM_CHECK(unit, resolves(f, IMAGE(6), SMLM_ACCESS_LOAD, FROZEN, NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(6), SMLM_ACCESS_STORE, FROZEN,
	    NULL));
	SMLM_CHECK(unit, !resolves(f, IMAGE(6), SMLM_ACCESS_FREEZE, FROZEN,
	    NULL));
	SMLM_CHECK(unit, resolves(f, 4 * cell.at, SMLM_ACCESS_STORE, CELL,
	    NULL));
	release(f);
}

/*
 * Each access of "One resolver" gives an object only under the shapes it
 * accepts: a load or a store exactly the named shape (admission proves the
 * shape an instruction names of the table, and writable for a store, so
 * a builtin or immutable shape named here is no case: the verifier's
 * samples fields_load_loan_descriptor and fields_store_constructor), a tag
 * a constructor, a call a closure, the freeze the array its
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
	SMLM_CHECK(unit, resolves(f, IMAGE(0), SMLM_ACCESS_LOAD, PAIR, &o) &&
	    load(f, &o, 0, &value) && value == 7);

	SMLM_CHECK(unit, resolves(f, 4 * pair.at, SMLM_ACCESS_TAG, 0, &o) &&
	    smlm_code_shape(f->code, o.shape, &shape) && shape.link == 1);
	SMLM_CHECK(unit, resolves(f, IMAGE(0), SMLM_ACCESS_TAG, 0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * run.at, SMLM_ACCESS_TAG, 0, NULL));
	SMLM_CHECK(unit, !resolves(f, 4 * bytes.at, SMLM_ACCESS_TAG, 0, NULL));

	SMLM_CHECK(unit, !resolves(f, 4 * pair.at, SMLM_ACCESS_STORE, CELL,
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
	kernel = (smlm_access_t){ .kind = SMLM_ACCESS_KERNEL, .slots = 2,
	    .references = &run_refs };
	SMLM_CHECK(unit, smlm_resolve(f->objects, 4 * run.at, &kernel, &o));
	kernel.writes = true;
	SMLM_CHECK(unit, !smlm_resolve(f->objects, 4 * run.at, &kernel, &o));
	release(f);
}

/*
 * The store writes only a payload word of a cell inside its object, never
 * the image.  A field store row accepts only a cell (spec/isa's
 * field_of_unsized_kind and store_accepts_unwritable), so no field store
 * reaches a count word: admission refuses an element shape on a field row
 * (the verifier's sample fields_load_array).
 */
static void
test_store(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	smlm_object_t cell, image, scratch;
	uint32_t value;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, CELL, 0, NULL, 0, &cell));
	SMLM_CHECK(unit, store(f, &cell, 0, 0x64636261));
	SMLM_CHECK(unit, !store(f, &cell, 1, 0));
	SMLM_CHECK(unit, load(f, &cell, 0, &value) &&
	    value == 0x64636261);
	/* A scratch word leaves the inline near leg for the one out of line. */
	SMLM_CHECK(unit, create(f, SMLM_SPACE_SCRATCH, CELL, 0, NULL, 0,
	    &scratch));
	SMLM_CHECK(unit, store(f, &scratch, 0, 0x41424344));
	SMLM_CHECK(unit, !store(f, &scratch, 1, 0));
	SMLM_CHECK(unit, load(f, &scratch, 0, &value) && value == 0x41424344 &&
	    !load(f, &scratch, 1, &value));
	SMLM_CHECK(unit, resolves(f, IMAGE(0), SMLM_ACCESS_LOAD, PAIR, &image));
	SMLM_CHECK(unit, !store(f, &image, 0, 1));
	release(f);
}

/*
 * A store resolves its word itself, so what an earlier resolve reported is
 * no license to write: once its array is frozen the object takes no store
 * under the array's shape (admission refuses a store naming the vector's),
 * and a word that names no header (an interior word,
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

/*
 * The steps of the object family,
 * run by the interpreter on hand-assembled code over objects that the
 * tests create through the allocation interface.  The code names the
 * shapes of the table above; it loads each reference with LI, so it
 * states the reference word of each object, which the heap's frontier
 * makes known: the first object's header is at word HEAP_AT, and each
 * test checks that the objects it creates lie where its code says.
 */

/* The reference word of the first object of the heap. */
#define	FIRST_REF	(4 * HEAP_AT)

/* The instruction of the row op of the element rows. */
static void
emit_element(smlm_asm_t *p, smlm_isa_opcode_t op, uint32_t a, uint32_t b,
    uint32_t shape, uint32_t slot)
{
	if (op == SMLM_ISA_OPCODE_LDE)
		smlm_op_lde(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_STE)
		smlm_op_ste(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_LDEW)
		smlm_op_ldew(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_STEW)
		smlm_op_stew(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_LDED)
		smlm_op_lded(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_STED)
		smlm_op_sted(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_LDEB)
		smlm_op_ldeb(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_STEB)
		smlm_op_steb(p, a, b, shape, slot);
	else if (op == SMLM_ISA_OPCODE_LDEH)
		smlm_op_ldeh(p, a, b, shape, slot, 0);
	else if (op == SMLM_ISA_OPCODE_STEH)
		smlm_op_steh(p, a, b, shape, slot, 0);
	else
		abort();
}

/*
 * Makes the object memory of the program, which ends with HALT r0, of one
 * function whose frame is STEP_SLOTS slots.
 */
static fixture_t *
step_fixture(smlm_unit_t *unit, smlm_asm_t *p)
{
	/* The code borrows it for as long as it lives, the same for each. */
	static uint8_t table[4];
	smlm_image_word_info_t function = { .bytes = 0 };

	smlm_op_halt(p, 0);
	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &function);
	if (function.bytes != sizeof(table))
		smlm_unit_fail(unit, __FILE__, __LINE__, "function word"), exit(1);
	put_le(table, field(SMLM_IMAGE_WORD_FIELD_ENTRY, 0) |
	    field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, STEP_SLOTS - 1));
	return (fixture_of(unit, SMLM_ISA_ROLE_TEST, table, sizeof(table),
	    p->bytes, smlm_asm_finish(p)));
}

/*
 * Runs function entry of the fixture's code with the object memory objects
 * (NULL for none) on stack, until it ends.  Its scratch is the object
 * memory's, all of it, and none without one.
 */
static smlm_call_t
run_function(smlm_unit_t *unit, fixture_t *f, smlm_objects_t *objects,
    uint32_t stack[STEP_SLOTS], uint32_t entry)
{
	smlm_process_t *process;
	smlm_start_t request = {
		.code = f->code, .objects = objects, .stack = stack,
		.entry = smlm_function_id(entry),
		.stack_words = smlm_words(STEP_SLOTS),
		.scratch_bytes = UINT32_MAX,
	};

	if (!smlm_process_start(&request, &f->process, &process).started)
		smlm_unit_fail(unit, __FILE__, __LINE__, "not started"), exit(1);
	return (interpret(process, smlm_fuel(1000)));
}

/* Runs function 0, as run_function does. */
static smlm_call_t
run_steps(smlm_unit_t *unit, fixture_t *f, smlm_objects_t *objects,
    uint32_t stack[STEP_SLOTS])
{
	return (run_function(unit, f, objects, stack, 0));
}

static bool
faulted_bounds(smlm_call_t call)
{
	return (call.result == SMLM_ISA_RESULT_FAULTED &&
	    call.fault == SMLM_ISA_FAULT_BOUNDS);
}

/* The field step op of slot 1's object under shape: slot A from word index. */
static void
emit_field(smlm_asm_t *p, smlm_isa_opcode_t op, uint8_t a, uint32_t shape,
    uint32_t index)
{
	if (op == SMLM_ISA_OPCODE_LDF)
		smlm_op_ldf(p, a, 1, shape, index);
	else if (op == SMLM_ISA_OPCODE_LDF2)
		smlm_op_ldf2(p, a, 1, shape, index);
	else if (op == SMLM_ISA_OPCODE_LDF3)
		smlm_op_ldf3(p, a, 1, shape, index);
	else if (op == SMLM_ISA_OPCODE_STF)
		smlm_op_stf(p, a, 1, shape, index);
	else if (op == SMLM_ISA_OPCODE_STF2)
		smlm_op_stf2(p, a, 1, shape, index);
	else if (op == SMLM_ISA_OPCODE_ADDOF)
		smlm_op_addof(p, a, 1, shape, index, 1);
	else
		smlm_op_stf3(p, a, 1, shape, index);
}

#ifdef SMLM_EVERY_DISPATCH
/*
 * Every refusal of the resolver, its near leg inline in the steps and its
 * leg out of line, faults a field load or store with Bounds under every
 * dispatch strategy and writes no slot and no object: null, an unaligned
 * word, an interior word, a word past the heap's frontier, a pair under
 * the cell shape; null and the word past the frontier go to the cold leg of
 * the step.  A load of the pair under its shape and a store to a cell under
 * its shape pass.  The legs for the image are
 * test_step_constants', test_step_odd_constants' and test_step_constant_writes_fault's.
 */
static void
test_step_field_faults_every_dispatch(smlm_unit_t *unit)
{
	static const struct {
		smlm_isa_opcode_t	op;
		uint32_t		word;
		uint32_t		shape;
		bool			faults;
		uint32_t		value;
	} cases[] = {
		{ SMLM_ISA_OPCODE_LDF, 0, PAIR, true, 0 },
		{ SMLM_ISA_OPCODE_LDF, FIRST_REF + 2, PAIR, true, 0 },
		{ SMLM_ISA_OPCODE_LDF, FIRST_REF + 4, PAIR, true, 0 },
		{ SMLM_ISA_OPCODE_LDF, FIRST_REF + 4 * 5, PAIR, true, 0 },
		{ SMLM_ISA_OPCODE_LDF, FIRST_REF, CELL, true, 0 },
		{ SMLM_ISA_OPCODE_STF, FIRST_REF, CELL, true, 0 },
		{ SMLM_ISA_OPCODE_LDF2, 0, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_LDF2, FIRST_REF, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_LDF3, 0, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_LDF3, FIRST_REF, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_STF2, 0, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_STF2, FIRST_REF, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_STF3, 0, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_STF3, FIRST_REF, BIG, true, 0 },
		{ SMLM_ISA_OPCODE_ADDOF, 0, CELL, true, 0 },
		{ SMLM_ISA_OPCODE_ADDOF, FIRST_REF, CELL, true, 0 },
		{ SMLM_ISA_OPCODE_ADDOF, FIRST_REF + 4, CELL, true, 0 },
		{ SMLM_ISA_OPCODE_ADDOF, FIRST_REF + 4 * 5, CELL, true, 0 },
		{ SMLM_ISA_OPCODE_LDF2, FIRST_REF + 4, PAIR, true, 0 },
		{ SMLM_ISA_OPCODE_LDF2, FIRST_REF, PAIR, false,
		    PAIR << SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT | 2 },
		{ SMLM_ISA_OPCODE_STF, FIRST_REF + 4, CELL, true, 0 },
		{ SMLM_ISA_OPCODE_TAG, 0, PAIR, true, 0 },
		{ SMLM_ISA_OPCODE_TAG, FIRST_REF + 4, PAIR, true, 0 },
		{ SMLM_ISA_OPCODE_TAG, FIRST_REF, PAIR, false, 1 },
		{ SMLM_ISA_OPCODE_LDF, FIRST_REF, PAIR, false,
		    PAIR << SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT | 2 },
		{ SMLM_ISA_OPCODE_STF, FIRST_REF + 4 * 3, CELL, false, 77 },
	};
	static const smlm_dispatch_t dispatches[] = { SMLM_DISPATCH_SWITCH,
	    SMLM_DISPATCH_GOTO, SMLM_DISPATCH_TAIL };
	/* The interior word reads as a header of the pair's own shape. */
	const uint32_t pair[2] = { header(PAIR, 2), 6 };
	smlm_access_t load = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(PAIR) };
	smlm_access_t cell = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(CELL) };

	for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); c++) {
		for (size_t d = 0; d < 3; d++) {
			smlm_asm_t p = { .size = 0 };
			uint32_t stack[STEP_SLOTS] = { 0 }, first, second;
			uint64_t counts[SMLM_ASM_BYTES] = { 0 };
			smlm_pc_counts_t pc_counts;
			smlm_call_work_t work = { 0 };
			smlm_process_t *process;
			smlm_start_t request;
			smlm_object_t o;
			smlm_call_t call;
			fixture_t *f;

			smlm_op_li(&p, 0, 77);
			smlm_op_li(&p, 1, cases[c].word);
			if (cases[c].op == SMLM_ISA_OPCODE_TAG)
				smlm_op_tag(&p, 0, 1);
			else
				emit_field(&p, cases[c].op, 0, cases[c].shape, 0);
			f = step_fixture(unit, &p);
			SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, pair,
			    2, &o) > 0 && smlm_object_word(&o) == FIRST_REF);
			SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, CELL, 0, NULL,
			    0, &o) > 0 && smlm_object_word(&o) == FIRST_REF + 4 * 3);
			request = (smlm_start_t){ .code = f->code,
			    .objects = f->objects, .stack = stack,
			    .entry = smlm_function_id(0),
			    .stack_words = smlm_words(STEP_SLOTS),
			    .scratch_bytes = UINT32_MAX };
			if (!smlm_process_start(&request, &f->process,
			    &process).started)
				smlm_unit_fail(unit, __FILE__, __LINE__,
				    "not started"), exit(1);
			pc_counts = (smlm_pc_counts_t){ .counts = counts,
			    .units = smlm_asm_next_pc(&p) };
			call = smlm_interpret_by(dispatches[d], process,
			    smlm_fuel(1000),
			    &smlm_unstopped, &work, &pc_counts);
			SMLM_CHECK(unit, cases[c].faults ? faulted_bounds(call) &&
			    stack[0] == 77 :
			    call.result == SMLM_ISA_RESULT_HALTED &&
			    stack[0] == cases[c].value);
			SMLM_CHECK(unit, smlm_object_load(f->objects, FIRST_REF,
			    &load, 0, &first) && first == pair[0] &&
			    smlm_object_load(f->objects, FIRST_REF, &load, 1,
			    &second) && second == 6);
			SMLM_CHECK(unit, smlm_object_load(f->objects,
			    FIRST_REF + 4 * 3, &cell, 0, &first) &&
			    first == (cases[c].op == SMLM_ISA_OPCODE_STF &&
			    !cases[c].faults ? 77 : 0));
			release(f);
		}
	}
}
#endif

/* TAG of a constructor gives the tag its shape states. */
static void
test_step_tag(smlm_unit_t *unit)
{
	const uint32_t pair[2] = { 5, 0 };
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t o;
	smlm_shape_t shape;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_tag(&p, 0, 1);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, pair, 2, &o) > 0 &&
	    smlm_object_word(&o) == FIRST_REF);
	SMLM_CHECK(unit, smlm_code_shape(f->code, smlm_shape_id(PAIR), &shape));
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == shape.link && shape.link == 1);
	release(f);
}

/*
 * TAG of a closure, a vector and a byte string faults with Bounds and
 * writes no slot.
 */
static void
test_step_tag_faults(smlm_unit_t *unit)
{
	const uint32_t one[1] = { 3 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	for (int kind = 0; kind < 3; kind++) {
		smlm_asm_t p = { .size = 0 };

		smlm_op_li(&p, 0, 77);
		smlm_op_li(&p, 1, FIRST_REF);
		smlm_op_tag(&p, 0, 1);
		f = step_fixture(unit, &p);
		if (kind == 0)
			SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, CLOSURE, 0,
			    one, 1, &o) > 0);
		else if (kind == 1)
			SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 1,
			    NULL, 0, &o) > 0 && smlm_freeze(f->objects,
			    FIRST_REF, smlm_shape_id(FROZEN)));
		else
			SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP,
			    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 3, one, 1,
			    &o) > 0);
		SMLM_CHECK(unit, smlm_object_word(&o) == FIRST_REF);
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77);
		release(f);
	}
}

/*
 * LDF of the last word of a pair from a cell, an object of fewer words, faults
 * with Bounds: the shape alone bounds a field load.  The seeded fault
 * SMLM_OBJECT_SEED_ANY_SHAPE reads the word after the cell.
 */
static void
test_step_field_load_other_shape(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 0, 77);
	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_ldf(&p, 0, 1, PAIR, 1);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, CELL, 0, NULL, 0, &o) > 0);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77);
	release(f);
}

/* LDF reads each word of a constructor's payload. */
static void
test_step_load_each_word(smlm_unit_t *unit)
{
	const uint32_t pair[2] = { 5, FIRST_REF };
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_ldf(&p, 0, 1, PAIR, 0);
	smlm_op_ldf(&p, 2, 1, PAIR, 1);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, pair, 2, &o) > 0);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 5 && stack[2] == FIRST_REF);
	release(f);
}

/*
 * A load of a payload word past the object's size reads nothing, of the
 * image's pair at word 0 and of one in the heap.  The seeded fault
 * SMLM_OBJECT_SEED_NO_LOAD_BOUND drops the bound, and both loads then read
 * the word after the pair.
 */
static void
test_load_past_size(smlm_unit_t *unit)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(PAIR) };
	fixture_t *f = fixture(unit);
	smlm_object_t pair;
	uint32_t value = 77;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, NULL, 0, &pair));
	SMLM_CHECK(unit, smlm_object_load(f->objects, IMAGE(0), &access, 1,
	    &value) && value == 0);
	value = 77;
	SMLM_CHECK(unit, !smlm_object_load(f->objects, IMAGE(0), &access, 2,
	    &value) && value == 77);
	SMLM_CHECK(unit, !smlm_object_load(f->objects, smlm_object_word(&pair),
	    &access, 2, &value) && value == 77);
	release(f);
}

/* STF into a cell, then LDF of the same word, reads the value back. */
static void
test_step_store_then_load(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 3, 42);
	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_stf(&p, 3, 1, CELL, 0);
	smlm_op_ldf(&p, 0, 1, CELL, 0);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, CELL, 0, NULL, 0, &o) > 0);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 42);
	release(f);
}

/*
 * STF under the cell shape into a constructor faults with Bounds and
 * writes nothing.
 */
static void
test_step_store_faults(smlm_unit_t *unit)
{
	const uint32_t pair[2] = { 5, 0 };
	smlm_access_t load = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(PAIR) };
	smlm_asm_t wrong = { .size = 0 };
	uint32_t stack[STEP_SLOTS], word;
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&wrong, 0, 42);
	smlm_op_li(&wrong, 1, FIRST_REF);
	smlm_op_stf(&wrong, 0, 1, CELL, 0);
	f = step_fixture(unit, &wrong);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, pair, 2, &o) > 0);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted_bounds(call) &&
	    smlm_object_load(f->objects, FIRST_REF, &load, 0, &word) &&
	    word == 5);
	release(f);
}

/*
 * STF2 and LDF2, STF3 and LDF3: the words go to neighboring words of the cell
 * and come back to neighboring slots, a load's slots taking in its
 * reference's; the words and slots beside them
 * keep what they held.
 */
static void
test_step_field_runs(smlm_unit_t *unit)
{
	const uint32_t zeros[BIG_WORDS] = { 0 };
	smlm_access_t load = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(BIG) };
	uint32_t stack[STEP_SLOTS], word;
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	for (uint32_t words = 2; words <= 3; words++) {
		smlm_asm_t p = { .size = 0 };

		smlm_op_li(&p, 0, FIRST_REF);
		for (uint32_t i = 0; i < 3; i++)
			smlm_op_li(&p, (uint8_t)(1 + i), 11 + i);
		smlm_op_li(&p, 7, 77);
		if (words == 2) {
			smlm_op_stf2(&p, 1, 0, BIG, 2);
			smlm_op_ldf2(&p, 5, 0, BIG, 2);
			smlm_op_ldf2(&p, 0, 0, BIG, 2);
		} else {
			smlm_op_stf3(&p, 1, 0, BIG, 2);
			smlm_op_ldf3(&p, 4, 0, BIG, 2);
			smlm_op_ldf3(&p, 0, 0, BIG, 2);
		}
		f = step_fixture(unit, &p);
		SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BIG, 0,
		    zeros, BIG_WORDS, &o) > 0);
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    call.value == 11);
		for (uint32_t i = 0; i < BIG_WORDS; i++)
			SMLM_CHECK(unit, smlm_object_load(f->objects, FIRST_REF,
			    &load, i, &word) &&
			    word == (i >= 2 && i < 2 + words ? 9 + i : 0));
		for (uint32_t i = 0; i < words; i++) {
			SMLM_CHECK_EQ(unit, stack[i], 11 + i);
			SMLM_CHECK_EQ(unit, stack[(words == 2 ? 5 : 4) + i],
			    11 + i);
		}
		if (words == 2)
			SMLM_CHECK_EQ(unit, stack[7], 77);
		release(f);
	}
}

/* The runs of a cell in the innermost region, which the cold legs move. */
static void
test_step_field_runs_in_region(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	fixture_t *f;

	smlm_op_li(&p, 0, 4 * SCRATCH_WORDS);
	smlm_op_enter(&p, 0);
	smlm_op_allocr(&p, 1, 2, BIG);
	for (uint32_t i = 0; i < 5; i++)
		smlm_op_li(&p, (uint8_t)(5 + i), 11 + i);
	smlm_op_stf3(&p, 5, 1, BIG, 20);
	smlm_op_stf2(&p, 8, 1, BIG, 23);
	smlm_op_ldf2(&p, 12, 1, BIG, 20);
	smlm_op_ldf3(&p, 14, 1, BIG, 22);
	smlm_op_leave(&p);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, run_steps(unit, f, f->objects, stack).result ==
	    SMLM_ISA_RESULT_HALTED);
	for (uint32_t i = 0; i < 5; i++)
		SMLM_CHECK_EQ(unit, stack[12 + i], 11 + i);
	release(f);
}

/*
 * ADDOF to a cell in the heap and, by the cold leg, in the innermost region:
 * the word and slot A become the sum, slot A being the reference's or another,
 * and the words beside it stay.  A sum outside the signed range faults with
 * Overflow and leaves the word and the slot.
 */
static void
test_step_added_field(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	word;
		int32_t		addend;
		bool		overflows;
		uint32_t	sum;
	} cases[] = {
		{ 41, 1, false, 42 },
		{ 0, -1, false, UINT32_MAX },
		{ 5, INT8_MAX, false, 132 },
		{ 5, INT8_MIN, false, (uint32_t)-123 },
		{ INT32_MAX - 1, 1, false, INT32_MAX },
		{ (uint32_t)INT32_MIN + 1, -1, false, (uint32_t)INT32_MIN },
		{ INT32_MAX, 1, true, INT32_MAX },
		{ (uint32_t)INT32_MIN, -1, true, (uint32_t)INT32_MIN },
	};
	uint32_t stack[STEP_SLOTS];

	for (size_t c = 0; c < 4 * sizeof(cases) / sizeof(cases[0]); c++) {
		const typeof(cases[0]) *of = &cases[c / 4];
		const bool in_region = c % 2 != 0;
		/* The sum's slot: the reference's or one apart. */
		const uint8_t a = c / 2 % 2 != 0 ? 1 : 20;
		smlm_asm_t p = { .size = 0 };
		smlm_call_t call;
		fixture_t *f;

		smlm_op_li(&p, 0, 4 * SCRATCH_WORDS);
		smlm_op_enter(&p, 0);
		if (in_region)
			smlm_op_allocr(&p, 1, 2, BIG);
		else {
			smlm_op_reserve(&p, BIG_WORDS + 1);
			smlm_op_alloc(&p, 1, 2, BIG);
		}
		smlm_op_mov(&p, 2, 1);
		smlm_op_li(&p, 5, 11);
		smlm_op_li(&p, 6, of->word & UINT16_MAX);
		smlm_op_lih(&p, 6, of->word >> 16);
		smlm_op_li(&p, 7, 13);
		smlm_op_stf3(&p, 5, 1, BIG, BIG_WORDS - 3);
		smlm_op_li(&p, 20, 77);
		smlm_op_addof(&p, a, 1, BIG, BIG_WORDS - 2, of->addend);
		smlm_op_ldf3(&p, 10, 2, BIG, BIG_WORDS - 3);
		smlm_op_leave(&p);
		f = step_fixture(unit, &p);
		call = run_steps(unit, f, f->objects, stack);
		if (of->overflows) {
			SMLM_CHECK(unit, call.result ==
			    SMLM_ISA_RESULT_FAULTED &&
			    call.fault == SMLM_ISA_FAULT_OVERFLOW);
			SMLM_CHECK_EQ(unit, stack[a], a == 1 ? stack[2] : 77);
			SMLM_CHECK_EQ(unit, f->block[stack[2] / 4 +
			    SMLM_IMAGE_OBJECT_HEADER_WORDS + BIG_WORDS - 2],
			    of->word);
		} else {
			SMLM_CHECK(unit, call.result ==
			    SMLM_ISA_RESULT_HALTED);
			SMLM_CHECK_EQ(unit, stack[a], of->sum);
			SMLM_CHECK_EQ(unit, stack[10], 11);
			SMLM_CHECK_EQ(unit, stack[11], of->sum);
			SMLM_CHECK_EQ(unit, stack[12], 13);
		}
		release(f);
	}
}

/*
 * A run of fields that a step refuses moves no word: the constructor under the
 * cell's shape, a word inside the cell and the null word, for a load and for a
 * store.
 */
static void
test_step_field_runs_fault(smlm_unit_t *unit)
{
	const uint32_t words[BIG_WORDS] = { 5, 0, 7, 8 };
	smlm_access_t load = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(BIG) };
	const struct {
		uint32_t	word;
		uint16_t	shape;
	} refused[] = {
		{ FIRST_REF, SPAN },
		{ FIRST_REF + 4, BIG },
		{ 0, BIG },
	};
	uint32_t stack[STEP_SLOTS], word;
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	for (size_t c = 0; c < sizeof(refused) / sizeof(refused[0]); c++)
		for (uint32_t op = 0; op < 4; op++) {
			smlm_asm_t p = { .size = 0 };

			smlm_op_li(&p, 1, refused[c].word);
			smlm_op_li(&p, 2, 42);
			smlm_op_li(&p, 3, 43);
			smlm_op_li(&p, 4, 44);
			if (op == 0)
				smlm_op_ldf2(&p, 2, 1, refused[c].shape, 0);
			else if (op == 1)
				smlm_op_ldf3(&p, 2, 1, refused[c].shape, 0);
			else if (op == 2)
				smlm_op_stf2(&p, 2, 1, refused[c].shape, 0);
			else
				smlm_op_stf3(&p, 2, 1, refused[c].shape, 0);
			f = step_fixture(unit, &p);
			SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BIG,
			    0, words, BIG_WORDS, &o) > 0);
			call = run_steps(unit, f, f->objects, stack);
			SMLM_CHECK(unit, faulted_bounds(call));
			for (uint32_t i = 0; i < 4; i++)
				SMLM_CHECK(unit, smlm_object_load(f->objects,
				    FIRST_REF, &load, i, &word) &&
				    word == words[i]);
			for (uint32_t i = 0; i < 3; i++)
				SMLM_CHECK_EQ(unit, stack[2 + i], 42 + i);
			release(f);
		}
}

/*
 * LEN of an array of a run of slots, of an array whose elements occupy no
 * slot (its count word) and of a vector.
 */
static void
test_step_length(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t run, units, frozen;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_len(&p, 0, 1, RUN);
	smlm_op_li(&p, 1, 4 * (HEAP_AT + 7));
	smlm_op_len(&p, 2, 1, UNITS);
	smlm_op_li(&p, 1, 4 * (HEAP_AT + 9));
	smlm_op_len(&p, 3, 1, FROZEN);
	f = step_fixture(unit, &p);
	/* Six words of payload, then one (the count), then four. */
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 3, NULL, 0, &run) > 0 &&
	    create(f, SMLM_SPACE_HEAP, UNITS, 4, NULL, 0, &units) > 0 &&
	    create(f, SMLM_SPACE_HEAP, RUN, 2, NULL, 0, &frozen) > 0);
	SMLM_CHECK(unit, smlm_object_word(&units) == 4 * (HEAP_AT + 7) &&
	    smlm_object_word(&frozen) == 4 * (HEAP_AT + 9) &&
	    smlm_freeze(f->objects, smlm_object_word(&frozen),
	    smlm_shape_id(FROZEN)));
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 3 && stack[2] == 4 && stack[3] == 2);
	release(f);
}

/*
 * LEN naming the vector shape of an array not yet frozen faults with Bounds
 * and writes nothing: the resolver gives an object only under exactly the
 * shape an access names.
 */
static void
test_step_length_vector_of_array(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 0, 77);
	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_len(&p, 0, 1, FROZEN);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, NULL, 0, &o) > 0);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77);
	release(f);
}

/*
 * A null reference faults with Bounds and writes nothing, and so does a
 * reference to an object in a process given no object memory.
 */
static void
test_step_null_faults(smlm_unit_t *unit)
{
	static const struct {
		smlm_isa_opcode_t	op;
		uint32_t		shape;
	} rows[] = {
		{ SMLM_ISA_OPCODE_LDE, RUN }, { SMLM_ISA_OPCODE_STE, RUN },
		{ SMLM_ISA_OPCODE_LDEW, WORDS }, { SMLM_ISA_OPCODE_STEW, WORDS },
		{ SMLM_ISA_OPCODE_LDED, RUN }, { SMLM_ISA_OPCODE_STED, RUN },
		{ SMLM_ISA_OPCODE_LDEB, BYTES }, { SMLM_ISA_OPCODE_STEB, BYTES },
	};
	const uint32_t pair[2] = { 5, 0 };
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 0, 77);
	smlm_op_ldf(&p, 0, 1, PAIR, 0);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77);
	release(f);

	p = (smlm_asm_t){ .size = 0 };
	smlm_op_li(&p, 0, 77);
	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_tag(&p, 0, 1);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, PAIR, 0, pair, 2, &o) > 0);
	call = run_steps(unit, f, NULL, stack);
	SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77);
	release(f);

	for (size_t i = 0; i < 2 + sizeof(rows) / sizeof(rows[0]); i++) {
		p = (smlm_asm_t){ .size = 0 };
		smlm_op_li(&p, 0, 77);
		smlm_op_li(&p, 1, FIRST_REF);
		smlm_op_li(&p, 2, 0);
		if (i == 0)
			smlm_op_ldf(&p, 0, 1, PAIR, 0);
		else if (i == 1)
			smlm_op_stf(&p, 0, 1, CELL, 0);
		else
			emit_element(&p, rows[i - 2].op, 0, 1,
			    rows[i - 2].shape, 2);
		f = step_fixture(unit, &p);
		call = run_steps(unit, f, NULL, stack);
		SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77);
		release(f);
	}
}

/*
 * The start refuses an object memory made for other admitted code, even
 * code of the same bytes, and writes nothing.
 */
static void
test_start_objects_of_other_code(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 }, q = { .size = 0 };
	uint32_t stack[STEP_SLOTS] = { 9, 9, 9, 9 };
	smlm_process_storage_t storage, other;
	smlm_process_t *process = NULL;
	smlm_start_outcome_t outcome;
	smlm_start_t request;
	fixture_t *f, *g;

	f = step_fixture(unit, &p);
	g = step_fixture(unit, &q);
	outcome = smlm_process_start(&(smlm_start_t){
		.code = f->code, .objects = g->objects, .stack = stack,
		.entry = smlm_function_id(0),
		.stack_words = smlm_words(STEP_SLOTS),
	}, &storage, &process);
	SMLM_CHECK(unit, !outcome.started && outcome.objects_of_other_code &&
	    process == NULL && stack[0] == 9);

	/*
	 * A start binds the object memory to its process's copy of the code,
	 * so a second start with it is refused.
	 */
	request = (smlm_start_t){
		.code = f->code, .objects = f->objects, .stack = stack,
		.entry = smlm_function_id(0),
		.stack_words = smlm_words(STEP_SLOTS),
	};
	SMLM_CHECK(unit, smlm_process_start(&request, &storage, &process).started);
	outcome = smlm_process_start(&request, &other, &process);
	SMLM_CHECK(unit, !outcome.started && outcome.objects_of_other_code);
	release(g);
	release(f);
}

/*
 * ENTER with a limit of limit bytes: LI LIMIT_SLOT, plus LIH LIMIT_SLOT
 * from 2^16 up, then ENTER LIMIT_SLOT.  No program that enters a region
 * uses LIMIT_SLOT for anything else.
 */
enum { LIMIT_SLOT = 15 };

static void
emit_enter(smlm_asm_t *p, uint32_t limit)
{
	smlm_op_li(p, LIMIT_SLOT, limit & 0xFFFF);
	if (limit > 0xFFFF)
		smlm_op_lih(p, LIMIT_SLOT, limit >> 16);
	smlm_op_enter(p, LIMIT_SLOT);
}

static bool
faulted(smlm_call_t call, smlm_isa_fault_t fault)
{
	return (call.result == SMLM_ISA_RESULT_FAULTED && call.fault == fault);
}

/* The cost of op's row in the generated table. */
static uint32_t
row_cost(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return ((uint32_t)info.cost);
}

/*
 * The price of a step of an ALLOC whose shape has payload_words words,
 * computed here apart from smlm_price(): the row's cost plus the object's
 * words with its header, up to the creation chunk.
 */
static uint32_t
creation_price(uint32_t payload_words)
{
	uint32_t words = payload_words + 1;

	if (words > SMLM_ISA_CREATION_CHUNK)
		words = SMLM_ISA_CREATION_CHUNK;
	return (row_cost(SMLM_ISA_OPCODE_ALLOC) + words);
}

/*
 * RESERVE of the whole heap commits and one word more faults with
 * HeapLimit; a small ALLOC after it writes its payload from the slots and
 * gives the object's reference, which a field load then reads.
 */
static void
test_step_reserve_and_alloc(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	smlm_asm_t over = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t value;
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(PAIR) };
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, 7);
	smlm_op_reserve(&p, HEAP_WORDS);
	smlm_op_alloc(&p, 0, 1, PAIR);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 3);
	SMLM_CHECK(unit, smlm_object_load(f->objects, FIRST_REF, &access, 0,
	    &value) && value == 7);
	SMLM_CHECK(unit, smlm_object_load(f->objects, FIRST_REF, &access, 1,
	    &value) && value == 0);
	/* The noise in the start map is gone from the object's own words. */
	SMLM_CHECK(unit, !resolves(f, FIRST_REF + 4, SMLM_ACCESS_COLLECTOR, 0,
	    NULL) && !resolves(f, FIRST_REF + 8, SMLM_ACCESS_COLLECTOR, 0,
	    NULL));
	release(f);

	smlm_op_reserve(&over, HEAP_WORDS + 1);
	f = step_fixture(unit, &over);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted(call, SMLM_ISA_FAULT_HEAP_LIMIT));
	release(f);
}

/*
 * An ALLOC at every place of the heap leaves the start map with the bit of its
 * header and none of its payload, whatever the map held: across the end of a
 * word of the map too.
 */
static void
test_step_alloc_starts(smlm_unit_t *unit)
{
	for (int before = 24; before < 36; before++) {
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS];
		uint32_t word;
		smlm_object_t o;
		smlm_call_t call;
		fixture_t *f;

		smlm_op_alloc(&p, 0, 1, PAIR);
		f = step_fixture(unit, &p);
		/* Of before words: a header, a count and the bytes. */
		SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BYTES,
		    (before - 2) * 4, NULL, 0, &o) > 0);
		word = smlm_frontier(f->objects, SMLM_SPACE_HEAP) * 4;
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    call.value == word);
		SMLM_CHECK(unit, resolves(f, word, SMLM_ACCESS_COLLECTOR, 0,
		    NULL));
		SMLM_CHECK(unit, !resolves(f, word + 4, SMLM_ACCESS_COLLECTOR,
		    0, NULL) && !resolves(f, word + 8, SMLM_ACCESS_COLLECTOR,
		    0, NULL));
		release(f);
	}
}

/*
 * An ALLOC with no room faults with HeapLimit before it writes: the
 * frontier stays, and the word past it keeps its contents; it is no
 * collection point.  A RESERVE that the room cannot cover is one: it
 * collects the dead filler, which no root reaches, and commits.
 */
static void
test_step_alloc_heap_limit(smlm_unit_t *unit)
{
	for (int op = 0; op < 2; op++) {
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS];
		uint32_t frontier, past;
		smlm_object_t o;
		smlm_call_t call;
		fixture_t *f;

		if (op == 0)
			smlm_op_alloc(&p, 0, 1, PAIR);
		else
			smlm_op_reserve(&p, 3);
		f = step_fixture(unit, &p);
		/* An array of units of count 0 fills all but two words. */
		SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BYTES,
		    (HEAP_WORDS - 4) * 4, NULL, 0, &o) > 0);
		frontier = smlm_frontier(f->objects, SMLM_SPACE_HEAP);
		SMLM_CHECK(unit, frontier == HEAP_AT + HEAP_WORDS - 2);
		past = f->block[frontier];
		call = run_steps(unit, f, f->objects, stack);
		if (op == 1) {
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
			    smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
			    HEAP_AT &&
			    smlm_objects_collections(f->objects).count == 1);
			release(f);
			continue;
		}
		SMLM_CHECK(unit, faulted(call, SMLM_ISA_FAULT_HEAP_LIMIT));
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
		    frontier && f->block[frontier] == past);
		release(f);
	}
}

/*
 * An ALLOC of BIG_WORDS + 1 words takes three steps of the creation chunk
 * (12, 12, 7) at one price each.  Stopped after every step, with a query
 * of a quantum of zero between them: the PC stays at the ALLOC, the pending
 * step's price is the creation price, the frontier has not moved and the resolver
 * finds no object at the new reference, until the step that writes the last
 * word publishes it and writes A.
 */
static void
test_step_alloc_stopped_after_every_step(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t value;
	smlm_label_t alloc, after;
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(BIG) };
	smlm_process_t *process;
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;
	smlm_start_t request = { .stack = stack,
	    .entry = smlm_function_id(0),
	    .stack_words = smlm_words(STEP_SLOTS) };
	uint32_t price = creation_price(BIG_WORDS);

	static_assert(BIG_WORDS + 1 > 2 * SMLM_ISA_CREATION_CHUNK &&
	    BIG_WORDS + 1 <= 3 * SMLM_ISA_CREATION_CHUNK, "three chunks");
	smlm_op_li(&p, 3, 0x1234);
	smlm_op_li(&p, 15, 0x5678);	/* payload word 14 */
	smlm_op_reserve(&p, BIG_WORDS + 1);
	alloc = smlm_asm_here(&p);
	smlm_op_alloc(&p, 0, 1, BIG);
	after = smlm_asm_here(&p);
	f = step_fixture(unit, &p);
	request.code = f->code;
	request.objects = f->objects;
	SMLM_CHECK(unit, smlm_process_start(&request, &f->process,
	    &process).started);
	/* LI, LI, RESERVE and the first step of ALLOC. */
	call = interpret(process, smlm_fuel(2 * row_cost(SMLM_ISA_OPCODE_LI) +
	    row_cost(SMLM_ISA_OPCODE_RESERVE) + price));
	for (int step = 1; step < 3; step++) {
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.needed.raw == price);
		SMLM_CHECK(unit, smlm_process_pc(process).raw ==
		    smlm_asm_pc(&p, alloc));
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
		    HEAP_AT);
		SMLM_CHECK(unit, !smlm_resolve(f->objects, FIRST_REF, &access,
		    &o));
		call = interpret(process, smlm_fuel(0));
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.needed.raw == price);
		call = interpret(process, smlm_fuel(price));
	}
	/* The last step published the object; HALT is still to run. */
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
	    smlm_process_pc(process).raw == smlm_asm_pc(&p, after));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + BIG_WORDS + 1);
	call = interpret(process, smlm_fuel(1));
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF);
	SMLM_CHECK(unit, smlm_object_load(f->objects, FIRST_REF, &access, 2,
	    &value) && value == 0x1234);
	SMLM_CHECK(unit, smlm_object_load(f->objects, FIRST_REF, &access,
	    14, &value) && value == 0x5678);
	SMLM_CHECK(unit, smlm_object_load(f->objects, FIRST_REF, &access, 0,
	    &value) && value == 0);
	release(f);
}

/*
 * A step of ALLOC is charged the creation price before it writes: a pair,
 * three words with its header, costs 7, and
 * every step of BIG, of more words than a chunk, 16.  After the RESERVE, a
 * quantum one below the price runs no step of the ALLOC: the process asks
 * for the price, its PC stays at the ALLOC and the word at the frontier
 * keeps its contents.  A quantum equal to it runs the step, which writes
 * the header there.
 */
static void
test_step_alloc_price(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	shape, words, price;
	} objects[] = { { PAIR, 2, 7 }, { BIG, BIG_WORDS, 16 } };
	const uint32_t poison = 0xDEADBEEF;

	for (size_t i = 0; i < sizeof(objects) / sizeof(objects[0]); i++) {
		for (uint32_t enough = 0; enough < 2; enough++) {
			smlm_asm_t p = { .size = 0 };
			uint32_t stack[STEP_SLOTS];
			uint32_t price = creation_price(objects[i].words);
			smlm_label_t alloc;
			smlm_process_t *process;
			smlm_call_t call;
			fixture_t *f;
			smlm_start_t request = { .stack = stack,
			    .entry = smlm_function_id(0),
			    .stack_words = smlm_words(STEP_SLOTS) };

			SMLM_CHECK(unit, price == objects[i].price);
			smlm_op_reserve(&p, objects[i].words + 1);
			alloc = smlm_asm_here(&p);
			smlm_op_alloc(&p, 0, 1, objects[i].shape);
			f = step_fixture(unit, &p);
			request.code = f->code;
			request.objects = f->objects;
			SMLM_CHECK(unit, smlm_process_start(&request, &f->process,
			    &process).started);
			f->block[HEAP_AT] = poison;
			call = interpret(process, smlm_fuel(
			    row_cost(SMLM_ISA_OPCODE_RESERVE) + price - 1 +
			    enough));
			if (enough == 0) {
				SMLM_CHECK(unit,
				    call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
				    call.needed.raw == price);
				SMLM_CHECK(unit,
				    smlm_process_pc(process).raw ==
				    smlm_asm_pc(&p, alloc) &&
				    f->block[HEAP_AT] == poison);
			} else
				SMLM_CHECK(unit, f->block[HEAP_AT] != poison);
			release(f);
		}
	}
}

/*
 * ALLOCN of 20 elements of RUN, two slots each, 41 words over four steps:
 * its A is its length slot B, written only in the last step, so every step
 * reads the length and the element the compiler placed, and every element
 * is the initial value.
 */
static void
test_step_allocn_run(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t value;
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(RUN) };
	smlm_call_t call;
	fixture_t *f;
	bool every = true;

	smlm_op_li(&p, 1, 20);
	smlm_op_li(&p, 2, 0x1234);
	smlm_op_allocn(&p, 1, 1, RUN);
	smlm_op_halt(&p, 1);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 41);
	for (uint32_t i = 0; i < 40; i++)
		every = every && smlm_object_load(f->objects, FIRST_REF,
		    &access, i, &value) && value == (i % 2 == 0 ? 0x1234 : 0);
	SMLM_CHECK(unit, every);
	release(f);
}

/*
 * What the slots of an element of shape hold at each creation of
 * test_step_array_of_each_length(), its second slot null, and the word i of
 * the payload of count such elements.
 */
static const uint32_t LENGTH_ELEMENT[5] = { 0x9C41, 0, 0x3333, 0x4444, 0x5555 };

static uint32_t
array_word(uint32_t slots, uint32_t width, uint32_t count, uint32_t i)
{
	uint32_t word = 0;

	if (width == 0 && slots > 0)
		return (LENGTH_ELEMENT[i % slots]);
	if (i == 0)
		return (count);
	for (uint32_t b = 0; b < 4 && (i - 1) * 4 + b < count * width; b++)
		word |= (LENGTH_ELEMENT[0] >> 8 * (b % width) & 0xFF) << 8 * b;
	return (word);
}

/*
 * An array of each length up to three chunks that its space holds (in the
 * scratch, up to 30 payload words) and of each kind of element, by
 * ALLOCN in the heap behind an object that puts it across a word of the start
 * map, by ALLOCRN and by TRYALLOCRN: its header, its payload, its start bits
 * and nothing past it are written, and it takes the fuel of its chunks,
 * whether one step makes it or several.
 */
static void
test_step_array_of_each_length(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	shape, slots, width;
	} kinds[] = {
		{ WORDS, 1, 0 }, { RUN, 2, 0 }, { FIVE, 5, 0 },
		{ BYTES, 0, 1 }, { HALVES, 0, 2 }, { UNITS, 0, 0 },
	};
	static void (*const emit[])(smlm_asm_t *, uint32_t, uint32_t,
	    uint32_t) = { smlm_op_allocn, smlm_op_allocrn, smlm_op_tryallocrn };

	for (uint32_t n = 0; n < 6 * 3 * 36; n++) {
		const uint32_t count = n % 36, row = n / 36 % 3;
		const uint32_t slots = kinds[n / 108].slots;
		const uint32_t width = kinds[n / 108].width;
		const uint32_t size = slots > 0 ? count * slots :
		    1 + (count * width + 3) / 4;
		const uint32_t chunks = (size + SMLM_ISA_CREATION_CHUNK) /
		    SMLM_ISA_CREATION_CHUNK;
		const uint32_t map_at = row == 0 ? HEAP_MAP_AT : SCRATCH_MAP_AT;
		const uint32_t space_at = row == 0 ? HEAP_AT : SCRATCH_AT;
		const uint32_t at = space_at + (row == 0 ? 25 : 0);
		smlm_asm_t p = { .size = 0 };
		const uint32_t past = at - space_at + size + 1;
		uint32_t stack[STEP_SLOTS];
		smlm_object_t filler;
		smlm_call_t call;
		fixture_t *f;
		bool every = true;

		if (past >= (row == 0 ? HEAP_WORDS : SCRATCH_WORDS))
			continue;
		smlm_op_li(&p, 1, count);
		for (uint32_t i = 0; i < 5; i++)
			smlm_op_li(&p, 2 + i, LENGTH_ELEMENT[i]);
		emit[row](&p, 0, 1, kinds[n / 108].shape);
		f = step_fixture(unit, &p);
		if (row == 0)
			SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BYTES,
			    23 * 4, NULL, 0, &filler) > 0);
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    call.value == at * 4 && 1000 - call.left.raw ==
		    6 * row_cost(SMLM_ISA_OPCODE_LI) + chunks *
		    (row_cost(SMLM_ISA_OPCODE_ALLOCN) +
		    SMLM_ISA_CREATION_CHUNK) + row_cost(SMLM_ISA_OPCODE_HALT));
		SMLM_CHECK(unit, smlm_frontier(f->objects, row == 0 ?
		    SMLM_SPACE_HEAP : SMLM_SPACE_SCRATCH) == at + size + 1);
		SMLM_CHECK(unit, f->block[at] == (kinds[n / 108].shape <<
		    SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT | size));
		for (uint32_t i = 0; i < size; i++)
			every = every && f->block[at + 1 + i] ==
			    array_word(slots, width, count, i);
		for (uint32_t i = at - space_at; i < past; i++)
			every = every && (f->block[map_at + i / 32] >> i % 32 &
			    1) == (i == at - space_at);
		SMLM_CHECK(unit, every);
		/* The noise that the fixture began with, past the object. */
		SMLM_CHECK(unit, f->block[at + size + 1] == 0xA5A5A5A5 &&
		    (past % 32 == 0 || f->block[map_at + past / 32] >>
		    past % 32 == UINT32_C(0xA5A5A5A5) >> past % 32));
		release(f);
	}
}

/*
 * An object that one step makes whole takes its payload from its inputs as they
 * were, A among them: ALLOCN, ALLOCRN and TRYALLOCRN with A the first slot of
 * the element, and ALLOCR with A the first slot of the payload.
 */
static void
test_step_whole_over_its_input(smlm_unit_t *unit)
{
	static const struct {
		void	(*emit)(smlm_asm_t *, uint32_t, uint32_t, uint32_t);
		uint32_t at, b, shape;
	} rows[] = {
		{ smlm_op_allocn, HEAP_AT, 1, RUN },
		{ smlm_op_allocrn, SCRATCH_AT, 1, RUN },
		{ smlm_op_tryallocrn, SCRATCH_AT, 1, RUN },
		{ smlm_op_allocr, SCRATCH_AT, 2, PAIR },
	};

	for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS] = { 0 };
		smlm_call_t call;
		fixture_t *f;

		smlm_op_li(&p, 1, 3);
		smlm_op_li(&p, 2, 0x77);
		smlm_op_li(&p, 3, 0);
		rows[i].emit(&p, 2, rows[i].b, rows[i].shape);
		f = step_fixture(unit, &p);
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    stack[2] == rows[i].at * 4);
		SMLM_CHECK(unit, f->block[rows[i].at + 1] == 0x77 &&
		    f->block[rows[i].at + 2] == 0);
		if (rows[i].shape == RUN)
			SMLM_CHECK(unit, f->block[rows[i].at + 5] == 0x77);
		release(f);
	}
}

/*
 * ALLOCR of an object of more than a chunk takes a step for each chunk, each
 * at the price of a whole one, and is not there before the last.
 */
static void
test_step_region_fixed_of_chunks(smlm_unit_t *unit)
{
	const uint32_t chunks = (BIG_WORDS + SMLM_ISA_CREATION_CHUNK) /
	    SMLM_ISA_CREATION_CHUNK;
	const uint32_t price = row_cost(SMLM_ISA_OPCODE_ALLOCR) +
	    SMLM_ISA_CREATION_CHUNK;

	for (uint32_t steps = 1; steps <= chunks; steps++) {
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS] = { 0 };
		smlm_process_t *process;
		smlm_start_t request = { .stack = stack,
		    .entry = smlm_function_id(0),
		    .stack_words = smlm_words(STEP_SLOTS),
		    .scratch_bytes = UINT32_MAX };
		smlm_call_t call;
		fixture_t *f;

		smlm_op_allocr(&p, 0, 1, BIG);
		f = step_fixture(unit, &p);
		request.code = f->code;
		request.objects = f->objects;
		SMLM_CHECK(unit, smlm_process_start(&request, &f->process,
		    &process).started);
		call = interpret(process, smlm_fuel(steps * price));
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.left.raw == 0);
		SMLM_CHECK(unit, smlm_frontier(f->objects,
		    SMLM_SPACE_SCRATCH) == SCRATCH_AT +
		    (steps == chunks ? BIG_WORDS + 1 : 0));
		release(f);
	}
}

/*
 * A packed initial value with high bits set: every byte element of a
 * BYTES array of 5 is the slot's low byte, and the tail of the last word
 * is zero.  An array of elements of no
 * slot of the largest LI length is two words, created in one step, and
 * reads no slot past its length.
 */
static void
test_step_allocn_packed_and_empty(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	smlm_asm_t u = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, 5);
	smlm_op_li(&p, 2, 0x0141);
	smlm_op_allocn(&p, 0, 1, BYTES);
	smlm_op_halt(&p, 0);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF);
	SMLM_CHECK(unit, f->block[HEAP_AT + 1] == 5 &&
	    f->block[HEAP_AT + 2] == 0x41414141 &&
	    f->block[HEAP_AT + 3] == 0x41);
	release(f);

	smlm_op_li(&u, 15, 0xFFFF);
	smlm_op_allocn(&u, 0, 15, UNITS);
	smlm_op_halt(&u, 0);
	f = step_fixture(unit, &u);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 2 && f->block[HEAP_AT + 1] == 0xFFFF);
	release(f);
}

/*
 * Every step of ALLOCN pays its row's cost and a whole chunk, whatever the
 * length: an array of one element, one
 * below that price, runs no step of it and writes nothing.  A negative
 * length and a length too long for the heap each fault before writing,
 * with Bounds and HeapLimit, at the same price.
 */
static void
test_step_allocn_price_and_faults(smlm_unit_t *unit)
{
	uint32_t price = row_cost(SMLM_ISA_OPCODE_ALLOCN) +
	    SMLM_ISA_CREATION_CHUNK;
	uint32_t lead = row_cost(SMLM_ISA_OPCODE_LI);
	smlm_isa_fault_t expect[] = { 0, SMLM_ISA_FAULT_BOUNDS,
	    SMLM_ISA_FAULT_HEAP_LIMIT };

	for (size_t c = 0; c < sizeof expect / sizeof expect[0]; c++) {
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS];
		uint32_t past;
		smlm_start_t request = { .stack = stack,
		    .entry = smlm_function_id(0),
		    .stack_words = smlm_words(STEP_SLOTS) };
		smlm_process_t *process;
		smlm_call_t call;
		fixture_t *f;

		smlm_op_li(&p, 1, c == 2 ? HEAP_WORDS : 1);
		if (c == 1) {
			smlm_op_li(&p, 2, 2);
			smlm_op_sub(&p, 1, 2);
			lead += row_cost(SMLM_ISA_OPCODE_LI) +
			    row_cost(SMLM_ISA_OPCODE_SUB);
		}
		smlm_op_allocn(&p, 0, 1, RUN);
		smlm_op_halt(&p, 0);
		f = step_fixture(unit, &p);
		request.code = f->code;
		request.objects = f->objects;
		past = f->block[HEAP_AT];
		SMLM_CHECK(unit, smlm_process_start(&request, &f->process,
		    &process).started);
		call = interpret(process, smlm_fuel(lead + price - 1));
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.needed.raw == price && f->block[HEAP_AT] == past);
		call = interpret(process, smlm_fuel(price +
		    row_cost(SMLM_ISA_OPCODE_HALT)));
		SMLM_CHECK(unit, c == 0 ?
		    call.result == SMLM_ISA_RESULT_HALTED &&
		    call.value == FIRST_REF :
		    faulted(call, expect[c]) && f->block[HEAP_AT] == past &&
		    smlm_frontier(f->objects, SMLM_SPACE_HEAP) == HEAP_AT);
		release(f);
		lead = row_cost(SMLM_ISA_OPCODE_LI);
	}
}

/*
 * ALLOCN of 6 elements of FIVE, 31 words in three steps of the creation
 * chunk (12, 12, 7), with A = B + 1, the element's first slot.  Stopped
 * after every step, with a query of a quantum of zero between them: the PC
 * stays at the ALLOCN, each step's price is the row's cost and a whole
 * chunk, the frontier has not moved and the resolver finds no object,
 * until the last step publishes it and writes A; every element is the
 * initial value, so no step read A's new value.  The room is there: a step
 * stopped where a collection runs
 * waits for the collector (tracker reserve_before_collector_stopgap).
 */
static void
test_step_allocn_stopped_after_every_step(smlm_unit_t *unit)
{
	static const uint32_t element[5] = { 0x1111, 0, 0x3333, 0x4444,
	    0x5555 };
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t value;
	smlm_label_t allocn, after;
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(FIVE) };
	smlm_process_t *process;
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;
	smlm_start_t request = { .stack = stack,
	    .entry = smlm_function_id(0),
	    .stack_words = smlm_words(STEP_SLOTS) };
	uint32_t price = row_cost(SMLM_ISA_OPCODE_ALLOCN) +
	    SMLM_ISA_CREATION_CHUNK;
	uint32_t lead = 0;
	bool every = true;

	static_assert(1 + 6 * 5 > 2 * SMLM_ISA_CREATION_CHUNK &&
	    1 + 6 * 5 <= 3 * SMLM_ISA_CREATION_CHUNK, "three chunks");
	smlm_op_li(&p, 1, 6);
	lead += row_cost(SMLM_ISA_OPCODE_LI);
	for (uint32_t s = 0; s < 5; s++) {
		if (element[s] == 0)
			continue;
		smlm_op_li(&p, 2 + s, element[s]);
		lead += row_cost(SMLM_ISA_OPCODE_LI);
	}
	allocn = smlm_asm_here(&p);
	smlm_op_allocn(&p, 2, 1, FIVE);
	after = smlm_asm_here(&p);
	smlm_op_halt(&p, 2);
	f = step_fixture(unit, &p);
	request.code = f->code;
	request.objects = f->objects;
	SMLM_CHECK(unit, smlm_process_start(&request, &f->process,
	    &process).started);
	call = interpret(process, smlm_fuel(lead + price));
	for (int step = 1; step < 3; step++) {
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.needed.raw == price);
		SMLM_CHECK(unit, smlm_process_pc(process).raw ==
		    smlm_asm_pc(&p, allocn));
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
		    HEAP_AT);
		SMLM_CHECK(unit, !smlm_resolve(f->objects, FIRST_REF, &access,
		    &o));
		call = interpret(process, smlm_fuel(0));
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.needed.raw == price);
		call = interpret(process, smlm_fuel(price));
	}
	/* The last step published the object; HALT is still to run. */
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
	    smlm_process_pc(process).raw == smlm_asm_pc(&p, after));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 1 + 6 * 5);
	call = interpret(process, smlm_fuel(row_cost(SMLM_ISA_OPCODE_HALT)));
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF);
	for (uint32_t i = 0; i < 6 * 5; i++)
		every = every && smlm_object_load(f->objects, FIRST_REF,
		    &access, i, &value) && value == element[i % 5];
	SMLM_CHECK(unit, every);
	release(f);
}

/*
 * A region's array lives until its LEAVE: ALLOCRN of 3 RUN elements, 7 words,
 * at
 * the scratch's first word; after LEAVE the frontier is back there, LEN on
 * the reference kept across the LEAVE faults with Bounds, and the next
 * region's array takes the same words.  An array of 10 elements, 21 words,
 * takes two steps and lives below the frontier until its region ends.
 */
static void
test_step_region_allocation(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	smlm_asm_t q = { .size = 0 };
	smlm_asm_t r = { .size = 0 };
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(RUN) };
	uint32_t first = 4 * SCRATCH_AT;
	uint32_t stack[STEP_SLOTS];
	smlm_object_t object;
	uint32_t value;
	smlm_call_t call;
	fixture_t *f;

	emit_enter(&p, 64);
	smlm_op_li(&p, 1, 3);
	smlm_op_li(&p, 2, 0x77);
	smlm_op_allocrn(&p, 0, 1, RUN);
	smlm_op_leave(&p);
	emit_enter(&p, 64);
	smlm_op_li(&p, 2, 0x99);
	smlm_op_allocrn(&p, 4, 1, RUN);
	smlm_op_halt(&p, 0);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == first && stack[4] == first);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
	    SCRATCH_AT + 7);
	SMLM_CHECK(unit, smlm_object_load(f->objects, first, &access, 0,
	    &value) && value == 0x99);
	release(f);

	emit_enter(&q, 64);
	smlm_op_li(&q, 1, 3);
	smlm_op_allocrn(&q, 0, 1, RUN);
	smlm_op_leave(&q);
	smlm_op_halt(&q, 0);
	f = step_fixture(unit, &q);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == first);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
	    SCRATCH_AT);
	SMLM_CHECK(unit, !smlm_resolve(f->objects, first, &access, &object));
	release(f);

	emit_enter(&r, 128);
	smlm_op_li(&r, 1, 10);
	smlm_op_allocrn(&r, 0, 1, RUN);
	smlm_op_len(&r, 5, 0, RUN);
	smlm_op_leave(&r);
	smlm_op_len(&r, 5, 0, RUN);
	smlm_op_halt(&r, 0);
	f = step_fixture(unit, &r);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted_bounds(call) && stack[5] == 10);
	release(f);
}

/*
 * ALLOCRN tests its room against the region's ceiling, in whole words:
 * under a limit of 28 bytes an array of 3 RUN elements, 7 words,
 * fits exactly; under limits of 27 and 24 bytes it faults with RegionLimit,
 * the bump offset unchanged and no word written, though the scratch has
 * room.  A limit of 65,540 bytes, whose low half alone would refuse it,
 * makes room for the array: the step reads the whole word.  Under limits
 * of 65,535 and of 2^32 - 1 bytes an array larger than the scratch faults
 * with RegionLimit and leaves the scratch's start map alone: the ceiling
 * never passes the scratch, and the largest limit does not wrap it.  A
 * negative length faults with Bounds first.
 */
static void
test_step_region_ceiling(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	limit;
		uint32_t	length;
		bool		fits;
		smlm_isa_fault_t fault;
	} cases[] = {
		{ .limit = 28, .length = 3, .fits = true },
		/* 41 words: past the scratch, under a limit far beyond it. */
		{ 0xFFFF, 20, false, SMLM_ISA_FAULT_REGION_LIMIT },
		{ .limit = 0x10004, .length = 3, .fits = true },
		{ UINT32_MAX, 20, false, SMLM_ISA_FAULT_REGION_LIMIT },
		{ 27, 3, false, SMLM_ISA_FAULT_REGION_LIMIT },
		{ 24, 3, false, SMLM_ISA_FAULT_REGION_LIMIT },
		{ 0, 1, false, SMLM_ISA_FAULT_BOUNDS },
	};
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		smlm_asm_t p = { .size = 0 };

		emit_enter(&p, cases[i].limit);
		smlm_op_li(&p, 1, cases[i].length);
		/* The last case's length, 1 - 2. */
		if (i + 1 == sizeof(cases) / sizeof(cases[0])) {
			smlm_op_li(&p, 2, 2);
			smlm_op_sub(&p, 1, 2);
		}
		smlm_op_allocrn(&p, 0, 1, RUN);
		smlm_op_halt(&p, 0);
		f = step_fixture(unit, &p);
		memset(f->block + SCRATCH_AT, 0xA5, SCRATCH_WORDS * 4);
		f->block[SCRATCH_MAP_AT] = 0;
		call = run_steps(unit, f, f->objects, stack);
		if (cases[i].fits)
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
			    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
			    SCRATCH_AT + 7);
		else
			SMLM_CHECK(unit, faulted(call, cases[i].fault) &&
			    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
			    SCRATCH_AT &&
			    f->block[SCRATCH_AT] == 0xA5A5A5A5 &&
			    f->block[SCRATCH_MAP_AT] == 0);
		release(f);
	}
}

/*
 * A limit of 2^32 - 1 bytes above a bump offset that is not zero keeps the
 * old ceiling and does not wrap: under a limit of 64 bytes an array of 3
 * RUN elements, 7 words, moves the bump offset to 28; two nested ENTERs of
 * the largest limit leave the ceiling at 64, so a second such array fits
 * and a third faults with RegionLimit.  A sum that wrapped would set the
 * ceiling to 27, below the bump offset, and refuse the second array.
 */
static void
test_step_region_limit_no_wrap(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	emit_enter(&p, 64);
	smlm_op_li(&p, 1, 3);
	smlm_op_allocrn(&p, 0, 1, RUN);
	emit_enter(&p, UINT32_MAX);
	emit_enter(&p, UINT32_MAX);
	smlm_op_allocrn(&p, 4, 1, RUN);
	smlm_op_allocrn(&p, 5, 1, RUN);
	smlm_op_halt(&p, 0);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted(call, SMLM_ISA_FAULT_REGION_LIMIT) &&
	    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) == SCRATCH_AT + 14);
	release(f);
}

/*
 * ALLOCR places a PAIR, 3 words, in the innermost region: its fields read
 * back, the scratch's frontier moves past it and the heap's does not move,
 * since a region allocation takes nothing from the heap.  Under a limit of
 * 11 bytes,
 * two whole words, it faults with RegionLimit, the frontier unchanged and
 * no word written; with no object memory, RegionLimit.
 */
static void
test_step_region_fixed(smlm_unit_t *unit)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(PAIR) };
	uint32_t stack[STEP_SLOTS];
	uint32_t value;
	smlm_call_t call;
	fixture_t *f;

	for (uint32_t limit = 12; limit >= 11; limit--) {
		smlm_asm_t p = { .size = 0 };

		emit_enter(&p, limit);
		smlm_op_li(&p, 1, 0x55);
		smlm_op_li(&p, 2, 0);
		smlm_op_allocr(&p, 0, 1, PAIR);
		smlm_op_halt(&p, 0);
		f = step_fixture(unit, &p);
		memset(f->block + SCRATCH_AT, 0xA5, SCRATCH_WORDS * 4);
		f->block[SCRATCH_MAP_AT] = 0;
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
		    HEAP_AT);
		if (limit == 12) {
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
			    call.value == 4 * SCRATCH_AT);
			SMLM_CHECK(unit, smlm_frontier(f->objects,
			    SMLM_SPACE_SCRATCH) == SCRATCH_AT + 3);
			SMLM_CHECK(unit, smlm_object_load(f->objects, call.value,
			    &access, 0, &value) && value == 0x55);
		} else
			SMLM_CHECK(unit,
			    faulted(call, SMLM_ISA_FAULT_REGION_LIMIT) &&
			    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
			    SCRATCH_AT && f->block[SCRATCH_AT] == 0xA5A5A5A5 &&
			    f->block[SCRATCH_MAP_AT] == 0);
		release(f);
	}

	{
		smlm_asm_t p = { .size = 0 };

		smlm_op_allocr(&p, 0, 1, PAIR);
		smlm_op_halt(&p, 0);
		f = step_fixture(unit, &p);
		call = run_steps(unit, f, NULL, stack);
		SMLM_CHECK(unit, faulted(call, SMLM_ISA_FAULT_REGION_LIMIT));
		release(f);
	}
}

/*
 * TRYALLOCRN is ALLOCRN, checked: under a limit of 28 bytes an array of 3 RUN
 * elements, 7 words, is created; under a limit of 27 bytes its slot A
 * becomes null,
 * the NONE, and the process goes on, the frontier unchanged and no word or
 * start bit written; a negative length faults with Bounds even under
 * a limit of 0 bytes, where there is no room either.
 */
static void
test_step_region_checked(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	limit;
		uint32_t	length;
	} cases[] = { { 28, 3 }, { 27, 3 }, { 0, 0 } };
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		smlm_asm_t p = { .size = 0 };

		emit_enter(&p, cases[i].limit);
		smlm_op_li(&p, 0, 0x1234);
		smlm_op_li(&p, 1, cases[i].length);
		/* The last case's length, 0 - 1. */
		if (i == 2) {
			smlm_op_li(&p, 2, 1);
			smlm_op_sub(&p, 1, 2);
		}
		smlm_op_tryallocrn(&p, 0, 1, RUN);
		smlm_op_halt(&p, 0);
		f = step_fixture(unit, &p);
		memset(f->block + SCRATCH_AT, 0xA5, SCRATCH_WORDS * 4);
		f->block[SCRATCH_MAP_AT] = 0;
		call = run_steps(unit, f, f->objects, stack);
		if (i == 0)
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
			    call.value == 4 * SCRATCH_AT &&
			    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
			    SCRATCH_AT + 7);
		else if (i == 1)
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
			    call.value == 0 &&
			    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
			    SCRATCH_AT && f->block[SCRATCH_AT] == 0xA5A5A5A5 &&
			    f->block[SCRATCH_MAP_AT] == 0);
		else
			SMLM_CHECK(unit, faulted_bounds(call) &&
			    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
			    SCRATCH_AT);
		release(f);
	}
}

/*
 * A process without object memory has no heap and no scratch, yet ALLOCN,
 * ALLOCRN and TRYALLOCRN validate the length before any room, as with
 * object memory: a negative length faults with Bounds and one far above
 * the element payload limit with ObjectTooLarge, for each; a length of 1
 * finds no room, so ALLOCN faults with HeapLimit, ALLOCRN with RegionLimit
 * and TRYALLOCRN answers null.
 */
static void
test_step_create_without_objects(smlm_unit_t *unit)
{
	enum op { ALLOCN, ALLOCRN, TRYALLOCRN };
	enum length { ONE, MINUS_ONE, HUGE };
	static const struct {
		enum op		op;
		enum length	length;
		/* Halts with null in A, else faults with fault. */
		bool		none;
		smlm_isa_fault_t fault;
	} cases[] = {
		{ ALLOCN, ONE, .fault = SMLM_ISA_FAULT_HEAP_LIMIT },
		{ ALLOCN, MINUS_ONE, .fault = SMLM_ISA_FAULT_BOUNDS },
		{ ALLOCN, HUGE, .fault = SMLM_ISA_FAULT_OBJECT_TOO_LARGE },
		{ ALLOCRN, ONE, .fault = SMLM_ISA_FAULT_REGION_LIMIT },
		{ ALLOCRN, MINUS_ONE, .fault = SMLM_ISA_FAULT_BOUNDS },
		{ ALLOCRN, HUGE, .fault = SMLM_ISA_FAULT_OBJECT_TOO_LARGE },
		{ TRYALLOCRN, ONE, .none = true },
		{ TRYALLOCRN, MINUS_ONE, .fault = SMLM_ISA_FAULT_BOUNDS },
		{ TRYALLOCRN, HUGE, .fault = SMLM_ISA_FAULT_OBJECT_TOO_LARGE },
	};
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		smlm_asm_t p = { .size = 0 };

		smlm_op_li(&p, 0, 0x1234);
		switch (cases[i].length) {
		case ONE:
			smlm_op_li(&p, 1, 1);
			break;
		case MINUS_ONE:
			smlm_op_li(&p, 1, 1);
			smlm_op_li(&p, 2, 2);
			smlm_op_sub(&p, 1, 2);
			break;
		case HUGE:
			/* 0x7FFF0000, positive. */
			smlm_op_li(&p, 1, 0x7FFF);
			smlm_op_shl(&p, 1, 15);
			smlm_op_shl(&p, 1, 1);
			break;
		}
		switch (cases[i].op) {
		case ALLOCN:
			smlm_op_allocn(&p, 0, 1, RUN);
			break;
		case ALLOCRN:
			smlm_op_allocrn(&p, 0, 1, RUN);
			break;
		case TRYALLOCRN:
			smlm_op_tryallocrn(&p, 0, 1, RUN);
			break;
		}
		smlm_op_halt(&p, 0);
		f = step_fixture(unit, &p);
		call = run_steps(unit, f, NULL, stack);
		if (cases[i].none)
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
			    call.value == 0);
		else
			SMLM_CHECK(unit, faulted(call, cases[i].fault));
		release(f);
	}
}

/*
 * A LEAVE in the debug profile writes SMLM_REGION_POISON into every word
 * its region released, an array of 3 RUN elements, 7 words, and no word
 * beyond; in every other build it writes nothing, so the array's words
 * keep their values.
 */
static void
test_step_region_poisoning(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	bool poisoned = true;
	bool kept = false;
	smlm_call_t call;
	fixture_t *f;

	emit_enter(&p, 64);
	smlm_op_li(&p, 1, 3);
	smlm_op_li(&p, 2, 0x77);
	smlm_op_li(&p, 3, 0);
	smlm_op_allocrn(&p, 0, 1, RUN);
	smlm_op_leave(&p);
	smlm_op_halt(&p, 0);
	f = step_fixture(unit, &p);
	memset(f->block + SCRATCH_AT, 0xA5, SCRATCH_WORDS * 4);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) == SCRATCH_AT);
	for (uint32_t w = SCRATCH_AT; w < SCRATCH_AT + 7; w++) {
		poisoned = poisoned && f->block[w] == SMLM_REGION_POISON;
		kept = kept || f->block[w] == 0x77;
	}
#ifdef SMLM_PROFILE_DEBUG
	SMLM_CHECK(unit, poisoned && !kept);
#else
	SMLM_CHECK(unit, !poisoned && kept);
#endif
	SMLM_CHECK(unit, f->block[SCRATCH_AT + 7] == 0xA5A5A5A5);
	release(f);
}

/*
 * Nested regions: LEAVE releases its own region's objects and nothing
 * else.  X (3 RUN elements, 7 words) in the outer region, Y in the inner;
 * after the inner LEAVE, Z takes Y's words, X still holds its values and
 * the frontier is X's end plus Z's size.
 */
static void
test_step_region_nested(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(RUN) };
	uint32_t stack[STEP_SLOTS];
	uint32_t value;
	smlm_call_t call;
	fixture_t *f;

	emit_enter(&p, 128);
	smlm_op_li(&p, 1, 3);
	smlm_op_li(&p, 2, 0x11);
	smlm_op_allocrn(&p, 0, 1, RUN);
	emit_enter(&p, 64);
	smlm_op_li(&p, 2, 0x22);
	smlm_op_allocrn(&p, 4, 1, RUN);
	smlm_op_leave(&p);
	smlm_op_li(&p, 2, 0x33);
	smlm_op_allocrn(&p, 5, 1, RUN);
	smlm_op_halt(&p, 0);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * SCRATCH_AT &&
	    stack[4] == 4 * (SCRATCH_AT + 7) && stack[5] == stack[4]);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) ==
	    SCRATCH_AT + 14);
	SMLM_CHECK(unit, smlm_object_load(f->objects, 4 * SCRATCH_AT, &access,
	    4, &value) && value == 0x11);
	SMLM_CHECK(unit, smlm_object_load(f->objects, stack[5], &access, 0,
	    &value) && value == 0x33);
	release(f);
}

/*
 * A creation pending at one ALLOC, reached by another.  The test begins BIG's
 * creation as the ALLOC that the JMP passes over, and writes its first
 * chunk.  The ALLOC after it finds a creation that it did not
 * begin: it writes nothing and faults with Bounds, the frontier and the
 * heap's words as the first chunk left them.
 */
static void
test_step_alloc_other_owner(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t source[BIG_WORDS] = { 0 };
	uint32_t heap[HEAP_WORDS];
	smlm_owner_t owner = { .kind = SMLM_PENDING_CREATION };
	smlm_label_t jump, other = smlm_asm_label(&p);
	smlm_process_t *process;
	smlm_object_t o;
	smlm_call_t call;
	fixture_t *f;
	smlm_start_t request = { .stack = stack,
	    .entry = smlm_function_id(0),
	    .stack_words = smlm_words(STEP_SLOTS) };

	smlm_op_reserve(&p, BIG_WORDS + 1);
	jump = smlm_asm_here(&p);
	smlm_op_jmp(&p, other);
	owner.pc = smlm_asm_next_pc(&p);
	smlm_op_alloc(&p, 0, 1, BIG);
	smlm_asm_place(&p, other);
	smlm_op_alloc(&p, 2, 0, PAIR);
	f = step_fixture(unit, &p);
	request.code = f->code;
	request.objects = f->objects;
	SMLM_CHECK(unit, smlm_process_start(&request, &f->process,
	    &process).started);
	/*
	 * The RESERVE commits first: one finding a creation pending would
	 * fault with Bounds itself, as a step that the pending operation does
	 * not name.
	 */
	call = interpret(process, smlm_fuel(row_cost(SMLM_ISA_OPCODE_RESERVE)));
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
	    smlm_process_pc(process).raw == smlm_asm_pc(&p, jump));
	SMLM_CHECK(unit, smlm_create_begin(f->objects, owner, SMLM_SPACE_HEAP,
	    smlm_shape_id(BIG), 0, BIG_WORDS) == SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_create_step(f->objects, owner, source, &o) ==
	    SMLM_CREATE_MORE);
	memcpy(heap, f->block + HEAP_AT, sizeof(heap));
	call = interpret(process, smlm_fuel(1000));
	SMLM_CHECK(unit, faulted_bounds(call));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) == HEAP_AT &&
	    memcmp(heap, f->block + HEAP_AT, sizeof(heap)) == 0);
	release(f);
}

/*
 * Element loads and stores:
 * STE writes element 1 of an array of three five-slot elements from slots
 * 10 to 14, and LDE reads it back into slots 1 to 5, over its own reference
 * and index, and element 2 into slots 20 to 24, which the store left as
 * the creation's initial value.  Each step is priced the row's cost plus
 * the element's slots: five here, one for a packed element, none for an
 * element of no slot, and a vector's through its array.
 */
static void
test_step_element_run(smlm_unit_t *unit)
{
	const uint32_t fill[5] = { 1, 2, 3, 4, 5 };
	const uint32_t shapes[4] = { FIVE, BYTES, UNITS, FROZEN };
	const uint32_t slots[4] = { 5, 1, 0, 2 };
	smlm_isa_opcode_info_t lde = { .cost = 0 };
	smlm_asm_t p = { .size = 0 }, priced = { .size = 0 };
	smlm_label_t loads[4];
	uint32_t stack[STEP_SLOTS];
	smlm_operands_t o;
	smlm_object_t run;
	smlm_call_t call;
	fixture_t *f;

	for (uint32_t i = 0; i < 5; i++)
		smlm_op_li(&p, 10 + i, 10 + i);
	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_li(&p, 2, 1);
	smlm_op_ste(&p, 10, 1, FIVE, 2);
	smlm_op_li(&p, 7, 2);
	smlm_op_li(&p, 6, FIRST_REF);
	smlm_op_lde(&p, 1, 1, FIVE, 2);
	smlm_op_lde(&p, 20, 6, FIVE, 7);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, FIVE, 3, fill, 5, &run) > 0 &&
	    smlm_object_word(&run) == FIRST_REF);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED);
	for (uint32_t i = 0; i < 5; i++)
		SMLM_CHECK(unit, stack[1 + i] == 10 + i && stack[20 + i] == 1 + i);
	release(f);

	(void)smlm_isa_opcode_lookup(SMLM_ISA_OPCODE_LDE, &lde);
	for (uint32_t i = 0; i < 4; i++) {
		loads[i] = smlm_asm_here(&priced);
		smlm_op_lde(&priced, 0, 1, shapes[i], 2);
	}
	f = step_fixture(unit, &priced);
	for (uint32_t i = 0; i < 4; i++) {
		smlm_test_operands_at(f->code, smlm_asm_pc(&priced, loads[i]),
		    &o);
		SMLM_CHECK(unit, smlm_price(f->code, SMLM_ISA_OPCODE_LDE, &o) ==
		    (uint32_t)lde.cost + slots[i]);
	}
	release(f);
}

/*
 * A packed element: STE writes only the element's low bits, and LDE gives
 * them zero-extended, a byte of 0xAB as 0xAB and not sign-extended; the
 * neighbors keep the creation's value.  The same for two-byte elements.
 */
static void
test_step_element_packed(smlm_unit_t *unit)
{
	const uint32_t byte = 0x1AB, half = 0x1ABCD;
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t bytes, halves;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_li(&p, 2, 2);
	smlm_op_li(&p, 0, 0xFF7F);
	smlm_op_ste(&p, 0, 1, BYTES, 2);
	smlm_op_lde(&p, 3, 1, BYTES, 2);
	smlm_op_li(&p, 2, 4);
	smlm_op_lde(&p, 4, 1, BYTES, 2);
	smlm_op_li(&p, 6, 4 * (HEAP_AT + 4));
	smlm_op_li(&p, 7, 1);
	smlm_op_li(&p, 0, 0x1234);
	smlm_op_ste(&p, 0, 6, HALVES, 7);
	smlm_op_lde(&p, 8, 6, HALVES, 7);
	smlm_op_li(&p, 7, 2);
	smlm_op_lde(&p, 9, 6, HALVES, 7);
	f = step_fixture(unit, &p);
	/* Five bytes: a count word and two payload words; three halves. */
	SMLM_CHECK(unit,
	    create(f, SMLM_SPACE_HEAP, BYTES, 5, &byte, 1, &bytes) > 0 &&
	    create(f, SMLM_SPACE_HEAP, HALVES, 3, &half, 1, &halves) > 0 &&
	    smlm_object_word(&halves) == 4 * (HEAP_AT + 4));
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    stack[3] == 0x7F && stack[4] == 0xAB && stack[8] == 0x1234 &&
	    stack[9] == 0xABCD);
	SMLM_CHECK(unit, f->block[HEAP_AT + 2] == 0xAB7FABAB &&
	    f->block[HEAP_AT + 3] == 0xAB);
	release(f);
}

static void	fixture_holds(smlm_unit_t *unit, bool held);

/* Starts function 0 of the fixture's code on stack. */
static smlm_process_t *
start_steps(smlm_unit_t *unit, fixture_t *f, uint32_t stack[STEP_SLOTS])
{
	smlm_process_t *process;
	smlm_start_t request = {
		.code = f->code, .objects = f->objects, .stack = stack,
		.entry = smlm_function_id(0),
		.stack_words = smlm_words(STEP_SLOTS),
		.scratch_bytes = UINT32_MAX,
	};

	fixture_holds(unit, smlm_process_start(&request, &f->process,
	    &process).started);
	return (process);
}

/*
 * An element of every form, in a heap array of three: a load of the element at
 * index gives what the object memory's own store wrote at index 1, a packed
 * one zero-extended with its top bit set, and at index 2 the creation's
 * value; a store writes what the object memory's own load reads, and leaves the
 * neighbors; and an index of 3 faults, though a packed element there still
 * lies inside the last payload word.  A vector is read through the array it
 * names.  Every access spends what smlm_price() says.  The seeded faults
 * SMLM_OBJECT_SEED_NARROW_ELEMENT, SMLM_OBJECT_SEED_SIGNED_ELEMENT and
 * SMLM_STEPS_SEED_VECTOR_OWN_FORM (test/CMakeLists.txt) fail here.
 */
enum { ELEMENT_COUNT = 3, ELEMENT_MOST = 5 };

typedef struct element_case {
	uint32_t	array, vector;	/* vector is 0 for none */
	uint32_t	slots, mask;
	smlm_isa_opcode_t	load, store;
} element_case_t;

typedef enum element_way {
	LOAD_FROM_ARRAY,
	LOAD_FROM_VECTOR,
	STORE_TO_ARRAY,
} element_way_t;

static void
check_element_access(smlm_unit_t *unit, const element_case_t *c,
    element_way_t way, uint32_t index)
{
	enum { REF = 1, INDEX = 2, TO = 3, FROM = 9 };
	const uint32_t first[ELEMENT_MOST] = { 0x5A5A, 0, 7, 8, 9 };
	const uint32_t other[ELEMENT_MOST] = { 0xC3F1, 0, 17, 18, 19 };
	const bool stores = way == STORE_TO_ARRAY;
	const smlm_isa_opcode_t op = stores ? c->store : c->load;
	const uint32_t shape = way == LOAD_FROM_VECTOR ? c->vector : c->array;
	const uint32_t value_at = c->slots == 0 ? 0 : stores ? FROM : TO;
	uint32_t stack[STEP_SLOTS] = { 0 }, read[ELEMENT_MOST], price;
	smlm_asm_t p = { .size = 0 };
	smlm_label_t access;
	smlm_object_t object;
	smlm_operands_t o;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, REF, FIRST_REF);
	smlm_op_li(&p, INDEX, index);
	for (uint32_t i = 0; i < ELEMENT_MOST; i++)
		smlm_op_li(&p, FROM + i, other[i]);
	access = smlm_asm_here(&p);
	emit_element(&p, op, value_at, REF, shape, INDEX);
	f = step_fixture(unit, &p);
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, c->array, ELEMENT_COUNT,
	    first, c->slots, &object) > 0 &&
	    smlm_object_word(&object) == FIRST_REF);
	fixture_holds(unit, stores || smlm_object_element_store(f->objects,
	    FIRST_REF, smlm_shape_id(c->array), 1, other));
	fixture_holds(unit, way != LOAD_FROM_VECTOR || smlm_freeze(f->objects,
	    FIRST_REF, smlm_shape_id(shape)));
	call = interpret(start_steps(unit, f, stack),
	    smlm_fuel(1000));
	smlm_test_operands_at(f->code, smlm_asm_pc(&p, access), &o);
	price = (2 + ELEMENT_MOST) * row_cost(SMLM_ISA_OPCODE_LI) +
	    smlm_price(f->code, op, &o);
	if (index == ELEMENT_COUNT) {
		SMLM_CHECK(unit, faulted_bounds(call) &&
		    1000 - call.left.raw == price && stack[TO] == 0);
		release(f);
		return;
	}
	price += row_cost(SMLM_ISA_OPCODE_HALT);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    1000 - call.left.raw == price);
	for (uint32_t i = 0; i < c->slots && !stores; i++)
		SMLM_CHECK(unit, stack[TO + i] ==
		    ((index == 1 ? other : first)[i] & c->mask));
	SMLM_CHECK(unit, stores || stack[TO + c->slots] == 0);
	for (uint32_t at = 0; at < ELEMENT_COUNT && stores; at++) {
		SMLM_CHECK(unit, smlm_object_element_load(f->objects, FIRST_REF,
		    smlm_shape_id(c->array), at, read));
		for (uint32_t i = 0; i < c->slots; i++)
			SMLM_CHECK(unit, read[i] ==
			    ((at == index ? other : first)[i] & c->mask));
	}
	release(f);
}

static void
test_step_element_forms(smlm_unit_t *unit)
{
	/* The rows that read the element's form from the shape. */
#define	BY_SHAPE	SMLM_ISA_OPCODE_LDE, SMLM_ISA_OPCODE_STE
	static const element_case_t cases[] = {
		{ WORDS, 0, 1, UINT32_MAX, BY_SHAPE },
		{ WORDS, 0, 1, UINT32_MAX, SMLM_ISA_OPCODE_LDEW,
		    SMLM_ISA_OPCODE_STEW },
		{ RUN, FROZEN, 2, UINT32_MAX, BY_SHAPE },
		{ RUN, FROZEN, 2, UINT32_MAX, SMLM_ISA_OPCODE_LDED,
		    SMLM_ISA_OPCODE_STED },
		{ FIVE, 0, 5, UINT32_MAX, BY_SHAPE },
		{ BYTES, TEXT, 1, 0xFF, BY_SHAPE },
		{ BYTES, TEXT, 1, 0xFF, SMLM_ISA_OPCODE_LDEB,
		    SMLM_ISA_OPCODE_STEB },
		{ HALVES, UNITS_16, 1, 0xFFFF, BY_SHAPE },
		{ HALVES, UNITS_16, 1, 0xFFFF, SMLM_ISA_OPCODE_LDEH,
		    SMLM_ISA_OPCODE_STEH },
		{ UNITS, 0, 0, 0, BY_SHAPE },
	};

	for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); c++) {
		for (uint32_t index = 0; index <= ELEMENT_COUNT; index++) {
			check_element_access(unit, &cases[c], LOAD_FROM_ARRAY,
			    index);
			check_element_access(unit, &cases[c], STORE_TO_ARRAY,
			    index);
			if (cases[c].vector != 0)
				check_element_access(unit, &cases[c],
				    LOAD_FROM_VECTOR, index);
		}
	}
#undef BY_SHAPE
}

/*
 * The objects that the fault tests' code names, in the heap from HEAP_AT:
 * an array of RUN of three elements (words HEAP_AT to HEAP_AT + 6), one of
 * UNITS of four (HEAP_AT + 7, + 8), and one of RUN of two frozen into
 * FROZEN (HEAP_AT + 9 to + 13), the heap's frontier at HEAP_AT + 14.
 */
static bool
fault_objects(fixture_t *f)
{
	smlm_object_t run, units, frozen;

	return (create(f, SMLM_SPACE_HEAP, RUN, 3, NULL, 0, &run) > 0 &&
	    create(f, SMLM_SPACE_HEAP, UNITS, 4, NULL, 0, &units) > 0 &&
	    create(f, SMLM_SPACE_HEAP, RUN, 2, NULL, 0, &frozen) > 0 &&
	    smlm_object_word(&frozen) == 4 * (HEAP_AT + 9) &&
	    smlm_freeze(f->objects, smlm_object_word(&frozen),
	    smlm_shape_id(FROZEN)) &&
	    smlm_frontier(f->objects, SMLM_SPACE_HEAP) == HEAP_AT + 14);
}

/*
 * Element rows that fault with Bounds and write nothing: an index equal to
 * the count, a negative index, an index whose product with the element's
 * slots wraps to 0, an element of no slot at its count, a store into a
 * frozen array under the array's shape, a load and a store under another
 * array shape, and a reference that names no object (null, an interior
 * word).  Each program writes 77 to slot 0, the load's destination.  The
 * seeded fault SMLM_OBJECT_SEED_NO_ELEMENT_BOUND (test/CMakeLists.txt)
 * drops the index test, which the first three cases then pass.
 */
static void
test_step_element_faults(smlm_unit_t *unit)
{
	static const struct {
		smlm_isa_opcode_t	op;
		uint32_t		shape, ref, index;
	} cases[] = {
		{ SMLM_ISA_OPCODE_LDE, RUN, FIRST_REF, 3 },
		{ SMLM_ISA_OPCODE_LDE, RUN, FIRST_REF, UINT32_MAX },
		{ SMLM_ISA_OPCODE_LDE, RUN, FIRST_REF, UINT32_C(0x80000000) },
		{ SMLM_ISA_OPCODE_STE, RUN, FIRST_REF, UINT32_C(0x80000000) },
		{ SMLM_ISA_OPCODE_LDE, UNITS, 4 * (HEAP_AT + 7), 4 },
		{ SMLM_ISA_OPCODE_STE, RUN, 4 * (HEAP_AT + 9), 0 },
		{ SMLM_ISA_OPCODE_LDE, FIVE, FIRST_REF, 0 },
		{ SMLM_ISA_OPCODE_LDEW, WORDS, FIRST_REF, 0 },
		{ SMLM_ISA_OPCODE_STEW, WORDS, FIRST_REF, 0 },
		{ SMLM_ISA_OPCODE_LDEW, WORDS, 0, 0 },
		{ SMLM_ISA_OPCODE_STEW, WORDS, 0, 0 },
		{ SMLM_ISA_OPCODE_LDED, RUN, FIRST_REF, 3 },
		{ SMLM_ISA_OPCODE_STED, RUN, FIRST_REF, 3 },
		{ SMLM_ISA_OPCODE_LDED, RUN, FIRST_REF, UINT32_C(0x80000000) },
		{ SMLM_ISA_OPCODE_STED, RUN, FIRST_REF, UINT32_C(0x80000000) },
		{ SMLM_ISA_OPCODE_STED, RUN, 4 * (HEAP_AT + 9), 0 },
		{ SMLM_ISA_OPCODE_LDED, RUN, FIRST_REF + 4, 0 },
		{ SMLM_ISA_OPCODE_STED, RUN, FIRST_REF + 4, 0 },
		{ SMLM_ISA_OPCODE_LDED, RUN, 0, 0 },
		{ SMLM_ISA_OPCODE_LDEB, BYTES, FIRST_REF, 0 },
		{ SMLM_ISA_OPCODE_STEB, BYTES, FIRST_REF, 0 },
		{ SMLM_ISA_OPCODE_STEB, BYTES, 0, 0 },
		{ SMLM_ISA_OPCODE_LDE, RUN, 0, 0 },
		{ SMLM_ISA_OPCODE_LDE, RUN, FIRST_REF + 4, 0 },
		{ SMLM_ISA_OPCODE_STE, RUN, FIRST_REF + 4, 0 },
	};
	uint32_t stack[STEP_SLOTS], before[HEAP_WORDS];
	smlm_call_t call;
	fixture_t *f;

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		smlm_asm_t p = { .size = 0 };

		smlm_op_li(&p, 0, 77);
		smlm_op_li(&p, 1, cases[i].ref & 0xFFFF);
		smlm_op_li(&p, 2, cases[i].index & 0xFFFF);
		smlm_op_li(&p, 3, cases[i].index >> 16);
		/* Slot 2 becomes the index: its high half shifted in. */
		smlm_op_shl(&p, 3, 15);
		smlm_op_shl(&p, 3, 1);
		smlm_op_or(&p, 2, 3);
		emit_element(&p, cases[i].op, 0, 1, cases[i].shape, 2);
		f = step_fixture(unit, &p);
		SMLM_CHECK(unit, fault_objects(f));
		/* The scalar of an element looks like the header of a RUN. */
		f->block[FIRST_REF / 4 + 1] = header(RUN, 2);
		memcpy(before, &f->block[HEAP_AT], sizeof(before));
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77 &&
		    stack[2] == cases[i].index &&
		    memcmp(before, &f->block[HEAP_AT], sizeof(before)) == 0);
		release(f);
	}
}

/*
 * STEH, LDEH and LDEHS at the sum, modulo 2^32, of a slot and a constant, over
 * an array of four elements of two bytes: the store takes the low half of its
 * slot, the loads give it zero-extended and with its sign.  A sum that names no
 * element faults with Bounds and writes nothing.
 */
static void
test_step_moved_index(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	index;
		int32_t		addend;
		bool		there;
	} cases[] = {
		{ 0, 0, true }, { 3, 0, true }, { 2, 1, true }, { 4, -1, true },
		{ 130, -128, true }, { UINT32_MAX, 1, true },
		{ UINT32_MAX - 125, 127, true }, { 4, 0, false },
		{ 3, 1, false }, { 0, -1, false }, { INT32_MAX, 1, false },
		{ UINT32_C(1) << 31, -1, false }, { UINT32_C(1) << 31, 0, false },
	};
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	smlm_object_t halves;
	fixture_t *f;

	for (size_t c = 0; c < 3 * sizeof(cases) / sizeof(cases[0]); c++) {
		const uint32_t index = cases[c / 3].index;
		const int32_t addend = cases[c / 3].addend;
		smlm_asm_t p = { .size = 0 };

		smlm_op_li(&p, 0, 0xFF80);
		smlm_op_li(&p, 1, FIRST_REF);
		smlm_op_li(&p, 2, index & 0xFFFF);
		smlm_op_lih(&p, 2, index >> 16);
		/* The case's row first, so that it is the one that faults. */
		if (c % 3 == 1)
			smlm_op_ldeh(&p, 3, 1, HALVES, 2, addend);
		if (c % 3 == 2)
			smlm_op_ldehs(&p, 3, 1, HALVES, 2, addend);
		smlm_op_steh(&p, 0, 1, HALVES, 2, addend);
		smlm_op_ldeh(&p, 3, 1, HALVES, 2, addend);
		smlm_op_ldehs(&p, 0, 1, HALVES, 2, addend);
		f = step_fixture(unit, &p);
		SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, HALVES, 4, NULL, 0,
		    &halves) > 0 && smlm_object_word(&halves) == FIRST_REF);
		call = run_steps(unit, f, f->objects, stack);
		if (cases[c / 3].there)
			SMLM_CHECK(unit, stack[3] == 0xFF80 &&
			    stack[0] == UINT32_C(0xFFFFFF80));
		else
			SMLM_CHECK(unit, faulted_bounds(call) &&
			    stack[0] == 0xFF80 && stack[2] == index);
		release(f);
	}
}

/*
 * FREEZE: the array keeps its place, size and
 * elements and takes the vector shape, so LEN and LDE then read it under
 * FROZEN, and an element store under RUN, the array's shape, faults with
 * Bounds and writes nothing.  The freeze is priced by its row alone.
 */
static void
test_step_freeze(smlm_unit_t *unit)
{
	const uint32_t fill[2] = { 3, 0 };
	smlm_isa_opcode_info_t freeze = { .cost = 0 };
	smlm_asm_t p = { .size = 0 }, stored = { .size = 0 };
	smlm_label_t frozen;
	uint32_t stack[STEP_SLOTS];
	smlm_operands_t o;
	smlm_object_t run;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_li(&p, 2, 1);
	smlm_op_li(&p, 4, 9);
	smlm_op_ste(&p, 4, 1, RUN, 2);
	frozen = smlm_asm_here(&p);
	smlm_op_freeze(&p, 1, FROZEN);
	smlm_op_len(&p, 3, 1, FROZEN);
	smlm_op_lde(&p, 6, 1, FROZEN, 2);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, fill, 2, &run) > 0 &&
	    smlm_object_word(&run) == FIRST_REF);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    stack[3] == 2 && stack[6] == 9);
	SMLM_CHECK(unit, f->block[HEAP_AT] == header(FROZEN, 4) &&
	    f->block[HEAP_AT + 1] == 3 && f->block[HEAP_AT + 3] == 9 &&
	    smlm_frontier(f->objects, SMLM_SPACE_HEAP) == HEAP_AT + 5);
	smlm_test_operands_at(f->code, smlm_asm_pc(&p, frozen), &o);
	(void)smlm_isa_opcode_lookup(SMLM_ISA_OPCODE_FREEZE, &freeze);
	SMLM_CHECK(unit, smlm_price(f->code, SMLM_ISA_OPCODE_FREEZE, &o) ==
	    (uint32_t)freeze.cost);
	release(f);

	smlm_op_li(&stored, 1, FIRST_REF);
	smlm_op_li(&stored, 2, 0);
	smlm_op_li(&stored, 4, 9);
	smlm_op_freeze(&stored, 1, FROZEN);
	smlm_op_ste(&stored, 4, 1, RUN, 2);
	f = step_fixture(unit, &stored);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, fill, 2, &run) > 0 &&
	    smlm_object_word(&run) == FIRST_REF);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, faulted_bounds(call) &&
	    f->block[HEAP_AT] == header(FROZEN, 4) && f->block[HEAP_AT + 1] == 3);
	release(f);
}

/*
 * FREEZE faults with Bounds and changes nothing where the resolver refuses
 * its reference under the array shape that FROZEN names: null, an interior
 * word, an array of another shape, the vector already frozen, and storage
 * at the heap's frontier.  The seeded fault SMLM_OBJECT_SEED_FREEZE_ANY_OBJECT
 * (test/CMakeLists.txt) accepts any object of the table: the third case then
 * rewrites the other array's header, and the fourth commits without a fault.
 */
static void
test_step_freeze_faults(smlm_unit_t *unit)
{
	static const uint32_t refs[] = {
		0, FIRST_REF + 4, 4 * (HEAP_AT + 7), 4 * (HEAP_AT + 9),
		4 * (HEAP_AT + 14),
	};
	uint32_t stack[STEP_SLOTS], before[HEAP_WORDS];
	smlm_call_t call;
	fixture_t *f;

	for (size_t i = 0; i < sizeof(refs) / sizeof(refs[0]); i++) {
		smlm_asm_t p = { .size = 0 };

		smlm_op_li(&p, 1, refs[i]);
		smlm_op_freeze(&p, 1, FROZEN);
		f = step_fixture(unit, &p);
		SMLM_CHECK(unit, fault_objects(f));
		memcpy(before, &f->block[HEAP_AT], sizeof(before));
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, faulted_bounds(call) &&
		    memcmp(before, &f->block[HEAP_AT], sizeof(before)) == 0);
		release(f);
	}
}

/* Puts the image word of byte offset offset of the section in slot a. */
static void
emit_image_bytes(smlm_asm_t *p, uint32_t a, uint32_t offset)
{
	smlm_op_li(p, a, 1);
	smlm_op_shl(p, a, 15);
	smlm_op_shl(p, a, 15);
	smlm_op_shl(p, a, 1);
	smlm_op_li(p, a + 1, offset);
	smlm_op_or(p, a, a + 1);
}

/* Puts the image reference to word of the constant section in slot a. */
static void
emit_image_ref(smlm_asm_t *p, uint32_t a, uint32_t word)
{
	emit_image_bytes(p, a, 4 * word);
}

/* Puts the header of an object of shape and size in slot a. */
static void
emit_header(smlm_asm_t *p, uint32_t a, uint32_t shape, uint32_t size)
{
	smlm_op_li(p, a, shape);
	smlm_op_shl(p, a, 15);
	smlm_op_shl(p, a, 1);
	smlm_op_li(p, a + 1, size);
	smlm_op_or(p, a, a + 1);
}

/*
 * A word that names no object start faults a field load, a tag and a field
 * store with Bounds, in the heap, the scratch and the constant section, and
 * writes no slot, although the word there reads as a header of the shape
 * named: the first payload word of a pair or a cell holds one.  The start map
 * alone refuses it.  The pair itself loads and gives its tag.
 */
static void
test_step_interior_words(smlm_unit_t *unit)
{
	const uint32_t forged[2] = { header(PAIR, 2), 9 };
	const uint32_t cell[1] = { header(CELL, 1) };

	for (int c = 0; c < 11; c++) {
		const bool tag = c == 3 || c == 4 || c >= 9;
		const bool store = c == 5 || c == 6;
		const bool interior = c < 7 || c == 9;
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS] = { 0 };
		smlm_object_t o;
		smlm_call_t call;
		fixture_t *f;

		smlm_op_li(&p, 0, 77);
		/* The constant section, then the scratch, then the heap. */
		if (c == 0 || c == 3 || c == 7)
			emit_image_ref(&p, 1, interior ? 1 : 0);
		else if (c == 1 || c == 5 || c >= 8) {
			/* The object of the scratch, its payload from slot 2. */
			emit_header(&p, 2, store ? CELL : PAIR, store ? 1 : 2);
			emit_enter(&p, 16);
			smlm_op_allocr(&p, 1, 2, store ? CELL : PAIR);
			smlm_op_li(&p, 1, 4 * (SCRATCH_AT + (interior ? 1 : 0)));
		} else
			smlm_op_li(&p, 1, FIRST_REF + 4);
		if (tag)
			smlm_op_tag(&p, 0, 1);
		else if (store)
			smlm_op_stf(&p, 0, 1, CELL, 0);
		else
			smlm_op_ldf(&p, 0, 1, PAIR, 0);
		f = step_fixture(unit, &p);
		put_le(f->constants + 4, forged[0]);
		SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, store ? CELL : PAIR,
		    0, store ? cell : forged, store ? 1 : 2, &o) > 0 &&
		    smlm_object_word(&o) == FIRST_REF);
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, interior ? faulted_bounds(call) &&
		    stack[0] == 77 : call.result == SMLM_ISA_RESULT_HALTED &&
		    stack[0] == (tag ? 1 : forged[0]));
		release(f);
	}
}

/*
 * The constants of admitted code load as its section holds them: LDF of the
 * pair's first word, LEN and LDE of the vector's one element, LDE of a byte.
 */
static void
test_step_constants(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	emit_image_ref(&p, 1, 0);
	smlm_op_ldf(&p, 3, 1, PAIR, 0);
	smlm_op_ldf2(&p, 10, 1, PAIR, 0);
	smlm_op_ldf(&p, 12, 1, PAIR, 1);
	emit_image_ref(&p, 1, 6);
	smlm_op_len(&p, 4, 1, FROZEN);
	smlm_op_li(&p, 2, 0);
	smlm_op_lde(&p, 5, 1, FROZEN, 2);
	emit_image_ref(&p, 7, 11);
	smlm_op_li(&p, 8, 2);
	smlm_op_lde(&p, 9, 7, TEXT, 8);
	smlm_op_li(&p, 0, 0);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    stack[3] == 7 && stack[4] == 1 && stack[5] == 5 && stack[6] == 0 &&
	    stack[9] == 0xC2 && stack[10] == 7 && stack[11] == stack[12]);
	release(f);
}

/*
 * A constant section at an odd address reads as one at a word's: the field, the
 * tag, the length and the elements of its objects, and Bounds for its interior
 * word, the word past its end and a word that is no multiple of four.
 */
static void
test_step_odd_constants(smlm_unit_t *unit)
{
	static const uint32_t refused[] = { 4, 4 * CONSTANT_WORDS, 2 };

	for (size_t c = 0; c < 2 * 4; c++) {
		const size_t bad = c / 2;
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS] = { 0 };
		smlm_call_t call;
		fixture_t *f;

		emit_image_ref(&p, 1, 0);
		smlm_op_ldf(&p, 3, 1, PAIR, 0);
		smlm_op_tag(&p, 6, 1);
		smlm_op_ldf2(&p, 17, 1, PAIR, 0);
		emit_image_ref(&p, 1, 6);
		smlm_op_len(&p, 4, 1, FROZEN);
		/* Its element 0, by the index in slot 2. */
		smlm_op_li(&p, 2, 0);
		smlm_op_lde(&p, 7, 1, FROZEN, 2);
		smlm_op_lded(&p, 13, 1, FROZEN, 2);
		emit_image_ref(&p, 9, 11);
		smlm_op_li(&p, 10, 2);
		smlm_op_lde(&p, 11, 9, TEXT, 10);
		smlm_op_ldeb(&p, 15, 9, TEXT, 10);
		if (bad < 3) {
			emit_image_bytes(&p, 1, refused[bad]);
			smlm_op_ldf(&p, 5, 1, PAIR, 0);
		}
		constants_odd = c % 2 == 0;
		f = step_fixture(unit, &p);
		constants_odd = false;
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, bad < 3 ? faulted_bounds(call) :
		    call.result == SMLM_ISA_RESULT_HALTED);
		SMLM_CHECK(unit, stack[3] == 7 && stack[4] == 1 &&
		    stack[5] == 0 && stack[6] == 1 && stack[7] == 5 &&
		    stack[8] == 0 && stack[11] == 0xC2 &&
		    stack[13] == 5 && stack[14] == 0 && stack[15] == 0xC2 &&
		    stack[17] == 7 && stack[18] == 0);
		release(f);
	}
}

/*
 * The rows of two-word and byte elements on arrays of the scratch, which lie
 * outside the near spaces: each loads what it stored at index 1, and the
 * creation's value at index 0.
 */
static void
test_step_scratch_elements(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	emit_enter(&p, SCRATCH_WORDS * SMLM_IMAGE_WORD_BYTES);
	smlm_op_li(&p, 2, 3);
	smlm_op_li(&p, 3, 7);
	smlm_op_li(&p, 4, 0);
	smlm_op_allocrn(&p, 1, 2, RUN);
	smlm_op_allocrn(&p, 5, 2, BYTES);
	smlm_op_li(&p, 6, 1);
	smlm_op_li(&p, 7, 0);
	smlm_op_li(&p, 8, 0x1AB);
	smlm_op_li(&p, 9, 0);
	smlm_op_sted(&p, 8, 1, RUN, 6);
	smlm_op_steb(&p, 8, 5, BYTES, 6);
	smlm_op_lded(&p, 10, 1, RUN, 6);
	smlm_op_lded(&p, 12, 1, RUN, 7);
	smlm_op_ldeb(&p, 14, 5, BYTES, 6);
	smlm_op_ldeb(&p, 16, 5, BYTES, 7);
	f = step_fixture(unit, &p);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK(unit, stack[1] == 4 * SCRATCH_AT && stack[10] == 0x1AB &&
	    stack[11] == 0 && stack[12] == 7 && stack[13] == 0 &&
	    stack[14] == 0xAB && stack[16] == 7);
	release(f);
}

/*
 * A load of two words over its own reference and index, which it has read
 * before it writes either.
 */
static void
test_step_pair_over_operands(smlm_unit_t *unit)
{
	const uint32_t fill[2] = { 7, 0 };
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_object_t run;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, FIRST_REF);
	smlm_op_li(&p, 2, 1);
	smlm_op_lded(&p, 1, 1, RUN, 2);
	f = step_fixture(unit, &p);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, fill, 2, &run) > 0);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    stack[1] == 7 && stack[2] == 0);
	release(f);
}

/*
 * A store, an element store and a freeze whose reference names a constant
 * fault with Bounds and write nothing, neither in the section nor in the
 * block: STF under the cell shape into the image's pair, STE under RUN and
 * FREEZE to FROZEN on the image's vector.  The seeded fault
 * SMLM_OBJECT_SEED_WRITE_IMAGE lets the writing funnel take an object of
 * the section past its shape tests too (admission and the shapes a write
 * accepts refuse every constant already), and each step then writes into
 * the block.
 */
static void
test_step_constant_writes_fault(smlm_unit_t *unit)
{
	uint8_t constants[sizeof(((fixture_t *)0)->constants)];
	uint32_t stack[STEP_SLOTS], before[STACK_AT];
	smlm_call_t call;
	fixture_t *f;

	for (int i = 0; i < 6; i++) {
		smlm_asm_t p = { .size = 0 };

		smlm_op_li(&p, 0, 42);
		smlm_op_li(&p, 4, 43);
		if (i == 0 || i > 2) {
			emit_image_ref(&p, 1, 0);
			emit_field(&p, i == 0 ? SMLM_ISA_OPCODE_STF : i == 3 ?
			    SMLM_ISA_OPCODE_STF2 : i == 4 ?
			    SMLM_ISA_OPCODE_STF3 : SMLM_ISA_OPCODE_ADDOF, 0,
			    i == 0 || i == 5 ? CELL : BIG, 0);
		} else {
			emit_image_ref(&p, 1, 6);
			smlm_op_li(&p, 2, 0);
			if (i == 1)
				smlm_op_ste(&p, 4, 1, RUN, 2);
			else
				smlm_op_freeze(&p, 1, FROZEN);
		}
		f = step_fixture(unit, &p);
		memcpy(constants, f->constants, sizeof(constants));
		memcpy(before, f->block, sizeof(before));
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, faulted_bounds(call));
		SMLM_CHECK(unit,
		    memcmp(constants, f->constants, sizeof(constants)) == 0);
		SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) == 0);
		release(f);
	}
}

/*
 * The closure call tests run code of two functions.  Function 0, the one
 * CLOSURE's shape names, is the callee: it returns in its slot 0 the word
 * its closure captured plus its slot 1, the argument.  Function 1, the
 * caller, is the test's code, which runs in a frame of STEP_SLOTS slots
 * and calls through the closure in slot CALL_CLOSURE with the argument in
 * the slot above it: CALLC writes its record into the slot below the
 * closure, and TAILCALLC moves the closure and the argument.
 */
#define	CALL_CLOSURE	2
#define	CALL_ARGUMENT	(CALL_CLOSURE + 1)

/*
 * Begins the code with the callee, function 0; gives the entry of the caller,
 * whose code follows.
 */
static smlm_label_t
begin_calls(smlm_asm_t *p)
{
	smlm_op_ldf(p, 2, 0, CLOSURE, 0);
	smlm_op_add(p, 2, 1);
	smlm_op_ret(p, 2, 1);
	return (smlm_asm_here(p));
}

/*
 * Ends the code begin_calls began with HALT r0, fills table with the two
 * function words (the callee at entry 0 with last slot callee_last, the
 * caller at entry caller with STEP_SLOTS slots) and returns the object
 * memory of the code.
 */
static fixture_t *
calls_fixture(smlm_unit_t *unit, smlm_asm_t *p, smlm_label_t caller,
    uint8_t table[8], uint32_t callee_last)
{
	smlm_op_halt(p, 0);
	put_le(table, field(SMLM_IMAGE_WORD_FIELD_ENTRY, 0) |
	    field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, callee_last));
	put_le(table + 4,
	    field(SMLM_IMAGE_WORD_FIELD_ENTRY, smlm_asm_pc(p, caller)) |
	    field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, STEP_SLOTS - 1));
	return (fixture_of(unit, SMLM_ISA_ROLE_TEST, table, 8, p->bytes,
	    smlm_asm_finish(p)));
}

/*
 * Puts ref in slot a: a word of the heap by LI, an image word through
 * emit_image_ref, which uses slot a + 1 too.
 */
static void
emit_ref(smlm_asm_t *p, uint32_t a, uint32_t ref)
{
	if (ref >> 31 != 0)
		emit_image_ref(p, a, (ref & ~(UINT32_C(1) << 31)) / 4);
	else
		smlm_op_li(p, a, ref);
}

/*
 * The closure call of the tests: CALLC with its record below the closure
 * when tail is false, else TAILCALLC of the closure and the argument.
 */
static void
emit_closure_call(smlm_asm_t *p, bool tail)
{
	if (tail)
		smlm_op_tailcallc(p, CALL_CLOSURE, 2);
	else
		smlm_op_callc(p, CALL_CLOSURE - 1);
}

/*
 * The caller's code before its closure call: 77 in slots 0 and 1, which a
 * call that faults leaves there, the closure word ref and the argument 2.
 */
static void
emit_call_setup(smlm_asm_t *p, uint32_t ref)
{
	smlm_op_li(p, 0, 77);
	smlm_op_li(p, 1, 77);
	emit_ref(p, CALL_CLOSURE, ref);
	smlm_op_li(p, CALL_ARGUMENT, 2);
}

/*
 * CALLC calls the closure with the argument 2, and the callee's result
 * comes back in the closure's slot.  TAILCALLC moves the closure and the
 * argument to slots 0 and 1, and the callee returns from the entry frame
 * with its result in stack word 0.  Each calls a closure that ALLOC makes
 * under CLOSURE, capturing 40, and the closure of the constant section,
 * which captures 5.  CALLC is priced by its row; the price of TAILCALLC
 * adds its count B.
 */
static void
test_step_closure_calls(smlm_unit_t *unit)
{
	uint8_t table[8];
	uint32_t stack[STEP_SLOTS];
	smlm_operands_t o;
	smlm_call_t call;
	fixture_t *f;

	for (int i = 0; i < 4; i++) {
		smlm_asm_t p = { .size = 0 };
		smlm_label_t caller, at;
		bool tail = i & 1, constant = i & 2;
		uint32_t want = (constant ? 5 : 40) + 2;
		smlm_isa_opcode_t op = tail ? SMLM_ISA_OPCODE_TAILCALLC :
		    SMLM_ISA_OPCODE_CALLC;

		caller = begin_calls(&p);
		if (constant)
			emit_image_ref(&p, CALL_CLOSURE, 9);
		else {
			smlm_op_li(&p, 4, 40);
			smlm_op_reserve(&p, 2);
			smlm_op_alloc(&p, CALL_CLOSURE, 4, CLOSURE);
		}
		smlm_op_li(&p, CALL_ARGUMENT, 2);
		at = smlm_asm_here(&p);
		emit_closure_call(&p, tail);
		smlm_op_halt(&p, CALL_CLOSURE);
		f = calls_fixture(unit, &p, caller, table, 2);
		call = run_function(unit, f, f->objects, stack, 1);
		SMLM_CHECK(unit, tail ?
		    call.result == SMLM_ISA_RESULT_RETURNED && stack[0] == want :
		    call.result == SMLM_ISA_RESULT_HALTED && call.value == want);
		smlm_test_operands_at(f->code, smlm_asm_pc(&p, at), &o);
		SMLM_CHECK(unit, smlm_price(f->code, op, &o) ==
		    row_cost(op) + (tail ? 2 : 0));
		release(f);
	}
}

/*
 * A closure call faults with Bounds, writing no slot and no object, where
 * the resolver refuses its word for a closure call: null, a word inside an
 * object, an array of the heap, the pair of the constant section and
 * storage at the heap's frontier; and in a process with no object memory,
 * the closure of the constant section.  Slots 0 and 1 keep 77: CALLC's
 * record and TAILCALLC's moved words are not written.  The seeded fault
 * SMLM_OBJECT_SEED_CALL_ANY_OBJECT accepts any object of the table: the
 * array and the pair are then called, and the record is written.
 */
static void
test_step_closure_call_faults(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	ref;
		bool		objects;
	} cases[] = {
		{ 0, true }, { FIRST_REF + 4, true }, { FIRST_REF, true },
		{ IMAGE(0), true }, { 4 * (HEAP_AT + 14), true },
		{ IMAGE(9), false },
	};
	uint8_t table[8];
	uint32_t stack[STEP_SLOTS], before[HEAP_WORDS];
	smlm_call_t call;
	fixture_t *f;

	for (size_t i = 0; i < 2 * sizeof(cases) / sizeof(cases[0]); i++) {
		smlm_asm_t p = { .size = 0 };
		smlm_label_t caller;
		bool tail = i & 1;
		uint32_t ref = cases[i / 2].ref;

		caller = begin_calls(&p);
		emit_call_setup(&p, ref);
		emit_closure_call(&p, tail);
		f = calls_fixture(unit, &p, caller, table, 2);
		SMLM_CHECK(unit, fault_objects(f));
		memcpy(before, &f->block[HEAP_AT], sizeof(before));
		call = run_function(unit, f,
		    cases[i / 2].objects ? f->objects : NULL, stack, 1);
		SMLM_CHECK(unit, faulted_bounds(call) && stack[0] == 77 &&
		    stack[1] == 77 && stack[CALL_CLOSURE] == ref &&
		    memcmp(before, &f->block[HEAP_AT], sizeof(before)) == 0);
		release(f);
	}
}

/*
 * A closure call runs when its callee's frame ends exactly at the end of
 * the stack and faults with StackLimit, writing nothing, when the frame
 * is one slot larger: STEP_SLOTS - 3 is the last slot of a callee that
 * fits above CALLC's record (its frame starts at the closure's slot), and
 * STEP_SLOTS - 1 that of one in TAILCALLC's entry frame.  The word is
 * resolved first: null faults with Bounds even where the frame would not
 * fit.
 */
static void
test_step_closure_call_stack_limit(smlm_unit_t *unit)
{
	static const struct {
		bool		tail;
		uint32_t	ref, callee_last;
		smlm_isa_result_t result;
		smlm_isa_fault_t fault;
	} cases[] = {
		{ false, IMAGE(9), STEP_SLOTS - 3, SMLM_ISA_RESULT_HALTED, 0 },
		{ false, IMAGE(9), STEP_SLOTS - 2, SMLM_ISA_RESULT_FAULTED,
		    SMLM_ISA_FAULT_STACK_LIMIT },
		{ false, 0, STEP_SLOTS, SMLM_ISA_RESULT_FAULTED,
		    SMLM_ISA_FAULT_BOUNDS },
		{ true, IMAGE(9), STEP_SLOTS - 1, SMLM_ISA_RESULT_RETURNED, 0 },
		{ true, IMAGE(9), STEP_SLOTS, SMLM_ISA_RESULT_FAULTED,
		    SMLM_ISA_FAULT_STACK_LIMIT },
		{ true, 0, STEP_SLOTS, SMLM_ISA_RESULT_FAULTED,
		    SMLM_ISA_FAULT_BOUNDS },
	};
	uint8_t table[8];
	uint32_t stack[STEP_SLOTS];
	smlm_call_t call;
	fixture_t *f;

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		smlm_asm_t p = { .size = 0 };
		smlm_label_t caller = begin_calls(&p);

		emit_call_setup(&p, cases[i].ref);
		emit_closure_call(&p, cases[i].tail);
		smlm_op_halt(&p, CALL_CLOSURE);
		f = calls_fixture(unit, &p, caller, table,
		    cases[i].callee_last);
		call = run_function(unit, f, f->objects, stack, 1);
		if (cases[i].result == SMLM_ISA_RESULT_FAULTED)
			SMLM_CHECK(unit, faulted(call, cases[i].fault) &&
			    stack[0] == 77 && stack[1] == 77);
		else
			SMLM_CHECK(unit, call.result == cases[i].result &&
			    (cases[i].tail ? stack[0] : call.value) == 5 + 2);
		release(f);
	}
}

/* ------------------------------------------------------------ collector */

/*
 * The tables that admitted code of two functions borrows for as long as it
 * lives: its function table, and a root-map table of up to four entries,
 * each a key and its bits.
 */
typedef struct maps maps_t;

struct maps {
	uint8_t		functions[8];
	uint8_t		bytes[4 * SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES];
	size_t		count;
};

/*
 * Adds the entry for window 0 at the next instruction of p; a fifth entry
 * ends the test program.
 */
static void
map_here(maps_t *m, const smlm_asm_t *p, uint32_t bits)
{
	uint8_t *at;

	if (m->count >= sizeof(m->bytes) / SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES)
		abort();
	at = m->bytes + m->count++ * SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES;

	put_le(at, field(SMLM_IMAGE_WORD_FIELD_MAP_PC, smlm_asm_next_pc(p)) |
	    field(SMLM_IMAGE_WORD_FIELD_MAP_WINDOW, 0));
	put_le(at + 4, bits);
}

/*
 * The object memory of a program of two functions: function 0 of
 * STEP_SLOTS slots from the start, and function 1 of callee_slots slots from
 * callee; p ends with function 1's code.
 */
static fixture_t *
two_function_fixture(smlm_unit_t *unit, smlm_asm_t *p, smlm_label_t callee,
    uint32_t callee_slots, maps_t *m)
{
	put_le(m->functions, field(SMLM_IMAGE_WORD_FIELD_ENTRY, 0) |
	    field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, STEP_SLOTS - 1));
	put_le(m->functions + 4,
	    field(SMLM_IMAGE_WORD_FIELD_ENTRY, smlm_asm_pc(p, callee)) |
	    field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, callee_slots - 1));
	return (fixture_mapped(unit, SMLM_ISA_ROLE_TEST, m->functions,
	    sizeof(m->functions), p->bytes, smlm_asm_finish(p), m->bytes,
	    m->count * SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES));
}

/* A dead byte array of words words, header included (at least 2). */
static void
filler(smlm_unit_t *unit, fixture_t *f, uint32_t words)
{
	smlm_object_t o;

	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, BYTES,
	    (int32_t)(words - 2) * 4, NULL, 0, &o) > 0);
}

/* A PAIR of the heap holding scalar and reference; its reference word. */
static uint32_t
pair(smlm_unit_t *unit, fixture_t *f, uint32_t scalar, uint32_t reference)
{
	const uint32_t payload[2] = { scalar, reference };
	smlm_object_t o;

	if (create(f, SMLM_SPACE_HEAP, PAIR, 0, payload, 2, &o) == 0)
		smlm_unit_fail(unit, __FILE__, __LINE__, "pair"), exit(1);
	return (smlm_object_word(&o));
}

/* Whether word names a PAIR holding scalar and reference. */
static bool
holds_pair(fixture_t *f, uint32_t word, uint32_t scalar, uint32_t reference)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(PAIR) };
	uint32_t s, r;

	return (smlm_object_load(f->objects, word, &access, 0, &s) &&
	    smlm_object_load(f->objects, word, &access, 1, &r) &&
	    s == scalar && r == reference);
}

/*
 * A collection at a RESERVE in a callee keeps what the suspended caller's
 * listed slot and a scratch object reach, slides the survivors down in
 * address order with their references updated, and keeps the scratch and
 * the image as they were.  Heap, from word 1: a dead filler of 12 words,
 * P1 = (11, null), a filler, P2 = (22, P1), P0 = (33, null), a filler to
 * near the end.  Function 0 holds P2 in slot 3, lists it and slot 5 at its
 * call's continuation, and calls function 1 with record slot 4, so slot 5
 * is the callee's slot 0, where it writes a scalar the collector must not
 * read; a scratch RUN element that ALLOCRN makes holds P0.  The RESERVE
 * of 10 words finds 4
 * free and collects: P1 to word 1, P2 to 4, P0 to 7, the frontier to 10;
 * the caller then returns slot 3.
 */
static void
test_collect_survivors(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint8_t constants[CONSTANT_WORDS * 4];
	uint32_t p1;
	smlm_label_t callee;
	smlm_call_t call;
	maps_t m = { .count = 0 };
	fixture_t *f;

	smlm_op_li(&p, 3, 4 * 28);				/* P2 */
	smlm_op_li(&p, 6, 1);				/* length 1 */
	smlm_op_li(&p, 7, 5);
	smlm_op_li(&p, 8, 4 * 31);				/* P0 */
	smlm_op_allocrn(&p, 9, 6, RUN);			/* (5, P0) */
	smlm_op_call(&p, 4, 1);
	map_here(&m, &p, 1u << 3 | 1u << 5);
	smlm_op_halt(&p, 3);
	callee = smlm_asm_here(&p);
	smlm_op_li(&p, 0, 12345);			/* function 1 */
	smlm_op_reserve(&p, 10);
	smlm_op_ret(&p, 0, 0);
	f = two_function_fixture(unit, &p, callee, 4, &m);
	memcpy(constants, f->constants, sizeof(constants));

	filler(unit, f, 12);
	p1 = pair(unit, f, 11, 0);
	filler(unit, f, 12);
	SMLM_CHECK(unit, pair(unit, f, 22, p1) == 4 * 28);
	SMLM_CHECK(unit, pair(unit, f, 33, 0) == 4 * 31);
	filler(unit, f, HEAP_WORDS - 4 - 33);
	SMLM_CHECK(unit, !smlm_heap_has_room(f->objects, 10));

	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * 4);
	SMLM_CHECK(unit, holds_pair(f, 4 * 4, 22, 4 * 1) &&
	    holds_pair(f, 4 * 1, 11, 0) && holds_pair(f, 4 * 7, 33, 0));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) == 10);
	/* The scratch element names P0 at its destination, all else kept. */
	SMLM_CHECK(unit, f->block[SCRATCH_AT] == header(RUN, 2) &&
	    f->block[SCRATCH_AT + 1] == 5 && f->block[SCRATCH_AT + 2] == 4 * 7);
	SMLM_CHECK(unit, memcmp(constants, f->constants,
	    sizeof(constants)) == 0);
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).count == 1 &&
	    smlm_objects_collections(f->objects).live_words == 9 &&
	    smlm_objects_collections(f->objects).most_live_words == 9);
	release(f);
}

/*
 * A graph that fills the mark stack of MARK_ENTRIES entries: an array A of
 * two elements naming array B, B's two naming pair Q, Q naming pair Z.
 * Tracing holds A's and B's entries when it reaches Q, so Q is marked
 * without an entry and owes a walk, which marks Z.  Fillers below each
 * make every object move.
 */
static void
test_collect_walk(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t element[2], value;
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(RUN) };
	smlm_label_t callee;
	smlm_object_t o;
	smlm_call_t call;
	maps_t m = { .count = 0 };
	fixture_t *f;

	smlm_op_li(&p, 3, 4 * 28);				/* A */
	map_here(&m, &p, 1u << 3);
	smlm_op_reserve(&p, 40);
	smlm_op_halt(&p, 3);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	f = two_function_fixture(unit, &p, callee, 1, &m);

	filler(unit, f, 4);
	element[0] = 1;
	element[1] = pair(unit, f, 99, 0);		/* Z */
	filler(unit, f, 4);
	element[1] = pair(unit, f, 98, element[1]);	/* Q */
	filler(unit, f, 4);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, element, 2, &o) >
	    0);
	element[1] = smlm_object_word(&o);		/* B */
	filler(unit, f, 4);
	SMLM_CHECK(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, element, 2, &o) >
	    0 && smlm_object_word(&o) == 4 * 28);

	call = run_steps(unit, f, f->objects, stack);
	/* Z at 1, Q at 4, B at 7, A at 12. */
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * 12);
	SMLM_CHECK(unit, smlm_object_load(f->objects, 4 * 12, &access, 3,
	    &value) && value == 4 * 7);
	SMLM_CHECK(unit, smlm_object_load(f->objects, 4 * 7, &access, 1,
	    &value) && value == 4 * 4);
	SMLM_CHECK(unit, holds_pair(f, 4 * 4, 98, 4 * 1) &&
	    holds_pair(f, 4 * 1, 99, 0));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) == 17);
	release(f);
}

/*
 * The request is tested against what marking left, before anything moves:
 * a RESERVE of more than the heap less the live words faults with
 * HeapLimit and leaves every word of the heap and its start map as it
 * was, counted as a collection; one of more than the heap collects
 * nothing.  A listed slot that holds a scalar faults with Bounds, again
 * with nothing changed and nothing counted.
 */
static void
test_collect_refusals(smlm_unit_t *unit)
{
	for (int c = 0; c < 3; c++) {
		static const uint32_t request[3] = { HEAP_WORDS - 2,
		    HEAP_WORDS + 1, 10 };
		smlm_asm_t p = { .size = 0 };
		uint32_t stack[STEP_SLOTS];
		uint32_t heap[HEAP_WORDS + 2];
		smlm_label_t callee;
		smlm_call_t call;
		maps_t m = { .count = 0 };
		fixture_t *f;

		smlm_op_li(&p, 3, c == 2 ? 6 : 4 * 13);
		map_here(&m, &p, 1u << 3);
		smlm_op_reserve(&p, request[c]);
		smlm_op_halt(&p, 0);
		callee = smlm_asm_here(&p);
		smlm_op_halt(&p, 0);			/* function 1 */
		f = two_function_fixture(unit, &p, callee, 1, &m);
		filler(unit, f, 12);
		SMLM_CHECK(unit, pair(unit, f, 1, 0) == 4 * 13);
		filler(unit, f, HEAP_WORDS - 15);
		memcpy(heap, f->block + HEAP_AT, sizeof(heap));
		call = run_steps(unit, f, f->objects, stack);
		SMLM_CHECK(unit, faulted(call, c == 2 ?
		    SMLM_ISA_FAULT_BOUNDS : SMLM_ISA_FAULT_HEAP_LIMIT));
		SMLM_CHECK(unit, memcmp(heap, f->block + HEAP_AT,
		    sizeof(heap)) == 0);
		SMLM_CHECK(unit, smlm_objects_collections(f->objects).count ==
		    (c == 0 ? 1u : 0u));
		release(f);
	}
}

/*
 * Under the stress mode a RESERVE that has room collects too, and an
 * ALLOCN, a collection point, collects before it creates, its initial
 * value among the listed slots updated: the array's element names the
 * moved pair.
 */
static void
test_collect_always(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t value;
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(RUN) };
	smlm_label_t callee;
	smlm_call_t call;
	maps_t m = { .count = 0 };
	fixture_t *f;

	smlm_op_li(&p, 3, 4 * 5);				/* the pair */
	map_here(&m, &p, 1u << 3);
	smlm_op_reserve(&p, 1);
	smlm_op_li(&p, 1, 1);				/* length 1 */
	map_here(&m, &p, 1u << 3);
	smlm_op_allocn(&p, 2, 1, RUN);			/* from slots 1..3 */
	smlm_op_halt(&p, 2);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	f = two_function_fixture(unit, &p, callee, 1, &m);
	smlm_objects_collect_always(f->objects);
	filler(unit, f, 4);
	SMLM_CHECK(unit, pair(unit, f, 7, 0) == 4 * 5);
	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * 4);
	SMLM_CHECK(unit, holds_pair(f, 4 * 1, 7, 0) &&
	    smlm_object_load(f->objects, 4 * 4, &access, 1, &value) &&
	    value == 4 * 1);
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).count == 2);
	release(f);
}

/* Whether the scratch below its frontier ends at word end. */
static bool
scratch_ends_at(fixture_t *f, uint32_t end)
{
	return (smlm_frontier(f->objects, SMLM_SPACE_SCRATCH) == end);
}

/*
 * A region object holding the only reference to a heap object keeps it
 * alive, and the collection updates that reference in place.  Under ENTER
 * 64, ALLOCR makes R = (0x55, P), P = (11, null) the heap pair above a dead
 * filler of 12 words; the slot that held P is cleared, and a RESERVE of 10
 * words finds the heap full and collects.  P moves to word 1, R names it
 * there, and R stays where it was.  Without the walk of the scratch
 * (SMLM_OBJECT_SEED_NO_SCRATCH_WALK) P dies and R names its old place.
 */
static void
test_collect_region_reference(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_label_t callee;
	smlm_call_t call;
	maps_t m = { .count = 0 };
	fixture_t *f;

	emit_enter(&p, 64);
	smlm_op_li(&p, 1, 0x55);
	smlm_op_li(&p, 2, 4 * 13);				/* P */
	smlm_op_allocr(&p, 0, 1, PAIR);			/* R */
	smlm_op_li(&p, 2, 0);
	map_here(&m, &p, 1u << 0);
	smlm_op_reserve(&p, 10);
	smlm_op_halt(&p, 0);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	f = two_function_fixture(unit, &p, callee, 1, &m);

	filler(unit, f, 12);
	SMLM_CHECK(unit, pair(unit, f, 11, 0) == 4 * 13);
	filler(unit, f, HEAP_WORDS - 15);
	SMLM_CHECK(unit, !smlm_heap_has_room(f->objects, 10));

	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * SCRATCH_AT);
	SMLM_CHECK(unit, holds_pair(f, 4 * SCRATCH_AT, 0x55, 4 * 1) &&
	    holds_pair(f, 4 * 1, 11, 0));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 3 && scratch_ends_at(f, SCRATCH_AT + 3));
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).live_words == 3);
	release(f);
}

/*
 * Marking asserts Older on each object it visits.  Under a limit of 64
 * bytes, ALLOCR
 * makes X = (0x11, null) and Y = (0x22, X), and ALLOCRN a scratch array of
 * RUN of one element (0x44, null); slot 4 holds H = (0x33, null), a heap
 * pair, and slots 5 and 6 X and Y, since a frame slot may name any object.
 * A RESERVE that collects, under the stress mode, finds Older kept: the
 * program halts.  Each case then breaks it once, and the collection faults
 * with Bounds: H names X (a heap object holding a scratch reference), X
 * names Y (a scratch object naming one allocated after it), or the array's
 * element names X (a writable field holding one).  Without the assertion
 * (SMLM_OBJECT_SEED_NO_OLDER) every case halts.
 */
static void
test_collect_older(smlm_unit_t *unit)
{
	enum { KEPT, HEAP_NAMES_SCRATCH, NAMES_YOUNGER, WRITABLE, CASES };
	const uint32_t x = 4 * SCRATCH_AT, y = 4 * (SCRATCH_AT + 3);
	uint32_t stack[STEP_SLOTS];
	smlm_label_t callee;
	smlm_call_t call;
	fixture_t *f;

	for (int c = KEPT; c < CASES; c++) {
		smlm_asm_t p = { .size = 0 };
		maps_t m = { .count = 0 };

		emit_enter(&p, 64);
		smlm_op_li(&p, 1, 0x11);
		smlm_op_li(&p, 2, c == NAMES_YOUNGER ? y : 0);
		smlm_op_allocr(&p, 5, 1, PAIR);			/* X */
		smlm_op_li(&p, 1, 0x22);
		smlm_op_li(&p, 2, x);
		smlm_op_allocr(&p, 6, 1, PAIR);			/* Y */
		smlm_op_li(&p, 7, 1);				/* length 1 */
		smlm_op_li(&p, 8, 0x44);
		smlm_op_li(&p, 9, c == WRITABLE ? x : 0);
		smlm_op_allocrn(&p, 10, 7, RUN);		/* from slots 7..9 */
		smlm_op_li(&p, 4, 4 * HEAP_AT);			/* H */
		map_here(&m, &p, 1u << 4 | 1u << 5 | 1u << 6);
		smlm_op_reserve(&p, 1);
		smlm_op_halt(&p, 4);
		callee = smlm_asm_here(&p);
		smlm_op_halt(&p, 0);			/* function 1 */
		f = two_function_fixture(unit, &p, callee, 1, &m);
		smlm_objects_collect_always(f->objects);
		SMLM_CHECK(unit, pair(unit, f, 0x33,
		    c == HEAP_NAMES_SCRATCH ? x : 0) == 4 * HEAP_AT);

		call = run_steps(unit, f, f->objects, stack);
		if (c == KEPT)
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
			    call.value == 4 * HEAP_AT &&
			    holds_pair(f, y, 0x22, x) &&
			    smlm_objects_collections(f->objects).count == 1);
		else
			SMLM_CHECK(unit, faulted(call, SMLM_ISA_FAULT_BOUNDS) &&
			    smlm_objects_collections(f->objects).count == 0);
		release(f);
	}
}

/*
 * A collection in a nested region visits the objects of every open
 * region.  The outer region holds X = (0x11, A), the inner Y = (0x22, B)
 * and Z = (0x33, X), a region-to-region reference; A = (1, null) and
 * B = (2, null) are heap pairs above dead fillers, which only X and Y
 * reach.  A RESERVE that finds the heap full collects: A moves to word 1,
 * B to 4, X and Y name them there, and Z keeps naming X, since the scratch
 * does not move.  A walk of the innermost region alone
 * (SMLM_OBJECT_SEED_INNERMOST_ONLY) loses A.
 */
static void
test_collect_nested_regions(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_label_t callee;
	smlm_call_t call;
	maps_t m = { .count = 0 };
	fixture_t *f;

	emit_enter(&p, 64);
	smlm_op_li(&p, 1, 0x11);
	smlm_op_li(&p, 2, 4 * 5);				/* A */
	smlm_op_allocr(&p, 4, 1, PAIR);			/* X */
	emit_enter(&p, 32);
	smlm_op_li(&p, 1, 0x22);
	smlm_op_li(&p, 2, 4 * 12);				/* B */
	smlm_op_allocr(&p, 5, 1, PAIR);			/* Y */
	smlm_op_li(&p, 2, 0);
	smlm_op_li(&p, 3, 0x33);
	smlm_op_allocr(&p, 6, 3, PAIR);			/* Z, from slots 3..4 */
	map_here(&m, &p, 1u << 4 | 1u << 5 | 1u << 6);
	smlm_op_reserve(&p, 10);
	smlm_op_halt(&p, 6);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	f = two_function_fixture(unit, &p, callee, 1, &m);

	filler(unit, f, 4);
	SMLM_CHECK(unit, pair(unit, f, 1, 0) == 4 * 5);
	filler(unit, f, 4);
	SMLM_CHECK(unit, pair(unit, f, 2, 0) == 4 * 12);
	filler(unit, f, HEAP_WORDS - 14);
	SMLM_CHECK(unit, !smlm_heap_has_room(f->objects, 10));

	call = run_steps(unit, f, f->objects, stack);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * (SCRATCH_AT + 6));
	SMLM_CHECK(unit, holds_pair(f, 4 * SCRATCH_AT, 0x11, 4 * 1) &&
	    holds_pair(f, 4 * (SCRATCH_AT + 3), 0x22, 4 * 4) &&
	    holds_pair(f, 4 * (SCRATCH_AT + 6), 0x33, 4 * SCRATCH_AT));
	SMLM_CHECK(unit, holds_pair(f, 4 * 1, 1, 0) &&
	    holds_pair(f, 4 * 4, 2, 0));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 6 && scratch_ends_at(f, SCRATCH_AT + 9));
	release(f);
}

/*
 * A region left between two collections stops keeping what it reached.
 * Collecting at every reservation, the outer region holds X = (0x11, Q)
 * and the inner Y = (0x22, R), Q = (7, null) and R = (8, null) heap pairs
 * above dead fillers.  The first RESERVE keeps both: Q moves to word 1, R
 * to 4.  LEAVE releases Y, whose words still hold its header and its
 * reference to R past the frontier outside the debug profile.  The second
 * RESERVE walks X alone, so R dies: 6 live words, then 3, with Q still at
 * word 1 and X naming it.  A walk that went on to the highest bump
 * reached, or to the ceiling, would keep R or fault.
 */
static void
test_collect_region_left(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	smlm_label_t callee;
	smlm_collections_t counts;
	smlm_call_t call;
	maps_t m = { .count = 0 };
	fixture_t *f;

	emit_enter(&p, 64);
	smlm_op_li(&p, 1, 0x11);
	smlm_op_li(&p, 2, 4 * 5);				/* Q */
	smlm_op_allocr(&p, 4, 1, PAIR);			/* X */
	emit_enter(&p, 32);
	smlm_op_li(&p, 1, 0x22);
	smlm_op_li(&p, 2, 4 * 12);				/* R */
	smlm_op_allocr(&p, 5, 1, PAIR);			/* Y */
	smlm_op_li(&p, 2, 0);
	map_here(&m, &p, 1u << 4 | 1u << 5);
	smlm_op_reserve(&p, 1);
	smlm_op_leave(&p);
	map_here(&m, &p, 1u << 4);
	smlm_op_reserve(&p, 1);
	smlm_op_halt(&p, 4);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	f = two_function_fixture(unit, &p, callee, 1, &m);
	smlm_objects_collect_always(f->objects);

	filler(unit, f, 4);
	SMLM_CHECK(unit, pair(unit, f, 7, 0) == 4 * 5);
	filler(unit, f, 4);
	SMLM_CHECK(unit, pair(unit, f, 8, 0) == 4 * 12);

	call = run_steps(unit, f, f->objects, stack);
	counts = smlm_objects_collections(f->objects);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * SCRATCH_AT);
	SMLM_CHECK(unit, counts.count == 2 && counts.live_words == 6 + 3 &&
	    counts.most_live_words == 6);
	SMLM_CHECK(unit, holds_pair(f, 4 * SCRATCH_AT, 0x11, 4 * 1) &&
	    holds_pair(f, 4 * 1, 7, 0));
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 3 && scratch_ends_at(f, SCRATCH_AT + 3));
	release(f);
}

/*
 * A region-allocating program collected at every reservation.  Under ENTER
 * 64, each of three rounds k reserves 6 words, makes a dead heap pair and
 * H_k = (10 + k, null), and places R_k = (100 + k, H_k) in the region, so
 * that only R_k reaches H_k; a last RESERVE closes.  Each RESERVE
 * collects, so each H_k moves once, over the dead pair below it, in the
 * collection after the round that made it, reached through R_k alone: the
 * H_k end at words 1, 4 and 7, each R_k naming its own.
 */
static void
test_collect_always_regions(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS];
	uint32_t listed = 0;
	smlm_label_t callee;
	smlm_collections_t counts;
	smlm_call_t call;
	maps_t m = { .count = 0 };
	fixture_t *f;

	emit_enter(&p, 64);
	for (uint32_t k = 1; k <= 3; k++) {
		map_here(&m, &p, listed);
		smlm_op_reserve(&p, 6);
		smlm_op_li(&p, 1, k);
		smlm_op_li(&p, 2, 0);
		smlm_op_alloc(&p, 3, 1, PAIR);		/* dead */
		smlm_op_li(&p, 1, 10 + k);
		smlm_op_alloc(&p, 6, 1, PAIR);		/* H_k */
		smlm_op_li(&p, 5, 100 + k);
		smlm_op_allocr(&p, 9 + k, 5, PAIR); /* R_k = (slot 5, H_k) */
		listed |= 1u << (9 + k);
	}
	map_here(&m, &p, listed);
	smlm_op_reserve(&p, 1);
	smlm_op_halt(&p, 10);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	f = two_function_fixture(unit, &p, callee, 1, &m);
	smlm_objects_collect_always(f->objects);

	call = run_steps(unit, f, f->objects, stack);
	counts = smlm_objects_collections(f->objects);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 4 * SCRATCH_AT);
	SMLM_CHECK(unit, counts.count == 4 &&
	    counts.live_words == 0 + 3 + 6 + 9 && counts.most_live_words == 9);
	for (uint32_t k = 1; k <= 3; k++) {
		uint32_t h = 4 * (HEAP_AT + 3 * (k - 1));

		SMLM_CHECK(unit, holds_pair(f, 4 * (SCRATCH_AT + 3 * (k - 1)),
		    100 + k, h) && holds_pair(f, h, 10 + k, 0));
	}
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) ==
	    HEAP_AT + 9 && scratch_ends_at(f, SCRATCH_AT + 9));
	release(f);
}

#ifdef SMLM_EVERY_DISPATCH
/*
 * Collecting at every collection point, a RESERVE runs its collection in
 * steps at its PC and an ALLOCN of 20 elements of RUN collects, then
 * creates its 41 words in chunks, all at its PC: each instruction counts
 * once, and only at its start, however many steps resume it, where a
 * count blind to resumption would count both once for each of their
 * steps.
 */
static void
test_counts_resumed_once(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	uint32_t stack[STEP_SLOTS] = { 0 };
	smlm_shadow_word_t words[STEP_SLOTS];
	uint64_t counts[SMLM_ASM_BYTES] = { 0 };
	smlm_label_t started[6], callee;
	uint32_t units, step = 0;
	smlm_pc_counts_t pc_counts;
	smlm_shadow_report_t report;
	smlm_process_t *process;
	smlm_call_t call;
	uint64_t spent;
	fixture_t *f;

	started[0] = smlm_asm_here(&p);
	smlm_op_li(&p, 1, 20);				/* length 20 */
	started[1] = smlm_asm_here(&p);
	smlm_op_li(&p, 2, 0x1234);
	started[2] = smlm_asm_here(&p);
	smlm_op_li(&p, 3, 0);				/* null */
	started[3] = smlm_asm_here(&p);
	map_here(&m, &p, 1u << 3);
	smlm_op_reserve(&p, 3);
	started[4] = smlm_asm_here(&p);
	map_here(&m, &p, 1u << 3);
	smlm_op_allocn(&p, 4, 1, RUN);			/* from slots 1..3 */
	started[5] = smlm_asm_here(&p);
	smlm_op_halt(&p, 1);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	units = smlm_asm_next_pc(&p);
	f = two_function_fixture(unit, &p, callee, 1, &m);
	pc_counts = (smlm_pc_counts_t){ .counts = counts, .units = units };
	memset(words, 0, sizeof(words));
	smlm_objects_collect_always(f->objects);
	if (!smlm_process_start(&(smlm_start_t){
	    .code = f->code, .objects = f->objects, .stack = stack,
	    .entry = smlm_function_id(0),
	    .stack_words = smlm_words(STEP_SLOTS),
	    .scratch_bytes = UINT32_MAX }, &f->process, &process).started)
		smlm_unit_fail(unit, __FILE__, __LINE__, "not started"), exit(1);
	call = smlm_shadow_check(&(smlm_shadow_run_t){
	    .process = process, .objects = f->objects, .code = f->code,
	    .stack = stack, .words = words, .stack_words = STEP_SLOTS,
	    .fuel_cap = 1000, .pc_counts = &pc_counts }, &spent, &report);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 20 && report.finding == SMLM_SHADOW_AGREES);
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).count == 2);
	for (uint32_t pc = 0; pc < units; pc++) {
		bool start = step < sizeof(started) / sizeof(started[0]) &&
		    smlm_asm_pc(&p, started[step]) == pc;

		SMLM_CHECK(unit, counts[pc] == (start ? 1u : 0u));
		step += start ? 1 : 0;
	}
	SMLM_CHECK(unit, step == sizeof(started) / sizeof(started[0]));
	release(f);
}
#endif

/*
 * The program of the root-map check's cases: function 0 makes slot 3 a
 * scalar, then a PAIR (7, null) of the heap, and calls function 1 with its
 * record in slot 10; function 1 reserves, which collects at every
 * reservation, and returns; function 0 then halts with slot 3.  The PAIR
 * lives across the call, so the map at the call's continuation, whose label
 * goes to *continuation, lists slot 3 when listed is true and omits it
 * otherwise.
 */
static fixture_t *
shadow_fixture(smlm_unit_t *unit, smlm_asm_t *p, maps_t *m, bool listed,
    smlm_label_t *continuation)
{
	smlm_label_t callee;

	smlm_op_li(p, 1, 7);
	smlm_op_li(p, 2, 0);				/* null */
	smlm_op_li(p, 3, 5);
	smlm_op_add(p, 3, 1);				/* a scalar */
	smlm_op_reserve(p, 3);
	smlm_op_alloc(p, 3, 1, PAIR);			/* the PAIR */
	smlm_op_call(p, 10, 1);
	*continuation = smlm_asm_here(p);
	if (listed)
		map_here(m, p, 1u << 3);
	smlm_op_halt(p, 3);
	callee = smlm_asm_here(p);
	smlm_op_reserve(p, 3);				/* function 1 */
	smlm_op_ret(p, 0, 0);
	return (two_function_fixture(unit, p, callee, 1, m));
}

/*
 * Runs function 0 of the fixture's code under the root-map check,
 * collecting at every reservation; its last call in *call.
 */
static smlm_shadow_report_t
shadow_run(smlm_unit_t *unit, fixture_t *f, smlm_call_t *call)
{
	uint32_t stack[STEP_SLOTS] = { 0 };
	smlm_shadow_word_t words[STEP_SLOTS];
	smlm_shadow_report_t report;
	smlm_process_t *process;
	smlm_start_t request = {
		.code = f->code, .objects = f->objects, .stack = stack,
		.entry = smlm_function_id(0),
		.stack_words = smlm_words(STEP_SLOTS),
		.scratch_bytes = UINT32_MAX,
	};
	uint64_t spent;

	memset(words, 0, sizeof(words));
	smlm_objects_collect_always(f->objects);
	if (!smlm_process_start(&request, &f->process, &process).started)
		smlm_unit_fail(unit, __FILE__, __LINE__, "not started"), exit(1);
	*call = smlm_shadow_check(&(smlm_shadow_run_t){
	    .process = process, .objects = f->objects, .code = f->code,
	    .stack = stack, .words = words, .stack_words = STEP_SLOTS,
	    .fuel_cap = 1000 }, &spent, &report);
	return (report);
}

/*
 * The root-map check agrees with maps that list every live reference, at
 * the two collections of the run, one with a suspended frame below.  Its
 * seeded fault SMLM_SHADOW_SEED_FORGET_WRITE, a shadow that forgets the
 * creation's write, reports the listed slot 3 as a scalar here.
 */
static void
test_shadow_agrees(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	smlm_shadow_report_t report;
	smlm_label_t continuation;
	smlm_call_t call;
	fixture_t *f;

	f = shadow_fixture(unit, &p, &m, true, &continuation);
	report = shadow_run(unit, f, &call);
	SMLM_CHECK(unit, report.finding == SMLM_SHADOW_AGREES);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF);
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).count == 2);
	release(f);
}

/*
 * A map that drops a live reference slot is caught: the map of function 0
 * at its continuation omits slot 3, which the HALT there reads.
 */
static void
test_shadow_omitted_live(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	smlm_shadow_report_t report;
	smlm_label_t continuation;
	smlm_call_t call;
	fixture_t *f;

	f = shadow_fixture(unit, &p, &m, false, &continuation);
	report = shadow_run(unit, f, &call);
	SMLM_CHECK(unit, report.finding == SMLM_SHADOW_OMITTED_LIVE &&
	    report.function == 0 &&
	    report.pc == smlm_asm_pc(&p, continuation) && report.slot == 3 &&
	    report.read_pc == report.pc);
	release(f);
}

/*
 * An element of an array of references is a reference to the check, by any
 * row that loads it, and so is the second word of a pair: the map at the
 * reservation after the load lists its slot, or leaves it out and the HALT that
 * reads it is caught.
 */
static void
test_shadow_element(smlm_unit_t *unit)
{
	const smlm_isa_opcode_t ops[] = { SMLM_ISA_OPCODE_LDE,
	    SMLM_ISA_OPCODE_LDEW, SMLM_ISA_OPCODE_LDED };

	for (uint32_t i = 0; i < 6; i++) {
		const bool listed = i % 2 == 0;
		const bool pair = ops[i / 2] == SMLM_ISA_OPCODE_LDED;
		/* The array's first value and the loaded reference's slot. */
		const uint32_t held = pair ? 6 : 5, read = pair ? 9 : 8;
		smlm_label_t collects, callee;
		smlm_asm_t p = { .size = 0 };
		maps_t m = { .count = 0 };
		smlm_shadow_report_t report;
		smlm_call_t call;
		fixture_t *f;

		smlm_op_li(&p, 1, 7);
		smlm_op_li(&p, 2, 0);				/* null */
		smlm_op_reserve(&p, 3);
		smlm_op_alloc(&p, 3, 1, PAIR);
		smlm_op_li(&p, 4, 1);
		smlm_op_li(&p, 5, 9);
		smlm_op_mov(&p, held, 3);
		map_here(&m, &p, 1u << held);
		smlm_op_allocn(&p, 6, 4, pair ? RUN : REFS);
		smlm_op_li(&p, 7, 0);
		emit_element(&p, ops[i / 2], 8, 6, pair ? RUN : REFS, 7);
		collects = smlm_asm_here(&p);
		if (listed)
			map_here(&m, &p, 1u << read);
		smlm_op_reserve(&p, 3);
		smlm_op_halt(&p, read);
		callee = smlm_asm_here(&p);
		smlm_op_halt(&p, 0);			/* function 1 */
		f = two_function_fixture(unit, &p, callee, 1, &m);
		report = shadow_run(unit, f, &call);
		SMLM_CHECK(unit, listed ?
		    report.finding == SMLM_SHADOW_AGREES &&
		    call.result == SMLM_ISA_RESULT_HALTED :
		    report.finding == SMLM_SHADOW_OMITTED_LIVE &&
		    report.pc == smlm_asm_pc(&p, collects) &&
		    report.slot == read);
		release(f);
	}
}

/*
 * A creation reads the slots its shape gives, not its B alone.  A closure
 * of no captures reads no slot: its B, which admission keeps at zero, is no
 * read, so slot 0 may hold a PAIR that the map at the reservation before
 * it leaves out as dead, and the check agrees.
 */
static void
test_shadow_empty_payload(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	smlm_shadow_report_t report;
	smlm_label_t callee;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 1, 7);
	smlm_op_li(&p, 2, 0);				/* null */
	smlm_op_reserve(&p, 3);
	smlm_op_alloc(&p, 0, 1, PAIR);			/* dead from here */
	smlm_op_reserve(&p, 1);				/* collects */
	smlm_op_alloc(&p, 3, 0, EMPTY);			/* reads no slot */
	smlm_op_halt(&p, 3);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	f = two_function_fixture(unit, &p, callee, 1, &m);
	report = shadow_run(unit, f, &call);
	SMLM_CHECK(unit, report.finding == SMLM_SHADOW_AGREES);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).count == 2);
	release(f);
}

/*
 * A window load writes as many slots as its window's width takes.  The PAIR
 * in slot 5 is left out of the map at the BUILD.  A window of 64 bits
 * over slots 4 and 5 ends it there, so the check agrees; one of 32 bits
 * leaves it, and the ADD that reads slot 5 is caught.
 */
static void
test_shadow_window_widths(smlm_unit_t *unit)
{
	smlm_shadow_report_t report;
	smlm_call_t call;
	fixture_t *f;

	for (int wide = 0; wide < 2; wide++) {
		smlm_label_t collects, reads, callee;
		smlm_asm_t p = { .size = 0 };
		maps_t m = { .count = 0 };

		smlm_op_li(&p, 1, 7);
		smlm_op_li(&p, 2, 0);			/* null */
		smlm_op_reserve(&p, 3);
		smlm_op_alloc(&p, 5, 1, PAIR);
		smlm_op_li(&p, 3, 64);
		collects = smlm_asm_here(&p);
		smlm_op_build(&p, 3, 0);		/* collects */
		for (int i = 0; i < 4; i++)
			smlm_op_put(&p, 1, 15);
		smlm_op_seal(&p, 6);			/* slots 6 to 8 */
		smlm_op_ldw(&p, 4, 6, wide != 0 ? 64 : 32, 0);
		reads = smlm_asm_here(&p);
		smlm_op_add(&p, 5, 1);			/* reads slot 5 */
		smlm_op_halt(&p, 5);
		callee = smlm_asm_here(&p);
		smlm_op_halt(&p, 0);			/* function 1 */
		f = two_function_fixture(unit, &p, callee, 1, &m);
		report = shadow_run(unit, f, &call);
		if (wide != 0)
			SMLM_CHECK(unit,
			    report.finding == SMLM_SHADOW_AGREES &&
			    call.result == SMLM_ISA_RESULT_HALTED &&
			    call.value == 0x00070007 + 7);
		else
			SMLM_CHECK(unit,
			    report.finding == SMLM_SHADOW_OMITTED_LIVE &&
			    report.slot == 5 &&
			    report.pc == smlm_asm_pc(&p, collects) &&
			    report.read_pc == smlm_asm_pc(&p, reads));
		release(f);
	}
}

/*
 * An array creation reads its length and its whole initial element: the
 * map at the ALLOCN that leaves out the element's reference in
 * slot 7 is caught, and the map that lists it agrees.
 */
static void
test_shadow_element_input(smlm_unit_t *unit)
{
	smlm_shadow_report_t report;
	smlm_call_t call;
	fixture_t *f;

	for (int listed = 0; listed < 2; listed++) {
		smlm_label_t collects, callee;
		smlm_asm_t p = { .size = 0 };
		maps_t m = { .count = 0 };

		smlm_op_li(&p, 1, 7);
		smlm_op_li(&p, 2, 0);			/* null */
		smlm_op_reserve(&p, 3);
		smlm_op_alloc(&p, 7, 1, PAIR);		/* its reference */
		smlm_op_li(&p, 5, 1);			/* length 1 */
		smlm_op_li(&p, 6, 9);			/* its scalar */
		collects = smlm_asm_here(&p);
		if (listed)
			map_here(&m, &p, 1u << 7);
		smlm_op_allocn(&p, 8, 5, RUN);		/* collects */
		smlm_op_halt(&p, 8);
		callee = smlm_asm_here(&p);
		smlm_op_halt(&p, 0);			/* function 1 */
		f = two_function_fixture(unit, &p, callee, 1, &m);
		report = shadow_run(unit, f, &call);
		if (listed)
			SMLM_CHECK(unit, report.finding == SMLM_SHADOW_AGREES &&
			    call.result == SMLM_ISA_RESULT_HALTED);
		else
			SMLM_CHECK(unit,
			    report.finding == SMLM_SHADOW_OMITTED_LIVE &&
			    report.function == 0 &&
			    report.pc == smlm_asm_pc(&p, collects) &&
			    report.slot == 7 && report.read_pc == report.pc);
		release(f);
	}
}

/*
 * A RET that returns to itself, in the frame below, has ended: function 1
 * calls itself twice and returns through the same RET, its last, each time.
 * Its slot 0 held a reference, dead at the call, which the collections in the
 * calls it makes leave out, and the RET writes a scalar there, which
 * function 0 reads.
 */
static void
test_shadow_return_to_itself(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	smlm_label_t callee, again = smlm_asm_label(&p);
	smlm_shadow_report_t report;
	smlm_call_t call;
	fixture_t *f;

	smlm_op_li(&p, 4, 2);				/* the count */
	smlm_op_call(&p, 3, 1);
	smlm_op_halt(&p, 4);
	callee = smlm_asm_here(&p);
	smlm_op_jnz(&p, 0, again);			/* function 1 */
	smlm_op_li(&p, 1, 9);
	smlm_op_reserve(&p, 3);
	smlm_op_ret(&p, 1, 1);
	smlm_asm_place(&p, again);
	smlm_op_li(&p, 5, 1);
	smlm_op_mov(&p, 4, 0);
	smlm_op_sub(&p, 4, 5);				/* one fewer */
	smlm_op_li(&p, 1, 7);
	smlm_op_li(&p, 2, 0);				/* null */
	smlm_op_reserve(&p, 3);
	smlm_op_alloc(&p, 0, 1, PAIR);			/* dead from here */
	smlm_op_li(&p, 1, 9);
	smlm_op_call(&p, 3, 1);
	smlm_op_ret(&p, 1, 1);
	f = two_function_fixture(unit, &p, callee, 6, &m);
	report = shadow_run(unit, f, &call);
	SMLM_CHECK(unit, report.finding == SMLM_SHADOW_AGREES);
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == 9);
	release(f);
}

/* Fails the test and exits unless holds: a fixture cannot go on. */
static void
fixture_holds(smlm_unit_t *unit, bool holds)
{
	if (!holds)
		smlm_unit_fail(unit, __FILE__, __LINE__, "fixture"), exit(1);
}

/*
 * The heap, scratch and frame of a collection that needs every kind of unit
 * of marking: from word 1, a dead filler, pair Z = (99, null), pair Q =
 * (98, Z), a filler, arrays B and A of two RUN elements each naming Q and
 * B (so the mark stack of MARK_ENTRIES fills and Q owes a walk), pair Y =
 * (7, null), a filler, and a BIG cell naming Y, whose bits span two words
 * of the bitmap.  Slot 3 holds A and slot 4 Y, both listed at the RESERVE;
 * slot 6 holds a scalar, unlisted; a scratch RUN element holds BIG.  The
 * request of 10 words finds 7 free, so a collection runs.  The code is p and
 * its root maps m, which the caller keeps while it uses the fixture.
 */
static fixture_t *
slicing_fixture(smlm_unit_t *unit, smlm_asm_t *p, maps_t *m,
    uint32_t stack[STEP_SLOTS], smlm_frames_t *frames)
{
	uint32_t element[2], big[BIG_WORDS] = { 0 }, y;
	smlm_label_t collects, callee;
	smlm_object_t o;
	fixture_t *f;

	smlm_op_li(p, 3, 0);
	collects = smlm_asm_here(p);
	map_here(m, p, 1u << 3 | 1u << 4);
	smlm_op_reserve(p, 10);
	smlm_op_halt(p, 3);
	callee = smlm_asm_here(p);
	smlm_op_halt(p, 0);				/* function 1 */
	f = two_function_fixture(unit, p, callee, 1, m);

	filler(unit, f, 3);
	element[0] = 1;
	element[1] = pair(unit, f, 99, 0);		/* Z */
	element[1] = pair(unit, f, 98, element[1]);	/* Q */
	filler(unit, f, 2);
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, element, 2, &o) >
	    0);
	element[1] = smlm_object_word(&o);		/* B */
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, RUN, 2, element, 2, &o) >
	    0);
	for (uint32_t i = 0; i < STEP_SLOTS; i++)
		stack[i] = 0x5A5A0000 | i;
	stack[3] = smlm_object_word(&o);		/* A */
	y = pair(unit, f, 7, 0);			/* Y */
	stack[4] = y;
	stack[6] = 6;
	filler(unit, f, 2);
	big[0] = 0xB16;
	big[1] = y;
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, BIG, 0, big, BIG_WORDS,
	    &o) > 0);
	element[0] = 5;
	element[1] = smlm_object_word(&o);
	fixture_holds(unit, create(f, SMLM_SPACE_SCRATCH, RUN, 1, element, 2,
	    &o) > 0);
	fixture_holds(unit, !smlm_heap_has_room(f->objects, 10));
	*frames = (smlm_frames_t){ .stack = stack, .words = STEP_SLOTS,
	    .base = 0, .pc = smlm_asm_pc(p, collects) };
	return (f);
}

/*
 * The heap, its start map, the scratch and its start map (block words
 * HEAP_AT up to STACK_AT) and frame slots 0 to 7 that the collection of
 * slicing_fixture() leaves, taken from a collection run to completion in
 * one step and so the oracle of every collection in steps: Z at word 1, Q at 4, B at 7, A at 12,
 * Y at 17, BIG at 20, the frontier at 51, the words above it as the slide
 * left them, slots 3 and 4 naming A and Y, the scratch element BIG.
 */
static const uint32_t COLLECTED[STACK_AT - HEAP_AT] = {
	0x00040002, 0x00000063, 0x00000000, 0x00040002, 0x00000062,
	0x00000004, 0x00070004, 0x00000001, 0x00000010, 0x00000001,
	0x00000010, 0x00070004, 0x00000001, 0x0000001C, 0x00000001,
	0x0000001C, 0x00040002, 0x00000007, 0x00000000, 0x000C001E,
	0x00000B16, 0x00000044, 0x00000000, 0x00000000, 0x00000000,
	0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	0x00000000, 0x00000000, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5,
	0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0x00090849,
	0xA4000000, 0x00070002, 0x00000005, 0x00000050, 0xA5A5A5A5,
	0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5,
	0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5,
	0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5,
	0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5,
	0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5,
	0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A5, 0xA5A5A5A1,
};

static const uint32_t COLLECTED_SLOTS[8] = {
	0x5A5A0000, 0x5A5A0001, 0x5A5A0002, 0x00000030, 0x00000044,
	0x5A5A0005, 0x00000006, 0x5A5A0007,
};

/*
 * Steps the collection under way to its end, each step as large as its
 * phase allows: the outcome in *ended, the units of all the steps the
 * result.
 */
static uint32_t
finish_collection(fixture_t *f, smlm_room_outcome_t *ended)
{
	uint32_t total = 0, used;

	while (!smlm_collection_step(f->objects, TEST_COLLECTOR, UINT32_MAX,
	    &used, ended))
		total += used;
	return (total + used);
}

/*
 * Does units units of the collection under way, one a step; false when it
 * ended before.
 */
static bool
step_units(fixture_t *f, uint32_t units)
{
	smlm_room_outcome_t ended;
	uint32_t used;

	for (uint32_t i = 0; i < units; i++)
		if (smlm_collection_step(f->objects, TEST_COLLECTOR, 1, &used,
		    &ended))
			return (false);
	return (true);
}

/* Begins slicing_fixture()'s collection; false when it does not begin. */
static bool
begin_collection(fixture_t *f, const smlm_frames_t *frames)
{
	smlm_room_outcome_t decided;

	return (smlm_collection_begin(f->objects, TEST_COLLECTOR, frames, 10, &decided));
}

/* The units and the price of a step of phase, from the generated figures. */
static smlm_sched_collector_step_info_t
phase_figures(smlm_sched_collector_step_t phase)
{
	smlm_sched_collector_step_info_t figures = { .units = 0 };

	(void)smlm_sched_collector_step_lookup(phase, &figures);
	return (figures);
}

/*
 * Runs slicing_fixture()'s collection in steps of at most units units,
 * adding the units of each step to the count of the phase it began in
 * (indexed by the phase), and checks that it leaves the heap, start maps,
 * scratch and frame slots byte for byte as the run to completion did.  A
 * step takes no more units than it was given or than the figures give its
 * phase, and all that its limit allows unless its phase or the collection
 * ends.
 */
static void
collect_by_phase(smlm_unit_t *unit, uint32_t units,
    uint32_t by_phase[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1])
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	uint32_t stack[STEP_SLOTS], used, limit, steps = 0;
	smlm_room_outcome_t ended;
	smlm_sched_collector_step_t before, after;
	smlm_frames_t frames;
	fixture_t *f = slicing_fixture(unit, &p, &m, stack, &frames);
	bool done, bounded = true;

	SMLM_CHECK(unit, begin_collection(f, &frames) &&
	    smlm_collection_pending(f->objects));
	do {
		fixture_holds(unit, smlm_collection_phase(f->objects, &before));
		limit = phase_figures(before).units < units ?
		    phase_figures(before).units : units;
		done = smlm_collection_step(f->objects, TEST_COLLECTOR, units,
		    &used, &ended);
		by_phase[before] += used;
		bounded = bounded && used <= limit && (done || used == limit ||
		    (smlm_collection_phase(f->objects, &after) && after != before));
		steps++;
	} while (!done && steps < 10000);
	SMLM_CHECK(unit, done && bounded && ended == SMLM_ROOM_THERE &&
	    !smlm_collection_pending(f->objects));
	SMLM_CHECK(unit, memcmp(f->block + HEAP_AT, COLLECTED,
	    sizeof(COLLECTED)) == 0 && memcmp(stack, COLLECTED_SLOTS,
	    sizeof(COLLECTED_SLOTS)) == 0);
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).count == 1 &&
	    smlm_objects_collections(f->objects).live_words == 50);
	release(f);
}

/*
 * A collection in steps of every size from one unit to more than it takes
 * leaves what the run to completion did (collect_by_phase()), and a step
 * never crosses a phase: the units that steps beginning in each phase do
 * are that phase's units, the count that steps of one unit find, whatever
 * the steps' size.  Every phase stops between its units: the BIG cell
 * slides down by fewer words than it has, so its move overwrites its own
 * source header, and steps of one unit stop after every chunk of that
 * move.
 */
static void
test_collect_in_steps(smlm_unit_t *unit)
{
	uint32_t single[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1] = { 0 };

	collect_by_phase(unit, 1, single);
	for (uint32_t units = 2; units <= 400; units += units < 40 ? 1 : 120) {
		uint32_t by_phase[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1] = { 0 };

		collect_by_phase(unit, units, by_phase);
		SMLM_CHECK(unit, memcmp(by_phase, single, sizeof(single)) == 0);
	}
	for (uint32_t phase = 1; phase <= SMLM_SCHED_COLLECTOR_STEP_COUNT;
	    phase++)
		SMLM_CHECK(unit, single[phase] > 0);
}

/*
 * The units of each phase, and of its longest step, of a collection in a heap
 * of heap words that is full of dead objects but for the first, whose one pair
 * lives; steps are as long as their phase allows.
 */
typedef struct full_heap {
	uint32_t	units[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1];
	uint32_t	longest[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1];
} full_heap_t;

static full_heap_t
collect_full_heap(smlm_unit_t *unit, uint32_t heap)
{
	const smlm_block_layout_t layout = object_block_layout(heap, 32);
	const uint32_t words = OBJECT_BLOCK_WORDS(heap, 32);
	uint32_t *const block = smlm_unit_alloc(words * sizeof(*block));
	static smlm_objects_storage_t storage;
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	full_heap_t found = { .units = { 0 } };
	uint32_t stack[STEP_SLOTS], used;
	smlm_sched_collector_step_t phase;
	smlm_room_outcome_t ended;
	smlm_frames_t frames;
	fixture_t *f = slicing_fixture(unit, &p, &m, stack, &frames);
	bool done;

	fixture_holds(unit, smlm_objects_init(&storage, block, words, &layout,
	    f->code, &f->objects));
	f->region_state = smlm_regions_init(&f->regions, UINT32_MAX);
	smlm_objects_bind(f->objects, f->code, f->region_state);
	stack[3] = stack[4] = pair(unit, f, 1, 0);
	while (smlm_heap_has_room(f->objects, 10))
		filler(unit, f, 3);
	fixture_holds(unit, begin_collection(f, &frames) &&
	    smlm_collection_pending(f->objects));
	do {
		fixture_holds(unit, smlm_collection_phase(f->objects, &phase));
		done = smlm_collection_step(f->objects, TEST_COLLECTOR,
		    UINT32_MAX, &used, &ended);
		found.units[phase] += used;
		if (used > found.longest[phase])
			found.longest[phase] = used;
	} while (!done);
	fixture_holds(unit, ended == SMLM_ROOM_THERE &&
	    smlm_objects_collections(f->objects).live_words == 3);
	release(f);
	free(block);
	return (found);
}

/* The units that a pass over the bitmap of a heap of words takes. */
static uint32_t
stretches(uint32_t words)
{
	const uint32_t bitmap = (words + 31) / 32;

	return ((bitmap + SMLM_SCHED_BITMAP_STRETCH - 1) /
	    SMLM_SCHED_BITMAP_STRETCH);
}

/*
 * A collection of a full heap of one process's share of the default memory takes
 * no longer step than one of the least heap, and more units by exactly what its
 * bitmap has more: in the phase that computes, which writes a count for each word
 * of the bitmap, the words, and in each other phase the stretches of them.
 */
static void
test_collect_shared_heap(smlm_unit_t *unit)
{
	const uint32_t least = SMLM_BUDGET_LEAST_HEAP_SPACE_BYTES / 4;
	const uint32_t share = (SMLM_BUDGET_DEFAULT_MEMORY_BYTES -
	    SMLM_BUDGET_DEFAULT_STACK_BYTES - SMLM_BUDGET_DEFAULT_SCRATCH_BYTES -
	    SMLM_BUDGET_DEFAULT_MAILBOX_BYTES) / 4;
	const uint32_t words = (share - least) / 32;
	const uint32_t runs = stretches(share) - stretches(least);
	const full_heap_t small = collect_full_heap(unit, least);
	const full_heap_t large = collect_full_heap(unit, share);

	for (uint32_t phase = 1; phase <= SMLM_SCHED_COLLECTOR_STEP_COUNT;
	    phase++) {
		SMLM_CHECK_EQ(unit, large.longest[phase], small.longest[phase]);
		SMLM_CHECK_EQ(unit, large.units[phase] - small.units[phase],
		    phase == SMLM_SCHED_COLLECTOR_STEP_COMPUTE ? words : runs);
	}
}

/*
 * What becomes ready for another process has nothing of a heap written: a reset
 * is the same work under any heap.
 */
static void
test_reset_writes_no_heap(smlm_unit_t *unit)
{
	fixture_t *f = fixture(unit);
	uint32_t before[BLOCK_WORDS];

	(void)pair(unit, f, 1, 0);
	memcpy(before, f->block, sizeof(before));
	smlm_objects_reset(f->objects, f->code);
	SMLM_CHECK(unit, memcmp(before, f->block, sizeof(before)) == 0);
	SMLM_CHECK(unit, smlm_frontier(f->objects, SMLM_SPACE_HEAP) == HEAP_AT);
	release(f);
}

/*
 * The units, each a step of its own, of a collection whose one root, slot 3,
 * names an object of shape and payload words payload, every word null,
 * after a dead filler when moves, so that the slide moves the object: the
 * object memory collects at every collection point.
 */
static uint32_t
units_to_collect(smlm_unit_t *unit, uint32_t shape, uint32_t payload,
    bool moves)
{
	smlm_asm_t p = { .size = 0 };
	uint32_t stack[STEP_SLOTS] = { 0 }, source[SPAN_WORDS + 1] = { 0 };
	uint32_t steps = 0, used;
	smlm_room_outcome_t outcome = SMLM_ROOM_BOUNDS;
	smlm_frames_t frames = { .stack = stack, .words = STEP_SLOTS };
	smlm_label_t collects, callee;
	smlm_object_t o;
	maps_t m = { .count = 0 };
	fixture_t *f;

	smlm_op_li(&p, 3, 0);
	collects = smlm_asm_here(&p);
	map_here(&m, &p, 1u << 3);
	smlm_op_reserve(&p, 1);
	smlm_op_halt(&p, 3);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	frames.pc = smlm_asm_pc(&p, collects);
	f = two_function_fixture(unit, &p, callee, 1, &m);
	smlm_objects_collect_always(f->objects);
	if (moves)
		filler(unit, f, 3);
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, shape, 0, source,
	    payload, &o) > 0);
	stack[3] = smlm_object_word(&o);
	fixture_holds(unit, smlm_collection_begin(f->objects, TEST_COLLECTOR, &frames, 1,
	    &outcome));
	while (!smlm_collection_step(f->objects, TEST_COLLECTOR, 1, &used, &outcome) &&
	    steps < 10000)
		steps++;
	fixture_holds(unit, outcome == SMLM_ROOM_THERE);
	release(f);
	return (steps + 1);
}

/*
 * No unit grows with the size of an object, and the units cross and move
 * the payload stretch and the move chunk of the collector's figures.  BIG's
 * payload after its reference is one stretch, so marking and the update each
 * cross it in at most one unit more than a pair's two words take, where a word
 * per unit would take most of BIG_WORDS units more; the slide moves BIG's
 * BIG_WORDS + 1 words in chunks, at least one unit per chunk, where a word
 * per unit would take a unit per word.  A unit crosses no more than the
 * stretch: SPAN_PAST, whose payload after its reference is one word longer
 * than the stretch, takes one unit more than SPAN to mark and one more to
 * update, the two spanning the same words of the heap's map.
 */
static void
test_collect_units_bounded(smlm_unit_t *unit)
{
	uint32_t small = units_to_collect(unit, PAIR, 2, false);
	uint32_t big = units_to_collect(unit, BIG, BIG_WORDS, false);
	uint32_t moved = units_to_collect(unit, BIG, BIG_WORDS, true);
	uint32_t span = units_to_collect(unit, SPAN, SPAN_WORDS, false);
	uint32_t past = units_to_collect(unit, SPAN_PAST, SPAN_WORDS + 1, false);
	uint32_t chunks = (BIG_WORDS + 1 + SMLM_SCHED_MOVE_CHUNK - 1) /
	    SMLM_SCHED_MOVE_CHUNK;

	static_assert(BIG_WORDS - 2 <= SMLM_SCHED_PAYLOAD_STRETCH,
	    "BIG's payload after its reference is one stretch");
	static_assert(BIG_WORDS + 1 > 2 * SMLM_SCHED_MOVE_CHUNK,
	    "BIG moves in several chunks, far fewer than its words");
	static_assert(BIG_WORDS <= SPAN_WORDS + 1 && SPAN_WORDS + 2 <= HEAP_WORDS &&
	    SPAN_WORDS / 32 == (SPAN_WORDS + 1) / 32,
	    "the source holds BIG; SPAN_PAST fits the heap; SPAN and SPAN_PAST "
	    "span the same map words");
	SMLM_CHECK(unit, big <= small + 2);
	SMLM_CHECK(unit, moved >= big + chunks);
	SMLM_CHECK(unit, moved < big + BIG_WORDS + 1);
	SMLM_CHECK(unit, past == span + 2);
}

#define	SPARSE_HEAP	2048
#define	SPARSE_SCRATCH	32

/*
 * The units of each phase, added to units, of a collection of a heap of three
 * PAIRs, each naming the one before, with a dead byte array of gap words
 * below each.  Slot 3 names the last, and the three are there afterwards.
 */
static void
collect_sparse(smlm_unit_t *unit, uint32_t gap,
    uint32_t units[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1])
{
	static uint32_t block[OBJECT_BLOCK_WORDS(SPARSE_HEAP, SPARSE_SCRATCH)];
	const smlm_block_layout_t layout =
	    object_block_layout(SPARSE_HEAP, SPARSE_SCRATCH);
	uint32_t stack[STEP_SLOTS] = { 0 }, used;
	smlm_frames_t frames = { .stack = stack, .words = STEP_SLOTS };
	smlm_room_outcome_t outcome = SMLM_ROOM_BOUNDS;
	smlm_sched_collector_step_t phase = SMLM_SCHED_COLLECTOR_STEP_MARK;
	smlm_label_t collects, callee;
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	fixture_t *f;

	collects = smlm_asm_here(&p);
	map_here(&m, &p, 1u << 3);
	smlm_op_reserve(&p, 1);
	smlm_op_halt(&p, 3);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	frames.pc = smlm_asm_pc(&p, collects);
	f = two_function_fixture(unit, &p, callee, 1, &m);
	memset(block, 0xA5, sizeof(block));
	SMLM_CHECK(unit, smlm_objects_init(&f->storage, block,
	    sizeof(block) / sizeof(block[0]), &layout, f->code, &f->objects));
	smlm_objects_bind(f->objects, f->code, f->region_state);
	smlm_objects_collect_always(f->objects);
	for (uint32_t i = 1; i <= 3; i++) {
		filler(unit, f, gap);
		stack[3] = pair(unit, f, i, stack[3]);
	}
	SMLM_CHECK(unit, smlm_collection_begin(f->objects, TEST_COLLECTOR,
	    &frames, 1, &outcome));
	do {
		SMLM_CHECK(unit, smlm_collection_phase(f->objects, &phase));
		units[phase]++;
	} while (!smlm_collection_step(f->objects, TEST_COLLECTOR, 1, &used,
	    &outcome));
	SMLM_CHECK(unit, outcome == SMLM_ROOM_THERE);
	/* The three, slid to the heap's start. */
	SMLM_CHECK(unit, stack[3] == 4 * 7 && holds_pair(f, 4 * 7, 3, 4 * 4) &&
	    holds_pair(f, 4 * 4, 2, 4 * 1) && holds_pair(f, 4 * 1, 1, 0));
	release(f);
}

/*
 * A dead stretch of the heap takes units in the measure of its length, one
 * for each run of SMLM_SCHED_BITMAP_STRETCH words of the bitmap: more to
 * clear, to update across and to slide across than short gaps take, and far
 * fewer than one for each word of the bitmap.
 */
static void
test_collect_sparse(smlm_unit_t *unit)
{
	const uint32_t run = 32 * SMLM_SCHED_BITMAP_STRETCH, gap = 2 * run + 33;
	const smlm_sched_collector_step_t phases[] = {
	    SMLM_SCHED_COLLECTOR_STEP_MARK, SMLM_SCHED_COLLECTOR_STEP_UPDATE,
	    SMLM_SCHED_COLLECTOR_STEP_SLIDE };
	uint32_t near[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1] = { 0 };
	uint32_t far[SMLM_SCHED_COLLECTOR_STEP_COUNT + 1] = { 0 };
	uint32_t more;

	SMLM_CHECK(unit, 3 * (gap + 3) <= SPARSE_HEAP);
	collect_sparse(unit, 2, near);
	collect_sparse(unit, gap, far);
	for (size_t i = 0; i < sizeof(phases) / sizeof(phases[0]); i++) {
		more = far[phases[i]] - near[phases[i]];
		SMLM_CHECK(unit, more >= 3 * (gap / run) - 1 &&
		    more <= 3 * (gap / run + 1));
	}
}

/*
 * An object memory without a heap has no mark stack, and its working memory
 * may lie anywhere, here over the scratch: a collection at a collection
 * point that always collects visits a scratch object's reference words
 * without writing an entry for it, so the object is left as it was.
 */
static void
test_collect_no_heap(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	uint32_t stack[STEP_SLOTS] = { 0 }, element[2] = { 5, 0 };
	uint32_t before[3];
	smlm_frames_t frames = { .stack = stack, .words = STEP_SLOTS };
	smlm_label_t collects, callee;
	smlm_room_outcome_t ended;
	smlm_block_layout_t layout = LAYOUT;
	smlm_object_t o;
	fixture_t *f;

	smlm_op_li(&p, 3, 0);
	collects = smlm_asm_here(&p);
	map_here(&m, &p, 1u << 3);
	smlm_op_reserve(&p, 0);
	smlm_op_halt(&p, 3);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);				/* function 1 */
	frames.pc = smlm_asm_pc(&p, collects);
	f = two_function_fixture(unit, &p, callee, 1, &m);
	layout.heap_words = 0;
	layout.mark_stack_entries = 0;
	layout.mark_stack_at = SCRATCH_AT;
	fixture_holds(unit, smlm_objects_init(&f->storage, f->block,
	    BLOCK_WORDS, &layout, f->code, &f->objects));
	smlm_objects_bind(f->objects, f->code,
	    smlm_regions_init(&f->regions, UINT32_MAX));
	fixture_holds(unit, create(f, SMLM_SPACE_SCRATCH, RUN, 1, element, 2,
	    &o) > 0);
	memcpy(before, f->block + o.at, sizeof(before));
	smlm_objects_collect_always(f->objects);
	SMLM_CHECK(unit, smlm_collection_begin(f->objects, TEST_COLLECTOR, &frames, 0, &ended));
	(void)finish_collection(f, &ended);
	SMLM_CHECK(unit, ended == SMLM_ROOM_THERE);
	SMLM_CHECK(unit, memcmp(f->block + o.at, before, sizeof(before)) == 0);
	release(f);
}

/*
 * A step with no collection under way does nothing and ends with Bounds; a
 * collection cannot begin while another is under way; and a start drops a
 * collection begun before it, uncounted, so the next begins afresh.
 */
static void
test_collection_contract(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	uint32_t stack[STEP_SLOTS], used = 1;
	smlm_room_outcome_t ended = SMLM_ROOM_THERE;
	smlm_frames_t frames;
	fixture_t *f = slicing_fixture(unit, &p, &m, stack, &frames);

	SMLM_CHECK(unit, smlm_collection_step(f->objects, TEST_COLLECTOR, 5, &used, &ended) &&
	    used == 0 && ended == SMLM_ROOM_BOUNDS);
	SMLM_CHECK(unit, begin_collection(f, &frames) &&
	    !smlm_collection_begin(f->objects, TEST_COLLECTOR, &frames, 10, &ended) &&
	    ended == SMLM_ROOM_BOUNDS);
	SMLM_CHECK(unit, !smlm_collection_step(f->objects, TEST_COLLECTOR, 60, &used, &ended) &&
	    smlm_collection_pending(f->objects));
	smlm_objects_bind(f->objects, f->code,
	    smlm_regions_init(&f->regions, UINT32_MAX));
	SMLM_CHECK(unit, !smlm_collection_pending(f->objects));
	SMLM_CHECK(unit, begin_collection(f, &frames));
	(void)finish_collection(f, &ended);
	SMLM_CHECK(unit, ended == SMLM_ROOM_THERE);
	SMLM_CHECK(unit, smlm_objects_collections(f->objects).count == 1);
	release(f);
}

/*
 * Tries every change but the collector's on slicing_fixture()'s object
 * memory, whose collection is under way, a region open: a creation in the
 * heap and one in the scratch, a store, an element store and a freeze of
 * the scratch element (which no collection moves, so each would pass
 * otherwise), a store to the object slot 4 names, and a region's exit and
 * entry.  Each is refused, and the heap, both start maps, the scratch and
 * the region state are as they were.
 */
static void
check_changes_refused(smlm_unit_t *unit, fixture_t *f, const uint32_t *stack)
{
	uint32_t before[STACK_AT - HEAP_AT], element[2] = { 77, 0 };
	smlm_region_state_t now = smlm_region_now(f->region_state);
	smlm_shape_id_t run = smlm_shape_id(RUN);

	memcpy(before, f->block + HEAP_AT, sizeof(before));
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER,
	    SMLM_SPACE_SCRATCH, smlm_shape_id(PAIR), 0, 0) == SMLM_CREATE_BUSY);
	smlm_create_abandon(f->objects);
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER,
	    SMLM_SPACE_HEAP, smlm_shape_id(PAIR), 0, 0) == SMLM_CREATE_BUSY);
	SMLM_CHECK(unit, !smlm_creation_pending(f->objects));
	SMLM_CHECK(unit, !smlm_object_store(f->objects, 4 * SCRATCH_AT, run, 0,
	    77));
	SMLM_CHECK(unit, !smlm_object_element_store(f->objects, 4 * SCRATCH_AT,
	    run, 0, element));
	SMLM_CHECK(unit, !smlm_freeze(f->objects, 4 * SCRATCH_AT,
	    smlm_shape_id(FROZEN)));
	SMLM_CHECK(unit, !smlm_object_store(f->objects, stack[4],
	    smlm_shape_id(PAIR), 0, 77));
	SMLM_CHECK(unit, smlm_region_leave(f->region_state) ==
	    SMLM_REGION_REFUSED);
	SMLM_CHECK(unit, smlm_region_enter(f->region_state, 4) ==
	    SMLM_REGION_REFUSED);
	SMLM_CHECK(unit, memcmp(f->block + HEAP_AT, before,
	    sizeof(before)) == 0);
	SMLM_CHECK(unit, smlm_region_depth(f->region_state) == 1 &&
	    smlm_region_now(f->region_state).bump == now.bump &&
	    smlm_region_now(f->region_state).ceiling == now.ceiling);
}

/*
 * While a collection is under way the object memory refuses every change
 * but the collector's (check_changes_refused()), in marking after its first
 * unit and in the slide three units before the end, while BIG moves down
 * over its own source header; once it has ended, the collection has left
 * COLLECTED as if nothing had been tried, and the region opened before it
 * can be left again.
 */
static void
test_collection_refuses_changes(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	uint32_t stack[STEP_SLOTS], total, original;
	smlm_room_outcome_t ended;
	smlm_frames_t frames;
	fixture_t *f = slicing_fixture(unit, &p, &m, stack, &frames);

	original = smlm_frontier(f->objects, SMLM_SPACE_HEAP);
	fixture_holds(unit, begin_collection(f, &frames));
	total = finish_collection(f, &ended);
	fixture_holds(unit, total > 3);
	release(f);
	for (uint32_t i = 0; i < 2; i++) {
		uint32_t into = i == 0 ? 1 : total - 3;

		p = (smlm_asm_t){ .size = 0 };
		m = (maps_t){ .count = 0 };
		f = slicing_fixture(unit, &p, &m, stack, &frames);
		fixture_holds(unit, smlm_region_enter(f->region_state, 16) ==
		    SMLM_REGION_DONE &&
		    begin_collection(f, &frames) && step_units(f, into));
		/* Only the slide has moved the frontier back. */
		fixture_holds(unit, (smlm_frontier(f->objects,
		    SMLM_SPACE_HEAP) < original) == (i == 1));
		check_changes_refused(unit, f, stack);
		(void)finish_collection(f, &ended);
		SMLM_CHECK(unit, ended == SMLM_ROOM_THERE);
		SMLM_CHECK(unit, memcmp(f->block + HEAP_AT, COLLECTED,
		    sizeof(COLLECTED)) == 0 && memcmp(stack, COLLECTED_SLOTS,
		    sizeof(COLLECTED_SLOTS)) == 0);
		SMLM_CHECK(unit, smlm_region_leave(f->region_state) ==
		    SMLM_REGION_DONE);
		release(f);
	}
}

/* An instruction that sends, and one at another place. */
static const smlm_owner_t SENDER = { .kind = SMLM_PENDING_MESSAGE, .pc = 9 };
static const smlm_owner_t OTHER_SENDER = { .kind = SMLM_PENDING_MESSAGE,
    .pc = 8 };

/*
 * A process packs a message in its mark stack between collections and at no
 * time during one, whatever unit it stopped after; and a collection leaves the
 * same whatever a message left there.  A walk that goes on keeps the room for the
 * instruction that began it, and no collection, creation, build or region begins
 * until it ends.
 */
static void
test_packing_room(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	uint32_t stack[STEP_SLOTS], used, steps = 0;
	smlm_room_outcome_t ended;
	smlm_frames_t frames;
	fixture_t *f = slicing_fixture(unit, &p, &m, stack, &frames);
	const smlm_message_place_t place = { .at = 3, .depth = 1 }, *kept;
	uint8_t *room;

	/* Its mark stack holds less than a message. */
	SMLM_CHECK(unit, smlm_objects_packing_room(f->objects, SENDER,
	    &kept) == NULL);
	release(f);
	p = (smlm_asm_t){ .size = 0 };
	m = (maps_t){ .count = 0 };
	deep = true;
	f = slicing_fixture(unit, &p, &m, stack, &frames);
	deep = false;
	room = smlm_objects_packing_room(f->objects, SENDER,
	    &kept);
	SMLM_CHECK(unit, room == (uint8_t *)&f->block[MARK_STACK_AT]);
	memset(room, 0x5a, SMLM_IMAGE_GREATEST_MESSAGE_LIMIT);
	fixture_holds(unit, begin_collection(f, &frames));
	do {
		SMLM_CHECK(unit, smlm_objects_packing_room(f->objects, SENDER,
	    &kept) == NULL);
		steps++;
	} while (!smlm_collection_step(f->objects, TEST_COLLECTOR, 1, &used,
	    &ended) && steps < 10000);
	SMLM_CHECK(unit, ended == SMLM_ROOM_THERE &&
	    smlm_objects_packing_room(f->objects, SENDER,
	    &kept) == room);
	SMLM_CHECK(unit, memcmp(f->block + HEAP_AT, COLLECTED,
	    sizeof(COLLECTED)) == 0 && memcmp(stack, COLLECTED_SLOTS,
	    sizeof(COLLECTED_SLOTS)) == 0);
	/* The walk of a message that goes on. */
	SMLM_CHECK(unit, kept == NULL);
	smlm_message_walk_keep(f->objects, SENDER, &place);
	SMLM_CHECK(unit, smlm_objects_packing_room(f->objects, SENDER,
	    &kept) == room &&
	    smlm_objects_packing_room(f->objects, OTHER_SENDER,
	    &kept) == NULL);
	(void)smlm_objects_packing_room(f->objects, SENDER, &kept);
	SMLM_CHECK(unit, kept != NULL && kept->at == 3);
	SMLM_CHECK(unit, !begin_collection(f, &frames) &&
	    !smlm_collection_pending(f->objects));
	SMLM_CHECK(unit, smlm_create_begin(f->objects, TEST_OWNER,
	    SMLM_SPACE_HEAP, smlm_shape_id(PAIR), 0, 0) != SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_region_enter(f->region_state, 16) !=
	    SMLM_REGION_DONE);
	smlm_message_walk_end(f->objects);
	SMLM_CHECK(unit, smlm_objects_packing_room(f->objects, SENDER,
	    &kept) == room && kept == NULL);
	/* Nor does a walk outlive its process. */
	smlm_message_walk_keep(f->objects, SENDER, &place);
	smlm_objects_bind(f->objects, f->code, f->region_state);
	SMLM_CHECK(unit, smlm_objects_packing_room(f->objects, SENDER,
	    &kept) == room && kept == NULL);
	/* No other pending operation gives it either. */
	fixture_holds(unit, smlm_create_begin(f->objects, TEST_OWNER,
	    SMLM_SPACE_HEAP, smlm_shape_id(PAIR), 0, 0) == SMLM_CREATE_STARTED);
	SMLM_CHECK(unit, smlm_objects_packing_room(f->objects, SENDER,
	    &kept) == NULL);
	release(f);
}

/*
 * A store op, of a field or an element, to an object of the heap while a collection is under
 * way, inline or out of line by the strategy, faults with Bounds and writes
 * nothing.
 */
static void
check_store_mid_collection(smlm_unit_t *unit, smlm_isa_opcode_t op)
{
	const smlm_frames_t none = { 0 };
	const uint32_t held[BIG_WORDS] = { 5, 0, 7 };
	const uint32_t shape = op == SMLM_ISA_OPCODE_STF ||
	    op == SMLM_ISA_OPCODE_ADDOF ? CELL :
	    op == SMLM_ISA_OPCODE_STF2 || op == SMLM_ISA_OPCODE_STF3 ? BIG :
	    op == SMLM_ISA_OPCODE_STED ? RUN :
	    op == SMLM_ISA_OPCODE_STEB ? BYTES : WORDS;
	/* Packed elements follow the count word. */
	const uint32_t at = FIRST_REF / 4 + (shape == BYTES ? 2 : 1);
	uint32_t stack[STEP_SLOTS] = { 0 };
	smlm_asm_t p = { .size = 0 };
	smlm_room_outcome_t decided;
	smlm_process_t *process;
	smlm_object_t object;
	fixture_t *f;

	smlm_op_li(&p, 0, 77);
	smlm_op_li(&p, 1, FIRST_REF);
	/* Field 0, or element 0 by the index in slot 2, which stays 0. */
	if (shape == CELL || shape == BIG)
		emit_field(&p, op, 0, shape, 0);
	else
		emit_element(&p, op, 0, 1, shape, 2);
	f = step_fixture(unit, &p);
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, shape, 1, held,
	    shape == BIG ? BIG_WORDS : shape == RUN ? 2 : 1, &object) > 0 &&
	    smlm_object_word(&object) == FIRST_REF);
	process = start_steps(unit, f, stack);
	/* The start ends a collection under way, so this one begins after it. */
	fixture_holds(unit, smlm_collection_begin(f->objects, TEST_COLLECTOR,
	    &none, HEAP_WORDS, &decided));
	SMLM_CHECK(unit, faulted_bounds(interpret(process,
	    smlm_fuel(1000))));
	SMLM_CHECK(unit, f->block[at] == held[0]);
	if (shape == BIG)
		SMLM_CHECK(unit, f->block[at + 1] == 0 &&
		    f->block[at + 2] == held[2]);
	release(f);
}

static void
test_step_store_mid_collection(smlm_unit_t *unit)
{
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_STF);
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_STF2);
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_STF3);
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_ADDOF);
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_STE);
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_STEW);
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_STED);
	check_store_mid_collection(unit, SMLM_ISA_OPCODE_STEB);
}

/* The program of turns_fixture(), its root maps and its two RESERVEs. */
typedef struct turns turns_t;

struct turns {
	smlm_asm_t	p;
	maps_t		m;
	smlm_label_t	first, second;
};

/*
 * Writes a program, *t, whose second RESERVE finds too little room: a dead
 * array fills all of the heap but 8 words, and the program reserves 3, makes
 * a pair from slot 2 in slot 1 and reserves 6.
 * Where called, that RESERVE is the first instruction of function 1, which
 * function 0 calls right after making the pair, its continuation listing
 * slot 1, so the collection walks two frames from a callee that has run
 * nothing yet; else function 0 reserves itself, slot 1 listed at the
 * RESERVE.  The collection keeps the pair and drops the array, and
 * function 0 halts with slot 1.
 */
static fixture_t *
turns_fixture(smlm_unit_t *unit, turns_t *t, bool called)
{
	smlm_asm_t *p = &t->p;
	maps_t *m = &t->m;
	smlm_label_t callee;
	smlm_object_t o;
	fixture_t *f;

	*t = (turns_t){ .p = { .size = 0 } };
	smlm_op_li(p, 2, 0x77);
	t->first = smlm_asm_here(p);
	map_here(m, p, 0);
	smlm_op_reserve(p, 3);
	smlm_op_alloc(p, 1, 2, PAIR);
	if (called) {
		smlm_op_call(p, 4, 1);
		map_here(m, p, 1u << 1);
		smlm_op_halt(p, 1);
		callee = smlm_asm_here(p);		/* function 1 */
		t->second = callee;
		map_here(m, p, 0);
		smlm_op_reserve(p, 6);
		smlm_op_ret(p, 0, 0);
	} else {
		t->second = smlm_asm_here(p);
		map_here(m, p, 1u << 1);
		smlm_op_reserve(p, 6);
		smlm_op_halt(p, 1);
		callee = smlm_asm_here(p);
		smlm_op_halt(p, 0);			/* function 1 */
	}
	f = two_function_fixture(unit, p, callee, 1, m);
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, BYTES,
	    (HEAP_WORDS - 10) * 4, NULL, 0, &o) > 0);
	return (f);
}

/* Starts function 0 of turns_fixture()'s program on f. */
static smlm_process_t *
turns_start(smlm_unit_t *unit, fixture_t *f, uint32_t stack[STEP_SLOTS])
{
	smlm_process_t *process;
	smlm_start_t request = { .code = f->code, .objects = f->objects,
	    .stack = stack, .entry = smlm_function_id(0),
	    .stack_words = smlm_words(STEP_SLOTS), .scratch_bytes = UINT32_MAX };

	fixture_holds(unit, smlm_process_start(&request, &f->process,
	    &process).started);
	return (process);
}

/*
 * turns_fixture()'s program, written afresh in *t, which the
 * fixture reads until released, on a fresh fixture under the stress mode
 * that collects at every reservation where always, its process started.
 */
static fixture_t *
turns_ready(smlm_unit_t *unit, turns_t *t, bool called, bool always,
    uint32_t stack[STEP_SLOTS], smlm_process_t **process)
{
	fixture_t *f = turns_fixture(unit, t, called);

	if (always)
		smlm_objects_collect_always(f->objects);
	*process = turns_start(unit, f, stack);
	return (f);
}

/*
 * A collection point that starts a collection spends the process's turns
 * on it.  Run one step per call (a call with no fuel asks the price of the
 * next step, a call with exactly that runs it), every step of a
 * collection asks the fuel that the generated figures give its phase, the
 * PC stays at the RESERVE that began it, and the step that ends the
 * collection commits that RESERVE; the heap, the stack, the result, the
 * count of collections and the fuel spent equal those of one call with
 * fuel enough, the run to completion.  Under quanta of several sizes the same holds.  Where
 * called, the collecting RESERVE directly follows a CALL, so every stop
 * falls between two steps with two frames on the stack; where always,
 * the first RESERVE collects too.
 */
static void
collect_in_turns(smlm_unit_t *unit, bool called, bool always)
{
	uint32_t golden[STACK_AT - HEAP_AT], stack[STEP_SLOTS];
	uint32_t golden_stack[STEP_SLOTS];
	turns_t t;
	smlm_sched_collector_step_t phase;
	smlm_process_t *process;
	smlm_call_t call;
	fixture_t *f = turns_ready(unit, &t, called, always, stack, &process);
	const uint32_t first = smlm_asm_pc(&t.p, t.first);
	const uint32_t second = smlm_asm_pc(&t.p, t.second);
	uint64_t collections, golden_spent, spent;
	uint32_t collecting = 0, given, pc, phases = 0;
	bool priced = true;

	call = interpret(process, smlm_fuel(1000));
	golden_spent = 1000 - call.left.raw;
	collections = smlm_objects_collections(f->objects).count;
	SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
	    call.value == FIRST_REF && collections == (always ? 2 : 1));
	memcpy(golden, f->block + HEAP_AT, sizeof(golden));
	memcpy(golden_stack, stack, sizeof(golden_stack));
	release(f);

	for (uint32_t quantum = 0; quantum <= 40; quantum += 20) {
		f = turns_ready(unit, &t, called, always, stack, &process);
		spent = 0;
		for (uint32_t i = 0; i < 10000; i++) {
			given = quantum;
			if (quantum == 0) {
				call = interpret(process, smlm_fuel(0));
				if (smlm_collection_phase(f->objects, &phase)) {
					collecting++;
					phases |= 1u << phase;
					pc = smlm_process_pc(process).raw;
					priced = priced && call.needed.raw ==
					    phase_figures(phase).fuel &&
					    (pc == second || (always && pc == first));
				}
				given = call.needed.raw;
				call = interpret(process, call.needed);
				priced = priced && (call.result !=
				    SMLM_ISA_RESULT_OUT_OF_FUEL || call.left.raw == 0);
			} else
				call = interpret(process, smlm_fuel(quantum));
			spent += given - call.left.raw;
			if (call.result != SMLM_ISA_RESULT_OUT_OF_FUEL)
				break;
		}
		SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED &&
		    call.value == FIRST_REF && spent == golden_spent);
		SMLM_CHECK(unit, memcmp(f->block + HEAP_AT, golden,
		    sizeof(golden)) == 0 && memcmp(stack, golden_stack,
		    sizeof(golden_stack)) == 0);
		SMLM_CHECK(unit,
		    smlm_objects_collections(f->objects).count == collections);
		release(f);
	}
	SMLM_CHECK(unit, priced);
	SMLM_CHECK(unit, collecting >= SMLM_SCHED_COLLECTOR_STEP_COUNT);
	SMLM_CHECK(unit, phases == (1u << SMLM_SCHED_COLLECTOR_STEP_COMPUTE |
	    1u << SMLM_SCHED_COLLECTOR_STEP_MARK |
	    1u << SMLM_SCHED_COLLECTOR_STEP_SLIDE |
	    1u << SMLM_SCHED_COLLECTOR_STEP_UPDATE));
}

#ifdef SMLM_EVERY_DISPATCH
/*
 * A program whose collection, or whose construction in chunks, a window
 * ends in: the collecting one makes a pair and reserves room that a dead
 * array has taken, as turns_fixture()'s does, and then runs steps of more
 * than a window; the other builds an array of 6 elements of FIVE in three
 * chunks.  Both halt with a reference to what they made.
 */
static fixture_t *
windows_fixture(smlm_unit_t *unit, smlm_asm_t *p, maps_t *m, bool collects)
{
	smlm_label_t callee;
	smlm_object_t o;
	fixture_t *f;

	*p = (smlm_asm_t){ .size = 0 };
	*m = (maps_t){ .count = 0 };
	if (!collects) {
		smlm_op_li(p, 1, 6);
		for (uint32_t s = 0; s < 5; s++)
			smlm_op_li(p, 2 + s, 0x1000 + s);
		smlm_op_allocn(p, 2, 1, FIVE);
		smlm_op_halt(p, 2);
		return (step_fixture(unit, p));
	}
	smlm_op_li(p, 2, 0x77);
	map_here(m, p, 0);
	smlm_op_reserve(p, 3);
	smlm_op_alloc(p, 1, 2, PAIR);
	map_here(m, p, 1u << 1);
	smlm_op_reserve(p, 6);
	for (uint32_t i = 0; i < SMLM_ISA_POLL; i++)
		smlm_op_nop(p);
	smlm_op_halt(p, 1);
	callee = smlm_asm_here(p);
	smlm_op_halt(p, 0);				/* function 1 */
	f = two_function_fixture(unit, p, callee, 1, m);
	fixture_holds(unit, create(f, SMLM_SPACE_HEAP, BYTES,
	    (HEAP_WORDS - 10) * 4, NULL, 0, &o) > 0);
	return (f);
}

/* What a run of windows_fixture()'s program leaves. */
typedef struct {
	uint32_t	block[STACK_AT - HEAP_AT];
	uint32_t	stack[STEP_SLOTS];
	uint64_t	collections;
	smlm_call_t	end;
} left_t;

static void
leave(const fixture_t *f, const uint32_t stack[STEP_SLOTS], smlm_call_t end,
    left_t *left)
{
	memcpy(left->block, f->block + HEAP_AT, sizeof(left->block));
	memcpy(left->stack, stack, sizeof(left->stack));
	left->collections = smlm_objects_collections(f->objects).count;
	left->end = end;
}

static bool
same_left(const left_t *a, const left_t *b)
{
	return (memcmp(a->block, b->block, sizeof(a->block)) == 0 &&
	    memcmp(a->stack, b->stack, sizeof(a->stack)) == 0 &&
	    a->collections == b->collections &&
	    smlm_same_answer(&a->end, &b->end));
}

/* At a poll: whether the operation of the program is under way. */
typedef struct {
	const smlm_objects_t	*objects;
	uint32_t		 under_way;
} seen_t;

static void
see(void *ctx)
{
	seen_t *seen = ctx;

	if (smlm_collection_pending(seen->objects) ||
	    smlm_creation_pending(seen->objects))
		seen->under_way++;
}

/*
 * The model of a call of quantum on f's program (support.h), told each step
 * of a run of one step per call, and what that run leaves.
 */
static smlm_work_model_t
modeled(smlm_unit_t *unit, fixture_t *f, uint32_t quantum, left_t *left)
{
	uint32_t stack[STEP_SLOTS];
	smlm_process_t *process = turns_start(unit, f, stack);
	smlm_work_model_t m = smlm_work_begin(quantum);
	smlm_work_pending_t s = { .spent = 0 };
	smlm_call_t call;

	do {
		call = interpret(process, smlm_fuel(0));
		s.price = call.needed.raw;
		smlm_work_step(&m, &s);
		s.spent += s.price;
		call = interpret(process, call.needed);
	} while (call.result == SMLM_ISA_RESULT_OUT_OF_FUEL);
	call.left.raw = quantum - s.spent;
	leave(f, stack, call, left);
	return (m);
}

/*
 * One call of a quantum of several windows through a collection, and
 * through a construction in chunks, under each strategy.  It polls and does
 * the fuel work that the steps of a run of one step per call imply: the
 * polls at the same fuel under every strategy, one of them inside the
 * operation.  Stopped at each poll in turn, the
 * operation under way or not, and called again with what it left, it leaves
 * what the uninterrupted call does.
 */
static void
test_step_windows_in_operations(smlm_unit_t *unit)
{
	const uint32_t quantum = 1000;
	uint32_t stack[STEP_SLOTS];
	smlm_asm_t p;
	maps_t m;
	left_t cut, golden, whole;
	seen_t seen;
	smlm_work_model_t model;
	smlm_call_work_t work;
	smlm_polls_t first, polls;
	static const _Atomic uint32_t set = 1;
	smlm_stop_reader_t reader = smlm_polls_reader(&polls);
	smlm_stop_reader_t stopping = smlm_stop_reader(&set, NULL, NULL);
	smlm_process_t *process;
	smlm_call_t call;
	fixture_t *f;

	for (uint32_t c = 0; c < 2; c++) {
		for (size_t n = 0; n < SMLM_STRATEGIES; n++) {
			smlm_dispatch_t strategy = smlm_strategies[n];

			f = windows_fixture(unit, &p, &m, c == 0);
			model = modeled(unit, f, quantum, &golden);
			release(f);

			f = windows_fixture(unit, &p, &m, c == 0);
			process = turns_start(unit, f, stack);
			seen = (seen_t){ .objects = f->objects };
			polls = (smlm_polls_t){ .at_poll = see, .ctx = &seen };
			call = smlm_interpret_by(strategy, process,
			    smlm_fuel(quantum), &reader, &work, NULL);
			leave(f, stack, call, &whole);
			release(f);
			SMLM_CHECK(unit, call.result == SMLM_ISA_RESULT_HALTED);
			SMLM_CHECK(unit, same_left(&whole, &golden));
			SMLM_CHECK(unit, seen.under_way > 0);
			SMLM_CHECK(unit, smlm_same_polls(&polls, &model.polls));
			SMLM_CHECK(unit, smlm_same_work(&work, &model.work));
			SMLM_CHECK(unit, smlm_polls_apart(&polls,
			    quantum - call.left.raw));
			if (n == 0)
				first = polls;
			SMLM_CHECK(unit, smlm_same_polls(&polls, &first));

			/* With nothing told of the polls, as many are made. */
			f = windows_fixture(unit, &p, &m, c == 0);
			model = modeled(unit, f, quantum, &golden);
			release(f);
			f = windows_fixture(unit, &p, &m, c == 0);
			process = turns_start(unit, f, stack);
			call = smlm_interpret_by(strategy, process,
			    smlm_fuel(quantum), &smlm_unstopped, &work, NULL);
			leave(f, stack, call, &cut);
			release(f);
			SMLM_CHECK(unit, same_left(&cut, &golden));
			SMLM_CHECK(unit, work.polls == first.count);
			SMLM_CHECK(unit, smlm_same_work(&work, &model.work));

			/* Stopped again and again, each time at its first poll. */
			f = windows_fixture(unit, &p, &m, c == 0);
			process = turns_start(unit, f, stack);
			call.left.raw = quantum;
			do {
				uint32_t before = call.left.raw;

				call = smlm_interpret_by(strategy, process,
				    call.left, &stopping, &work, NULL);
				SMLM_CHECK(unit, before > call.left.raw &&
				    before - call.left.raw <= SMLM_ISA_POLL);
			} while (call.result == SMLM_ISA_RESULT_STOPPED);
			leave(f, stack, call, &cut);
			release(f);
			SMLM_CHECK(unit, same_left(&cut, &golden));

			for (uint32_t k = 0; k < first.count; k++) {
				f = windows_fixture(unit, &p, &m, c == 0);
				process = turns_start(unit, f, stack);
				polls = (smlm_polls_t){ .stops = true,
				    .stop_from = first.at[k] };
				call = smlm_interpret_by(strategy, process,
				    smlm_fuel(quantum), &reader, &work, NULL);
				SMLM_CHECK(unit, call.result ==
				    SMLM_ISA_RESULT_STOPPED &&
				    call.left.raw == quantum - first.at[k]);
				polls.stops = false;
				call = smlm_interpret_by(strategy, process,
				    call.left, &reader, &work, NULL);
				leave(f, stack, call, &cut);
				SMLM_CHECK(unit, same_left(&cut, &whole));
				release(f);
			}
		}
	}
}
#endif

/*
 * Collections in turns (collect_in_turns()), at a RESERVE of the caller
 * and at one that directly follows a CALL, each also under the stress
 * mode.  A stop between two steps, here in the update, leaves the
 * collection pending at the RESERVE, uncounted.
 */
static void
test_step_collect_in_turns(smlm_unit_t *unit)
{
	uint32_t stack[STEP_SLOTS];
	turns_t t;
	smlm_sched_collector_step_t phase;
	smlm_process_t *process;
	fixture_t *f;

	for (uint32_t i = 0; i < 4; i++)
		collect_in_turns(unit, (i & 1) != 0, (i & 2) != 0);

	f = turns_ready(unit, &t, false, false, stack, &process);
	for (uint32_t i = 0; i < 10000 && !(smlm_collection_phase(f->objects,
	    &phase) && phase == SMLM_SCHED_COLLECTOR_STEP_UPDATE); i++)
		(void)interpret(process,
		    interpret(process, smlm_fuel(0)).needed);
	SMLM_CHECK(unit, smlm_collection_pending(f->objects) &&
	    smlm_process_pc(process).raw == smlm_asm_pc(&t.p, t.second) &&
	    smlm_objects_collections(f->objects).count == 0);
	release(f);
}

#ifdef SMLM_STRESS_COLLECT
#define	MOVES_HEAP	128
#define	MOVES_SLOTS	6
#define	MOVES_LAG	SMLM_SHIFT_APART

typedef struct moving moving_t;

/* An object memory whose heap moves or stays, and the slots that hold it. */
struct moving {
	smlm_objects_storage_t	 storage;
	smlm_regions_storage_t	 regions;
	smlm_objects_t		*objects;
	uint32_t		 stack[STEP_SLOTS];
	uint32_t		 block[OBJECT_BLOCK_WORDS(MOVES_HEAP, 32)];
};

static void
moving_open(smlm_unit_t *unit, moving_t *m, const smlm_code_t *code,
    uint32_t shift)
{
	smlm_block_layout_t layout = object_block_layout(MOVES_HEAP, 32);

	memset(m, 0, sizeof(*m));
	layout.heap_shift = shift;
	SMLM_CHECK(unit, smlm_objects_init(&m->storage, m->block,
	    OBJECT_BLOCK_WORDS(MOVES_HEAP, 32), &layout, code, &m->objects));
	smlm_objects_bind(m->objects, code, smlm_regions_init(&m->regions,
	    32 * 4));
}

/* A PAIR in space of m of scalar and the object that slot to names. */
static uint32_t
pair_in(smlm_unit_t *unit, moving_t *m, smlm_space_kind_t space,
    uint32_t scalar, uint32_t to)
{
	const uint32_t payload[2] = { scalar, m->stack[to] };
	smlm_object_t o;

	if (smlm_create_begin(m->objects, TEST_OWNER, space,
	    smlm_shape_id(PAIR), 0, 2) != SMLM_CREATE_STARTED ||
	    smlm_create_step(m->objects, TEST_OWNER, payload, &o) !=
	    SMLM_CREATE_DONE)
		smlm_unit_fail(unit, __FILE__, __LINE__, "pair_in"), exit(1);
	return (smlm_object_word(&o));
}

/* Puts in slot such a PAIR of the heap. */
static void
moving_pair(smlm_unit_t *unit, moving_t *m, uint32_t slot, uint32_t scalar,
    uint32_t to)
{
	m->stack[slot] = pair_in(unit, m, SMLM_SPACE_HEAP, scalar, to);
}

/* Collects m, and gives the units that its steps took. */
static void
moving_collect(smlm_unit_t *unit, moving_t *m, uint32_t pc, uint32_t *units)
{
	const smlm_frames_t frames = { .stack = m->stack, .words = STEP_SLOTS,
	    .base = 0, .pc = pc };
	smlm_room_outcome_t ended;
	uint32_t used;

	SMLM_CHECK(unit, smlm_collection_begin(m->objects, TEST_COLLECTOR,
	    &frames, 1, &ended));
	*units = 0;
	while (!smlm_collection_step(m->objects, TEST_COLLECTOR, UINT32_MAX,
	    &used, &ended))
		*units += used;
	*units += used;
	SMLM_CHECK(unit, ended == SMLM_ROOM_THERE);
}

/*
 * A heap that moves at every collection beside one that stays, of the same
 * objects: PAIRs named by listed slots, one of them replaced before each
 * collection, and one that a scratch object alone names.  Both hold the same
 * scalars and take the same units; no pair of the heap that moves is where it
 * was after any of the MOVES_LAG collections before, and the words that the
 * move left hold the poison.
 * The collections go round the places of the heap more than twice.
 */
static void
test_collect_moves(smlm_unit_t *unit)
{
	static moving_t moves, stays;
	static uint32_t had[MOVES_SLOTS][MOVES_LAG];
	const smlm_access_t load = { .kind = SMLM_ACCESS_LOAD,
	    .shape = smlm_shape_id(PAIR) };
	uint32_t scalars[MOVES_SLOTS], names[MOVES_SLOTS];
	uint32_t age[MOVES_SLOTS] = { 0 };
	uint32_t random = 1, slot, live, end, was_end, was_at, at, v, pc,
	    units, held;
	smlm_asm_t p = { .size = 0 };
	maps_t m = { .count = 0 };
	smlm_label_t collects, callee;
	fixture_t *f;

	collects = smlm_asm_here(&p);
	map_here(&m, &p, (1u << MOVES_SLOTS) - 1);
	smlm_op_reserve(&p, 1);
	smlm_op_halt(&p, 0);
	callee = smlm_asm_here(&p);
	smlm_op_halt(&p, 0);
	f = two_function_fixture(unit, &p, callee, 1, &m);
	pc = smlm_asm_pc(&p, collects);
	moving_open(unit, &moves, f->code, SMLM_SHIFT_ROOM(MOVES_HEAP));
	moving_open(unit, &stays, f->code, 0);
	smlm_objects_collect_always(moves.objects);
	smlm_objects_collect_always(stays.objects);
	/* The first names itself through the last, which holds null still. */
	for (slot = 0; slot < MOVES_SLOTS; slot++) {
		scalars[slot] = slot;
		names[slot] = slot == 0 ? 0 : slot - 1;
		moving_pair(unit, &moves, slot, slot, names[slot]);
		moving_pair(unit, &stays, slot, slot, names[slot]);
	}
	/* A scratch object names a pair that its slot will not name for long. */
	held = pair_in(unit, &moves, SMLM_SPACE_SCRATCH, 0, MOVES_SLOTS - 1);
	(void)pair_in(unit, &stays, SMLM_SPACE_SCRATCH, 0, MOVES_SLOTS - 1);
	was_at = 1;
	for (uint32_t round = 0; round < 700; round++) {
		random = random * 1664525 + 1013904223;
		slot = (random >> 16) % MOVES_SLOTS;
		/* Mostly the youngest, so that a few live for long. */
		if ((random >> 24) % 8 != 0)
			slot = MOVES_SLOTS - 1;
		names[slot] = scalars[MOVES_SLOTS - 2];
		scalars[slot] = 100 + round;
		age[slot] = 0;
		moving_pair(unit, &moves, slot, scalars[slot], MOVES_SLOTS - 2);
		moving_pair(unit, &stays, slot, scalars[slot], MOVES_SLOTS - 2);

		was_end = smlm_frontier(moves.objects, SMLM_SPACE_HEAP);
		live = (uint32_t)smlm_objects_collections(
		    moves.objects).live_words;
		moving_collect(unit, &moves, pc, &units);
		moving_collect(unit, &stays, pc, &v);
		SMLM_CHECK(unit, units == v);
		end = smlm_frontier(moves.objects, SMLM_SPACE_HEAP);
		live = (uint32_t)smlm_objects_collections(
		    moves.objects).live_words - live;
		at = end - live;
		SMLM_CHECK(unit, at != was_at);
		for (uint32_t w = was_at; w < was_end; w++)
			SMLM_CHECK(unit, (w >= at && w < end) ||
			    moves.block[w] == SMLM_SHIFT_POISON);
		was_at = at;
		SMLM_CHECK(unit, smlm_object_load(moves.objects, held, &load,
		    1, &v) && smlm_object_load(moves.objects, v, &load, 0, &v) &&
		    v == MOVES_SLOTS - 1);

		for (slot = 0; slot < MOVES_SLOTS; slot++) {
			SMLM_CHECK(unit, smlm_object_load(moves.objects,
			    moves.stack[slot], &load, 0, &v) &&
			    v == scalars[slot]);
			SMLM_CHECK(unit, smlm_object_load(stays.objects,
			    stays.stack[slot], &load, 0, &v) &&
			    v == scalars[slot]);
			SMLM_CHECK(unit, smlm_object_load(moves.objects,
			    moves.stack[slot], &load, 1, &v));
			SMLM_CHECK(unit, v == 0 ? slot == 0 :
			    smlm_object_load(moves.objects, v, &load, 0, &v) &&
			    v == names[slot]);
			for (uint32_t i = 0; i < age[slot] && i < MOVES_LAG; i++)
				SMLM_CHECK(unit, had[slot][i] !=
				    moves.stack[slot]);
			had[slot][age[slot]++ % MOVES_LAG] = moves.stack[slot];
		}
	}
	release(f);
}
#endif

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_step_collect_in_turns),
	SMLM_UNIT_CASE(test_collection_refuses_changes),
	SMLM_UNIT_CASE(test_packing_room),
	SMLM_UNIT_CASE(test_step_store_mid_collection),
	SMLM_UNIT_CASE(test_step_closure_calls),
	SMLM_UNIT_CASE(test_step_closure_call_faults),
	SMLM_UNIT_CASE(test_step_closure_call_stack_limit),
	SMLM_UNIT_CASE(test_collect_in_steps),
	SMLM_UNIT_CASE(test_collect_units_bounded),
	SMLM_UNIT_CASE(test_collect_sparse),
	SMLM_UNIT_CASE(test_collect_no_heap),
	SMLM_UNIT_CASE(test_collection_contract),
	SMLM_UNIT_CASE(test_collect_survivors),
#ifdef SMLM_STRESS_COLLECT
	SMLM_UNIT_CASE(test_collect_moves),
#endif
	SMLM_UNIT_CASE(test_collect_walk),
	SMLM_UNIT_CASE(test_collect_refusals),
	SMLM_UNIT_CASE(test_collect_always),
	SMLM_UNIT_CASE(test_collect_region_reference),
	SMLM_UNIT_CASE(test_collect_older),
	SMLM_UNIT_CASE(test_collect_shared_heap),
	SMLM_UNIT_CASE(test_reset_writes_no_heap),
	SMLM_UNIT_CASE(test_collect_nested_regions),
	SMLM_UNIT_CASE(test_collect_region_left),
	SMLM_UNIT_CASE(test_collect_always_regions),
#ifdef SMLM_EVERY_DISPATCH
	SMLM_UNIT_CASE(test_counts_resumed_once),
#endif
	SMLM_UNIT_CASE(test_shadow_agrees),
	SMLM_UNIT_CASE(test_shadow_omitted_live),
	SMLM_UNIT_CASE(test_shadow_element),
	SMLM_UNIT_CASE(test_shadow_empty_payload),
	SMLM_UNIT_CASE(test_shadow_window_widths),
	SMLM_UNIT_CASE(test_shadow_element_input),
	SMLM_UNIT_CASE(test_shadow_return_to_itself),
	SMLM_UNIT_CASE(test_step_region_allocation),
	SMLM_UNIT_CASE(test_step_region_limit_no_wrap),
	SMLM_UNIT_CASE(test_step_region_ceiling),
	SMLM_UNIT_CASE(test_step_region_nested),
	SMLM_UNIT_CASE(test_step_region_fixed),
	SMLM_UNIT_CASE(test_step_region_checked),
	SMLM_UNIT_CASE(test_step_create_without_objects),
	SMLM_UNIT_CASE(test_step_region_poisoning),
	SMLM_UNIT_CASE(test_step_freeze),
	SMLM_UNIT_CASE(test_step_freeze_faults),
	SMLM_UNIT_CASE(test_step_element_run),
	SMLM_UNIT_CASE(test_step_pair_over_operands),
	SMLM_UNIT_CASE(test_step_scratch_elements),
	SMLM_UNIT_CASE(test_step_element_packed),
	SMLM_UNIT_CASE(test_step_element_forms),
	SMLM_UNIT_CASE(test_step_element_faults),
	SMLM_UNIT_CASE(test_step_moved_index),
	SMLM_UNIT_CASE(test_step_alloc_price),
	SMLM_UNIT_CASE(test_step_alloc_other_owner),
	SMLM_UNIT_CASE(test_step_allocn_run),
	SMLM_UNIT_CASE(test_step_array_of_each_length),
	SMLM_UNIT_CASE(test_step_whole_over_its_input),
	SMLM_UNIT_CASE(test_step_region_fixed_of_chunks),
	SMLM_UNIT_CASE(test_step_allocn_packed_and_empty),
	SMLM_UNIT_CASE(test_step_allocn_price_and_faults),
	SMLM_UNIT_CASE(test_step_allocn_stopped_after_every_step),
	SMLM_UNIT_CASE(test_step_reserve_and_alloc),
	SMLM_UNIT_CASE(test_step_alloc_starts),
	SMLM_UNIT_CASE(test_step_alloc_heap_limit),
	SMLM_UNIT_CASE(test_step_alloc_stopped_after_every_step),
	SMLM_UNIT_CASE(test_held_object_refused),
	SMLM_UNIT_CASE(test_headers),
	SMLM_UNIT_CASE(test_layout_refused),
	SMLM_UNIT_CASE(test_creation_stopped_after_every_step),
	SMLM_UNIT_CASE(test_size_from_count),
	SMLM_UNIT_CASE(test_packed_tail_zero),
	SMLM_UNIT_CASE(test_resolver_refusals),
	SMLM_UNIT_CASE(test_resolver_accesses),
	SMLM_UNIT_CASE(test_store),
	SMLM_UNIT_CASE(test_step_tag),
	SMLM_UNIT_CASE(test_step_tag_faults),
	SMLM_UNIT_CASE(test_step_interior_words),
	SMLM_UNIT_CASE(test_step_field_load_other_shape),
	SMLM_UNIT_CASE(test_step_load_each_word),
	SMLM_UNIT_CASE(test_load_past_size),
	SMLM_UNIT_CASE(test_step_store_then_load),
	SMLM_UNIT_CASE(test_step_store_faults),
	SMLM_UNIT_CASE(test_step_field_runs),
	SMLM_UNIT_CASE(test_step_field_runs_in_region),
	SMLM_UNIT_CASE(test_step_field_runs_fault),
	SMLM_UNIT_CASE(test_step_added_field),
	SMLM_UNIT_CASE(test_step_length),
	SMLM_UNIT_CASE(test_step_constants),
	SMLM_UNIT_CASE(test_step_odd_constants),
	SMLM_UNIT_CASE(test_step_constant_writes_fault),
	SMLM_UNIT_CASE(test_step_length_vector_of_array),
	SMLM_UNIT_CASE(test_step_null_faults),
	SMLM_UNIT_CASE(test_start_objects_of_other_code),
};

#ifdef SMLM_EVERY_DISPATCH
/* The cases that run their code under every strategy themselves. */
static const smlm_unit_case_t once[] = {
	SMLM_UNIT_CASE(test_step_field_faults_every_dispatch),
	SMLM_UNIT_CASE(test_step_windows_in_operations),
};
#endif

int
main(int argc, char *argv[])
{
#ifdef SMLM_EVERY_DISPATCH
	return (smlm_strategies_main(cases, sizeof(cases) / sizeof(cases[0]),
	    once, sizeof(once) / sizeof(once[0]), argc, argv));
#else
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
#endif
}
