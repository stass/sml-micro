/*
 * fannkuch, ported from the SML/NJ benchmark suite's programs/fannkuch.
 *
 * COPYRIGHT (c) 2026 The Fellowship of SML/NJ (https://smlnj.org)
 * All rights reserved.
 *
 * Copyright (c) 2024, Standard ML of New Jersey
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * 1. Redistributions of source code must retain the above copyright notice, this
 *    list of conditions and the following disclaimer.
 *
 * 2. Redistributions in binary form must reproduce the above copyright notice,
 *    this list of conditions and the following disclaimer in the documentation
 *    and/or other materials provided with the distribution.
 *
 * 3. Neither the name of the copyright holder nor the names of its
 *    contributors may be used to endorse or promote products derived from
 *    this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
 * CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: fannkuch [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 228016, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration
 * runs fannkuch 7: over the 5,040 permutations of 7 numbers, the checksum of
 * the flips that bring 0 to the front, times 1,000, plus the most flips.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 228016 };

enum { MAX_N = 16 };

/* The number of flips before 0 is the first element. */
static int
count_flips(int *perm)
{
	int c = 0;

	for (int k; (k = perm[0]) != 0; c++) {
		/* Reverses the elements 0 to k. */
		for (int i = 0; i <= k / 2; i++) {
			int t = perm[i];

			perm[i] = perm[k - i];
			perm[k - i] = t;
		}
	}
	return c;
}

static int
fannkuch(int n, int *check_sum)
{
	int perm[MAX_N], perm1[MAX_N], count[MAX_N];
	int max_flips = 0;
	int r = n;

	*check_sum = 0;
	for (int i = 0; i < n; i++)
		perm1[i] = i;
	for (int n_perm = 0; r != 0; n_perm++) {
		int flips;

		for (int i = 0; i < n; i++)
			perm[i] = perm1[i];
		for (; r != 1; r--)
			count[r - 1] = r;
		flips = count_flips(perm);
		if (flips > max_flips)
			max_flips = flips;
		*check_sum += n_perm % 2 == 0 ? flips : -flips;
		/* Makes perm1 the next permutation; r is 0 after the last. */
		for (;; r++) {
			int t = perm1[0];

			if (r == n) {
				r = 0;
				break;
			}
			for (int i = 0; i < r; i++)
				perm1[i] = perm1[i + 1];
			perm1[r] = t;
			if (--count[r] > 0)
				break;
		}
	}
	return max_flips;
}

/* The size, read anew by every iteration, so that none is folded away. */
static volatile int size = 7;

static int
benchmark(void)
{
	int check_sum;
	int max_flips = fannkuch(size, &check_sum);

	return check_sum * 1000 + max_flips;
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
		fprintf(stderr, "usage: fannkuch [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
