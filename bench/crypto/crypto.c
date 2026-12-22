/*
 * RSA encryption and decryption, ported from Octane's crypto.js, which adapts
 * Tom Wu's library of big integers, with the random numbers of its base.js.
 *
 * Copyright (c) 2003-2005  Tom Wu
 * All Rights Reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining
 * a copy of this software and associated documentation files (the
 * "Software"), to deal in the Software without restriction, including
 * without limitation the rights to use, copy, modify, merge, publish,
 * distribute, sublicense, and/or sell copies of the Software, and to
 * permit persons to whom the Software is furnished to do so, subject to
 * the following conditions:
 *
 * The above copyright notice and this permission notice shall be
 * included in all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS-IS" AND WITHOUT WARRANTY OF ANY KIND,
 * EXPRESS, IMPLIED OR OTHERWISE, INCLUDING WITHOUT LIMITATION, ANY
 * WARRANTY OF MERCHANTABILITY OR FITNESS FOR A PARTICULAR PURPOSE.
 *
 * IN NO EVENT SHALL TOM WU BE LIABLE FOR ANY SPECIAL, INCIDENTAL,
 * INDIRECT OR CONSEQUENTIAL DAMAGES OF ANY KIND, OR ANY DAMAGES WHATSOEVER
 * RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER OR NOT ADVISED OF
 * THE POSSIBILITY OF DAMAGE, AND ON ANY THEORY OF LIABILITY, ARISING OUT
 * OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
 *
 * In addition, the following condition applies:
 *
 * All redistributions must retain an intact copy of this copyright notice
 * and disclaimer.
 *
 * The notice of the random numbers, from base.js:
 *
 * Copyright 2013 the V8 project authors. All rights reserved.
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 *     * Redistributions of source code must retain the above copyright
 *       notice, this list of conditions and the following disclaimer.
 *     * Redistributions in binary form must reproduce the above
 *       copyright notice, this list of conditions and the following
 *       disclaimer in the documentation and/or other materials provided
 *       with the distribution.
 *     * Neither the name of Google Inc. nor the names of its
 *       contributors may be used to endorse or promote products derived
 *       from this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
 * A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
 * OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
 * SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
 * LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: crypto [ITERATIONS]. Encrypts and decrypts a text ITERATIONS times
 * (default 1), prints the check value 44448, or the first result that differs
 * from it, and exits 0 only when every run gave the check value, a checksum of
 * the encrypted text, and the text back.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* A fused multiply-add would round otherwise than the SMLMicro program. */
#pragma STDC FP_CONTRACT OFF

enum { CHECK = 44448 };

/*
 * A number is digits of 28 bits, the lowest first, so that the sums of
 * partial products below fit in a word.
 */
enum { DIGIT_BITS = 28 };

static const uint32_t digit_mask = 0xfffffff;

enum { KEY_BITS = 384, KEY_BYTES = KEY_BITS / 8 };

/*
 * The digits that every number has room for: a product of two numbers of the
 * key's size and what the reductions put on top.
 */
enum { CAPACITY = 2 * ((KEY_BITS + DIGIT_BITS - 1) / DIGIT_BITS) + 4 };

/* A natural number: its digits, of which the first used count. */
typedef struct {
	int used;
	uint32_t digits[CAPACITY];
} big_t;

/* The word whose low n bits are set. */
static uint32_t
mask(int n)
{
	return ((uint32_t)1 << n) - 1;
}

/* Drops the high digits that are 0. */
static void
clamp(big_t *x)
{
	while (x->used > 0 && x->digits[x->used - 1] == 0)
		x->used--;
}

static void
copy_to(const big_t *x, big_t *r)
{
	for (int i = 0; i < x->used; i++)
		r->digits[i] = x->digits[i];
	r->used = x->used;
}

/* r = the number whose digits of k bits, the highest first, are source's. */
static void
from_digits(int k, const uint8_t *source, int count, big_t *r)
{
	int shift = 0;

	*r = (big_t){ 0 };
	for (int i = count - 1; i >= 0; i--) {
		uint32_t x = source[i];

		if (shift == 0) {
			r->digits[r->used++] = x;
		} else {
			r->digits[r->used - 1] |= x << shift & digit_mask;
			if (shift + k > DIGIT_BITS)
				r->digits[r->used++] =
				    x >> (DIGIT_BITS - shift);
		}
		shift += k;
		if (shift >= DIGIT_BITS)
			shift -= DIGIT_BITS;
	}
	clamp(r);
}

/* The digit of k bits of a number that has i such digits below it. */
static uint8_t
digit_of(int k, const big_t *x, int i)
{
	int place = i * k / DIGIT_BITS, shift = i * k % DIGIT_BITS;
	uint32_t d = x->digits[place] >> shift;

	if (shift + k > DIGIT_BITS && place + 1 < x->used)
		d |= x->digits[place + 1] << (DIGIT_BITS - shift);
	return (uint8_t)(d & mask(k));
}

/*
 * Writes the digits of k bits of a number, the highest first and not zero;
 * the answer is their count.
 */
static int
to_digits(int k, const big_t *x, uint8_t *digits)
{
	int count = (x->used * DIGIT_BITS + k - 1) / k;

	while (count > 0 && digit_of(k, x, count - 1) == 0)
		count--;
	for (int i = 0; i < count; i++)
		digits[i] = digit_of(k, x, count - 1 - i);
	return count;
}

/* The sign of x - y. */
static int
compare(const big_t *x, const big_t *y)
{
	if (x->used != y->used)
		return x->used - y->used;
	for (int i = x->used - 1; i >= 0; i--) {
		if (x->digits[i] != y->digits[i])
			return x->digits[i] > y->digits[i] ? 1 : -1;
	}
	return 0;
}

/* The number of bits of a word that is not 0. */
static int
word_bits(uint32_t x)
{
	int count = 1;

	for (int half = 16; half > 0; half /= 2) {
		if (x >> half != 0) {
			x >>= half;
			count += half;
		}
	}
	return count;
}

static int
bit_length(const big_t *x)
{
	if (x->used == 0)
		return 0;
	return DIGIT_BITS * (x->used - 1) + word_bits(x->digits[x->used - 1]);
}

/* r = x with n zero digits put below it, and without its n lowest. */
static void
shift_digits_left_to(const big_t *x, int n, big_t *r)
{
	for (int i = x->used - 1; i >= 0; i--)
		r->digits[i + n] = x->digits[i];
	for (int i = 0; i < n; i++)
		r->digits[i] = 0;
	r->used = x->used + n;
}

static void
shift_digits_right_to(const big_t *x, int n, big_t *r)
{
	for (int i = n; i < x->used; i++)
		r->digits[i - n] = x->digits[i];
	r->used = x->used > n ? x->used - n : 0;
}

/* r = x * 2^n and r = x / 2^n for n below the bits of a digit. */
static void
shift_left_to(const big_t *x, int n, big_t *r)
{
	int rest = DIGIT_BITS - n;
	uint32_t carry = 0;

	for (int i = x->used - 1; i >= 0; i--) {
		uint32_t d = x->digits[i];

		r->digits[i + 1] = d >> rest | carry;
		carry = (d & mask(rest)) << n;
	}
	r->digits[0] = carry;
	r->used = x->used + 1;
	clamp(r);
}

static void
shift_right_to(const big_t *x, int n, big_t *r)
{
	int rest = DIGIT_BITS - n;

	for (int i = 0; i < x->used; i++) {
		uint32_t d = x->digits[i];

		if (i > 0)
			r->digits[i - 1] |= (d & mask(n)) << rest;
		r->digits[i] = d >> n;
	}
	r->used = x->used;
	clamp(r);
}

/*
 * Writes the low bits of sum as digit i of r and gives the carry, a signed
 * number in a word.
 */
static uint32_t
put_digit(big_t *r, int i, uint32_t sum)
{
	r->digits[i] = sum & digit_mask;
	return (uint32_t)((int32_t)sum >> DIGIT_BITS);
}

/* r = x - y, where x is not less than y. */
static void
sub_to(const big_t *x, const big_t *y, big_t *r)
{
	int used_x = x->used, used_y = y->used;
	uint32_t carry = 0;
	int i = 0;

	for (; i < used_x && i < used_y; i++)
		carry = put_digit(r, i, carry + x->digits[i] - y->digits[i]);
	for (; i < used_x; i++)
		carry = put_digit(r, i, carry + x->digits[i]);
	for (; i < used_y; i++)
		carry = put_digit(r, i, carry - y->digits[i]);
	r->used = i;
	clamp(r);
}

/* r = x + y */
static void
add_to(const big_t *x, const big_t *y, big_t *r)
{
	int longer = x->used > y->used ? x->used : y->used;
	uint32_t carry = 0;

	for (int i = 0; i < longer; i++) {
		carry = put_digit(r, i, carry +
		    (i < x->used ? x->digits[i] : 0) +
		    (i < y->used ? y->digits[i] : 0));
	}
	r->digits[longer] = carry;
	r->used = longer + 1;
	clamp(r);
}

/*
 * Adds the n digits of x, times factor, to the digits of w, and gives the
 * carry. Each product of two digits is put together from products of their
 * halves.
 */
static uint32_t
multiply_add(const uint32_t *x, uint32_t factor, uint32_t *w, uint32_t carry,
    int n)
{
	uint32_t low = factor & 0x3fff, high = factor >> 14;

	for (int i = 0; i < n; i++) {
		uint32_t l = x[i] & 0x3fff, h = x[i] >> 14;
		uint32_t m = high * l + h * low;
		uint32_t sum = low * l + ((m & 0x3fff) << 14) + w[i] + carry;

		w[i] = sum & digit_mask;
		carry = (sum >> 28) + (m >> 14) + high * h;
	}
	return carry;
}

/* r = x * y, where r is another number than both. */
static void
multiply_to(const big_t *x, const big_t *y, big_t *r)
{
	int n = x->used;

	r->used = n + y->used;
	for (int i = 0; i < n; i++)
		r->digits[i] = 0;
	for (int i = 0; i < y->used; i++) {
		r->digits[i + n] = multiply_add(x->digits, y->digits[i],
		    &r->digits[i], 0, n);
	}
	clamp(r);
}

/*
 * r = x * x, where r is another number than x: each product of two different
 * digits is taken once and doubled.
 */
static void
square_to(const big_t *x, big_t *r)
{
	const uint32_t *dx = x->digits;
	uint32_t *digits = r->digits;
	int n = x->used;

	r->used = 2 * n;
	for (int i = 0; i < 2 * n; i++)
		digits[i] = 0;
	for (int i = 0; i < n - 1; i++) {
		uint32_t carry = multiply_add(&dx[i], dx[i], &digits[2 * i],
		    0, 1);

		digits[i + n] += multiply_add(&dx[i + 1], 2 * dx[i],
		    &digits[2 * i + 1], carry, n - i - 1);
		if (digits[i + n] > digit_mask) {
			digits[i + n] -= digit_mask + 1;
			digits[i + n + 1] = 1;
		}
	}
	if (n > 0) {
		digits[2 * n - 1] += multiply_add(&dx[n - 1], dx[n - 1],
		    &digits[2 * n - 2], 0, 1);
	}
	clamp(r);
}

/*
 * r = x mod m, where m is not 0; r may be x. Long division, on numbers
 * shifted so that the highest bit of m's highest digit is set: each digit of
 * the quotient is estimated in floating point from the two highest digits of
 * each number, and corrected.
 */
static void
remainder_to(const big_t *x, const big_t *m, big_t *r)
{
	int n = m->used, shift, count;
	big_t y = { 0 }, t = { 0 }, one = { .used = 1, .digits = { 1 } };
	uint32_t y0, y1;
	double top, d1, d2;

	if (x->used < n) {
		copy_to(x, r);
		return;
	}
	shift = DIGIT_BITS - word_bits(m->digits[n - 1]);
	if (shift > 0) {
		shift_left_to(m, shift, &y);
		shift_left_to(x, shift, r);
	} else {
		copy_to(m, &y);
		copy_to(x, r);
	}
	y0 = y.digits[n - 1];
	y1 = n > 1 ? y.digits[n - 2] >> 4 : 0;
	/* The two highest digits of y up to 52 bits, 2^52 / y and 2^24 / y. */
	top = y0 * 16777216.0 + y1;
	d1 = 4503599627370496.0 / top;
	d2 = 16777216.0 / top;
	count = r->used;
	shift_digits_left_to(&y, count - n, &t);
	if (compare(r, &t) >= 0) {
		r->digits[r->used++] = 1;
		sub_to(r, &t, r);
	}
	/*
	 * From here on y is 2^(28 n) - y, so that adding its multiples takes
	 * those of y off and leaves the quotient's digit above.
	 */
	shift_digits_left_to(&one, n, &t);
	sub_to(&t, &y, &y);
	while (y.used < n)
		y.digits[y.used++] = 0;
	for (int j = count - n - 1; j >= 0; j--) {
		int i = n + j;
		uint32_t quotient = digit_mask;

		if (r->digits[i] != y0) {
			quotient = (uint32_t)(r->digits[i] * d1 +
			    (r->digits[i - 1] + 16.0) * d2);
		}
		r->digits[i] += multiply_add(y.digits, quotient,
		    &r->digits[j], 0, n);
		if (r->digits[i] < quotient) {
			shift_digits_left_to(&y, j, &t);
			for (; r->digits[i] < quotient; quotient--)
				sub_to(r, &t, r);
		}
	}
	r->used = n;
	clamp(r);
	if (shift > 0)
		shift_right_to(r, shift, r);
}

/*
 * Montgomery's multiplication modulo an odd m: a number x stands for
 * x / 2^(28 n) mod m, where n is the number of m's digits. low and high, of
 * 15 and 13 bits, are -1 / m modulo 2^28.
 */
typedef struct {
	const big_t *m;
	uint32_t low, high;
} montgomery_t;

static montgomery_t
new_montgomery(const big_t *m)
{
	uint32_t x = m->digits[0];
	/* y is 1 / x modulo 2^2, and each step doubles the number of bits. */
	uint32_t y = x & 3, inverse;

	for (int i = 0; i < 4; i++)
		y *= 2 - x * y;
	inverse = -y & digit_mask;
	return (montgomery_t){ m, inverse & 0x7fff, inverse >> 15 };
}

static void
convert(const montgomery_t *z, const big_t *x, big_t *r)
{
	shift_digits_left_to(x, z->m->used, r);
	remainder_to(r, z->m, r);
}

static void
reduce(const montgomery_t *z, big_t *x)
{
	int n = z->m->used;

	while (x->used < 2 * n + 1)
		x->digits[x->used++] = 0;
	for (int i = 0; i < n; i++) {
		/* The digit times -1 / m, modulo 2^28. */
		uint32_t d = x->digits[i], l = d & 0x7fff;
		uint32_t h = (l * z->high + (d >> 15) * z->low) & 0x1fff;
		uint32_t factor = (l * z->low + (h << 15)) & digit_mask;
		int j = i + n;

		x->digits[j] += multiply_add(z->m->digits, factor,
		    &x->digits[i], 0, n);
		for (; x->digits[j] > digit_mask; j++) {
			x->digits[j] -= digit_mask + 1;
			x->digits[j + 1]++;
		}
	}
	clamp(x);
	shift_digits_right_to(x, n, x);
	if (compare(x, z->m) >= 0)
		sub_to(x, z->m, x);
}

static void
revert(const montgomery_t *z, const big_t *x, big_t *r)
{
	copy_to(x, r);
	reduce(z, r);
}

static void
mul_mod_to(const montgomery_t *z, const big_t *x, const big_t *y, big_t *r)
{
	multiply_to(x, y, r);
	reduce(z, r);
}

static void
square_mod_to(const montgomery_t *z, const big_t *x, big_t *r)
{
	square_to(x, r);
	reduce(z, r);
}

static void
swap_numbers(big_t **a, big_t **b)
{
	big_t *t = *a;

	*a = *b;
	*b = t;
}

/* result = x^e mod m for a word e that is not 0, bit by bit. */
static void
power_word(const big_t *x, uint32_t e, const big_t *m, big_t *result)
{
	montgomery_t z = new_montgomery(m);
	big_t g = { 0 }, a = { 0 }, b = { 0 };
	big_t *r = &a, *other = &b;

	convert(&z, x, &g);
	copy_to(&g, r);
	for (int i = word_bits(e) - 2; i >= 0; i--) {
		square_mod_to(&z, r, other);
		if ((e & (uint32_t)1 << i) != 0)
			mul_mod_to(&z, other, &g, r);
		else
			swap_numbers(&r, &other);
	}
	revert(&z, r, result);
}

enum { MAX_WINDOW = 6 };

/* The k bits of e from bit i of digit j down. */
static uint32_t
window(const big_t *e, int i, int j, int k)
{
	uint32_t w;

	if (i >= k - 1)
		return e->digits[j] >> (i - k + 1) & mask(k);
	w = (e->digits[j] & mask(i + 1)) << (k - 1 - i);
	if (j > 0)
		w |= e->digits[j - 1] >> (DIGIT_BITS + i - k + 1);
	return w;
}

/*
 * result = x^e mod m for a large e, by windows of up to k bits that start and
 * end with a 1.
 */
static void
power(const big_t *x, const big_t *e, const big_t *m, big_t *result)
{
	montgomery_t z = new_montgomery(m);
	int bits = bit_length(e);
	int k = bits < 18 ? 1 : bits < 48 ? 3 : bits < 144 ? 4 :
	    bits < 768 ? 5 : MAX_WINDOW;
	/* The odd powers of x. */
	big_t powers[1 << MAX_WINDOW];
	big_t a = { 0 }, b = { 0 };
	big_t *r = &a, *other = &b;
	bool started = false;
	int j = e->used - 1, i = word_bits(e->digits[j]) - 1;

	powers[1] = (big_t){ 0 };
	convert(&z, x, &powers[1]);
	if (k > 1) {
		big_t square = { 0 };

		square_mod_to(&z, &powers[1], &square);
		for (int n = 3; n < 1 << k; n += 2) {
			powers[n] = (big_t){ 0 };
			mul_mod_to(&z, &square, &powers[n - 2], &powers[n]);
		}
	}
	while (j >= 0) {
		uint32_t w = window(e, i, j, k);
		int n = k;

		for (; (w & 1) == 0; w >>= 1)
			n--;
		i -= n;
		if (i < 0) {
			i += DIGIT_BITS;
			j--;
		}
		if (started) {
			for (; n > 0; n--) {
				square_mod_to(&z, r, other);
				swap_numbers(&r, &other);
			}
			mul_mod_to(&z, r, &powers[w], other);
			swap_numbers(&r, &other);
		} else {
			copy_to(&powers[w], r);
			started = true;
		}
		while (j >= 0 && (e->digits[j] & (uint32_t)1 << i) == 0) {
			square_mod_to(&z, r, other);
			swap_numbers(&r, &other);
			if (--i < 0) {
				i = DIGIT_BITS - 1;
				j--;
			}
		}
	}
	revert(&z, r, result);
}

/* Arcfour, a generator of random bytes. */
typedef struct {
	uint8_t state[256];
	uint8_t i, j;
} arcfour_t;

/* Exchanges two bytes and gives the low byte of their sum. */
static uint8_t
swap_bytes(uint8_t *a, uint8_t *b)
{
	uint8_t t = *a;

	*a = *b;
	*b = t;
	return (uint8_t)(*a + *b);
}

static arcfour_t
new_arcfour(const uint8_t key[256])
{
	arcfour_t g = { 0 };
	uint8_t j = 0;

	for (int i = 0; i < 256; i++)
		g.state[i] = (uint8_t)i;
	for (int i = 0; i < 256; i++) {
		j = (uint8_t)(j + g.state[i] + key[i]);
		swap_bytes(&g.state[i], &g.state[j]);
	}
	return g;
}

static uint8_t
random_byte(arcfour_t *g)
{
	g->i++;
	g->j = (uint8_t)(g->j + g->state[g->i]);
	return g->state[swap_bytes(&g->state[g->i], &g->state[g->j])];
}

/*
 * The suite's random numbers, of 28 bits: Robert Jenkins' 32 bit integer hash
 * function of the number before.
 */
static uint32_t
next_random(uint32_t *seed)
{
	uint32_t x = *seed;

	x = (x + 0x7ed55d16) + (x << 12);
	x = (x ^ 0xc761c23c) ^ (x >> 19);
	x = (x + 0x165667b1) + (x << 5);
	x = (x + 0xd3a2646c) ^ (x << 9);
	x = (x + 0xfd7046c5) + (x << 3);
	x = (x ^ 0xb55a4f09) ^ (x >> 16);
	*seed = x;
	return x & 0xfffffff;
}

/*
 * The generator, its key made of random bytes, into which the original mixes
 * the time, a constant in the benchmark, twice.
 */
static arcfour_t
new_generator(void)
{
	static const uint32_t time = 1940525231;
	uint32_t seed = 49734321;
	uint8_t pool[256];

	for (int i = 0; i < 256; i += 2) {
		uint32_t x = next_random(&seed) >> 12;

		pool[i] = (uint8_t)(x >> 8);
		pool[i + 1] = (uint8_t)x;
	}
	for (int i = 0; i < 8; i++)
		pool[i] ^= (uint8_t)(time >> 8 * (i % 4));
	return new_arcfour(pool);
}

/*
 * The key, as words of 32 bits, the highest first: the modulus n, its factors
 * p and q, the private exponents modulo p - 1 and q - 1, and 1 / q modulo p.
 * The public exponent is 65537.
 */
static const uint32_t n_words[] = {
	0xb8ce5762, 0x9dace67f, 0x39e5a255, 0x00033eed, 0x86d3aa13, 0x4d444911,
	0x8cfa5149, 0xe94600e6, 0x3f2291a4, 0x1a10f557, 0xbf1d1778, 0x61d1d607,
};
static const uint32_t p_words[] = {
	0xf03b0bef, 0xea02b4c8, 0xf55f4371, 0x5e1b4ef0, 0xea8d9d6d, 0xd03648b3,
};
static const uint32_t q_words[] = {
	0xc4efe980, 0xfdc5dcfd, 0xb7505654, 0xae02b348, 0x55022e8b, 0xabe55f5d,
};
static const uint32_t dp_words[] = {
	0x17cfc27f, 0x2552df58, 0x8bf9c555, 0x975e5d94, 0xc3ab05cf, 0xbcb3a4c1,
};
static const uint32_t dq_words[] = {
	0x712defe4, 0x51f404ad, 0x4b4cc050, 0xaa30a318, 0x4ec2923d, 0x72ecbf81,
};
static const uint32_t coefficient_words[] = {
	0x2dd7a2da, 0x937e2222, 0x04a7a642, 0x639a9204, 0x66cede7f, 0xd207478d,
};

static const uint32_t public_exponent = 0x10001;

/* An RSA key, as numbers. */
typedef struct {
	big_t n, p, q, dp, dq, coefficient;
} rsa_key_t;

static void
from_words(const uint32_t *words, int count, big_t *r)
{
	uint8_t digits[KEY_BITS / 4];

	for (int i = 0; i < 8 * count; i++)
		digits[i] = words[i / 8] >> (28 - 4 * (i % 8)) & 0xf;
	from_digits(4, digits, 8 * count, r);
}

#define FROM_WORDS(words, r) \
	from_words(words, sizeof(words) / sizeof((words)[0]), r)

static void
read_key(rsa_key_t *key)
{
	FROM_WORDS(n_words, &key->n);
	FROM_WORDS(p_words, &key->p);
	FROM_WORDS(q_words, &key->q);
	FROM_WORDS(dp_words, &key->dp);
	FROM_WORDS(dq_words, &key->dq);
	FROM_WORDS(coefficient_words, &key->coefficient);
}

static const char text[] =
    "The quick brown fox jumped over it.";

enum { TEXT_LENGTH = sizeof(text) - 1 };

_Static_assert(TEXT_LENGTH + 11 <= KEY_BYTES, "the text fits the key");

/*
 * r = the text as a number of the key's size in bytes, padded in front with
 * random bytes that are not 0 (PKCS 1, type 2).
 */
static void
pad(big_t *r)
{
	arcfour_t generator = new_generator();
	uint8_t bytes[KEY_BYTES] = { 0, 2 };

	memcpy(&bytes[KEY_BYTES - TEXT_LENGTH], text, TEXT_LENGTH);
	for (int i = KEY_BYTES - TEXT_LENGTH - 2; i >= 2; i--) {
		while (bytes[i] == 0)
			bytes[i] = random_byte(&generator);
	}
	from_digits(8, bytes, KEY_BYTES, r);
}

/* The bytes of the longest number. */
enum { MAX_BYTES = (CAPACITY * DIGIT_BITS + 7) / 8 };

/* Whether x is the text with such a padding. */
static bool
is_padded(const big_t *x)
{
	uint8_t bytes[MAX_BYTES];
	int length = to_digits(8, x, bytes), start = 1;

	if (length != KEY_BYTES - 1 || bytes[0] != 2)
		return false;
	while (start < length && bytes[start] != 0)
		start++;
	start++;
	return length - start == TEXT_LENGTH &&
	    memcmp(&bytes[start], text, TEXT_LENGTH) == 0;
}

/*
 * Encrypts the text into hexadecimal digits, one a byte; the answer is their
 * count.
 */
static int
encrypt(uint8_t encrypted[2 * MAX_BYTES])
{
	rsa_key_t key;
	big_t padded, r = { 0 };

	read_key(&key);
	pad(&padded);
	power_word(&padded, public_exponent, &key.n, &r);
	return to_digits(4, &r, encrypted);
}

/*
 * Decrypts by the two factors of the key and puts the results together (the
 * Chinese remainder theorem). The answer is whether that gives the text.
 */
static bool
decrypt(const uint8_t *encrypted, int count)
{
	rsa_key_t key;
	big_t x, reduced = { 0 }, xp = { 0 }, xq = { 0 };
	big_t product = { 0 }, h = { 0 };

	read_key(&key);
	from_digits(4, encrypted, count, &x);
	remainder_to(&x, &key.p, &reduced);
	power(&reduced, &key.dp, &key.p, &xp);
	remainder_to(&x, &key.q, &reduced);
	power(&reduced, &key.dq, &key.q, &xq);
	while (compare(&xp, &xq) < 0)
		add_to(&xp, &key.p, &xp);
	sub_to(&xp, &xq, &xp);
	multiply_to(&xp, &key.coefficient, &product);
	remainder_to(&product, &key.p, &h);
	multiply_to(&h, &key.q, &product);
	add_to(&product, &xq, &x);
	return is_padded(&x);
}

/*
 * A checksum of the encrypted text, or -1 when it does not decrypt to the
 * text.
 */
static int
benchmark(void)
{
	uint8_t encrypted[2 * MAX_BYTES];
	int count = encrypt(encrypted), sum = 0;

	if (!decrypt(encrypted, count))
		return -1;
	for (int i = 0; i < count; i++)
		sum = (sum * 31 + encrypted[i]) % 65521;
	return sum;
}

/*
 * The iteration count: the one argument, a decimal from 1 to INT_MAX, or
 * 1 without one; 0 for anything else, which main refuses.
 */
static int
count_argument(int argc, char *argv[])
{
	char *end;
	long n;

	if (argc == 1)
		return 1;
	if (argc != 2)
		return 0;
	errno = 0;
	n = strtol(argv[1], &end, 10);
	if (errno != 0 || end == argv[1] || *end != '\0' || n < 1 ||
	    n > INT_MAX)
		return 0;
	return (int)n;
}

int
main(int argc, char *argv[])
{
	int iterations = count_argument(argc, argv);
	int result = CHECK;

	if (iterations == 0) {
		fprintf(stderr, "usage: crypto [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
