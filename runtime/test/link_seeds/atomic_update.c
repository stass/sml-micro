/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for link_check.rb on a build whose port supplies the shared
 * words' access functions: an atomic update in place, which such a core
 * does in a fourth function, __atomic_fetch_add_4, that no port supplies.
 * It breaks the unlisted_import rule and no other.
 */

#include <stdatomic.h>
#include <stdint.h>

uint32_t	smlm_seed_count(_Atomic uint32_t *w);

uint32_t
smlm_seed_count(_Atomic uint32_t *w)
{
	return (atomic_fetch_add_explicit(w, 1, memory_order_relaxed));
}
