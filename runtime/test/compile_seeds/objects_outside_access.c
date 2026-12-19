/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: code outside the object
 * memory and the interpreter that includes the object memory's own
 * header, object_access.h, where smlm_objects_t is complete, and moves
 * the heap's frontier past the allocation interface.
 */

#include "object_access.h"

void	smlm_seed_publish(smlm_objects_t *objects, uint32_t words);

void
smlm_seed_publish(smlm_objects_t *objects, uint32_t words)
{
	objects->heap_frontier += words;
}
