/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the schema section's fuzz target into the
 * directory its argument names: the section of spec/bytes/schemas_every.hex.
 */

#include <stdio.h>

#include "container.h"
#include "fixture_hex.h"
#include "fuzz_schemas.h"

int
main(int argc, char **argv)
{
	static uint8_t image[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
	smlm_container_section_t s;
	smlm_container_t c;
	char path[1024];
	FILE *file;
	size_t size;
	int n;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_schemas_seeds DIR\n");
		return (2);
	}
	size = smlm_fixture_hex(SMLM_SCHEMAS_EVERY_HEX, image, sizeof(image));
	if (smlm_container_read(image, size, &c) != SMLM_CONTAINER_ACCEPTED)
		return (1);
	s = smlm_container_section(&c,
	    SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS);
	n = snprintf(path, sizeof(path), "%s/every", argv[1]);
	if (n < 0 || (size_t)n >= sizeof(path) ||
	    (file = fopen(path, "wb")) == NULL) {
		fprintf(stderr, "fuzz_schemas_seeds: cannot write every\n");
		return (1);
	}
	if (fwrite(s.bytes, 1, s.size, file) != s.size) {
		fclose(file);
		return (1);
	}
	return (fclose(file) != 0);
}
