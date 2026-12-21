/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The runtime's own square root of an f32 and of a real, for a core with no
 * FPU, which has no square root instruction and no C math library to call.
 * Each takes and returns the IEEE 754 binary pattern and computes in
 * integers alone, so it calls no floating-point helper, and rounds the exact
 * root once, to nearest: the same result as a correctly rounded hardware
 * square root.  A NaN result is some quiet NaN; the step that stores it
 * makes it the canonical one.
 *
 * The method is the restoring digit-by-digit square root: with the
 * significand m scaled so that the exponent is even, each step decides one
 * bit of the root q of m, keeping the remainder m - q*q, until q holds the
 * significand's bits and one rounding bit.  A nonzero remainder means the
 * root is inexact; it then rounds up exactly when the rounding bit is set,
 * since a square root is never exactly halfway between two neighbors (the
 * square of a value with one more significant bit than the format holds
 * has more bits than the format's significand).  The rounded significand
 * is added to the halved exponent, so a carry out of the significand
 * becomes the next exponent.
 */

#ifndef SMLM_SOFT_SQRT_H
#define SMLM_SOFT_SQRT_H

#include <stdint.h>

/*
 * The root of the significand m, which the caller scaled to below
 * 2^(bits + 1) with an even exponent: bits + 1 bits of it, the last the
 * rounding bit, rounded to nearest at that bit.
 *
 * The root q gains bit r each step where it fits.  Instead of shifting the
 * root right, the loop shifts the remainder m left, so every quantity is in
 * units of the current bit: before each step m is twice the remainder of
 * the radicand over q squared, and s is twice q, the partial root.  Bit r
 * fits when (q + r)^2 does not exceed the radicand, which in those units is
 * s + r <= m; taking it subtracts s + r from m and adds 2r to s.  The first
 * doubling of m puts the radicand in those units before the first step.
 *
 * The callers add the halved exponent less one to the bias: the root's
 * leading bit, at the bit of the implicit one, adds the one back.
 */
static inline uint64_t
smlm_soft_sqrt_root(uint64_t m, unsigned bits)
{
	uint64_t q = 0, s = 0, t, r;

	m <<= 1;
	for (r = UINT64_C(1) << bits; r != 0; r >>= 1) {
		t = s + r;
		if (t <= m) {
			s = t + r;
			m -= t;
			q += r;
		}
		m <<= 1;
	}
	/* m is now the remainder, nonzero when the root is inexact. */
	if (m != 0)
		q += q & 1;
	return (q);
}

/* The square root of the f32 with pattern x. */
static inline uint32_t
smlm_soft_sqrt32(uint32_t x)
{
	const uint32_t sign = UINT32_C(1) << 31;
	uint32_t m;
	int32_t e;

	if ((x & ~sign) == 0)
		return (x);			/* the root of a zero is itself */
	if ((x & sign) != 0)
		return (UINT32_C(0x7fc00000));	/* a negative value or a NaN */
	if (x >= UINT32_C(0x7f800000))
		return (x == UINT32_C(0x7f800000) ? x : UINT32_C(0x7fc00000));
	e = (int32_t)(x >> 23);
	m = x & UINT32_C(0x007fffff);
	if (e == 0) {
		/* A subnormal: shift its leading bit up to the implicit one. */
		e = 1;
		while ((m & UINT32_C(0x00800000)) == 0) {
			m <<= 1;
			e--;
		}
	} else {
		m |= UINT32_C(0x00800000);
	}
	e -= 127;
	if ((e & 1) != 0) {
		m <<= 1;
		e--;
	}
	m = (uint32_t)smlm_soft_sqrt_root(m, 24);
	return ((m >> 1) + ((uint32_t)(e / 2 + 126) << 23));
}

/* The square root of the real with pattern x. */
static inline uint64_t
smlm_soft_sqrt64(uint64_t x)
{
	const uint64_t sign = UINT64_C(1) << 63;
	const uint64_t implicit = UINT64_C(1) << 52;
	uint64_t m;
	int32_t e;

	if ((x & ~sign) == 0)
		return (x);
	if ((x & sign) != 0)
		return (UINT64_C(0x7ff8000000000000));
	if (x >= UINT64_C(0x7ff0000000000000))
		return (x == UINT64_C(0x7ff0000000000000) ? x :
		    UINT64_C(0x7ff8000000000000));
	e = (int32_t)(x >> 52);
	m = x & (implicit - 1);
	if (e == 0) {
		e = 1;
		while ((m & implicit) == 0) {
			m <<= 1;
			e--;
		}
	} else {
		m |= implicit;
	}
	e -= 1023;
	if ((e & 1) != 0) {
		m <<= 1;
		e--;
	}
	m = smlm_soft_sqrt_root(m, 53);
	return ((m >> 1) + ((uint64_t)(e / 2 + 1022) << 52));
}

#endif
