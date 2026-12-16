/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a function ID passed where
 * a PC is expected, which would decode the instruction at the unit that
 * the ID happens to count to.  This must not compile.
 */

#include <stdbool.h>

#include "admission.h"
#include "units.h"

bool	smlm_seed_instr(const smlm_code_t *code, smlm_function_id_t id,
    smlm_instr_t *instr);

bool
smlm_seed_instr(const smlm_code_t *code, smlm_function_id_t id,
    smlm_instr_t *instr)
{
	return (smlm_code_instr(code, id, instr));
}
