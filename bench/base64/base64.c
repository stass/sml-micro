/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * base64: the text form of bytes in RFC 4648, written and read back.
 *
 * Usage: base64 [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 23807, or the first result that differs
 * from it, and exits 0 only when every run gave the check value. One
 * iteration writes messages of 1,022, 1,023 and 1,024 bytes as text, reads
 * each text back and gives a checksum of the texts and of the bytes read, or
 * -1 when a text is refused.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum {
	CHECK = 23807,
	LONGEST = 1024,
	LONGEST_TEXT = (LONGEST + 2) / 3 * 4,
	NONE = 64
};

static const char alphabet[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/*
 * What a byte of a text stands for: 6 bits, or NONE where it is not a
 * character of the alphabet.
 */
static uint8_t meaning[256];

static void
make_meaning(void)
{
	for (int i = 0; i < 256; i++)
		meaning[i] = NONE;
	for (int i = 0; i < 64; i++)
		meaning[(uint8_t)alphabet[i]] = (uint8_t)i;
}

/*
 * Writes the text of length bytes, 4 characters for every 3, a shorter rest
 * filled up with '=', and returns its length.
 */
static int
encode(const uint8_t *bytes, int length, uint8_t *text)
{
	int out = 0, i = 0;

	for (; i + 3 <= length; i += 3) {
		int x = bytes[i], y = bytes[i + 1], z = bytes[i + 2];

		text[out++] = (uint8_t)alphabet[x / 4];
		text[out++] = (uint8_t)alphabet[x % 4 * 16 + y / 16];
		text[out++] = (uint8_t)alphabet[y % 16 * 4 + z / 64];
		text[out++] = (uint8_t)alphabet[z % 64];
	}
	if (i < length) {
		int x = bytes[i], y = i + 1 < length ? bytes[i + 1] : 0;

		text[out++] = (uint8_t)alphabet[x / 4];
		text[out++] = (uint8_t)alphabet[x % 4 * 16 + y / 16];
		text[out++] = i + 1 < length ?
		    (uint8_t)alphabet[y % 16 * 4] : '=';
		text[out++] = '=';
	}
	return out;
}

/*
 * Writes the bytes a text of length characters stands for and returns how
 * many, or -1: a text is whole groups of 4 characters, only the last of them
 * padded, and the bits a padded group has no byte for are 0.
 */
static int
decode(const uint8_t *text, int length, uint8_t *bytes)
{
	int pads = 0, whole, out = 0;

	if (length % 4 != 0)
		return -1;
	if (length > 0 && text[length - 1] == '=')
		pads = text[length - 2] == '=' ? 2 : 1;
	whole = pads == 0 ? length : length - 4;
	for (int i = 0; i < whole; i += 4) {
		int a = meaning[text[i]], b = meaning[text[i + 1]];
		int c = meaning[text[i + 2]], d = meaning[text[i + 3]];

		if (a == NONE || b == NONE || c == NONE || d == NONE)
			return -1;
		bytes[out++] = (uint8_t)(a * 4 + b / 16);
		bytes[out++] = (uint8_t)(b % 16 * 16 + c / 4);
		bytes[out++] = (uint8_t)(c % 4 * 64 + d);
	}
	if (pads > 0) {
		int a = meaning[text[whole]], b = meaning[text[whole + 1]];
		int c = pads == 2 ? 0 : meaning[text[whole + 2]];

		if (a == NONE || b == NONE || c == NONE ||
		    (pads == 2 ? b % 16 : c % 4) != 0)
			return -1;
		bytes[out++] = (uint8_t)(a * 4 + b / 16);
		if (pads == 1)
			bytes[out++] = (uint8_t)(b % 16 * 16 + c / 4);
	}
	return out;
}

static int
mix(const uint8_t *bytes, int length, int sum)
{
	for (int i = 0; i < length; i++)
		sum = (sum * 31 + bytes[i]) % 65521;
	return sum;
}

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

/* The longest message's length, read anew by every iteration. */
static volatile int longest = LONGEST;

static int
benchmark(void)
{
	uint8_t message[LONGEST], text[LONGEST_TEXT], bytes[LONGEST + 2];
	int last = longest, sum = 0;

	fill(message, last);
	for (int length = last - 2; length <= last; length++) {
		int size = encode(message, length, text);
		int count = decode(text, size, bytes);

		if (count < 0)
			return -1;
		sum = mix(bytes, count, mix(text, size, sum));
	}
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
		fprintf(stderr, "usage: base64 [ITERATIONS]\n");
		return 2;
	}
	make_meaning();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
