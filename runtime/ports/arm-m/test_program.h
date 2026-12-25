/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A compiled program of a board's test, on an engine of its own. */

#ifndef SMLM_TEST_PROGRAM_H
#define SMLM_TEST_PROGRAM_H

#include <stddef.h>
#include <stdint.h>

#include "smlmicro.h"

/*
 * An engine of the size that the image asks for, with the program loaded and
 * started, or NULL and a failure's line under the name.
 */
smlm_engine_t	*smlm_port_test_program(const char *name,
		    const uint8_t *bytes, size_t size);

#endif /* SMLM_TEST_PROGRAM_H */
