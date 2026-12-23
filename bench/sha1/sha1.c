/*
 * sha1: the SHA-1 message digest, ported from SunSpider's crypto-sha1.js.
 *
 * A JavaScript implementation of the Secure Hash Algorithm, SHA-1, as defined
 * in FIPS PUB 180-1
 * Version 2.1a Copyright Paul Johnston 2000 - 2002.
 * Other contributors: Greg Holt, Andrew Kepert, Ydnar, Lostinet
 * Distributed under the BSD License
 * See http://pajhome.org.uk/crypt/md5 for details.
 *
 * Copyright (c) 1998 - 2009, Paul Johnston & Contributors
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * Redistributions of source code must retain the above copyright notice, this
 * list of conditions and the following disclaimer. Redistributions in binary
 * form must reproduce the above copyright notice, this list of conditions and
 * the following disclaimer in the documentation and/or other materials provided
 * with the distribution.
 *
 * Neither the name of the author nor the names of its contributors may be used
 * to endorse or promote products derived from this software without specific
 * prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
 * ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
 * LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
 * POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: sha1 [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 623170148, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration digests
 * a text of 10,064 bytes and gives the first word of the digest, read as a
 * signed number.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 623170148 };

static uint32_t
rotate_left(uint32_t x, int n)
{
	return x << n | x >> (32 - n);
}

typedef struct digest {
	uint32_t a, b, c, d, e;
} digest_t;

/* Extends a block's 16 words, the first of the schedule, to its 80. */
static void
extend(uint32_t schedule[80])
{
	for (int t = 16; t < 80; t++)
		schedule[t] = rotate_left(schedule[t - 3] ^ schedule[t - 8] ^
		    schedule[t - 14] ^ schedule[t - 16], 1);
}

/* Takes a block, by its schedule, into the digest. */
static void
block(const uint32_t schedule[80], digest_t *digest)
{
	uint32_t a = digest->a, b = digest->b, c = digest->c;
	uint32_t d = digest->d, e = digest->e;

	for (int t = 0; t < 80; t++) {
		uint32_t mixed, next;

		switch (t / 20) {
		case 0:
			mixed = ((b & c) | (~b & d)) + 0x5a827999;
			break;
		case 1:
			mixed = (b ^ c ^ d) + 0x6ed9eba1;
			break;
		case 2:
			mixed = ((b & c) | (b & d) | (c & d)) + 0x8f1bbcdc;
			break;
		default:
			mixed = (b ^ c ^ d) + 0xca62c1d6;
			break;
		}
		next = rotate_left(a, 5) + mixed + e + schedule[t];
		e = d;
		d = c;
		c = rotate_left(b, 30);
		b = a;
		a = next;
	}
	digest->a += a;
	digest->b += b;
	digest->c += c;
	digest->d += d;
	digest->e += e;
}

/*
 * The digest of length bytes: the message, then a bit 1, zeros up to 8 bytes
 * before a block's end, and the message's length in bits.
 */
static digest_t
sha1(const uint8_t *message, int length)
{
	digest_t digest = {
		0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0
	};
	int blocks = (length + 8) / 64 + 1;

	for (int n = 0; n < blocks; n++) {
		uint32_t schedule[80] = { 0 };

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

/* The prologue of Shakespeare's Romeo and Juliet. */
static const char prologue[] =
    "Two households, both alike in dignity,\n"
    "In fair Verona, where we lay our scene,\n"
    "From ancient grudge break to new mutiny,\n"
    "Where civil blood makes civil hands unclean.\n"
    "From forth the fatal loins of these two foes\n"
    "A pair of star-cross'd lovers take their life;\n"
    "Whole misadventured piteous overthrows\n"
    "Do with their death bury their parents' strife.\n"
    "The fearful passage of their death-mark'd love,\n"
    "And the continuance of their parents' rage,\n"
    "Which, but their children's end, nought could remove,\n"
    "Is now the two hours' traffic of our stage;\n"
    "The which if you with patient ears attend,\n"
    "What here shall miss, our toil shall strive to mend.";

enum { TEXT = sizeof(prologue) - 1, DOUBLINGS = 4 };

/* How often the text is doubled, read anew by every iteration. */
static volatile int doublings = DOUBLINGS;

static int
benchmark(void)
{
	static uint8_t message[TEXT << DOUBLINGS];
	size_t length = TEXT;

	memcpy(message, prologue, TEXT);
	for (int n = doublings; n > 0; n--) {
		memcpy(message + length, message, length);
		length *= 2;
	}
	return (int)sha1(message, (int)length).a;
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
		fprintf(stderr, "usage: sha1 [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
