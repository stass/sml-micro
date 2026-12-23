/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A value of a message type made from bytes, sized and encoded: for
 * message_verdicts, by which message_encoding.rb holds the codec to an
 * encoder of its own, and the fuzz target of the sending walks.
 *
 * A frame is the image of fuzz_tables.h, which must be admitted, and a value
 * for the first descriptor of it, every number little-endian:
 *
 *   u8     the limit of the walk less one
 *   u16    the bytes of the image's frame, then that frame
 *   9 u32  the slots of the message
 *   ...    the objects of the heap, in the order of their addresses, the first
 *          at word SMLM_MESSAGE_HEAP_AT of the block: a u16 of its shape, a
 *          u32 of its elements, and its payload words after a count word
 *
 * A word may be anything, but an object is one the object memory made, so its
 * size and its count are right.
 */

#ifndef FUZZ_MESSAGES_H
#define FUZZ_MESSAGES_H

#include <stddef.h>
#include <stdint.h>

#include "codec.h"

enum { SMLM_MESSAGE_HEAP_AT = 1 };

typedef struct message_verdict message_verdict_t;

struct message_verdict {
	smlm_sizing_t	outcome;
	uint32_t	bytes;
	uint32_t	table_words;	/* that the sizing walk read */
	uint32_t	judged;		/* bytes of texts that it judged */
	uint8_t		wire[256];
};

/*
 * Sizes the value of the frame and, where it is sized, encodes it with the
 * ring's end at every place in it, aborting unless every encoding is the
 * same and lies in its two pieces alone.  Returns false for a frame with no
 * admitted table.
 */
bool	fuzz_messages(const uint8_t *data, size_t size,
    message_verdict_t *verdict);

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif /* !FUZZ_MESSAGES_H */
