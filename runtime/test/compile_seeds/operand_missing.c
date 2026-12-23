/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: in a program written by
 * hand, an LDF without the index that follows its shape.  This must not
 * compile.
 */

#include "assembly.h"

void	smlm_seed_write(smlm_asm_t *p);

void
smlm_seed_write(smlm_asm_t *p)
{
	smlm_op_ldf(p, 0, 1, 4);
}
