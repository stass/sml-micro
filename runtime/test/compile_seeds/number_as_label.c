/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: in a program written by
 * hand, a number given as the target of a branch, a delta counted by hand.
 * This must not compile.
 */

#include "assembly.h"

void	smlm_seed_write(smlm_asm_t *p);

void
smlm_seed_write(smlm_asm_t *p)
{
	smlm_op_jnz(p, 0, 5);
}
