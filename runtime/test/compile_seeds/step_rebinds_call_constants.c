/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a step that points its hot
 * state at other constants than the call's.  Every strategy builds the hot
 * state's pointer to the call's constants from the home, so a step that
 * rebound it would see other constants than the next step.  The pointer is
 * a const member, so this must not compile.
 */

#define	SMLM_INTERPRETER
#include "steps.h"

void	smlm_seed_rebind(smlm_hot_t *r, const smlm_call_constants_t *other);

void
smlm_seed_rebind(smlm_hot_t *r, const smlm_call_constants_t *other)
{
	r->call = other;
}
