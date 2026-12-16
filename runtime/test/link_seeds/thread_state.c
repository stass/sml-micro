/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for link_check.rb: a thread-local object, which ELF marks
 * with no object kind.  It breaks the static_state rule and no other.
 */

#include <stdint.h>

uint32_t	smlm_seed_tick(void);

static _Thread_local uint32_t	ticks;

uint32_t
smlm_seed_tick(void)
{
	return (++ticks);
}
