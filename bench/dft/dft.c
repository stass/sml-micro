/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * dft: the discrete Fourier transform of a real signal, by its definition.
 *
 * Usage: dft [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 9119, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration makes a
 * signal of 128 samples, takes its first 64 frequencies and gives the mean
 * frequency, weighted by power, in thousandths of one turn per signal.
 */

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

/* A product and a sum are two operations, rounded each, as in SMLMicro. */
#pragma STDC FP_CONTRACT OFF

enum { CHECK = 9119, SIZE = 128 };

/* A whole turn of the cosine and of the sine, in SIZE steps. */
static double cosines[SIZE], sines[SIZE];

static void
make_tables(void)
{
	for (int i = 0; i < SIZE; i++) {
		double angle = 6.283185307179586 * i / (double)SIZE;

		cosines[i] = cos(angle);
		sines[i] = sin(angle);
	}
}

/* The power of the signal at frequency k. */
static double
power(const double signal[SIZE], int k)
{
	double re = 0.0, im = 0.0;
	int step = 0;	/* the angle, k * n steps, turns left out */

	for (int n = 0; n < SIZE; n++) {
		re += signal[n] * cosines[step];
		im -= signal[n] * sines[step];
		step += k;
		if (step >= SIZE)
			step -= SIZE;
	}
	return re * re + im * im;
}

/* The length of the signal's saw tooth, read anew by every iteration. */
static volatile int tooth_length = 32;

static int
benchmark(void)
{
	double signal[SIZE], sum = 0.0, weighted = 0.0;
	int tooth = tooth_length;

	/* A saw tooth and a rougher part. */
	for (int i = 0; i < SIZE; i++)
		signal[i] = i % tooth * 4 - 62 + i * i % 17;
	for (int k = 0; k < SIZE / 2; k++) {
		double p = power(signal, k);

		sum += p;
		weighted += k * p;
	}
	return (int)(1000.0 * weighted / sum);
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
		fprintf(stderr, "usage: dft [ITERATIONS]\n");
		return 2;
	}
	make_tables();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
