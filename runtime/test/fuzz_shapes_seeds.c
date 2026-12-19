/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the shape fuzz target, the framed shape and
 * constant sections of every shape vector and every constant vector, one
 * new file each under the directory its command line names.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "fuzz_shapes.h"
#include "smlm_admission_vectors.h"

static bool
write_seed(const char *dir, const char *prefix, size_t index,
    const smlm_vector_t *v)
{
	static uint8_t input[SMLM_FUZZ_SHAPES_MAX_INPUT];
	char path[1024];
	FILE *file;
	size_t size;
	int n;

	size = smlm_fuzz_shapes_frame(input, sizeof(input), v->shapes,
	    v->shapes_bytes, v->constants, v->constants_bytes, v->root_maps,
	    v->root_maps_bytes);
	n = snprintf(path, sizeof(path), "%s/%s_%zu", dir, prefix, index);
	if (size == 0 || n < 0 || (size_t)n >= sizeof(path)) {
		fprintf(stderr, "fuzz_shapes_seeds: %s too large\n", v->name);
		return (false);
	}
	file = fopen(path, "wbx");
	if (file == NULL) {
		perror(path);
		return (false);
	}
	if (fwrite(input, 1, size, file) != size) {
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
		if (!write_seed(argv[1], "shapes", i, &smlm_shape_vectors[i]))
			return (1);
	for (size_t i = 0; i < sizeof(smlm_constant_vectors) /
	    sizeof(smlm_constant_vectors[0]); i++)
		if (!write_seed(argv[1], "constants", i,
		    &smlm_constant_vectors[i]))
			return (1);
	for (size_t i = 0; i < sizeof(smlm_root_map_vectors) /
	    sizeof(smlm_root_map_vectors[0]); i++)
		if (!write_seed(argv[1], "root_maps", i,
		    &smlm_root_map_vectors[i]))
			return (1);
	return (0);
}
