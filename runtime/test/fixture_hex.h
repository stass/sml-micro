/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The byte fixtures of spec/bytes, read by the tests that take one. */

#ifndef SMLM_FIXTURE_HEX_H
#define SMLM_FIXTURE_HEX_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

/* Reads the hex fixture at path into bytes; gives the count, or 0. */
static inline size_t
smlm_fixture_hex(const char *path, uint8_t *bytes, size_t cap)
{
	FILE *file = fopen(path, "r");
	size_t n = 0;
	int c;
	unsigned int byte;

	if (file == NULL)
		return (0);
	while ((c = fgetc(file)) != EOF) {
		if (c == '#') {
			while ((c = fgetc(file)) != EOF && c != '\n')
				;
		} else if (c != ' ' && c != '\n' && ungetc(c, file) != EOF) {
			if (n == cap || fscanf(file, "%2x", &byte) != 1)
				break;
			bytes[n++] = (uint8_t)byte;
		}
	}
	fclose(file);
	return (n);
}

#endif
