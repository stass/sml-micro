/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the trace reader's fuzz target into the
 * directory its argument names: the bytes of every vector of spec/trace's
 * cases (smlm_trace_vectors.h), one file each, named by the vector.
 */

#include <stdio.h>

#include "smlm_trace_vectors.h"

int
main(int argc, char **argv)
{
	char path[1024];
	FILE *file;
	int n;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_trace_seeds DIR\n");
		return (2);
	}
	for (size_t i = 0; i < SMLM_TRACE_VECTOR_COUNT; i++) {
		const smlm_trace_vector_t *v = &smlm_trace_vectors[i];

		n = snprintf(path, sizeof(path), "%s/%s", argv[1], v->name);
		if (n < 0 || (size_t)n >= sizeof(path) ||
		    (file = fopen(path, "wb")) == NULL) {
			fprintf(stderr, "fuzz_trace_seeds: cannot write %s\n",
			    v->name);
			return (1);
		}
		if (fwrite(v->bytes, 1, v->size, file) != v->size) {
			fclose(file);
			return (1);
		}
		if (fclose(file) != 0)
			return (1);
	}
	return (0);
}
