/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * sparks: light sparks on a strip of 256 lights, which fade.
 *
 * Usage: sparks [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 48499, or the first result that differs from it,
 * and exits 0 only when every run gave the check value.
 *
 * One iteration plays 40 frames, each of three new sparks and a pass that
 * fades every color, and takes a checksum of the last picture.
 */
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK 48499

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

/* Three new sparks a frame, and every color fades by 3. */
static void
play(uint8_t *strip)
{
	int seed = 1;

	for (int n = 0; n < FRAMES; n++) {
		for (int s = 0; s < 3; s++) {
			uint8_t *light;

			seed = next(seed);
			light = &strip[3 * (seed / 16 % PIXELS)];
			light[0] = 255;
			light[1] = 102;
			light[2] = 0;
		}
		for (int i = 0; i < 3 * PIXELS; i++)
			strip[i] = strip[i] > 3 ? (uint8_t)(strip[i] - 3) : 0;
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
		fprintf(stderr, "usage: sparks [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
