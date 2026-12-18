/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a store through a report
 * of an object kept from an earlier resolve, which a freeze may have made
 * stale.  A store takes the reference word and resolves it itself, so this
 * must not compile (design section 6, "One resolver").
 */

#include "object.h"

void	smlm_seed_store(smlm_objects_t *objects, const smlm_object_t *held);

void
smlm_seed_store(smlm_objects_t *objects, const smlm_object_t *held)
{
	(void)smlm_object_store(objects, held, held->shape, 0, 0);
}
