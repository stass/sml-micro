/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a step that moves the code
 * that a PC counts from.  The code is the admitted code for the whole call, and
 * no strategy writes it back, so a step that moved it would leave a PC of other
 * code in the process.  The code is a constant of the call, so this must not
 * compile.
 */

#define	SMLM_INTERPRETER
#include "steps.h"

void	smlm_seed_move_code(smlm_hot_t *r, const uint8_t *other);

void
smlm_seed_move_code(smlm_hot_t *r, const uint8_t *other)
{
	r->call->code = other;
}
