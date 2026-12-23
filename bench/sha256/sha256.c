/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * sha256: the SHA-256 message digest, written from FIPS 180-4.
 *
 * Usage: sha256 [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value -1882045605, or the first result that differs
 * from it, and exits 0 only when every run gave the check value. One
 * iteration digests two sample messages, "abc" and one of 56
 * bytes, and a message of 1,000 bytes, and gives the exclusive or of the
 * first words of the digests, read as a signed number.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = -1882045605 };

/*
 * The first 32 bits of the fractional parts of the cube roots of the first
 * 64 primes.
 */
static const uint32_t k[64] = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
	0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
	0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
	0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
	0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
	0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
	0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
	0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
	0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
};

static uint32_t
rotate_right(uint32_t x, int n)
{
	return x >> n | x << (32 - n);
}

typedef struct digest {
	uint32_t a, b, c, d, e, f, g, h;
} digest_t;

/* Extends a block's 16 words, the first of the schedule, to its 64. */
static void
extend(uint32_t schedule[64])
{
	for (int t = 16; t < 64; t++) {
		uint32_t x = schedule[t - 15], y = schedule[t - 2];
		uint32_t s0 = rotate_right(x, 7) ^ rotate_right(x, 18) ^ x >> 3;
		uint32_t s1 = rotate_right(y, 17) ^ rotate_right(y, 19) ^
		    y >> 10;

		schedule[t] = s1 + schedule[t - 7] + s0 + schedule[t - 16];
	}
}

/* Takes a block, by its schedule, into the digest. */
static void
block(const uint32_t schedule[64], digest_t *digest)
{
	digest_t now = *digest;

	for (int t = 0; t < 64; t++) {
		uint32_t a = now.a, b = now.b, c = now.c;
		uint32_t e = now.e, f = now.f, g = now.g;
		uint32_t s1 = rotate_right(e, 6) ^ rotate_right(e, 11) ^
		    rotate_right(e, 25);
		uint32_t choice = (e & f) ^ (~e & g);
		uint32_t t1 = now.h + s1 + choice + k[t] + schedule[t];
		uint32_t s0 = rotate_right(a, 2) ^ rotate_right(a, 13) ^
		    rotate_right(a, 22);
		uint32_t majority = (a & b) ^ (a & c) ^ (b & c);

		now = (digest_t){ t1 + s0 + majority, a, b, c,
		    now.d + t1, e, f, g };
	}
	digest->a += now.a;
	digest->b += now.b;
	digest->c += now.c;
	digest->d += now.d;
	digest->e += now.e;
	digest->f += now.f;
	digest->g += now.g;
	digest->h += now.h;
}

/*
 * The digest of length bytes: the message, then a bit 1, zeros up to 8 bytes
 * before a block's end, and the message's length in bits.
 */
static digest_t
sha256(const uint8_t *message, int length)
{
	/* The first 32 bits of the square roots' fractions, of 8 primes. */
	digest_t digest = {
		0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
		0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
	};
	int blocks = (length + 8) / 64 + 1;

	for (int n = 0; n < blocks; n++) {
		uint32_t schedule[64] = { 0 };

		for (int i = 0; i < 64; i++) {
			int at = 64 * n + i;
			uint32_t byte = at < length ? message[at] :
			    at == length ? 0x80 : 0;

			schedule[i / 4] = schedule[i / 4] << 8 | byte;
		}
		/* The high word stays 0: messages are below 2^28 bytes. */
		if (n == blocks - 1)
			schedule[15] = (uint32_t)length * 8;
		extend(schedule);
		block(schedule, &digest);
	}
	return digest;
}

/* How much is digested, read anew by every iteration. */
static volatile int sample_count = 2, long_length = 1000;

/*
 * Fills bytes with numbers of 32 bits, high byte first, the last number of
 * the sequence at the start.
 */
static void
fill(uint8_t *bytes, int length)
{
	uint32_t x = 1;

	for (int at = length - 4; at >= 0; at -= 4) {
		for (int i = 0; i < 4; i++)
			bytes[at + i] = (uint8_t)(x >> (24 - 8 * i));
		x = x * 1664525 + 1013904223;
	}
}

static int
benchmark(void)
{
	static const char *const samples[] = {
		"abc", "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
	};
	uint8_t message[1000];
	int count = sample_count, length = long_length;
	uint32_t sum = 0;

	for (int i = 0; i < count; i++)
		sum ^= sha256((const uint8_t *)samples[i],
		    (int)strlen(samples[i])).a;
	fill(message, length);
	return (int)(sum ^ sha256(message, length).a);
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
		fprintf(stderr, "usage: sha256 [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
