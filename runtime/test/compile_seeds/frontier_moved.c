/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a frontier moved outside
 * the allocation interface, past words no creation wrote.  The object
 * memory has no complete type outside object.c, so this must not compile
 * (design section 6, "One way to create an object").
 */

#include "object.h"

void	smlm_seed_publish(smlm_objects_t *objects, uint32_t words);

void
smlm_seed_publish(smlm_objects_t *objects, uint32_t words)
{
	objects->heap.frontier += words;
}
