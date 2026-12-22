/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a count of bytes, the size
 * of a byte string, given to the interpreter as its quantum, which would
 * run a process on as much fuel as the string has bytes.  This must not
 * compile.
 */

#include "interp.h"
#include "units.h"
#include "unstopped.h"

smlm_call_t	smlm_seed_run(smlm_process_t *process, uint32_t bytes);

smlm_call_t
smlm_seed_run(smlm_process_t *process, uint32_t bytes)
{
	return (smlm_interpret(process, bytes, &smlm_unstopped));
}
