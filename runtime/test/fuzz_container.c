/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the container reader (fuzz_container.h).  It aborts
 * where the reader breaks a promise of container.h:
 *
 *   - a refusal is one of the rules and leaves *out unchanged;
 *   - an accepted image's sections lie inside its bytes, after the header
 *     and the directory,
 *     on the alignment and disjoint, so no reader of a section can be led
 *     outside the image or into another section;
 *   - the answer is the same on a second read.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container.h"
#include "fuzz_container.h"
#include "smlm_image.h"

static void
check_sections(const uint8_t *image, size_t size, const smlm_container_t *c)
{
	/* Accepted, so the header and its section count are present. */
	const size_t dir_end = SMLM_IMAGE_HEADER_SIZE +
	    SMLM_IMAGE_DIRECTORY_RECORD_SIZE *
	    ((size_t)image[SMLM_IMAGE_HEADER_SECTION_COUNT_OFFSET] |
	    (size_t)image[SMLM_IMAGE_HEADER_SECTION_COUNT_OFFSET + 1] << 8);

	for (size_t k = 0; k < SMLM_IMAGE_SECTION_KIND_COUNT; k++) {
		const smlm_container_section_t *s = &c->sections[k];
		size_t at;

		if (s->bytes < image || s->bytes > image + size)
			abort();
		at = (size_t)(s->bytes - image);
		if (s->size > size - at)
			abort();
		if (s->size == 0)
			continue;
		if (at < dir_end ||
		    at % SMLM_IMAGE_ALIGNMENT != 0)
			abort();
		for (size_t j = 0; j < k; j++) {
			const smlm_container_section_t *t = &c->sections[j];

			if (t->size != 0 && s->bytes < t->bytes + t->size &&
			    t->bytes < s->bytes + s->size)
				abort();
		}
	}
}

smlm_container_rule_t
smlm_fuzz_container(const uint8_t *data, size_t size)
{
	smlm_container_t out, untouched;
	smlm_container_rule_t rule;
	uint8_t *image;

	if (size > SMLM_FUZZ_CONTAINER_MAX_INPUT)
		size = SMLM_FUZZ_CONTAINER_MAX_INPUT;
	/* An allocation of exactly the input, so a read past it reports. */
	image = malloc(size != 0 ? size : 1);
	if (image == NULL)
		abort();
	memcpy(image, data, size);
	memset(&out, 0xEE, sizeof(out));
	untouched = out;

	rule = smlm_container_read(image, size, &out);
	if (rule > SMLM_CONTAINER_RULE_LAST)
		abort();
	if (rule != SMLM_CONTAINER_ACCEPTED &&
	    memcmp(&out, &untouched, sizeof(out)) != 0)
		abort();
	if (rule == SMLM_CONTAINER_ACCEPTED)
		check_sections(image, size, &out);
	if (smlm_container_read(image, size, &out) != rule)
		abort();
	free(image);
	return (rule);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	(void)smlm_fuzz_container(data, size);
	return (0);
}
