/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: code outside the
 * interpreter that includes its own header, steps.h, where the process
 * type is complete, and writes a process's PC past the start's checks.
 * steps.h refuses every includer but interp.c, so this must not compile.
 */

#include "steps.h"

void	smlm_seed_move(smlm_process_t *process);

void
smlm_seed_move(smlm_process_t *process)
{
	process->pc = smlm_code_units(0);
}
