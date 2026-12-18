/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the container fuzz target (fuzz_container.h),
 * every sample of container_samples.h, one new file each under the
 * directory its command line names.
 */

#include <stdbool.h>
#include <stdio.h>

#include "container_samples.h"

static bool
write_seed(const char *dir, const smlm_named_sample_t *s)
{
	uint8_t image[SMLM_SAMPLE_MAX];
	char path[1024];
	FILE *file;
	size_t size;
	int n;

	size = smlm_sample_encode(&s->sample, image);
	n = snprintf(path, sizeof(path), "%s/%s", dir, s->name);
	if (n < 0 || (size_t)n >= sizeof(path)) {
		fprintf(stderr, "fuzz_container_seeds: path of %s too long\n",
		    s->name);
		return (false);
	}
	file = fopen(path, "wbx");
	if (file == NULL) {
		perror(path);
		return (false);
	}
	if (fwrite(image, 1, size, file) != size) {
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
	const smlm_named_sample_t *samples;
	size_t count;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_container_seeds DIRECTORY\n");
		return (2);
	}
	samples = smlm_samples(&count);
	for (size_t i = 0; i < count; i++)
		if (!write_seed(argv[1], &samples[i]))
			return (1);
	return (0);
}
