/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the runner's line reader's fuzz target into
 * the directory its argument names: a reset line and a start line, each
 * whole and with one digit of its checksum changed.
 */

#include <stdio.h>

#include "fuzz_run_line.h"

/* Writes line to dir/name; gives 0, or 1 when it cannot. */
static int
write_seed(const char *dir, const char *name, const uint8_t *line)
{
	char path[1024];
	FILE *file;
	int n = snprintf(path, sizeof(path), "%s/%s", dir, name);

	if (n < 0 || (size_t)n >= sizeof(path) ||
	    (file = fopen(path, "wb")) == NULL) {
		fprintf(stderr, "fuzz_run_line_seeds: cannot write %s\n", name);
		return (1);
	}
	if (fwrite(line, 1, SMLM_RUN_RUNNER_LINE_BYTES, file) !=
	    SMLM_RUN_RUNNER_LINE_BYTES) {
		fclose(file);
		return (1);
	}
	return (fclose(file) != 0);
}

int
main(int argc, char **argv)
{
	uint8_t reset[SMLM_RUN_RUNNER_LINE_BYTES];
	uint8_t start[SMLM_RUN_RUNNER_LINE_BYTES];
	int failed = 0;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_run_line_seeds DIR\n");
		return (2);
	}
	if (!smlm_fuzz_run_line_encode(SMLM_RUN_LINE_KIND_RESET,
	    0x0123456789abcdefu, reset) ||
	    !smlm_fuzz_run_line_encode(SMLM_RUN_LINE_KIND_START,
	    0xfedcba9876543210u, start))
		return (1);
	failed |= write_seed(argv[1], "reset", reset);
	failed |= write_seed(argv[1], "start", start);
	reset[SMLM_RUN_RUNNER_LINE_BYTES - 2] ^= 1;
	start[SMLM_RUN_RUNNER_LINE_BYTES - 2] ^= 1;
	failed |= write_seed(argv[1], "reset_checksum", reset);
	failed |= write_seed(argv[1], "start_checksum", start);
	return (failed);
}
