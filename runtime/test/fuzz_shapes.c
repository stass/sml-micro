/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the shape section (fuzz_shapes.h).  It checks that:
 *
 *   - admission gives a verdict, and a refusal is one of the shape rules
 *     (the program is fixed and valid, so no other rule can refuse);
 *   - admission writes no byte of the section, and reads none outside it
 *     (the allocation is exact: the sanitizer build reports any such read);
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
#include "fuzz_shapes.h"
#include "object.h"
#include "smlm_image.h"
#include "smlm_isa.h"

#define	HEAP_WORDS	96

/* The owner of the creations the fuzzer begins: no instruction's. */
#define	TEST_OWNER	((smlm_owner_t){ .kind = SMLM_PENDING_CREATION, \
			    .pc = UINT32_MAX })
#define	GUARD		0x5a5a5a5au

static void	exercise_objects(const smlm_code_t *code);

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
	smlm_isa_word_field_info_t op = { .shift = 0 };
	smlm_image_word_info_t word = { .bytes = 0 };
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	smlm_sections_t sections;
	const smlm_code_t *code;
	smlm_shape_t shape;
	uint8_t *copy, *map, *table, unit[SMLM_ISA_CODE_UNIT_BYTES];
	uint32_t count, id, index;

	if (size > SMLM_FUZZ_SHAPES_MAX_INPUT)
		size = SMLM_FUZZ_SHAPES_MAX_INPUT;
	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word);
	(void)smlm_isa_word_field_lookup(SMLM_ISA_WORD_FIELD_OP, &op);
	/* One function: entry 0, last slot 0, and one HALT. */
	table = allocate(word.bytes);
	memset(table, 0, word.bytes);
	memset(unit, 0, sizeof(unit));
	unit[op.shift / 8] = (uint8_t)(SMLM_ISA_OPCODE_HALT << op.shift % 8);
	copy = allocate(size);
	if (size > 0)
		memcpy(copy, data, size);
	map = allocate(smlm_admission_scratch_bytes(sizeof(unit)));
	sections = (smlm_sections_t){ .table = table,
	    .table_bytes = word.bytes, .code = unit, .code_bytes = sizeof(unit),
	    .shapes = copy, .shapes_bytes = size };

	outcome = smlm_admit(SMLM_ISA_ROLE_TEST, &sections, map,
	    smlm_admission_scratch_bytes(sizeof(unit)), NULL, 0, &storage,
	    &code, refusal);
	require(outcome == SMLM_ADMITTED || (outcome == SMLM_REFUSED &&
	    refusal->kind == SMLM_REFUSAL_SHAPE), "no verdict on the shapes");
	require(size == 0 || memcmp(copy, data, size) == 0,
	    "admission wrote the shape section");
	if (outcome == SMLM_ADMITTED) {
		count = size == 0 ? 0 : (uint32_t)copy[0] |
		    (uint32_t)copy[1] << 8 | (uint32_t)copy[2] << 16 |
		    (uint32_t)copy[3] << 24;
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
	}
	free(map);
	free(copy);
	free(table);
	return (outcome);
}

/*
 * One object of each shape of the table, and of the byte and bit strings,
 * created in a heap of HEAP_WORDS words between guard words and resolved.
 */
static void
exercise_objects(const smlm_code_t *code)
{
	const smlm_block_layout_t layout = { .heap_at = 2,
	    .heap_words = HEAP_WORDS, .heap_map_at = 2 + HEAP_WORDS };
	const smlm_constants_t none = { .words = 0 };
	const uint32_t source[1] = { 0x01020304 };
	uint32_t block[2 + HEAP_WORDS + HEAP_WORDS / 32 + 1];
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
	    sizeof(block) / sizeof(block[0]), &layout, code, &none, &objects),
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
