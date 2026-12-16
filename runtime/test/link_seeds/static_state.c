/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for link_check.rb: a mutable static-storage object.  It
 * breaks the static_state rule and no other.
 */

#include <stdint.h>

uint32_t	smlm_seed_count(void);

static uint32_t	calls;

uint32_t
smlm_seed_count(void)
{
	return (++calls);
}
