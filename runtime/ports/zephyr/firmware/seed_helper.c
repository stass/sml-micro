/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Seed: a library's multiplication that gives zero for a subnormal result. */

#include <stdint.h>

uint64_t	__real___aeabi_dmul(uint64_t a, uint64_t b);
uint64_t	__wrap___aeabi_dmul(uint64_t a, uint64_t b);

uint64_t
__wrap___aeabi_dmul(uint64_t a, uint64_t b)
{
	uint64_t product = __real___aeabi_dmul(a, b);

	return ((product >> 52 & 0x7ff) == 0 ? product & UINT64_C(1) << 63 :
	    product);
}
