/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The checks of lines made right (line_checks.h). */

#include <stdio.h>
#include <string.h>

#include "line_checks.h"
#include "run_line.h"

void
repair_line(uint8_t *line, size_t count)
{
	const uint8_t *space = memchr(line, ' ', count);
	const size_t tag = space == NULL ? count : (size_t)(space - line);
	smlm_run_crc_t crc = smlm_run_crc_begin();
	char digits[9];

	if (count < tag + 9)
		return;
	crc = smlm_run_crc_add(crc, line, tag);
	crc = smlm_run_crc_add(crc, line + tag + 9, count - tag - 9);
	(void)snprintf(digits, sizeof(digits), "%08x", smlm_run_crc_end(crc));
	memcpy(line + tag + 1, digits, 8);
}

void
repair_lines(uint8_t *bytes, size_t size)
{
	for (size_t start = 0, i = 0; i < size; i++)
		if (bytes[i] == '\n') {
			repair_line(bytes + start, i - start);
			start = i + 1;
		}
}
