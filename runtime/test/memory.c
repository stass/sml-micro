/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "memory.h"
#include "smlm_image.h"

/* The block: word 0, heap, its map, scratch, its map, collector memory. */
enum {
	HEAP_WORDS = 64,
	HEAP_MAP_AT = SMLM_MEMORY_HEAP_AT + HEAP_WORDS,
	SCRATCH_AT = HEAP_MAP_AT + 2,
	SCRATCH_WORDS = 32,
	SCRATCH_MAP_AT = SCRATCH_AT + SCRATCH_WORDS,
	MARK_AT = SCRATCH_MAP_AT + 1,
	BLOCKS_AT = MARK_AT + 2,
	MARK_STACK_AT = BLOCKS_AT + 8,
	MARK_ENTRIES = 4,
	BLOCK_WORDS = MARK_STACK_AT + 2 * MARK_ENTRIES,
};

static_assert(BLOCK_WORDS == SMLM_MEMORY_BLOCK_WORDS,
    "the block's words are the layout's");

static const smlm_block_layout_t LAYOUT = {
	.heap_at = SMLM_MEMORY_HEAP_AT, .heap_words = HEAP_WORDS,
	.heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT, .scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
	.mark_at = MARK_AT, .blocks_at = BLOCKS_AT,
	.mark_stack_at = MARK_STACK_AT, .mark_stack_entries = MARK_ENTRIES,
};

bool
smlm_memory_lend(smlm_memory_t *m, smlm_sections_t *sections)
{
	size_t words;

	if (sections->constants_bytes == 0)
		return (true);
	words = smlm_admission_start_words(sections->constants_bytes);
	if (words > SMLM_MEMORY_START_WORDS)
		return (false);
	sections->starts = m->starts;
	sections->start_words = words;
	return (true);
}

bool
smlm_memory_open(smlm_memory_t *m, const smlm_code_t *code)
{
	m->objects = NULL;
	if (smlm_code_constants(code).words == 0)
		return (true);
	memset(m->block, 0, sizeof(m->block));
	return (smlm_objects_init(&m->storage, m->block, BLOCK_WORDS, &LAYOUT,
	    code, &m->objects));
}

bool
smlm_memory_string(smlm_memory_t *m, const smlm_code_t *code,
    const uint8_t *bytes, uint32_t count, uint32_t *owner)
{
	smlm_owner_t creator = { .kind = SMLM_PENDING_CREATION,
	    .pc = UINT32_MAX };
	smlm_step_outcome_t step;
	smlm_object_t o;
	uint32_t fill = 0, w;

	if (m->objects == NULL || count > INT32_MAX)
		return (false);
	smlm_objects_bind(m->objects, code,
	    smlm_regions_init(&m->regions, UINT32_MAX));
	if (smlm_create_begin(m->objects, creator, SMLM_SPACE_HEAP,
	    smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING),
	    (int32_t)count, 1) != SMLM_CREATE_STARTED)
		return (false);
	do
		step = smlm_create_step(m->objects, creator, &fill, &o);
	while (step == SMLM_CREATE_MORE);
	if (step != SMLM_CREATE_DONE)
		return (false);
	/* The payload after the count word: element 0 at a word's low end. */
	for (uint32_t i = 0; i < count; i += 4) {
		w = 0;
		for (uint32_t j = 0; j < 4 && i + j < count; j++)
			w |= (uint32_t)bytes[i + j] << 8 * j;
		m->block[o.at + SMLM_IMAGE_OBJECT_HEADER_WORDS +
		    SMLM_IMAGE_COUNT_WORD + 1 + i / 4] = w;
	}
	*owner = SMLM_IMAGE_WORD_BYTES * o.at;
	return (true);
}
