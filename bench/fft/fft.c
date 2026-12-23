/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * fft: the discrete Fourier transform of a real signal, by the fast Fourier
 * transform of Cooley and Tukey, in place and by halves.
 *
 * Usage: fft [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 35407, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration makes a
 * signal of 512 samples, takes its frequencies and gives the mean of the lower
 * half of them, weighted by power, in thousandths of one turn per signal.
 */

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

/* A product and a sum are two operations, rounded each, as in SMLMicro. */
#pragma STDC FP_CONTRACT OFF

enum { CHECK = 35407, SIZE = 512 };

/* Half a turn of the cosine and of the sine, in steps of a SIZE-th turn. */
static double cosines[SIZE / 2], sines[SIZE / 2];

/*
 * The sample that stands at place i before the transform: i with its bits in
 * reverse.
 */
static int order[SIZE];

static void
make_tables(void)
{
	for (int i = 0; i < SIZE / 2; i++) {
		double angle = 6.283185307179586 * i / (double)SIZE;

		cosines[i] = cos(angle);
		sines[i] = sin(angle);
	}
	for (int i = 0; i < SIZE; i++) {
		int reversed = 0;

		for (int bit = 1; bit < SIZE; bit *= 2)
			reversed = reversed * 2 + i / bit % 2;
		order[i] = reversed;
	}
}

/*
 * Joins the transforms of the even and the odd samples of a group, which
 * stand one after the other from re and im, half long each.
 */
static void
join(double *re, double *im, int half)
{
	int stride = SIZE / (2 * half);

	for (int even = 0; even < half; even++) {
		int odd = even + half;
		double cosine = cosines[even * stride];
		double sine = sines[even * stride];
		double x = re[odd] * cosine + im[odd] * sine;
		double y = im[odd] * cosine - re[odd] * sine;

		re[odd] = re[even] - x;
		im[odd] = im[even] - y;
		re[even] += x;
		im[even] += y;
	}
}

/* Transforms re + i * im, whose samples stand in reversed order. */
static void
transform(double re[SIZE], double im[SIZE])
{
	for (int half = 1; half < SIZE; half *= 2)
		for (int first = 0; first < SIZE; first += 2 * half)
			join(re + first, im + first, half);
}

/* The length of the signal's saw tooth, read anew by every iteration. */
static volatile int tooth_length = 32;

static int
benchmark(void)
{
	double re[SIZE], im[SIZE], sum = 0.0, weighted = 0.0;
	int tooth = tooth_length;

	/* A saw tooth and a rougher part. */
	for (int place = 0; place < SIZE; place++) {
		int i = order[place];

		re[place] = i % tooth * 4 - 62 + i * i % 17;
		im[place] = 0.0;
	}
	transform(re, im);
	for (int k = 0; k < SIZE / 2; k++) {
		double p = re[k] * re[k] + im[k] * im[k];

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
		fprintf(stderr, "usage: fft [ITERATIONS]\n");
		return 2;
	}
	make_tables();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
