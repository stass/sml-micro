/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * stepper: the moves of a stepper motor that speeds up and slows down.
 *
 * Usage: stepper [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 16766, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration makes 40 moves of up to 200 steps each and takes a checksum of
 * the time of each and of the coils left on.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 16766 };

/* Microseconds between two steps: SLOWEST at rest, and CHANGE sooner for each
 * step while the motor speeds up, to FASTEST. */
enum { MOVES = 40, SLOWEST = 2000, FASTEST = 300, CHANGE = 45 };

/* Moves the motor from one position to another; returns the time it took and
 * gives in *coils the coils that are on at its end, one bit for each. */
static int
move(int from, int to, int *coils)
{
	bool forward = to >= from;
	int position = from, speeding = 0, delay = SLOWEST, time = 0;

	*coils = 0;
	for (int left = forward ? to - from : from - to; left > 0;) {
		position += forward ? 1 : -1;
		switch (position % 4) {
		case 0:
			*coils = 9;
			break;
		case 1:
			*coils = 3;
			break;
		case 2:
			*coils = 6;
			break;
		default:
			*coils = 12;
			break;
		}
		time += delay;
		left--;
		/* It slows down over as many steps as it took to speed up. */
		if (left <= speeding) {
			if (delay < SLOWEST)
				delay += CHANGE;
		} else if (delay - CHANGE >= FASTEST) {
			delay -= CHANGE;
			speeding++;
		}
	}
	return time;
}

static int
benchmark(void)
{
	int position = 0, sum = 0;

	for (int made = 0; made < MOVES; made++) {
		int target = made * 7919 % 200;
		int coils;
		int time = move(position, target, &coils);

		sum = (sum * 31 + time + coils) % 65521;
		position = target;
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
		fprintf(stderr, "usage: stepper [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
