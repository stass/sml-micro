/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a step that moves the code
 * bytes of its hot state.  The code is the admitted code for the whole
 * call, and no strategy writes it back, so a step that moved it would run
 * the next step from other code under one strategy and not another.  The
 * code is a const member, so this must not compile.
 */

#define	SMLM_INTERPRETER
#include "steps.h"

void	smlm_seed_move_code(smlm_hot_t *r, const uint8_t *other);

void
smlm_seed_move_code(smlm_hot_t *r, const uint8_t *other)
{
	r->code = other;
}
