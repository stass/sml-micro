/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The link check's seed: a floating-point helper of the firmware's own in the
 * place of the qualified library's, which stays out of the link.  No board
 * runs it.
 */

#include <stdint.h>

float	__aeabi_i2f(int32_t x);

float
__aeabi_i2f(int32_t x)
{
	return (x == 0 ? 0.0f : 1.0f);
}
