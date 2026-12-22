/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a count of code units, the
 * length of the code, given to the interpreter as its quantum, which would
 * run a process on as much fuel as its code has units.  This must not
 * compile.
 */

#include "admission.h"
#include "interp.h"
#include "units.h"
#include "unstopped.h"

smlm_call_t	smlm_seed_run(smlm_process_t *process, const smlm_code_t *code);

smlm_call_t
smlm_seed_run(smlm_process_t *process, const smlm_code_t *code)
{
	return (smlm_interpret(process, smlm_code_length(code),
	    &smlm_unstopped));
}
