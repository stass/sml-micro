/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a field of admitted code
 * written outside admission, which would hand the interpreter a count of
 * units that admission did not check.  This must not compile.
 */

#include "admission.h"

void	smlm_seed_lengthen(smlm_code_t *code);

void
smlm_seed_lengthen(smlm_code_t *code)
{
	code->units = 0xFFFFFF;
}
