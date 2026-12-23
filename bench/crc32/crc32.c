/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * crc32: the 32-bit cyclic redundancy check of Ethernet, zip and PNG, by a
 * table of 256 words.
 *
 * Usage: crc32 [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value -155409840, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration
 * fills a buffer of 4,096 bytes, checks it whole and then in pieces of 1 to
 * 64 bytes, and gives the check of the whole, read as a signed number, or 0
 * when the pieces give another.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = -155409840, SIZE = 4096 };

static uint32_t table[256];

/* The remainder of each byte: the polynomial's bits stand low bit first. */
static void
make_table(void)
{
	for (uint32_t i = 0; i < 256; i++) {
		uint32_t crc = i;

		for (int n = 0; n < 8; n++)
			crc = crc & 1 ? crc >> 1 ^ 0xedb88320 : crc >> 1;
		table[i] = crc;
	}
}

/* The check of some bytes, known by crc, and the count bytes after them. */
static uint32_t
extend(uint32_t crc, const uint8_t *bytes, int count)
{
	crc = ~crc;
	for (int i = 0; i < count; i++)
		crc = crc >> 8 ^ table[(crc ^ bytes[i]) & 0xff];
	return ~crc;
}

/* Pieces of 1, 2 and so on to 64 bytes, then of 1 again. */
static uint32_t
in_pieces(const uint8_t *buffer, int size)
{
	uint32_t crc = 0;

	for (int i = 0, piece = 1; i < size; piece = piece % 64 + 1) {
		int count = piece < size - i ? piece : size - i;

		crc = extend(crc, buffer + i, count);
		i += count;
	}
	return crc;
}

/* The buffer's size, read anew by every iteration. */
static volatile int buffer_size = SIZE;

static int
benchmark(void)
{
	uint8_t buffer[SIZE];
	int size = buffer_size;
	uint32_t x = 1, whole;

	for (int i = 0; i < size; i++) {
		buffer[i] = (uint8_t)(x >> 24);
		x = x * 1664525 + 1013904223;
	}
	whole = extend(0, buffer, size);
	return in_pieces(buffer, size) == whole ? (int)whole : 0;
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
		fprintf(stderr, "usage: crc32 [ITERATIONS]\n");
		return 2;
	}
	make_table();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
