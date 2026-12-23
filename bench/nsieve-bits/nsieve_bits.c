/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * nsieve-bits: the sieve of Eratosthenes over the bits of an array of words.
 *
 * Usage: nsieve_bits [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 4203, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration counts
 * the primes below 40,000.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 4203, SIZE = 40000 };

/* The end of the numbers sieved, read anew by every iteration. */
static volatile int sieve_size = SIZE;

static int
benchmark(void)
{
	/* Bit i is 1 while no divisor of i is known. */
	uint32_t flags[(SIZE + 31) / 32];
	int size = sieve_size, prime_count = 0;

	for (int i = 0; i < (size + 31) / 32; i++)
		flags[i] = UINT32_MAX;
	for (int i = 2; i < size; i++) {
		if ((flags[i / 32] & 1u << i % 32) == 0)
			continue;
		/* A smaller multiple of i has a smaller divisor. */
		for (int k = i * i; k < size; k += i)
			flags[k / 32] &= ~(1u << k % 32);
		prime_count++;
	}
	return prime_count;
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
		fprintf(stderr, "usage: nsieve_bits [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
