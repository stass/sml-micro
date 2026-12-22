/*
 * Mandelbrot, ported from Are We Fast Yet's Mandelbrot.java.
 *
 * This benchmark has been modified based on the SOM benchmark.
 *
 * Copyright (C) 2004-2013 Brent Fulgham
 *
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * * Redistributions of source code must retain the above copyright notice,
 *     this list of conditions and the following disclaimer.
 *
 * * Redistributions in binary form must reproduce the above copyright notice,
 *     this list of conditions and the following disclaimer in the documentation
 *     and/or other materials provided with the distribution.
 *
 * * Neither the name of "The Computer Language Benchmarks Game" nor the name
 *     of "The Computer Language Shootout Benchmarks" nor the names of its
 *     contributors may be used to endorse or promote products derived from this
 *     software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
 * CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * The Computer Language Benchmarks Game
 * http://benchmarksgame.alioth.debian.org
 *
 *  contributed by Karl von Laudermann
 *  modified by Jeremy Echols
 *  modified by Detlef Reichl
 *  modified by Joseph LaFata
 *  modified by Peter Zotov
 *
 * Usage: mandelbrot [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 37233, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration computes the bitmap of 50 by 50 points and adds its bytes.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 37233 };

/*
 * Every operation rounds, as in the original: a contracted product and sum
 * round once, and the bitmap differs at some sizes.
 */
#pragma STDC FP_CONTRACT OFF

/* The sum of the bytes of the bitmap of size by size points. */
static int
mandelbrot(int size)
{
	int sum = 0, byte_acc = 0, bit_num = 0;

	for (int y = 0; y < size; y++) {
		double ci = (2.0 * y / size) - 1.0;

		for (int x = 0; x < size; x++) {
			double zrzr = 0.0, zi = 0.0, zizi = 0.0;
			double cr = (2.0 * x / size) - 1.5;
			int escape = 0;

			for (int z = 0; escape == 0 && z < 50; z++) {
				double zr = zrzr - zizi + cr;

				zi = 2.0 * zr * zi + ci;
				/* preserve recalculation */
				zrzr = zr * zr;
				zizi = zi * zi;
				if (zrzr + zizi > 4.0)
					escape = 1;
			}
			byte_acc = (byte_acc << 1) + escape;
			bit_num += 1;
			/* Whole bytes need no shift, which is most of them. */
			if (bit_num == 8) {
				sum += byte_acc;
				byte_acc = 0;
				bit_num = 0;
			} else if (x == size - 1) {
				sum += byte_acc << (8 - bit_num);
				byte_acc = 0;
				bit_num = 0;
			}
		}
	}
	return sum;
}

/* The size, read anew by every iteration. */
static volatile int size = 50;

static int
benchmark(void)
{
	return mandelbrot(size);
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
		fprintf(stderr, "usage: mandelbrot [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
