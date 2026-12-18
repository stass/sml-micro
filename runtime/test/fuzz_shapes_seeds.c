/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the shape fuzz target (fuzz_shapes.h), the
 * shape section of every shape vector of spec/image, one new file each
 * under the directory its command line names.
 */

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include "smlm_admission_vectors.h"

static bool
write_seed(const char *dir, size_t index, const smlm_vector_t *v)
{
	char path[1024];
	FILE *file;
	int n;

	n = snprintf(path, sizeof(path), "%s/shapes_%zu", dir, index);
	if (n < 0 || (size_t)n >= sizeof(path)) {
		fprintf(stderr, "fuzz_shapes_seeds: path too long\n");
		return (false);
	}
	file = fopen(path, "wbx");
	if (file == NULL) {
		perror(path);
		return (false);
	}
	if (v->shapes_bytes > 0 &&
	    fwrite(v->shapes, 1, v->shapes_bytes, file) != v->shapes_bytes) {
		perror(path);
		fclose(file);
		return (false);
	}
	if (fclose(file) != 0) {
		perror(path);
		return (false);
	}
	return (true);
}

int
main(int argc, char *argv[])
{
	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_shapes_seeds DIRECTORY\n");
		return (2);
	}
	for (size_t i = 0;
	    i < sizeof(smlm_shape_vectors) / sizeof(smlm_shape_vectors[0]); i++)
		if (!write_seed(argv[1], i, &smlm_shape_vectors[i]))
			return (1);
	return (0);
}
