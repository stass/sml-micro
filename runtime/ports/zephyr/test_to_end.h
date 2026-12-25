/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A compiled program on an engine with the board's table, to its end. */

#ifndef SMLM_ZEPHYR_TEST_TO_END_H
#define	SMLM_ZEPHYR_TEST_TO_END_H

#include <stdbool.h>

#include "smlmicro.h"

/*
 * Whether the program returned, or a line that says what it did.  started is
 * called once the program has its devices and before it runs, unless it is NULL.
 */
bool	smlm_zephyr_run_to_end(const char *name, const smlm_image_t *image,
	    void (*started)(void));

#endif /* !SMLM_ZEPHYR_TEST_TO_END_H */
