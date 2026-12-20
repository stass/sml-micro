/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: code outside admission and
 * the object memory that includes the shape table's own header,
 * shape_table.h, and builds a shape table view from bytes admission never
 * checked, whose count the decoder then trusts to bound them.
 */

#include "shape_table.h"

bool	smlm_seed_forge(const uint8_t *bytes, uint32_t count,
	    smlm_shape_t *shape);

bool
smlm_seed_forge(const uint8_t *bytes, uint32_t count, smlm_shape_t *shape)
{
	return (smlm_shapes_find((smlm_shapes_t){ .section = bytes,
	    .count = count }, smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPES),
	    shape));
}
