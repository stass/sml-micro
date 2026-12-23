/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * gaussian-blur: a color image blurred by a Gaussian kernel, by the definition
 * of the convolution.
 *
 * Usage: gaussian_blur [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 11041, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration draws an image of 20 by 16 pixels of four bytes, blurs it with a
 * kernel of 5 by 5 and gives a checksum of the new image.
 */

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* A product and a sum are two operations, rounded each, as in SMLMicro. */
#pragma STDC FP_CONTRACT OFF

enum {
	CHECK = 11041,
	WIDTH = 20,
	HEIGHT = 16,
	REACH = 2,	/* how many pixels the kernel reaches to each side */
	SIDE = 2 * REACH + 1
};

/*
 * The weights of the kernel by rows, for a standard deviation of 1.2 pixels;
 * they add up to 1.
 */
static double kernel[SIDE * SIDE];

static void
make_kernel(void)
{
	double sum = 0.0;

	for (int i = 0; i < SIDE * SIDE; i++) {
		int x = i % SIDE - REACH, y = i / SIDE - REACH;

		kernel[i] = exp(-(x * x + y * y) / (2.0 * 1.2 * 1.2));
		sum += kernel[i];
	}
	for (int i = 0; i < SIDE * SIDE; i++)
		kernel[i] /= sum;
}

static int
clamp(int x, int limit)
{
	return x < 0 ? 0 : x >= limit ? limit - 1 : x;
}

/*
 * Writes the blurred pixel at (x, y) of image to out. Outside the image, a
 * pixel is the nearest one inside.
 */
static void
blur_pixel(const uint8_t *image, int x, int y, uint8_t out[4])
{
	double r = 0.0, g = 0.0, b = 0.0, a = 0.0;

	for (int j = 0; j < SIDE; j++)
		for (int i = 0; i < SIDE; i++) {
			int row = clamp(y + j - REACH, HEIGHT);
			int column = clamp(x + i - REACH, WIDTH);
			const uint8_t *from = image + 4 * (row * WIDTH + column);
			double weight = kernel[j * SIDE + i];

			r += weight * from[0];
			g += weight * from[1];
			b += weight * from[2];
			a += weight * from[3];
		}
	out[0] = (uint8_t)(r + 0.5);
	out[1] = (uint8_t)(g + 0.5);
	out[2] = (uint8_t)(b + 0.5);
	out[3] = (uint8_t)(a + 0.5);
}

/* The last channel's value, read anew by every iteration. */
static volatile int opaque = 255;

/* A slope in red, squares in green, noise in blue, and opaque. */
static void
draw(uint8_t *image)
{
	int alpha = opaque;

	for (int y = 0; y < HEIGHT; y++)
		for (int x = 0; x < WIDTH; x++) {
			*image++ = (uint8_t)(x * 8 + y * 5);
			*image++ = (x / 4 + y / 4) % 2 == 0 ? 230 : 20;
			*image++ = (uint8_t)(x * 97 + y * 57 + x * y * 31);
			*image++ = (uint8_t)alpha;
		}
}

static int
benchmark(void)
{
	uint8_t image[4 * WIDTH * HEIGHT], blurred[4 * WIDTH * HEIGHT];
	int sum = 0;

	draw(image);
	for (int y = 0; y < HEIGHT; y++)
		for (int x = 0; x < WIDTH; x++)
			blur_pixel(image, x, y, blurred + 4 * (y * WIDTH + x));
	for (int i = 0; i < 4 * WIDTH * HEIGHT; i++)
		sum = (sum * 31 + blurred[i]) % 65521;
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
		fprintf(stderr, "usage: gaussian_blur [ITERATIONS]\n");
		return 2;
	}
	make_kernel();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
