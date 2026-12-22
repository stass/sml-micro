/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * md5: the MD5 message digest, written from the description in RFC 1321.
 *
 * Usage: md5 [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 1125158077, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration
 * digests a message of 1,000 bytes and gives the first word of the digest,
 * read as a signed number.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 1125158077 };

/* The additive constants, k[i] = floor(2^32 * abs(sin(i + 1))). */
static const uint32_t k[64] = {
	0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
	0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
	0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
	0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
	0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
	0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
	0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
	0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
	0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
	0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
	0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
	0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
	0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
	0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
	0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
	0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
};

/* How far a step rotates, by its round and its place among four. */
static const int rotations[4][4] = {
	{ 7, 12, 17, 22 },
	{ 5, 9, 14, 20 },
	{ 4, 11, 16, 23 },
	{ 6, 10, 15, 21 }
};

static uint32_t
rotate_left(uint32_t x, int n)
{
	return x << n | x >> (32 - n);
}

typedef struct digest {
	uint32_t a, b, c, d;
} digest_t;

/* Takes a block of 16 words into the digest. */
static void
block(const uint32_t words[16], digest_t *digest)
{
	uint32_t a = digest->a, b = digest->b;
	uint32_t c = digest->c, d = digest->d;

	for (int i = 0; i < 64; i++) {
		int round = i / 16;
		uint32_t mixed, sum;
		int g;

		switch (round) {
		case 0:
			mixed = (b & c) | (~b & d);
			g = i;
			break;
		case 1:
			mixed = (b & d) | (c & ~d);
			g = (5 * i + 1) % 16;
			break;
		case 2:
			mixed = b ^ c ^ d;
			g = (3 * i + 5) % 16;
			break;
		default:
			mixed = c ^ (b | ~d);
			g = 7 * i % 16;
			break;
		}
		sum = a + mixed + k[i] + words[g];
		a = d;
		d = c;
		c = b;
		b += rotate_left(sum, rotations[round][i % 4]);
	}
	digest->a += a;
	digest->b += b;
	digest->c += c;
	digest->d += d;
}

/*
 * The digest of length bytes: the message, then a bit 1, zeros up to 8
 * bytes before a block's end, and the message's length in bits.
 */
static digest_t
md5(const uint8_t *bytes, int length)
{
	digest_t digest = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476 };
	int blocks = (length + 8) / 64 + 1;

	for (int n = 0; n < blocks; n++) {
		uint32_t words[16] = { 0 };

		for (int i = 0; i < 64; i++) {
			int at = 64 * n + i;
			uint32_t byte = at < length ? bytes[at] :
			    at == length ? 0x80 : 0;

			words[i / 4] |= byte << i % 4 * 8;
		}
		/* The high word stays 0: messages are below 2^28 bytes. */
		if (n == blocks - 1)
			words[14] = (uint32_t)length * 8;
		block(words, &digest);
	}
	return digest;
}

/* The message's length, read anew by every iteration. */
static volatile int message_length = 1000;

static int
benchmark(void)
{
	uint8_t message[1000];
	int length = message_length;

	for (int i = 0; i < length; i++)
		message[i] = (uint8_t)(i * 7 + i / 256);
	return (int)md5(message, length).a;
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
		fprintf(stderr, "usage: md5 [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
