/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The units of work of a step of a message's walk, which the walk that packs a
 * message and the one that decodes it count alike.  They follow from the codec
 * table and the value alone, so a message takes the same steps wherever its
 * bytes lie.
 */

#ifndef SMLM_WALK_UNITS_H
#define SMLM_WALK_UNITS_H

#include <stdint.h>

#include "smlm_image.h"
#include "smlm_isa.h"

/* The units of a copy of bytes bytes. */
static inline uint32_t
smlm_walk_copy_units(uint32_t bytes)
{
	return ((bytes + SMLM_ISA_WALK_BYTES - 1) / SMLM_ISA_WALK_BYTES);
}

/* smlm_walk_copy_units() of the longest message, as a constant. */
#define	SMLM_WALK_LONGEST_COPY_UNITS					\
	((SMLM_IMAGE_GREATEST_MESSAGE_LIMIT + SMLM_ISA_WALK_BYTES - 1U)	\
	/ SMLM_ISA_WALK_BYTES)

/*
 * The units of a visit that follows a reference or makes an object, and the
 * most of any visit with a copy of bytes of the record.
 */
#define	SMLM_WALK_OBJECT_UNITS	(1U + SMLM_ISA_WALK_OBJECT)
#define	SMLM_WALK_VISIT_UNITS						\
	(SMLM_WALK_OBJECT_UNITS + SMLM_WALK_LONGEST_COPY_UNITS)

/*
 * The most slots of an element taken by columns.  A pass over them costs a unit
 * for each, whatever the elements, and one more for each few elements, so a
 * step always pays for some.
 */
#define	SMLM_WALK_COLUMNS	(SMLM_ISA_WALK_UNITS / 2U)

static_assert(SMLM_WALK_VISIT_UNITS <= SMLM_ISA_WALK_UNITS,
    "a step pays for any visit");
static_assert((SMLM_WALK_COLUMNS + 1) / 2 <= SMLM_WALK_LONGEST_COPY_UNITS,
    "a look at an element's run costs no more than the longest copy");

/*
 * How many of the next count elements, count above 0, of slots slots each, a
 * walk with *units left may take by columns, which it takes off: a pass over
 * the columns costs a unit for each slot, and one more goes with each few
 * elements.  The seeded fault SMLM_CODEC_SEED_COLUMNS_FREE takes any number of
 * them for nothing.
 */
static inline uint32_t
smlm_walk_paid_elements(uint32_t *units, uint32_t slots, uint32_t count)
{
#ifndef SMLM_CODEC_SEED_COLUMNS_FREE
	uint32_t passes = 1 + (count + SMLM_ISA_WALK_ELEMENTS - 1) /
	    SMLM_ISA_WALK_ELEMENTS;

	if (passes * slots > *units) {
		passes = *units / slots;
		if (passes < 2)
			return (0);
		count = (passes - 1) * SMLM_ISA_WALK_ELEMENTS;
	}
	*units -= passes * slots;
#else
	(void)units;
	(void)slots;
#endif
	return (count);
}

#endif /* !SMLM_WALK_UNITS_H */
