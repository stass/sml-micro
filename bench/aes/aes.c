/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * aes: the block cipher AES, written from FIPS 197, with one table of words
 * for each direction.
 *
 * Usage: aes [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 293358924, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration, for each
 * of the standard's three sample keys, of 128, 192 and 256 bits, expands the
 * key, encrypts the sample block 8 times over and decrypts it as often. It
 * gives the exclusive or of the first words of the three ciphertexts, read as a
 * signed number, or 0 when a block does not come back.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 293358924, LONGEST_KEY = 8, MOST_KEYS = 4 * (LONGEST_KEY + 7) };

/* The tables of a direction of the cipher. */
typedef struct tables {
	uint32_t table[256];	/* what a byte adds to a column in a round */
	uint32_t box[256];	/* a byte substituted */
} tables_t;

static tables_t forward, inverse;

/*
 * A byte is a polynomial over the field of two elements, in the low 8 bits of
 * a word; products are taken modulo x^8 + x^4 + x^3 + x + 1.
 */
static uint32_t
twice(uint32_t x)
{
	return x < 0x80 ? x << 1 : x << 1 ^ 0x11b;
}

static uint32_t
times(uint32_t x, uint32_t y)
{
	uint32_t product = 0;

	for (; y != 0; y >>= 1) {
		if (y & 1)
			product ^= x;
		x = twice(x);
	}
	return product;
}

/* x to the power 254: the inverse of x, and 0 for 0. */
static uint32_t
reciprocal(uint32_t x)
{
	uint32_t power = x, product = 1;

	for (int n = 0; n < 7; n++) {
		power = times(power, power);
		product = times(product, power);
	}
	return product;
}

/* The word of four bytes, the first in the high byte. */
static uint32_t
word(uint32_t w, uint32_t x, uint32_t y, uint32_t z)
{
	return w << 24 | x << 16 | y << 8 | z;
}

/*
 * A table's word is the byte substituted, times the first column of the
 * matrix that mixes columns. The matrix's other columns are the first one
 * rotated.
 */
static void
make_tables(void)
{
	for (uint32_t i = 0; i < 256; i++) {
		uint32_t x = reciprocal(i);
		uint32_t sum = x ^ x << 1 ^ x << 2 ^ x << 3 ^ x << 4;
		uint32_t s = ((sum ^ sum >> 8) & 0xff) ^ 0x63;

		forward.box[i] = s;
		forward.table[i] = word(twice(s), s, s, twice(s) ^ s);
		inverse.box[s] = i;
		inverse.table[s] = word(times(i, 14), times(i, 9),
		    times(i, 13), times(i, 11));
	}
}

static uint32_t
look(const uint32_t entries[256], uint32_t x, int shift)
{
	return entries[x >> shift & 0xff];
}

static uint32_t
rotate_right(uint32_t x, int n)
{
	return x >> n | x << (32 - n);
}

/* The column made of byte 0 of w, 1 of x, 2 of y and 3 of z. */
static uint32_t
mix(const uint32_t table[256], uint32_t w, uint32_t x, uint32_t y, uint32_t z)
{
	return look(table, w, 24) ^ rotate_right(look(table, x, 16), 8) ^
	    rotate_right(look(table, y, 8), 16) ^
	    rotate_right(look(table, z, 0), 24);
}

/* The same without mixing, for the last round. */
static uint32_t
gather(const uint32_t box[256], uint32_t w, uint32_t x, uint32_t y, uint32_t z)
{
	return word(look(box, w, 24), look(box, x, 16), look(box, y, 8),
	    look(box, z, 0));
}

static uint32_t
substitute_word(uint32_t x)
{
	return gather(forward.box, x, x, x, x);
}

/*
 * Takes a block through a direction of the cipher, by count words of key, 4
 * for each round and one more. Decryption takes the bytes of a column from
 * the columns before it where encryption takes them from the columns after
 * it, so it is the same computation on the columns in the order 0, 3, 2, 1.
 */
static void
crypt(const tables_t *tables, const uint32_t *keys, int count,
    uint32_t block[4])
{
	uint32_t a = block[0] ^ keys[0], b = block[1] ^ keys[1];
	uint32_t c = block[2] ^ keys[2], d = block[3] ^ keys[3];
	int i;

	for (i = 4; i < count - 4; i += 4) {
		uint32_t w = mix(tables->table, a, b, c, d) ^ keys[i];
		uint32_t x = mix(tables->table, b, c, d, a) ^ keys[i + 1];
		uint32_t y = mix(tables->table, c, d, a, b) ^ keys[i + 2];
		uint32_t z = mix(tables->table, d, a, b, c) ^ keys[i + 3];

		a = w;
		b = x;
		c = y;
		d = z;
	}
	block[0] = gather(tables->box, a, b, c, d) ^ keys[i];
	block[1] = gather(tables->box, b, c, d, a) ^ keys[i + 1];
	block[2] = gather(tables->box, c, d, a, b) ^ keys[i + 2];
	block[3] = gather(tables->box, d, a, b, c) ^ keys[i + 3];
}

/*
 * Writes the words of key for encryption, from a key of 4, 6 or 8 words, and
 * returns how many.
 */
static int
expand(const uint32_t *key, int size, uint32_t keys[MOST_KEYS])
{
	int count = 4 * (size + 7);
	uint32_t constant = 1;

	for (int i = 0; i < count; i++) {
		uint32_t x;

		if (i < size) {
			keys[i] = key[i];
			continue;
		}
		x = keys[i - 1];
		if (i % size == 0) {
			x = rotate_right(substitute_word(x), 24) ^
			    constant << 24;
			constant = twice(constant);
		} else if (size == 8 && i % 8 == 4) {
			x = substitute_word(x);
		}
		keys[i] = keys[i - size] ^ x;
	}
	return count;
}

/*
 * Writes the words of key for decryption: the rounds in reverse, the columns
 * of a round in the order 0, 3, 2, 1, and all but the first and the last
 * round unmixed.
 */
static void
invert(const uint32_t *keys, int count, uint32_t inverted[MOST_KEYS])
{
	for (int i = 0; i < count; i++) {
		uint32_t x = keys[count - 4 - i / 4 * 4 + (4 - i % 4) % 4];

		if (i >= 4 && i < count - 4) {
			x = substitute_word(x);
			x = mix(inverse.table, x, x, x, x);
		}
		inverted[i] = x;
	}
}

/*
 * The standard's sample block, and its samples' longest key; the shorter ones
 * are the start of it.
 */
static const uint32_t sample[4] = {
	0x00112233, 0x44556677, 0x8899aabb, 0xccddeeff
};
static const uint32_t longest_key[LONGEST_KEY] = {
	0x00010203, 0x04050607, 0x08090a0b, 0x0c0d0e0f,
	0x10111213, 0x14151617, 0x18191a1b, 0x1c1d1e1f
};

/*
 * Gives the first word of the sample encrypted 8 times over with the key's
 * first size words, or returns false when decryption does not give the sample
 * again.
 */
static bool
first_word(int size, uint32_t *first)
{
	uint32_t keys[MOST_KEYS], inverted[MOST_KEYS], block[4], back[4];
	int count = expand(longest_key, size, keys);

	memcpy(block, sample, sizeof(block));
	for (int n = 0; n < 8; n++)
		crypt(&forward, keys, count, block);
	*first = block[0];
	invert(keys, count, inverted);
	for (int i = 0; i < 4; i++)
		back[i] = block[(4 - i) % 4];
	for (int n = 0; n < 8; n++)
		crypt(&inverse, inverted, count, back);
	for (int i = 0; i < 4; i++)
		if (back[i] != sample[(4 - i) % 4])
			return false;
	return true;
}

/* The shortest key's length in words, read anew by every iteration. */
static volatile int shortest_key = 4;

static int
benchmark(void)
{
	uint32_t sum = 0;

	for (int size = shortest_key; size <= LONGEST_KEY; size += 2) {
		uint32_t first;

		if (!first_word(size, &first))
			return 0;
		sum ^= first;
	}
	return (int)sum;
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
		fprintf(stderr, "usage: aes [ITERATIONS]\n");
		return 2;
	}
	make_tables();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
