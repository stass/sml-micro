/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The fuzz target of the reader of the schema section (fuzz_schemas.h). */

#include "fuzz_schemas.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "schema_text.h"

bool
smlm_fuzz_schemas(const uint8_t *data, size_t size)
{
	static FILE *sink;
	schema_fault_t first = { .what = NULL }, second = { .what = NULL };
	uint8_t *section;
	bool read;

	if (size > SMLM_FUZZ_SCHEMAS_MAX_INPUT)
		size = SMLM_FUZZ_SCHEMAS_MAX_INPUT;
	if (sink == NULL && (sink = fopen("/dev/null", "w")) == NULL)
		abort();
	section = malloc(size);
	if (section == NULL && size > 0)
		return (false);
	if (size > 0)
		memcpy(section, data, size);
	read = schema_text(section, size, NULL, &first);
	if (schema_text(section, size, sink, &second) != read ||
	    first.what != second.what || first.word != second.word)
		abort();
	if (!read && (first.what == NULL || first.word > size / 4))
		abort();
	free(section);
	return (read);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	(void)smlm_fuzz_schemas(data, size);
	return (0);
}
