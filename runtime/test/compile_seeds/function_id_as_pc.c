/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a function ID stored where
 * a PC is expected, a refusal that names the function's ID as the PC of the
 * instruction, which would point at the unit that the ID happens to count
 * to.  This must not compile.
 */

#include "admission.h"
#include "units.h"

void	smlm_seed_refuse(smlm_refusal_t *refusal, smlm_function_id_t id);

void
smlm_seed_refuse(smlm_refusal_t *refusal, smlm_function_id_t id)
{
	refusal->instruction.function = id;
	refusal->instruction.pc = id;
}
