/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The schema section of an image as text: each message descriptor by its
 * number, with its figures and its codec table, an entry a line and what a
 * run holds indented below its owner.
 *
 * The section is untrusted input.  One pass reads it from its first word to
 * its last, each word once, and holds one record for each open level and
 * none for a word.  Every place that a word names is compared with the place
 * the pass has reached, never followed.
 */

#ifndef SMLM_SCHEMA_TEXT_H
#define SMLM_SCHEMA_TEXT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

typedef struct schema_fault schema_fault_t;

/* Why a section is not read: what is wrong, and the index of the word. */
struct schema_fault {
	const char	*what;
	uint32_t	 word;
};

/*
 * Reads the schema section of size bytes at section and returns true, or
 * returns false with *fault when it is not laid out as a schema section is.
 * It writes the section's text to out as it reads, and none when out is
 * NULL, so a caller that wants no part of a refused section's text reads it
 * once without out first.  What spec/codec asks of a table beyond its
 * layout is not judged, nor whether the image has the shapes and singletons
 * it names.
 */
bool	schema_text(const uint8_t *section, size_t size, FILE *out,
	    schema_fault_t *fault);

#endif
