/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The codec of messages, the sending side: the walk that checks a value
 * against the codec table of its message descriptor and gives the bytes of
 * its encoding, and the encoder that writes them into the two pieces of a
 * mailbox's ring.
 *
 * A walk follows a table of admitted code and nothing else, since it takes
 * the table from the code of an object memory by the descriptor's number.
 * What admission proved of the table is not tested again: that the walk ends,
 * how many objects are open at once, that a run takes exactly the slots of
 * what it lies in.  The value is of the sender's own making, and its words may
 * be any words.  A walk tests what nothing else has:
 *
 *   - that a reference names an object of the sender or of the image under the
 *     shape the table gives, or is null where null is a constructor.  The
 *     verifier keeps scalars out of the slots of references, not one shape
 *     out of the place of another;
 *   - that a view is whole bytes inside its owner.  Its offset and its length
 *     are scalars to the verifier;
 *   - that the tag of a flat datatype names a constructor.  It is a scalar;
 *   - that the bytes of a string are UTF-8.  Its table alone tells it from
 *     bytes.
 *
 * It does not test what the object memory keeps true of every object: that
 * an object has the words its shape and its count give, and a count that no
 * int is below.  It does not test the width of a number, whose upper bits the
 * encoding leaves out, and it never reads a slot that a constructor leaves
 * unused, which holds whatever the sender's code left there.
 *
 * The encoding has no padding and no gap, so each byte of it is written by
 * the encoder that was given room for it.
 */

#ifndef SMLM_CODEC_WALK_H
#define SMLM_CODEC_WALK_H

#include <stdbool.h>
#include <stdint.h>

#include "object.h"

/* What the sizing walk makes of a value. */
typedef enum smlm_sizing {
	SMLM_SIZED = 1,
	/* A check failed in the bytes the limit admits: the sender's fault. */
	SMLM_SIZING_BAD_MESSAGE,
	/* The encoding passes the limit; nothing past it was read. */
	SMLM_SIZING_TOO_LARGE,
} smlm_sizing_t;

/*
 * A value that the sizing walk passed, with the bytes of its encoding.  It
 * names the slots and the objects of the value and holds no copy of them, so
 * it is good until any of them changes: within the step that sized it.
 */
typedef struct smlm_sized smlm_sized_t;

struct smlm_sized {
	const smlm_objects_t	*objects;
	const uint32_t		*slots;
	uint32_t		 descriptor;
	uint32_t		 bytes;
};

/*
 * Checks the value in slots, as many as the descriptor of the code of objects
 * states, and sizes its encoding against the smaller of limit and the message
 * limit of the code's app.  The first of a failed check and a part past the
 * limit, in the order of the encoding, decides the outcome; the size of each
 * part is tested before the part is read.  A number that is no descriptor's
 * is a bad message.  *sized is filled for SMLM_SIZED alone.
 *
 * For each byte sized and each object opened it visits at most
 * SMLM_CODEC_VISITS_PER_BYTE and SMLM_CODEC_VISITS_PER_OBJECT entries of the
 * table, whatever the outcome, and one more where that one stops the walk.  It
 * alone reads a text to judge it.
 */
smlm_sizing_t	smlm_message_size(const smlm_objects_t *objects,
    uint32_t descriptor, const uint32_t *slots, uint32_t limit,
    smlm_sized_t *sized);

/*
 * Writes the encoding of the value to first, first_bytes bytes, and what is
 * left of it to second, which is not read where the encoding fits in first.
 * Returns true with exactly sized->bytes bytes written.  It never writes
 * more.  False says that the value changed since it was sized, which no
 * process can do within a step but a host that posts its own memory can: fewer
 * bytes may be written then, and the caller must not publish the record.  It
 * judges no text again, nor the tags of a vector's plain elements, so such a
 * host has to keep its memory as it was sized until the record is published.
 */
[[nodiscard]] bool	smlm_message_encode(const smlm_sized_t *sized,
    uint8_t *first, uint32_t first_bytes, uint8_t *second);

#endif /* !SMLM_CODEC_WALK_H */
