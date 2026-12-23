/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A record of a message type made from bytes, decoded: for record_verdicts, by
 * which message_decoding.rb holds the decoder to one of its own, and the fuzz
 * target of the decoder.
 *
 * A frame is the image of fuzz_tables.h, which must be admitted, and a record
 * for a descriptor of it, every number little-endian:
 *
 *   u16    the bytes of the image's frame, then that frame
 *   u8     1 to decode into the scratch, 0 into the heap, and twice the
 *          descriptor's number
 *   u8     the bytes of the record in the first piece of the ring
 *   u16    the shape of an object with the slots of the message, which holds
 *          the value through a collection; any other has none held
 *   ...    the record
 */

#ifndef FUZZ_DECODE_H
#define FUZZ_DECODE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "codec.h"
#include "message_decode.h"
#include "smlm_codec.h"

/*
 * A received value: its slots, and the words of its objects, the first of
 * them word at of the block.
 */
typedef struct received received_t;

struct received {
	uint32_t	slots[SMLM_CODEC_SENDABLE_SLOTS];
	uint32_t	at;
	uint32_t	count;
	uint32_t	words[SMLM_CODEC_TABLE_SLOTS];
};

typedef struct record_verdict record_verdict_t;

struct record_verdict {
	smlm_decoding_t	outcome;
	uint32_t	room;		/* smlm_message_words() */
	uint32_t	table_words;	/* that the decode read */
	uint32_t	copied;		/* bytes of the record */
	uint32_t	closed;		/* objects written twice */
	received_t	value;
	bool		held;		/* through a collection, as: */
	received_t	kept;
};

/*
 * Decodes the record of the frame in the room of its type and no word more,
 * with the ring's end at every place in it, and once where there is room to
 * spare, and collects.  Aborts for a write outside the room or the slots, an
 * object of a refused record, a decode that depends on the ring's end, a value that does
 * not encode to the record, a decode in a room a word short.  Returns false for a
 * frame with no admitted table.
 */
bool	fuzz_decode(const uint8_t *data, size_t size,
    record_verdict_t *verdict);

/* The walks over a value with every byte string taken for a text. */
smlm_sizing_t	textless_message_size(const smlm_objects_t *objects,
    uint32_t descriptor, const uint32_t *slots, uint32_t limit,
    smlm_sized_t *sized);
bool		textless_message_encode(const smlm_sized_t *sized,
    uint8_t *first, uint32_t first_bytes, uint8_t *second);

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif /* !FUZZ_DECODE_H */
