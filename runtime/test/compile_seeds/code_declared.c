/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: admitted code made outside
 * admission, from bytes nothing has checked.  Admitted code has no complete
 * type outside admission.c, so this must not compile.
 */

#include "admission.h"

const smlm_code_t	*smlm_seed_code(void);

static const uint8_t unchecked[] = { 0x10, 0x03 };

const smlm_code_t *
smlm_seed_code(void)
{
	static const smlm_code_t code = { unchecked };

	return (&code);
}
