/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The value of a frame, sized and encoded (fuzz_messages.h).  The codec is
 * compiled here with a load and a judge of texts that count.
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

smlm_sizing_t	counted_message_size(const smlm_objects_t *objects,
    uint32_t descriptor, const uint32_t *slots, uint32_t limit,
    smlm_sized_t *sized);
bool		counted_message_encode(const smlm_sized_t *sized,
    uint8_t *first, uint32_t first_bytes, uint8_t *second);

/* Only the reads of a table and of the message's slots go through load.h. */
#define	smlm_load_le		counted_load
#define	smlm_load_word		counted_word
#define	smlm_utf8_valid		counted_utf8_valid
#define	smlm_message_size	counted_message_size
#define	smlm_message_encode	counted_message_encode
#include "../src/codec.c"
#undef	smlm_load_le
#undef	smlm_load_word
#undef	smlm_utf8_valid
#undef	smlm_message_size
#undef	smlm_message_encode

enum { HEAP = 1024, SCRATCH = 32, GUARD = 0xA5 };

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

/* Encodes the value with first_bytes in the first piece, and compares. */
static void
encode_split(const smlm_sized_t *sized, uint32_t first_bytes,
    message_verdict_t *verdict)
{
	const uint32_t head = first_bytes < sized->bytes ? first_bytes :
	    sized->bytes;
	uint8_t *first = malloc((size_t)first_bytes + 1);
	uint8_t *second = malloc((size_t)(sized->bytes - head) + 1);
	uint8_t wire[256] = { 0 };

	require(first != NULL && second != NULL, "out of memory");
	memset(first, GUARD, (size_t)first_bytes + 1);
	memset(second, GUARD, (size_t)(sized->bytes - head) + 1);
	loads = judged = 0;
	require(counted_message_encode(sized, first, first_bytes, second),
	    "a sized value that does not encode");
	require(judged == 0, "a text judged twice");
	for (uint32_t i = head; i <= first_bytes; i++)
		require(first[i] == GUARD, "a byte past the first piece's part");
	require(second[sized->bytes - head] == GUARD,
	    "a byte past the second piece's part");
	memcpy(wire, first, head);
	memcpy(wire + head, second, sized->bytes - head);
	if (first_bytes == 0)
		memcpy(verdict->wire, wire, sizeof(wire));
	require(memcmp(wire, verdict->wire, sizeof(wire)) == 0,
	    "an encoding that depends on where the ring ends");
	free(second);
	free(first);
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
	smlm_sized_t sized;

	memset(block, 0, sizeof(block));
	require(smlm_objects_init(&storage, block,
	    sizeof(block) / sizeof(block[0]), &layout, code, &objects),
	    "no object memory");
	for (uint32_t i = 0; i < SMLM_CODEC_SENDABLE_SLOTS; i++)
		slots[i] = take(&from, &left, 4);
	fill_heap(objects, block, from, left);

	loads = judged = 0;
	verdict->outcome = counted_message_size(objects, 0, slots, value->limit,
	    &sized);
	verdict->table_words = loads;
	verdict->judged = judged;
	require(judged <= value->limit, "a text judged past the limit");
	if (verdict->outcome != SMLM_SIZED)
		return;
	verdict->bytes = sized.bytes;
	require(sized.bytes <= value->limit, "a value past the limit");
	for (uint32_t split = 0; split <= sized.bytes + 1; split++)
		encode_split(&sized, split, verdict);
}

bool
fuzz_messages(const uint8_t *data, size_t size, message_verdict_t *verdict)
{
	smlm_refusal_t refusal;
	value_t value = { .verdict = verdict };
	const uint8_t *from = data;
	size_t image, left = size;

	*verdict = (message_verdict_t){ .outcome = SMLM_SIZING_BAD_MESSAGE };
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
