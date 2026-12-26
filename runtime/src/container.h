/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The container reader: the one place that reads an image's header and
 * directory (the layouts, the
 * values of a version 1 header and the section kinds are spec/image's).
 *
 * smlm_container_read() is a pure decision over the image's bytes: it
 * checks them and gives either the image's sections, as ranges of those
 * bytes, or the one rule the image breaks.  It copies nothing, writes
 * nothing but *out, and decodes each header and directory field once.  The
 * image is untrusted: every offset and size is checked by subtraction
 * against the bytes present before anything at it is read.
 *
 * The rules are tried in this order:
 * magic, version, features, sizes, section table, CRC, cost profile and
 * import ABI.  Within the section table the records are checked in
 * directory order, each against the rules in the order of the enumeration
 * below, then the image as a whole: the required kinds, trailing data and
 * the padding, which is checked last so that a section listed out of order
 * is refused for its order and not for its bytes in a gap.  One input
 * therefore has one refusal.
 * The rules spec/image states carry its names; the others are listed in
 * tracker item image_spec_container_refusals.
 */

#ifndef SMLM_CONTAINER_H
#define SMLM_CONTAINER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_image.h"

/* The outcome of reading an image: accepted, or the rule it breaks. */
typedef enum smlm_container_rule {
	SMLM_CONTAINER_ACCEPTED = 0,
	/* Fewer bytes than a header. */
	SMLM_CONTAINER_HEADER_TRUNCATED,
	/* The magic is not ASCII SMLM. */
	SMLM_CONTAINER_MAGIC_NOT_SMLM,
	/* The version is not 1.0. */
	SMLM_CONTAINER_VERSION_UNSUPPORTED,
	/* A required feature bit is set; version 1 defines none. */
	SMLM_CONTAINER_UNKNOWN_FEATURE,
	/* The header's size is not the size of a header. */
	SMLM_CONTAINER_HEADER_BYTES_NOT_HEADER_SIZE,
	/* The header's total is not the count of bytes given. */
	SMLM_CONTAINER_TOTAL_NOT_IMAGE_SIZE,
	/* The total is not a multiple of the alignment. */
	SMLM_CONTAINER_TOTAL_UNALIGNED,
	/* The directory does not start right after the header. */
	SMLM_CONTAINER_DIRECTORY_NOT_AFTER_HEADER,
	/* More sections than a version 1 image may have. */
	SMLM_CONTAINER_TOO_MANY_SECTIONS,
	/* The directory ends past the image's total. */
	SMLM_CONTAINER_DIRECTORY_PAST_END,
	/* A record's kind is not a section kind. */
	SMLM_CONTAINER_UNKNOWN_KIND,
	/* A record's flags are not zero. */
	SMLM_CONTAINER_NONZERO_FLAGS,
	/* A section does not start on the alignment. */
	SMLM_CONTAINER_MISALIGNED_SECTION,
	/* A section starts inside the header or the directory. */
	SMLM_CONTAINER_SECTION_IN_HEADER_OR_DIRECTORY,
	/* A section starts before the record before it. */
	SMLM_CONTAINER_SECTIONS_NOT_ASCENDING,
	/* A section starts inside the section before it. */
	SMLM_CONTAINER_SECTIONS_OVERLAP,
	/* A section ends past the image's total. */
	SMLM_CONTAINER_SECTION_PAST_END,
	/* A second record of one kind. */
	SMLM_CONTAINER_DUPLICATE_KIND,
	/* One of kinds 1 to 7 has no record. */
	SMLM_CONTAINER_MISSING_REQUIRED_KIND,
	/* The total passes the end of the last section rounded up. */
	SMLM_CONTAINER_TRAILING_DATA,
	/* A byte between or after the sections is not zero. */
	SMLM_CONTAINER_PADDING_NOT_ZERO,
	/* The CRC-32 of the image does not match the header's. */
	SMLM_CONTAINER_CRC_MISMATCH,
	/* The cost profile is not one this runtime has. */
	SMLM_CONTAINER_COST_PROFILE_UNSUPPORTED,
	/* The import ABI is not one this runtime has. */
	SMLM_CONTAINER_IMPORT_ABI_UNSUPPORTED,
} smlm_container_rule_t;

/* The last rule, for tests that walk them all. */
#define	SMLM_CONTAINER_RULE_LAST	SMLM_CONTAINER_IMPORT_ABI_UNSUPPORTED

/* A section: a range of the image's bytes, possibly empty. */
typedef struct smlm_container_section smlm_container_section_t;

struct smlm_container_section {
	const uint8_t	*bytes;		/* in the image, or at its end when empty */
	size_t		 size;
};

/*
 * An accepted image: its sections indexed by kind minus one.  The debug
 * section, kind 8, is optional; without a record it is empty and debug is
 * false.  process_classes is the header's count of process classes, as the
 * header states it: the reader of the quota section, whose table it counts,
 * checks the two against each other (admission.h, smlm_quotas_stated).
 * settings says that the section counts the app's settings.
 */
typedef struct smlm_container smlm_container_t;

struct smlm_container {
	smlm_container_section_t sections[SMLM_IMAGE_SECTION_KIND_COUNT];
	bool			 debug;
	bool			 settings;
	uint32_t		 process_classes;
};

/*
 * Reads the image of size bytes at image.  On acceptance fills *out and
 * returns SMLM_CONTAINER_ACCEPTED; otherwise returns the first rule the
 * image breaks, in the order above, and leaves *out unchanged.
 */
smlm_container_rule_t smlm_container_read(const uint8_t *image, size_t size,
    smlm_container_t *out);

/* The section of kind kind (1 to SMLM_IMAGE_SECTION_KIND_COUNT). */
static inline smlm_container_section_t
smlm_container_section(const smlm_container_t *c,
    smlm_image_section_kind_t kind)
{
	return (c->sections[kind - 1]);
}

#endif
