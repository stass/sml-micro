/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the admission fuzz target (fuzz_seeds.h) into
 * an existing empty directory, one raw file per admission vector, named
 * after the vector with each slash turned into a dot.  make soak runs it
 * into its build directory before each fuzzing run; the corpus is
 * generated, never committed.
 *
 * Usage: fuzz_admission_seeds DIRECTORY
 */

#include <stdio.h>
#include <string.h>

#include "fuzz_seeds.h"

/*
 * Writes one seed under dir; false, with a message, when it cannot.  The
 * file must be new, so two vectors whose names map to one file fail the
 * writer instead of losing a seed.
 */
static bool
write_seed(const char *dir, const smlm_vector_t *v)
{
	uint8_t input[SMLM_FUZZ_MAX_INPUT];
	char path[1024];
	FILE *file;
	size_t size;
	int n;
	char *p;

	if (!smlm_fuzz_seed(v, input, &size)) {
		fprintf(stderr, "fuzz_admission_seeds: vector %s is beyond "
		    "what the target takes\n", v->name);
		return (false);
	}
	n = snprintf(path, sizeof(path), "%s/%s", dir, v->name);
	if (n < 0 || (size_t)n >= sizeof(path)) {
		fprintf(stderr, "fuzz_admission_seeds: path of %s too long\n",
		    v->name);
		return (false);
	}
	for (p = path + strlen(dir) + 1; *p != '\0'; p++)
		if (*p == '/')
			*p = '.';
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
	size_t i;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_admission_seeds DIRECTORY\n");
		return (2);
	}
	for (i = 0; i < SMLM_FUZZ_SEED_COUNT; i++)
		if (!write_seed(argv[1], smlm_fuzz_seed_vector(i)))
			return (1);
	return (0);
}
