/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: the saved state of a
 * process written between two calls, which would have the interpreter run
 * from a PC that no admitted program reaches.  This must not compile.
 */

#include "interp.h"

void	smlm_seed_move(smlm_process_t *process);

void
smlm_seed_move(smlm_process_t *process)
{
	process->pc = 1;
}
