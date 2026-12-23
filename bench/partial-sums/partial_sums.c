/*
 * partial-sums, ported from SunSpider's math-partial-sums, which Isaac Gouy
 * contributed to the Computer Language Shootout, now the Benchmarks Game.
 *
 * Copyright (c) 2004-2008 Brent Fulgham, 2005-2025 Isaac Gouy
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 * - Redistributions of source code must retain the above copyright notice,
 *   this list of conditions and the following disclaimer.
 * - Redistributions in binary form must reproduce the above copyright
 *   notice, this list of conditions and the following disclaimer in the
 *   documentation and/or other materials provided with the distribution.
 * - Neither the name "The Computer Language Benchmarks Game" nor the name
 *   "The Benchmarks Game" nor the name "The Computer Language Shootout
 *   Benchmarks" nor the names of its contributors may be used to endorse
 *   or promote products derived from this software without specific prior
 *   written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
 * IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
 * LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
 * NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 * SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

/*
 * Usage: partial-sums [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 36900, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration adds up the first TERMS terms of nine series and takes a
 * checksum of the sums.
 */

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 36900, TERMS = 2048 };

/* The sums of the first terms of each series, in the source's order. */
typedef struct sums {
	double powers, roots, products;
	double flint_hills, cookson_hills, harmonic;
	double zeta, alternating, gregory;
} sums_t;

static sums_t
partial(int n)
{
	sums_t sums = {0};
	double sign = 1.0;

	for (int i = 1; i <= n; i++) {
		double k = i;
		double square = k * k;
		double cube = square * k;
		double sine = sin(k);
		double cosine = cos(k);

		sums.powers += pow(2.0 / 3.0, k - 1.0);
		sums.roots += pow(k, -0.5);
		sums.products += 1.0 / (k * (k + 1.0));
		sums.flint_hills += 1.0 / (cube * sine * sine);
		sums.cookson_hills += 1.0 / (cube * cosine * cosine);
		sums.harmonic += 1.0 / k;
		sums.zeta += 1.0 / square;
		sums.alternating += sign / k;
		sums.gregory += sign / (2.0 * k - 1.0);
		sign = -sign;
	}
	return sums;
}

/*
 * A sum to six decimal places: sin, cos and pow may differ in the last bit
 * from one library to another.
 */
static int
mix(int sum, double x)
{
	return (sum * 31 + (int)floor(x * 1000000.0) % 65521) % 65521;
}

/*
 * The number of terms is read from a volatile variable, so that the compiler
 * cannot make one run serve every iteration.
 */
static int
benchmark(void)
{
	static volatile int terms = TERMS;
	sums_t sums = partial(terms);
	int sum = 0;

	sum = mix(sum, sums.powers);
	sum = mix(sum, sums.roots);
	sum = mix(sum, sums.products);
	sum = mix(sum, sums.flint_hills);
	sum = mix(sum, sums.cookson_hills);
	sum = mix(sum, sums.harmonic);
	sum = mix(sum, sums.zeta);
	sum = mix(sum, sums.alternating);
	return mix(sum, sums.gregory);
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
		fprintf(stderr, "usage: partial-sums [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
