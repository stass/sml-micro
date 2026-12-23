/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * fir: a finite impulse response filter over 16-bit fixed-point samples.
 *
 * Usage: fir [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 49093, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration filters a
 * signal of 512 samples in blocks of 64 through 32 coefficients and gives a
 * checksum of the output.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum {
	CHECK = 49093,
	TAPS = 32,
	HISTORY = TAPS - 1,
	BLOCK_SIZE = 64,
	BLOCKS = 8
};

/*
 * A low-pass filter: a triangle whose sum is just below 1. Numbers have 15
 * bits after the point.
 */
static int16_t coefficients[TAPS];

static void
make_coefficients(void)
{
	for (int i = 0; i < TAPS; i++) {
		int rise = i < TAPS - 1 - i ? i : TAPS - 1 - i;

		coefficients[i] = (int16_t)((rise + 1) * 120);
	}
}

static int
saturate(int x)
{
	return x < -32768 ? -32768 : x > 32767 ? 32767 : x;
}

/*
 * One output: the coefficients times the TAPS samples up to last, the newest
 * first, rounded to the nearest.
 */
static int
output(const int16_t *last)
{
	int64_t sum = 0;

	for (int i = 0; i < TAPS; i++)
		sum += coefficients[i] * last[-i];
	return saturate((int)((sum + 16384) >> 15));
}

/* The height of the square wave, read anew by every iteration. */
static volatile int wave_height = 30000;

/*
 * A square wave of 40 samples with a rougher part on it, loud enough for the
 * sum of both to be cut.
 */
static int16_t
sample(int i, int height)
{
	return (int16_t)saturate((i % 40 < 20 ? height : -height) +
	    (i * 7919 % 9001 - 4500));
}

/* The remainder of a division rounded down, for a positive m. */
static int
modulo(int x, int m)
{
	return (x % m + m) % m;
}

static int
benchmark(void)
{
	/* The HISTORY samples before a block, then the block. */
	int16_t line[HISTORY + BLOCK_SIZE] = { 0 };
	int height = wave_height, sum = 0;

	for (int n = 0; n < BLOCKS; n++) {
		for (int i = 0; i < BLOCK_SIZE; i++)
			line[HISTORY + i] = sample(n * BLOCK_SIZE + i, height);
		for (int i = 0; i < BLOCK_SIZE; i++)
			sum = modulo(sum * 31 + output(line + HISTORY + i),
			    65521);
		for (int i = 0; i < HISTORY; i++)
			line[i] = line[i + BLOCK_SIZE];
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
		fprintf(stderr, "usage: fir [ITERATIONS]\n");
		return 2;
	}
	make_coefficients();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
