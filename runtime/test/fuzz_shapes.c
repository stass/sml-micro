/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the shape and constant sections.  It checks that:
 *
 *   - admission gives a verdict, and a refusal is a shape or constant rule
 *     (the program is fixed and valid, so no other rule can refuse);
 *   - admission writes no byte of either section, reads none outside them
 *     and writes none outside the start map (the allocations are exact: the
 *     sanitizer build reports any such access);
 *   - the start map of admitted constants marks exactly their headers, and
 *     the verifier passes or names a constant at a header;
 *   - an admitted table gives back a shape for every ID of the table and
 *     none for a built-in ID or one past it, and its bitmap bits are read
 *     inside the section;
 *   - a creation of each shape either is refused before writing or
 *     publishes an object that the collector's access and the load of its
 *     own shape resolve, with the frontier past it, and nothing outside the
 *     heap and its map is written.
 */

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "fuzz_shapes.h"
#include "least_quotas.h"
#include "object.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "verifier.h"

#define	HEAP_WORDS	96

/* The owner of the creations the fuzzer begins: no instruction's. */
#define	TEST_OWNER	((smlm_owner_t){ .kind = SMLM_PENDING_CREATION, \
			    .pc = UINT32_MAX })
#define	GUARD		0x5a5a5a5au

static void	check_root_maps(const smlm_code_t *code, const uint8_t *table,
    size_t bytes);
static void	check_starts(const smlm_code_t *code);
static uint32_t	constant_word(const smlm_constants_t *k, uint32_t w);
static void	exercise_objects(const smlm_code_t *code);
static void	verify(const smlm_code_t *code);

static void
require(bool holds, const char *what)
{
	if (!holds) {
		fprintf(stderr, "fuzz_shapes: %s\n", what);
		abort();
	}
}

static uint8_t *
allocate(size_t bytes)
{
	uint8_t *p;

	/* malloc(0) may return NULL: one byte more costs nothing. */
	p = malloc(bytes + 1);
	require(p != NULL, "out of memory");
	return (p);
}

smlm_admission_outcome_t
smlm_fuzz_shapes(const uint8_t *data, size_t size, smlm_refusal_t *refusal)
{
	smlm_image_word_info_t word = { .bytes = 0 };
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	smlm_sections_t sections;
	const smlm_code_t *code;
	smlm_shape_t shape;
	const uint8_t *constants_at, *root_maps_at, *shapes_at;
	uint8_t *code_bytes, *constants, *map, *root_maps, *shapes, *table;
	smlm_asm_t halt = { .size = 0 };
	uint32_t count, id, index, *starts;
	size_t constants_bytes, root_maps_bytes, shapes_bytes, start_words;

	if (size > SMLM_FUZZ_SHAPES_MAX_INPUT)
		size = SMLM_FUZZ_SHAPES_MAX_INPUT;
	/* The frame: two counts, each cut to the bytes after the counts. */
	shapes_bytes = constants_bytes = root_maps_bytes = 0;
	if (size >= 4) {
		shapes_bytes = (size_t)data[0] | (size_t)data[1] << 8;
		if (shapes_bytes > size - 4)
			shapes_bytes = size - 4;
		constants_bytes = (size_t)data[2] | (size_t)data[3] << 8;
		if (constants_bytes > size - 4 - shapes_bytes)
			constants_bytes = size - 4 - shapes_bytes;
		root_maps_bytes = size - 4 - shapes_bytes - constants_bytes;
	}
	shapes_at = size >= 4 ? data + 4 : data;
	constants_at = shapes_at + shapes_bytes;
	root_maps_at = constants_at + constants_bytes;
	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word);
	/* One function: entry 0, last slot 0, and one HALT. */
	table = allocate(word.bytes);
	memset(table, 0, word.bytes);
	smlm_op_halt(&halt, 0);
	/* Exactly its size: a read past it is a sanitizer report. */
	code_bytes = malloc(smlm_asm_finish(&halt));
	require(code_bytes != NULL, "out of memory");
	memcpy(code_bytes, halt.bytes, halt.size);
	shapes = allocate(shapes_bytes);
	if (shapes_bytes > 0)
		memcpy(shapes, shapes_at, shapes_bytes);
	constants = allocate(constants_bytes);
	if (constants_bytes > 0)
		memcpy(constants, constants_at, constants_bytes);
	root_maps = allocate(root_maps_bytes);
	if (root_maps_bytes > 0)
		memcpy(root_maps, root_maps_at, root_maps_bytes);
	/* Exactly the words asked for: a write past them is a sanitizer report. */
	start_words = smlm_admission_start_words(constants_bytes);
	starts = malloc(start_words * sizeof(uint32_t) + 1);
	require(starts != NULL, "out of memory");
	map = allocate(smlm_admission_scratch_bytes(halt.size, 0));
	sections = (smlm_sections_t){
	    .quotas = smlm_least_quotas,
	    .quotas_bytes = sizeof(smlm_least_quotas),
	    .table = table,
	    .table_bytes = word.bytes, .code = code_bytes,
	    .code_bytes = halt.size,
	    .shapes = shapes, .shapes_bytes = shapes_bytes,
	    .constants = constants, .constants_bytes = constants_bytes,
	    .root_maps = root_maps, .root_maps_bytes = root_maps_bytes,
	    .starts = starts, .start_words = start_words };

	outcome = smlm_admit(SMLM_ISA_ROLE_TEST, &sections, map,
	    smlm_admission_scratch_bytes(halt.size, 0), &storage, &code,
	    refusal);
	require(outcome == SMLM_ADMITTED || (outcome == SMLM_REFUSED &&
	    (refusal->kind == SMLM_REFUSAL_SHAPE ||
	    refusal->kind == SMLM_REFUSAL_CONSTANT ||
	    refusal->kind == SMLM_REFUSAL_ROOT_MAP)),
	    "no verdict on the sections");
	require((shapes_bytes == 0 ||
	    memcmp(shapes, shapes_at, shapes_bytes) == 0) &&
	    (constants_bytes == 0 ||
	    memcmp(constants, constants_at, constants_bytes) == 0) &&
	    (root_maps_bytes == 0 ||
	    memcmp(root_maps, root_maps_at, root_maps_bytes) == 0),
	    "admission wrote a section");
	if (outcome == SMLM_ADMITTED) {
		check_starts(code);
		verify(code);
		count = shapes_bytes == 0 ? 0 : (uint32_t)shapes[0] |
		    (uint32_t)shapes[1] << 8 | (uint32_t)shapes[2] << 16 |
		    (uint32_t)shapes[3] << 24;
		for (id = 0; id < count + SMLM_IMAGE_BUILTIN_SHAPES + 1; id++) {
			require(smlm_code_shape(code, smlm_shape_id(id),
			    &shape) == (id >= SMLM_IMAGE_BUILTIN_SHAPES &&
			    id < count + SMLM_IMAGE_BUILTIN_SHAPES),
			    "a shape ID read back wrongly");
			for (index = 0;
			    index <= SMLM_FUZZ_SHAPES_MAX_SLOTS / 32; index++)
				(void)smlm_code_shape_bitmap(code,
				    smlm_shape_id(id), index);
		}
		exercise_objects(code);
		check_root_maps(code, root_maps, root_maps_bytes);
	}
	free(map);
	free(root_maps);
	free(starts);
	free(constants);
	free(shapes);
	free(table);
	free(code_bytes);
	return (outcome);
}

/*
 * Each entry of an admitted table is above the one before it and is found
 * at its PC and window with its bits; a window past every frame, and a PC
 * that no key can hold, find nothing.  An entry is a key word, the window
 * in its low three bits, and a bitmap word.
 */
static void
check_root_maps(const smlm_code_t *code, const uint8_t *table, size_t bytes)
{
	uint32_t bits, key, previous;

	require(bytes % 8 == 0, "a table of part of an entry admitted");
	previous = 0;
	for (size_t at = 0; at < bytes; at += 8) {
		key = (uint32_t)table[at] | (uint32_t)table[at + 1] << 8 |
		    (uint32_t)table[at + 2] << 16 | (uint32_t)table[at + 3] << 24;
		bits = (uint32_t)table[at + 4] | (uint32_t)table[at + 5] << 8 |
		    (uint32_t)table[at + 6] << 16 | (uint32_t)table[at + 7] << 24;
		require(at == 0 || key > previous, "keys admitted out of order");
		previous = key;
		require(smlm_code_root_bits(code, smlm_code_units(key >> 3),
		    key & 7, 256) == bits, "an entry not found at its key");
		require(smlm_code_root_bits(code, smlm_code_units(key >> 3),
		    key & 7, (key & 7) * 32) == 0, "a slot at the bound found");
		require(smlm_code_root_bits(code, smlm_code_units(key >> 3),
		    8, UINT32_MAX) == 0, "a window past every frame found");
	}
	require(smlm_code_root_bits(code, smlm_code_units(UINT32_C(1) << 29),
	    0, 256) == 0, "a PC no key holds found");
}

/* Word w of admitted constants, below their words. */
static uint32_t
constant_word(const smlm_constants_t *k, uint32_t w)
{
	const uint8_t *p = k->bytes + (size_t)w * SMLM_IMAGE_WORD_BYTES;

	return ((uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 |
	    (uint32_t)p[3] << 24);
}

/*
 * The start map of admitted constants marks exactly the headers of the walk
 * from word 0, each header's size giving the next, and the walk ends at the
 * section's end.
 */
static void
check_starts(const smlm_code_t *code)
{
	smlm_constants_t k;
	uint32_t next, w;
	bool marked;

	k = smlm_code_constants(code);
	require(k.words == 0 || k.starts != NULL, "constants without a map");
	next = 0;
	for (w = 0; w < k.words; w++) {
		marked = (k.starts[w / 32] >> w % 32 & 1) != 0;
		require(marked == (w == next), "a start bit set wrongly");
		if (w == next)
			next = w + 1 + (constant_word(&k, w) & ((UINT32_C(1) <<
			    SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS) - 1));
	}
	require(next == k.words, "an object runs past the section");
}

/*
 * The verifier passes the program, one HALT, so its one possible breach is
 * a constant's reference, named at a header the start map marks.
 */
static void
verify(const smlm_code_t *code)
{
	smlm_verifier_outcome_t outcome;
	smlm_constants_t k;
	smlm_breach_t breach;
	uint8_t *scratch;
	size_t bytes;
	uint32_t w;

	bytes = smlm_verifier_scratch_bytes(code);
	scratch = allocate(bytes);
	outcome = smlm_verify_code(code, scratch, bytes, &breach);
	free(scratch);
	if (outcome != SMLM_BREACHED) {
		require(outcome == SMLM_VERIFIED, "no verdict of the verifier");
		return;
	}
	k = smlm_code_constants(code);
	require(breach.kind == SMLM_BREACH_CONSTANT &&
	    breach.constant.offset % SMLM_IMAGE_WORD_BYTES == 0,
	    "a breach not at a constant");
	w = breach.constant.offset / SMLM_IMAGE_WORD_BYTES;
	require(w < k.words && (k.starts[w / 32] >> w % 32 & 1) != 0,
	    "a breach not at a constant's header");
}

size_t
smlm_fuzz_shapes_frame(uint8_t *out, size_t capacity, const uint8_t *shapes,
    size_t shapes_bytes, const uint8_t *constants, size_t constants_bytes,
    const uint8_t *root_maps, size_t root_maps_bytes)
{
	if (shapes_bytes > UINT16_MAX || constants_bytes > UINT16_MAX ||
	    capacity < 4 || shapes_bytes > capacity - 4 ||
	    constants_bytes > capacity - 4 - shapes_bytes ||
	    root_maps_bytes > capacity - 4 - shapes_bytes - constants_bytes)
		return (0);
	out[0] = (uint8_t)shapes_bytes;
	out[1] = (uint8_t)(shapes_bytes >> 8);
	out[2] = (uint8_t)constants_bytes;
	out[3] = (uint8_t)(constants_bytes >> 8);
	if (shapes_bytes > 0)
		memcpy(out + 4, shapes, shapes_bytes);
	if (constants_bytes > 0)
		memcpy(out + 4 + shapes_bytes, constants, constants_bytes);
	if (root_maps_bytes > 0)
		memcpy(out + 4 + shapes_bytes + constants_bytes, root_maps,
		    root_maps_bytes);
	return (4 + shapes_bytes + constants_bytes + root_maps_bytes);
}

/*
 * One object of each shape of the table, and of the byte and bit strings,
 * created in a heap of HEAP_WORDS words between guard words and resolved.
 */
static void
exercise_objects(const smlm_code_t *code)
{
	const smlm_block_layout_t layout = { .heap_at = 2,
	    .heap_words = HEAP_WORDS, .heap_map_at = 2 + HEAP_WORDS,
	    .mark_at = 2 + HEAP_WORDS + HEAP_WORDS / 32,
	    .blocks_at = 2 + HEAP_WORDS + 2 * (HEAP_WORDS / 32),
	    .mark_stack_at = 2 + HEAP_WORDS + 3 * (HEAP_WORDS / 32),
	    .mark_stack_entries = 1 };
	const uint32_t source[1] = { 0x01020304 };
	uint32_t block[2 + HEAP_WORDS + 3 * (HEAP_WORDS / 32) + 2 + 1];
	smlm_objects_storage_t storage;
	smlm_create_outcome_t begun;
	smlm_step_outcome_t step;
	smlm_objects_t *objects;
	smlm_object_t object;
	smlm_access_t access;
	smlm_shape_t shape;
	uint32_t at, id, steps;

	for (size_t i = 0; i < sizeof(block) / sizeof(block[0]); i++)
		block[i] = GUARD;
	require(smlm_objects_init(&storage, block,
	    sizeof(block) / sizeof(block[0]), &layout, code, &objects),
	    "the layout was refused");
	for (id = 0; id < SMLM_IMAGE_BUILTIN_SHAPES ||
	    smlm_code_shape(code, smlm_shape_id(id), &shape); id++) {
		at = smlm_frontier(objects, SMLM_SPACE_HEAP);
		begun = smlm_create_begin(objects, TEST_OWNER, SMLM_SPACE_HEAP,
		    smlm_shape_id(id), SMLM_FUZZ_SHAPES_COUNT, 0);
		if (begun != SMLM_CREATE_STARTED) {
			require(smlm_frontier(objects, SMLM_SPACE_HEAP) == at,
			    "a refused creation moved the frontier");
			continue;
		}
		steps = 0;
		do
			step = smlm_create_step(objects, TEST_OWNER, source, &object);
		while (step == SMLM_CREATE_MORE && ++steps < HEAP_WORDS);
		require(step == SMLM_CREATE_DONE && object.at == at &&
		    smlm_frontier(objects, SMLM_SPACE_HEAP) ==
		    at + 1 + object.size, "a creation did not publish");
		access = (smlm_access_t){ .kind = SMLM_ACCESS_COLLECTOR };
		require(smlm_resolve(objects, smlm_object_word(&object),
		    &access, &object), "the collector missed an object");
		access = (smlm_access_t){ .kind = SMLM_ACCESS_LOAD,
		    .shape = smlm_shape_id(id) };
		require(id < SMLM_IMAGE_BUILTIN_SHAPES ||
		    smlm_resolve(objects, smlm_object_word(&object), &access,
		    &object), "a load of its own shape missed an object");
	}
	require(block[0] == GUARD && block[1] == GUARD &&
	    block[sizeof(block) / sizeof(block[0]) - 1] == GUARD,
	    "a write outside the heap and its map");
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_refusal_t refusal;

	(void)smlm_fuzz_shapes(data, size, &refusal);
	return (0);
}
