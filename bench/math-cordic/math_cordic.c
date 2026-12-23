/*
 * math-cordic: the sine and cosine of an angle by CORDIC, ported from
 * SunSpider's math-cordic.js.
 *
 * Copyright (C) Rich Moore.  All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY CONTRIBUTORS ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: math_cordic [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 414502, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration takes the sine times the cosine of one angle 1,000 times and
 * gives 1,000 times their sum, cut to an integer.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

/* A product and a sum are two operations, rounded each, as in SMLMicro. */
#pragma STDC FP_CONTRACT OFF

enum { CHECK = 414502, STEPS = 12, ROUNDS = 1000 };

/*
 * Numbers with 16 bits after the point, kept as doubles: a coordinate keeps
 * the fraction below them, and only the part of it that is added to the other
 * coordinate is cut to such a number.
 */
#define FIXED(x) ((x) * 65536.0)

/*
 * The product of the cosines of the angles. The turns leave out the cosines,
 * which together lengthen the point's distance from the origin by the inverse
 * of this, so the point starts at this distance to end at 1.
 */
static const double gain = 0.6072529350;

/* The angle in degrees whose tangent is 2 to the power -i, for each step i. */
static const double angles[STEPS] = {
	FIXED(45.0), FIXED(26.565), FIXED(14.0362), FIXED(7.12502),
	FIXED(3.57633), FIXED(1.78991), FIXED(0.895174), FIXED(0.447614),
	FIXED(0.223811), FIXED(0.111906), FIXED(0.055953), FIXED(0.027977)
};

/*
 * The sine times the cosine of degrees: the point (gain, 0) is turned by each
 * angle in turn, toward degrees.
 */
static double
sine_times_cosine(double degrees)
{
	double target = FIXED(degrees);
	double x = FIXED(gain), y = 0.0, angle = 0.0;

	for (int step = 0; step < STEPS; step++) {
		double dx = (int)y >> step, dy = (int)x >> step;

		if (target > angle) {
			x -= dx;
			y += dy;
			angle += angles[step];
		} else {
			x += dx;
			y -= dy;
			angle -= angles[step];
		}
	}
	return x / 65536.0 * (y / 65536.0);
}

/* The angle, read anew for every use. */
static volatile double target_angle = 28.027;

static int
benchmark(void)
{
	double total = 0.0;

	for (int i = 0; i < ROUNDS; i++)
		total += sine_times_cosine(target_angle);
	return (int)(total * 1000.0);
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
		fprintf(stderr, "usage: math_cordic [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
