/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a strategy that writes one
 * of the call's constants, here the object memory, in the home it was
 * handed.  The object memory a step reaches must stay the process's own,
 * which the start bound to the process's code.  The home's constants are a
 * const member, so this must not compile.
 */

#define	SMLM_INTERPRETER
#include "steps.h"

void	smlm_seed_rebind_home(smlm_home_t *home);

void
smlm_seed_rebind_home(smlm_home_t *home)
{
	home->constants.objects = NULL;
}
