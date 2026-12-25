/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The checks of a loader's lines made right, for the fuzz targets that read them. */

#ifndef SMLM_LINE_CHECKS_H
#define SMLM_LINE_CHECKS_H

#include <stddef.h>
#include <stdint.h>

/*
 * Makes the check of the line of count bytes, or of each line that ends in the
 * size bytes, right, where it has a tag and room for a check behind it.
 */
void	repair_line(uint8_t *line, size_t count);
void	repair_lines(uint8_t *bytes, size_t size);

#endif /* !SMLM_LINE_CHECKS_H */
