/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the images the bench runner's tests run, into the directory its
 * one argument names:
 *
 *	returns.img    an app whose main is the process "yield" of the
 *	               instruction set's vectors (LI r0,7; YIELD; HALT r0)
 *	               with 7 made 42 and its HALT, which an app may not
 *	               hold, made RET r0,1: it yields once and returns 42
 *	malformed.img  the container fuzz target's first forbidden seed,
 *	               which the container reader refuses
 *
 * Exits 0 when both are written, 1 otherwise, with a diagnostic.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "container_samples.h"
#include "vectors.h"

#define	TOOL	"bench_runner_images"

static bool	write_image(const char *dir, const char *name,
    const uint8_t *bytes, size_t size);

int
main(int argc, char *argv[])
{
	const smlm_vector_edit_t edits[] = {
		{ .at = 1, .was = 7, .now = 42 },
		{ .at = 3, .was = 0x0700, .now = 0x2201 },
	};
	const smlm_named_sample_t *samples;
	uint8_t code[SMLM_SAMPLE_MAX], image[SMLM_SAMPLE_MAX];
	const smlm_process_vector_t *yield;
	smlm_vector_t v;
	size_t count, i, size;

	if (argc != 2) {
		fputs("usage: " TOOL " DIRECTORY\n", stderr);
		return (1);
	}
	yield = smlm_process_vector_named("isa/yield/yield");
	if (yield == NULL) {
		fputs(TOOL ": no vector isa/yield/yield\n", stderr);
		return (1);
	}
	v = smlm_vector_edited(yield->program, code, sizeof(code), edits, 2);
	size = smlm_sample_program(v.code, v.code_bytes, v.table,
	    v.table_bytes, image);
	if (size == 0 || !write_image(argv[1], "returns.img", image, size))
		return (1);

	/* The bases come first, then the forbidden samples. */
	samples = smlm_samples(&count);
	for (i = 0; i < count; i++)
		if (samples[i].rule != SMLM_CONTAINER_ACCEPTED)
			break;
	if (i == count) {
		fputs(TOOL ": no forbidden container sample\n", stderr);
		return (1);
	}
	size = smlm_sample_encode(&samples[i].sample, image);
	if (!write_image(argv[1], "malformed.img", image, size))
		return (1);
	return (0);
}

/* Writes size bytes to the file name in dir. */
static bool
write_image(const char *dir, const char *name, const uint8_t *bytes,
    size_t size)
{
	char path[1024];
	FILE *out;
	bool written;
	int n;

	n = snprintf(path, sizeof(path), "%s/%s", dir, name);
	if (n < 0 || (size_t)n >= sizeof(path)) {
		fputs(TOOL ": the path is too long\n", stderr);
		return (false);
	}
	out = fopen(path, "wb");
	if (out == NULL) {
		fprintf(stderr, TOOL ": cannot write %s\n", name);
		return (false);
	}
	written = fwrite(bytes, 1, size, out) == size;
	if (fclose(out) != 0 || !written) {
		fprintf(stderr, TOOL ": cannot write %s\n", name);
		return (false);
	}
	return (true);
}
