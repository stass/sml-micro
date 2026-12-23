/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The value of a frame, packed (fuzz_messages.h).  The codec is compiled here
 * with a load and a judge of texts that count.
 */

#include "fuzz_messages.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fuzz_tables.h"
#include "load.h"
#include "object_block.h"
#include "utf8.h"

static uint32_t loads, judged;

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

static bool
counted_utf8_valid(const uint8_t *bytes, uint32_t count)
{
	judged += count;
	return (smlm_utf8_valid(bytes, count));
}

smlm_packing_t	counted_pack_first(smlm_message_walk_t *w,
    const smlm_objects_t *objects, uint32_t descriptor, const uint32_t *slots,
    uint32_t limit, uint8_t *record);
smlm_packing_t	counted_pack_next(smlm_message_walk_t *w,
    const smlm_objects_t *objects, uint32_t descriptor,
    const smlm_message_place_t *place);

/* Only the reads of a table and of the message's slots go through load.h. */
#define	smlm_load_le		counted_load
#define	smlm_load_word		counted_word
#define	smlm_utf8_valid		counted_utf8_valid
#define	smlm_message_pack_first	counted_pack_first
#define	smlm_message_pack_next	counted_pack_next
#include "../src/codec.c"
#undef	smlm_load_le
#undef	smlm_load_word
#undef	smlm_utf8_valid

#include "whole_walk.h"

enum {
	HEAP = 1024,
	SCRATCH = 32,
	GUARD = 0xA5,
	MOST = SMLM_IMAGE_GREATEST_MESSAGE_LIMIT,
	/* More units than a walk of any message takes. */
	NO_CUT = 1 << 20,
	/* The most loads through load.h that a unit of a step stands for. */
	LOADS_PER_UNIT = 8,
};

static void
require(bool holds, const char *what)
{
	if (!holds) {
		fprintf(stderr, "fuzz_messages: %s\n", what);
		abort();
	}
}

static uint32_t
take(const uint8_t **from, size_t *left, uint32_t bytes)
{
	uint32_t value;

	if (*left < bytes) {
		*left = 0;
		return (0);
	}
	value = smlm_load_le(*from, bytes);
	*from += bytes;
	*left -= bytes;
	return (value);
}

/*
 * The objects of the frame, made by the object memory as objects of zeros
 * whose payload words are then the frame's.  Ends at an object it refuses.
 */
static void
fill_heap(smlm_objects_t *objects, uint32_t *block, const uint8_t *from,
    size_t left)
{
	const smlm_code_t *code = smlm_objects_code(objects);

	while (left >= 6) {
		const smlm_shape_id_t shape = smlm_shape_id(
		    take(&from, &left, 2));
		const uint32_t count = take(&from, &left, 4);
		const smlm_owner_t owner = { .kind = SMLM_PENDING_CREATION };
		smlm_description_t d;
		smlm_step_outcome_t step;
		smlm_object_t object;

		if (!smlm_code_describe(code, shape, &d) ||
		    smlm_create_begin(objects, owner, SMLM_SPACE_HEAP, shape,
		    (int32_t)count, 0) != SMLM_CREATE_STARTED)
			return;
		do
			step = smlm_create_step(objects, owner, NULL, &object);
		while (step == SMLM_CREATE_MORE);
		require(step == SMLM_CREATE_DONE, "a creation that does not end");
		for (uint32_t i = d.count_word ? 1 : 0; i < object.size; i++)
			block[object.at + 1 + i] = take(&from, &left, 4);
	}
}

/*
 * Packs the value into memory of the greatest message's bytes exactly, and
 * requires that no byte past the limit, nor past a whole record, was written.
 */
static void
pack(const smlm_objects_t *objects, const uint32_t *slots, uint32_t limit,
    message_verdict_t *verdict)
{
	uint8_t *record = malloc(MOST);
	uint32_t bytes = 0;

	require(record != NULL, "out of memory");
	memset(record, GUARD, MOST);
	loads = judged = 0;
	verdict->outcome = whole_walk(objects, 0, slots, limit, NO_CUT, record,
	    &bytes);
	verdict->table_words = loads;
	verdict->judged = judged;
	require(judged <= limit, "a text judged past the limit");
	require(bytes <= limit, "a value past the limit");
	if (verdict->outcome == SMLM_PACKED) {
		verdict->bytes = bytes;
		memcpy(verdict->wire, record, bytes);
	}
	for (uint32_t i = verdict->outcome == SMLM_PACKED ? bytes : limit;
	    i < MOST; i++)
		require(record[i] == GUARD, "a byte past the record");
	free(record);
}

/*
 * Packs the value in steps of units units and requires of each that it does no
 * more than they pay for and goes on by something, and of all that they come to
 * what the walk without a cut did.
 */
static void
pack_in_steps(const smlm_objects_t *objects, const uint32_t *slots,
    uint32_t limit, uint32_t units, const message_verdict_t *verdict)
{
	uint8_t *record = malloc(MOST);
	smlm_message_place_t before;
	smlm_message_walk_t w;
	smlm_packing_t answer;

	require(record != NULL, "out of memory");
	w.units = units;
	loads = judged = 0;
	answer = smlm_message_pack_first(&w, objects, 0, slots, limit, record);
	for (;;) {
		require(w.units <= units, "a step above its units");
		require(judged <= units * SMLM_ISA_WALK_TEXT,
		    "more text judged than a step pays for");
		require(loads <= units * LOADS_PER_UNIT,
		    "more loads than a step pays for");
		if (answer != SMLM_PACKING_GOES_ON)
			break;
		before = w.place;
		w.units = units;
		loads = judged = 0;
		answer = smlm_message_pack_next(&w, objects, 0, &before);
		require(answer != SMLM_PACKING_GOES_ON ||
		    before.at != w.place.at || before.to != w.place.to ||
		    before.from != w.place.from ||
		    before.unjudged != w.place.unjudged,
		    "a step that does nothing");
	}
	require(answer == verdict->outcome, "a cut walk ends otherwise");
	require(answer != SMLM_PACKED || (w.place.to == record +
	    verdict->bytes && memcmp(record, verdict->wire,
	    verdict->bytes) == 0), "a cut walk packs otherwise");
	free(record);
}

typedef struct value value_t;

struct value {
	const uint8_t		*bytes;
	size_t			 size;
	uint32_t		 limit;
	message_verdict_t	*verdict;
};

/* The value over the admitted code. */
static void
send_value(const smlm_code_t *code, void *context)
{
	const value_t *value = context;
	message_verdict_t *verdict = value->verdict;
	const uint8_t *from = value->bytes;
	size_t left = value->size;
	const smlm_block_layout_t layout = object_block_layout(HEAP, SCRATCH);
	static uint32_t block[OBJECT_BLOCK_WORDS(HEAP, SCRATCH)];
	uint32_t slots[SMLM_CODEC_SENDABLE_SLOTS];
	smlm_objects_storage_t storage;
	smlm_objects_t *objects;

	memset(block, 0, sizeof(block));
	require(smlm_objects_init(&storage, block,
	    sizeof(block) / sizeof(block[0]), &layout, code, &objects),
	    "no object memory");
	for (uint32_t i = 0; i < SMLM_CODEC_SENDABLE_SLOTS; i++)
		slots[i] = take(&from, &left, 4);
	fill_heap(objects, block, from, left);

	pack(objects, slots, value->limit, verdict);
	for (uint32_t extra = 0; extra < 4; extra++)
		pack_in_steps(objects, slots, value->limit,
		    SMLM_ISA_WALK_UNITS + extra, verdict);
}

bool
fuzz_messages(const uint8_t *data, size_t size, message_verdict_t *verdict)
{
	smlm_refusal_t refusal;
	value_t value = { .verdict = verdict };
	const uint8_t *from = data;
	size_t image, left = size;

	*verdict = (message_verdict_t){ .outcome = SMLM_PACKING_BAD_MESSAGE };
	value.limit = take(&from, &left, 1) + 1;
	image = take(&from, &left, 2);
	if (image > left)
		image = left;
	value.bytes = from + image;
	value.size = left - image;
	return (smlm_fuzz_tables_then(from, image, &refusal, send_value,
	    &value) == SMLM_ADMITTED);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	message_verdict_t verdict;

	(void)fuzz_messages(data, size, &verdict);
	return (0);
}
