/*
 * Bounce, ported from Are We Fast Yet's Bounce.java and som/Random.java.
 *
 * This code is based on the SOM class library.
 *
 * Copyright (c) 2001-2016 see AUTHORS.md file
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the 'Software'), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED 'AS IS', WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 *
 * Usage: bounce [INNER_ITERATIONS]. Runs the benchmark INNER_ITERATIONS
 * times (default 1), prints 1331, the number of bounces, when every run
 * verifies, or -1 when one does not, and exits 0 only in the first case.
 * Each run allocates its balls, as the original does, and frees them.
 */

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

/* AWFY's random generator: a seed advanced on each call. */
static int
next(int *seed)
{
	*seed = ((*seed * 1309) + 13849) & 65535;
	return *seed;
}

typedef struct ball {
	int	x;
	int	y;
	int	x_vel;
	int	y_vel;
} ball_t;

static ball_t *
new_ball(int *random)
{
	ball_t *b = malloc(sizeof(*b));

	if (b == NULL)
		abort();
	b->x = next(random) % 500;
	b->y = next(random) % 500;
	b->x_vel = (next(random) % 300) - 150;
	b->y_vel = (next(random) % 300) - 150;
	return b;
}

static bool
bounce(ball_t *b)
{
	int x_limit = 500;
	int y_limit = 500;
	bool bounced = false;

	b->x += b->x_vel;
	b->y += b->y_vel;
	if (b->x > x_limit) {
		b->x = x_limit;
		b->x_vel = -abs(b->x_vel);
		bounced = true;
	}
	if (b->x < 0) {
		b->x = 0;
		b->x_vel = abs(b->x_vel);
		bounced = true;
	}
	if (b->y > y_limit) {
		b->y = y_limit;
		b->y_vel = -abs(b->y_vel);
		bounced = true;
	}
	if (b->y < 0) {
		b->y = 0;
		b->y_vel = abs(b->y_vel);
		bounced = true;
	}
	return bounced;
}

static int
benchmark(void)
{
	enum { BALL_COUNT = 100 };
	int random = 74755;
	int bounces = 0;
	ball_t **balls = malloc(BALL_COUNT * sizeof(*balls));

	if (balls == NULL)
		abort();
	for (int i = 0; i < BALL_COUNT; i++)
		balls[i] = new_ball(&random);
	for (int i = 0; i < 50; i++) {
		for (int j = 0; j < BALL_COUNT; j++) {
			if (bounce(balls[j]))
				bounces += 1;
		}
	}
	for (int i = 0; i < BALL_COUNT; i++)
		free(balls[i]);
	free(balls);
	return bounces;
}

static int
inner_benchmark_loop(int n)
{
	for (; n > 0; n--) {
		if (benchmark() != 1331)
			return -1;
	}
	return 1331;
}

int
main(int argc, char *argv[])
{
	int result = inner_benchmark_loop(argc > 1 ? atoi(argv[1]) : 1);

	printf("%d\n", result);
	return result == 1331 ? 0 : 1;
}
