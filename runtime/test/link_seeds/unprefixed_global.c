/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for link_check.rb: a global function outside the smlm_
 * prefix.  It breaks the unprefixed_global rule and no other.
 */

#include <stdint.h>

uint32_t	seed_twice(uint32_t x);

uint32_t
seed_twice(uint32_t x)
{
	return (x * 2);
}
