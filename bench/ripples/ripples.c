/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * ripples: drops on water on a panel of 16 by 16 lights.
 *
 * Usage: ripples [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 37203, or the first result that differs from it,
 * and exits 0 only when every run gave the check value.
 *
 * One iteration plays 40 frames of the wave equation over arrays of 16-bit
 * levels, lit from the left, and takes a checksum of the last picture.
 */
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK 37203

enum {
	WIDTH = 16,
	HEIGHT = 16,
	PIXELS = WIDTH * HEIGHT,
	FRAMES = 40,
};

/* The next of a row of numbers from 0 to 65535 that looks random. */
static int
next(int seed)
{
	return (seed * 2053 + 13849) % 65536;
}

/* The greatest whole number not above a / b, for b > 0. */
static int
floor_div(int a, int b)
{
	return a >= 0 ? a / b : -((b - 1 - a) / b);
}

/* Drops on water: the wave equation on the panel, lit from the left. */
static void
spread(const int16_t *now, int16_t *old)
{
	for (int y = 1; y < HEIGHT - 1; y++)
		for (int x = 1; x < WIDTH - 1; x++) {
			int i = y * WIDTH + x;
			int sum = now[i - 1] + now[i + 1] + now[i - WIDTH] +
			    now[i + WIDTH];
			int v = floor_div(sum, 2) - old[i];

			old[i] = (int16_t)(v - floor_div(v, 16));
		}
}

static void
paint(uint8_t *strip, const int16_t *now)
{
	for (int y = 1; y < HEIGHT - 1; y++)
		for (int x = 1; x < WIDTH - 1; x++) {
			int i = y * WIDTH + x;
			int light = 96 + now[i - 1] - now[i + 1];

			light = light < 0 ? 0 : light > 255 ? 255 : light;
			strip[3 * i] = (uint8_t)(light / 4);
			strip[3 * i + 1] = (uint8_t)(light / 2);
			strip[3 * i + 2] = (uint8_t)light;
		}
}

static void
play(uint8_t *strip)
{
	int16_t levels[2][PIXELS] = { 0 };
	int seed = 1;

	for (int t = 0; t < FRAMES; t++) {
		int16_t *now = levels[t % 2];
		int16_t *old = levels[1 - t % 2];

		if (t % 8 == 0) {
			seed = next(seed);
			now[(1 + seed / 256 % (HEIGHT - 2)) * WIDTH + 1 +
			    seed / 8 % (WIDTH - 2)] = 900;
		}
		spread(now, old);
		paint(strip, old);
	}
}

static int
benchmark(void)
{
	uint8_t strip[3 * PIXELS] = { 0 };
	int sum = 0;

	play(strip);
	for (int i = 0; i < 3 * PIXELS; i++)
		sum = (sum * 31 + strip[i]) % 65521;
	return sum;
}

/* The count in argv[1], 1 where there is none, or 0 where it is not one. */
static int
count_argument(int argc, char *argv[])
{
	char *end;
	long n;

	if (argc < 2)
		return 1;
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
		fprintf(stderr, "usage: ripples [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
