/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the decoder makes of records, for message_decoding.rb.
 *
 *   record_verdicts < FRAMES
 *
 * FRAMES holds a frame of fuzz_decode.h for each: its size in four bytes,
 * least significant first, and its bytes.  A line is printed for each: the
 * outcome, the words of the type's room, those of the table that the decode
 * read, the bytes copied, the objects closed and the units of work; then of a
 * decoded value, and again as a collection left it if it was held, a bar, the
 * block word of its first object, its slots, a colon and the words of its
 * objects.
 */

#include <stdio.h>
#include <stdlib.h>

#include "fuzz_decode.h"
#include "load.h"

static const char *
outcome_name(smlm_decoding_t outcome)
{
	switch (outcome) {
	case SMLM_DECODED:
		return ("decoded");
	case SMLM_DECODING_GOES_ON:
		break;
	case SMLM_DECODING_BUSY:
		return ("busy");
	case SMLM_DECODING_NO_ROOM:
		return ("no_room");
	case SMLM_DECODING_BAD_RECORD:
		return ("bad_record");
	}
	return ("no_outcome");
}

static void
print_value(const received_t *value)
{
	printf(" | %lu", (unsigned long)value->at);
	for (uint32_t i = 0; i < SMLM_CODEC_SENDABLE_SLOTS; i++)
		printf(" %lx", (unsigned long)value->slots[i]);
	printf(" :");
	for (uint32_t i = 0; i < value->count; i++)
		printf(" %lx", (unsigned long)value->words[i]);
}

int
main(void)
{
	record_verdict_t verdict;
	uint8_t head[4], *frame;
	uint32_t size;

	while (fread(head, 1, sizeof(head), stdin) == sizeof(head)) {
		size = smlm_load_le(head, sizeof(head));
		frame = malloc((size_t)size + 1);
		if (frame == NULL || fread(frame, 1, size, stdin) != size) {
			fprintf(stderr, "record_verdicts: a frame cut short\n");
			return (1);
		}
		if (!fuzz_decode(frame, size, &verdict)) {
			printf("refused");
		} else {
			printf("%s %lu %lu %lu %lu %lu",
			    outcome_name(verdict.outcome),
			    (unsigned long)verdict.room,
			    (unsigned long)verdict.table_words,
			    (unsigned long)verdict.copied,
			    (unsigned long)verdict.closed,
			    (unsigned long)verdict.units);
			if (verdict.outcome == SMLM_DECODED)
				print_value(&verdict.value);
			if (verdict.held)
				print_value(&verdict.kept);
		}
		printf("\n");
		free(frame);
	}
	return (0);
}
