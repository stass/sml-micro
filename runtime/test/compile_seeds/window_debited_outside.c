/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a step that takes fuel by
 * itself, beside the window's one operation that pays.  The window is a
 * type of its own, which no arithmetic applies to, so this must not
 * compile.
 */

#define	SMLM_INTERPRETER
#include "steps.h"

void	smlm_seed_debit(smlm_hot_t *r);

void
smlm_seed_debit(smlm_hot_t *r)
{
	r->window -= 1;
}
