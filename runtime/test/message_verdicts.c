/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the sending walks make of values, for message_encoding.rb.
 *
 *   message_verdicts < FRAMES
 *
 * FRAMES holds a frame of fuzz_messages.h for each: its size in four bytes,
 * least significant first, and its bytes.  A line is printed for each: the
 * outcome, the words loaded, the bytes of text judged and, of a value that is
 * sized, its encoding in hex.
 */

#include <stdio.h>
#include <stdlib.h>

#include "fuzz_messages.h"
#include "load.h"

static const char *
outcome_name(smlm_packing_t outcome)
{
	switch (outcome) {
	case SMLM_PACKED:
		return ("sized");
	case SMLM_PACKING_GOES_ON:
		break;
	case SMLM_PACKING_BAD_MESSAGE:
		return ("bad_message");
	case SMLM_PACKING_TOO_LARGE:
		return ("too_large");
	}
	return ("no_outcome");
}

int
main(void)
{
	message_verdict_t verdict;
	uint8_t head[4], *frame;
	uint32_t size;

	while (fread(head, 1, sizeof(head), stdin) == sizeof(head)) {
		size = smlm_load_le(head, sizeof(head));
		frame = malloc((size_t)size + 1);
		if (frame == NULL || fread(frame, 1, size, stdin) != size) {
			fprintf(stderr, "message_verdicts: a frame cut short\n");
			return (1);
		}
		if (!fuzz_messages(frame, size, &verdict)) {
			printf("refused\n");
		} else {
			printf("%s %lu %lu ", outcome_name(verdict.outcome),
			    (unsigned long)verdict.table_words,
			    (unsigned long)verdict.judged);
			for (uint32_t i = 0; i < verdict.bytes; i++)
				printf("%02x", (unsigned)verdict.wire[i]);
			printf("\n");
		}
		free(frame);
	}
	return (0);
}
