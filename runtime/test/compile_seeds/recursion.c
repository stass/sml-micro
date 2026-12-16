/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for the runtime's recursion check: a function that calls
 * itself, so its stack grows with its argument and has no static bound.
 * clang-tidy's misc-no-recursion must refuse it.
 */

#include <stdint.h>

uint32_t	smlm_seed_sum(uint32_t n);

uint32_t
smlm_seed_sum(uint32_t n)
{
	if (n == 0)
		return (0);
	return (n + smlm_seed_sum(n - 1));
}
