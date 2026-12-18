/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a write to an object of
 * the constant section, through the report the resolver gave for it.  The
 * writing funnel of the object memory takes a writable_t, which only the
 * heap and the scratch give, so this must not compile.  The funnel is
 * file-local, so the seed includes the object memory's source whole.
 */

#include "object.c"

void	smlm_seed_write(smlm_objects_t *objects);

void
smlm_seed_write(smlm_objects_t *objects)
{
	smlm_access_t load = { .kind = SMLM_ACCESS_COLLECTOR };
	smlm_object_t constant;

	if (smlm_resolve(objects, UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT,
	    &load, &constant))
		put_word(constant, 0, 0);
}
