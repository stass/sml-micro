/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * dot-product: dot products of vectors of 16-bit fixed-point numbers.
 *
 * Usage: dot_product [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 55016, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration makes
 * 16 vectors of 64 numbers, takes the dot product of each with itself and with
 * those after it, and gives a checksum of the 136 products.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 55016, VECTORS = 16, SIZE = 64 };

/*
 * The dot product of a and b, numbers with 15 bits after the point. The sum
 * has 30, in 64 bits, so no sum of products overflows; the answer has 15
 * again.
 */
static int
dot(const int16_t a[SIZE], const int16_t b[SIZE])
{
	int64_t sum = 0;

	for (int i = 0; i < SIZE; i++)
		sum += a[i] * b[i];
	return (int)(sum >> 15);
}

/* The remainder of a division rounded down, for a positive m. */
static int
modulo(int x, int m)
{
	return (x % m + m) % m;
}

/* The slope of the vectors, read anew by every iteration. */
static volatile int slope = 97;

static int
benchmark(void)
{
	int16_t rows[VECTORS][SIZE];
	int rise = slope, sum = 0;

	/* Vector n: a wave of its own length and a slope. */
	for (int n = 0; n < VECTORS; n++)
		for (int i = 0; i < SIZE; i++)
			rows[n][i] = (int16_t)((i * (n + 3) % 32 - 16) * 1500 +
			    i * rise - n * 300);
	for (int i = 0; i < VECTORS; i++)
		for (int j = i; j < VECTORS; j++)
			sum = modulo(sum * 31 + dot(rows[i], rows[j]), 65521);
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
		fprintf(stderr, "usage: dot_product [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
