/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The codec of messages, the sending side: the walk that checks a value
 * against the codec table of its message descriptor and writes its encoding
 * into memory of the sender, from where the finished record enters a ring.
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
 * The encoding has no padding and no gap, so each byte of it is one that the
 * walk wrote.
 */

#ifndef SMLM_CODEC_WALK_H
#define SMLM_CODEC_WALK_H

#include <stdbool.h>
#include <stdint.h>

#include "object.h"

/* What the walk makes of a value. */
typedef enum smlm_packing {
	SMLM_PACKED = 1,
	/* A check failed in the bytes the limit admits: the sender's fault. */
	SMLM_PACKING_BAD_MESSAGE,
	/* The encoding passes the limit; nothing past it was read. */
	SMLM_PACKING_TOO_LARGE,
} smlm_packing_t;

/*
 * Checks the value in slots, as many as the descriptor of the code of objects
 * states, and writes its encoding to record, *bytes bytes, against the smaller
 * of limit and the message limit of the code's app.  record has room for
 * SMLM_IMAGE_GREATEST_MESSAGE_LIMIT bytes, which the walk never writes past.
 * The first of a failed check and a part past the limit, in the order of the
 * encoding, decides the outcome; the size of each part is tested before the
 * part is read.  A number that is no descriptor's is a bad message.  *bytes is
 * written for SMLM_PACKED alone; after any other outcome record may hold part
 * of an encoding, which nobody may send.
 *
 * For each byte written and each object opened it visits at most
 * SMLM_CODEC_VISITS_PER_BYTE and SMLM_CODEC_VISITS_PER_OBJECT entries of the
 * table, whatever the outcome, and one more where that one stops the walk.  It
 * reads each word of the value once and judges a text in the record, so no byte
 * of a finished record is one that was not checked.
 */
smlm_packing_t	smlm_message_pack(const smlm_objects_t *objects,
    uint32_t descriptor, const uint32_t *slots, uint32_t limit,
    uint8_t *record, uint32_t *bytes);

#endif /* !SMLM_CODEC_WALK_H */
