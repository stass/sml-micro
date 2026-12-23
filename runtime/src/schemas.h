/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The schema section of an image: the codec table of each message
 * descriptor with its figures.  Its rules are the schema_rule of spec/image.
 * Admission alone calls it.
 */

#ifndef SMLM_SCHEMAS_H
#define SMLM_SCHEMAS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"

/* The memory of one pass over a table, whatever the section's size. */
#define	SMLM_SCHEMAS_SCRATCH_BYTES	4480

/*
 * Judges the bytes of a schema section against code, whose shapes and
 * constants have been admitted and whose start map is written, with every
 * figure derived again under message_limit bytes, the app's judged limit.  A
 * section of no bytes holds no descriptor and is accepted.  Any other needs
 * SMLM_SCHEMAS_SCRATCH_BYTES of scratch, aligned for a pointer.  Returns false
 * with *refusal set to the first rule broken.
 *
 * After true, whatever walks a table of the section may rely on this:
 *
 *   - every index in it is the place that a forward walk has reached, and a
 *     walk ends at the table's last word;
 *   - at most SMLM_CODEC_TABLE_LEVELS runs are open at once;
 *   - every entry reads a byte or opens an object;
 *   - each alternative writes exactly the slots its datatype states, each
 *     run of a box or an element exactly those of its shape, and a reference
 *     only where the collector looks for one;
 *   - each shape named is of the table, a constructor's of that number for a
 *     box and a vector's for a vector, and each singleton is a constant of
 *     its constructor's shape;
 *   - no value of a record within the limit decodes to more slots, objects or
 *     words than the descriptor states, nor encodes to fewer or more bytes.
 */
bool		smlm_schemas_admitted(const smlm_code_t *code,
    const uint8_t *section, size_t bytes, uint32_t message_limit,
    void *scratch, smlm_refusal_t *refusal);

#endif /* !SMLM_SCHEMAS_H */
