/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the loader's fuzz target into a directory: a
 * sequence of lines for each reader, their checks right.
 */

#include <stdio.h>
#include <string.h>

#include "fuzz_loader.h"
#include "loader_line.h"

/* The lines of a seed, as they grow. */
typedef struct {
	uint8_t	bytes[2048];
	size_t	count;
} lines_t;

static void
add(lines_t *lines, smlm_loader_line_t line)
{
	line.number = line.number == 0 ? SMLM_FUZZ_LOADER_NUMBER : line.number;
	lines->count += smlm_loader_line_write(&line,
	    lines->bytes + lines->count, sizeof(lines->bytes) - lines->count);
}

/* Writes the lines behind the input's first byte; gives 1 on failure. */
static int
write_seed(const char *dir, const char *name, int flags, const lines_t *lines)
{
	char path[1024];
	FILE *file;
	int n = snprintf(path, sizeof(path), "%s/%s", dir, name);
	bool written;

	if (n < 0 || (size_t)n >= sizeof(path) ||
	    (file = fopen(path, "wb")) == NULL) {
		fprintf(stderr, "fuzz_loader_seeds: cannot write %s\n", name);
		return (1);
	}
	written = fputc(flags, file) != EOF && fwrite(lines->bytes, 1,
	    lines->count, file) == lines->count;
	return (fclose(file) != 0 || !written);
}

int
main(int argc, char **argv)
{
	static const uint8_t image[400];
	static lines_t load, clear, request, line, said;
	const int loader = SMLM_FUZZ_LOADER_LOADER | SMLM_FUZZ_LOADER_REPAIR;
	int failed = 0;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_loader_seeds DIR\n");
		return (2);
	}
	add(&load, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_BEGIN,
	    .length = sizeof(image) });
	add(&load, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_DATA,
	    .bytes = { image, 384 } });
	add(&load, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_DATA,
	    .offset = 384, .bytes = { image, 16 } });
	add(&load, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_END });
	add(&clear, (smlm_loader_line_t){
	    .kind = SMLM_SLOT_LOADER_LINE_REQUEST });
	add(&clear, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_CLEAR });
	add(&request, (smlm_loader_line_t){
	    .kind = SMLM_SLOT_LOADER_LINE_REQUEST, .number = 9 });
	add(&line, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_DATA,
	    .bytes = { image, 4 } });
	line.count--;
	add(&said, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_REFUSES,
	    .rule = SMLM_SLOT_REFUSAL_OFFSET });
	said.count--;
	failed |= write_seed(argv[1], "load", loader, &load);
	failed |= write_seed(argv[1], "load_fails", loader |
	    3 << SMLM_FUZZ_LOADER_FAIL_SHIFT, &load);
	failed |= write_seed(argv[1], "load_erases", loader |
	    SMLM_FUZZ_LOADER_ERASE_FIRST, &load);
	failed |= write_seed(argv[1], "clear", loader, &clear);
	failed |= write_seed(argv[1], "unasked", loader |
	    SMLM_FUZZ_LOADER_UNASKED, &request);
	failed |= write_seed(argv[1], "request", SMLM_FUZZ_LOADER_REQUEST |
	    SMLM_FUZZ_LOADER_REPAIR, &request);
	failed |= write_seed(argv[1], "line", SMLM_FUZZ_LOADER_LINE |
	    SMLM_FUZZ_LOADER_REPAIR, &line);
	failed |= write_seed(argv[1], "said", SMLM_FUZZ_LOADER_READER |
	    SMLM_FUZZ_LOADER_REPAIR, &said);
	return (failed);
}
