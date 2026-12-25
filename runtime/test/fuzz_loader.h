/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of what a board reads from its serial port, over the host's
 * board (loader_board.h): the loader, the reader of the request, and the reader
 * of one line.  Since no bytes found by chance have the check of a line, an
 * input may ask that each line's check be made right.
 */

#ifndef SMLM_FUZZ_LOADER_H
#define SMLM_FUZZ_LOADER_H

#include <stddef.h>
#include <stdint.h>

/*
 * The first byte of an input: its two low bits choose the reader, and the
 * others are these.  The bytes after it are the console's.
 */
enum {
	SMLM_FUZZ_LOADER_LOADER = 0,
	SMLM_FUZZ_LOADER_REQUEST = 1,
	SMLM_FUZZ_LOADER_LINE = 2,
	SMLM_FUZZ_LOADER_READER = 3,
	SMLM_FUZZ_LOADER_REPAIR = 4,		/* each line's check */
	SMLM_FUZZ_LOADER_ERASE_FIRST = 8,
	SMLM_FUZZ_LOADER_UNASKED = 16,		/* the loader has no number */
	SMLM_FUZZ_LOADER_FAIL_SHIFT = 5,	/* the operation that fails */
};

/* The number of the command that the loader or the normal start has. */
#define SMLM_FUZZ_LOADER_NUMBER	7

/* Reads data; aborts if a promise is broken. */
void	smlm_fuzz_loader(const uint8_t *data, size_t size);

#endif /* !SMLM_FUZZ_LOADER_H */
