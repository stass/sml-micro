/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * thermostat: a heater switched by the temperature of a room.
 *
 * Usage: thermostat [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 2629072, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration runs a day of minutes, six readings in each, over a simulated
 * room, and takes a checksum of the coldest and the warmest reading, the
 * minutes of heat and the times the heater came on.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 2629072 };

/* REST: the minutes the heater keeps a state for at least. */
enum { MINUTES = 1440, READINGS = 6, REST = 8 };

/* Temperatures are in thousandths of a degree. */
enum { WARM = 21000, COOL = 17000, SLACK = 400 };

/* n over a positive d, rounded toward minus infinity. */
static int
floor_div(int n, int d)
{
	return n / d - (n % d < 0);
}

static int
benchmark(void)
{
	int room = 16000, outside = 2000, since = REST;
	int coldest = 100000, warmest = -100000, heated = 0, starts = 0;
	bool heating = false;

	for (int minute = 0; minute < MINUTES; minute++) {
		int hour = minute / 60;
		int target = hour >= 6 && hour < 22 ? WARM : COOL;
		int sum = 0, mean;

		/* The room follows the heater and the air outside; the sensor's
		 * error goes round with the readings. */
		for (int reading = 0; reading < READINGS; reading++) {
			room += (heating ? 60 : 0) -
			    floor_div(room - outside, 512);
			sum += room + (minute * 7 + reading * 13) % 41 - 20;
		}
		mean = floor_div(sum, READINGS);
		if (mean < coldest)
			coldest = mean;
		if (mean > warmest)
			warmest = mean;
		if (since < REST) {
			since++;
		} else if (heating && mean > target + SLACK) {
			heating = false;
			since = 0;
		} else if (!heating && mean < target - SLACK) {
			heating = true;
			since = 0;
			starts++;
		}
		if (heating)
			heated++;
		outside += hour >= 5 && hour < 15 ? 15 : -10;
	}
	return ((coldest * 31 + warmest) * 31 + heated) % 65521 * 100 + starts;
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
		fprintf(stderr, "usage: thermostat [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
