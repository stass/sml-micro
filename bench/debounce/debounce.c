/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * debounce: the presses of a button that bounces.
 *
 * Usage: debounce [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 20081120, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration samples the button 4,000 times and gives a checksum of its
 * presses, the long ones among them, and the samples it was held for.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 20081120 };

/* SETTLED: the samples a level must last to count; LONG_PRESS: those a press
 * must last to be a long one. */
enum { SAMPLES = 4000, SETTLED = 5, LONG_PRESS = 60 };

static int
benchmark(void)
{
	int noise = 42, stable = 0, held = 0;
	int presses = 0, longs = 0, total = 0;
	bool raw = false, level = false;

	for (int time = 0; time < SAMPLES; time++) {
		/* The finger is down for part of each 200 samples; the contact
		 * bounces for the first 12 samples after it moves. */
		int phase = time % 200;
		bool down = phase >= 80 && phase < 100 + time / 200 * 5;
		bool moved = (phase >= 80 && phase < 92) || phase < 12;
		bool now;

		noise = (noise * 1309 + 13849) % 65536;
		now = moved ? noise % 3 == 0 : down;
		if (now == raw) {
			stable++;
		} else {
			raw = now;
			stable = 0;
		}
		if (stable >= SETTLED && raw != level) {
			level = raw;
			if (level) {
				presses++;
				held = 0;
			} else if (held >= LONG_PRESS) {
				longs++;
			}
		}
		if (level) {
			held++;
			total++;
		}
	}
	return (presses * 100 + longs) * 10000 + total;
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
		fprintf(stderr, "usage: debounce [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
