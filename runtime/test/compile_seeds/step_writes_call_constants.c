/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a step that writes one of
 * the call's constants, here the object memory, through its hot state.
 * Every strategy writes back only what a step may change, and the object
 * memory a step reaches must stay the process's own, which the start bound
 * to the process's code.  The constants are const both in the home and
 * through the hot state's pointer, so this must not compile.
 */

#define	SMLM_INTERPRETER
#include "steps.h"

void	smlm_seed_rebind(smlm_hot_t *r);

void
smlm_seed_rebind(smlm_hot_t *r)
{
	r->call->objects = NULL;
}
