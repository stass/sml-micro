/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of kinds as a file, by which a host tool judges an image that needs
 * devices.  The bytes are untrusted: the table made of them is whole by the
 * checks that an engine makes of a firmware's.
 */

#ifndef SMLM_KINDS_FILE_H
#define SMLM_KINDS_FILE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlmicro.h"

/* The most bytes of a file that is read: more than 200 kinds of 256 rows. */
#define	KINDS_FILE_MAX	((size_t)1 << 18)

/* A table: count kinds, in memory that kinds_free() gives back. */
typedef struct {
	smlm_kind_t		*kinds;
	smlm_operation_t	*operations;
	uint32_t		 count;
} kinds_table_t;

/*
 * Makes *out of the size bytes at bytes, which need not outlive the call.
 * Returns NULL, or why there is no table, with *out empty.
 */
const char	*kinds_read(const uint8_t *bytes, size_t size, kinds_table_t *out);
void		 kinds_free(kinds_table_t *table);

#endif /* !SMLM_KINDS_FILE_H */
