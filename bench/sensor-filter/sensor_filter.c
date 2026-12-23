/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * sensor-filter: a running median and a moving average over the samples of a
 * noisy sensor.
 *
 * Usage: sensor-filter [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 17910, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration filters SAMPLES samples and takes a checksum of what the
 * filter puts out.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 17910, SAMPLES = 2000 };

/*
 * The median of the last samples. recent holds them in turn, the oldest at
 * the position oldest, and sorted holds the same samples in order.
 */
enum { MEDIAN_WIDTH = 9 };

typedef struct median {
	int recent[MEDIAN_WIDTH];
	int oldest;
	int sorted[MEDIAN_WIDTH];
} median_t;

/* The mean of the last samples, with their sum kept. */
enum { AVERAGE_WIDTH = 16 };

typedef struct average {
	int window[AVERAGE_WIDTH];
	int next;
	int sum;
} average_t;

static void
start_median(median_t *m, int first)
{
	for (int i = 0; i < MEDIAN_WIDTH; i++) {
		m->recent[i] = first;
		m->sorted[i] = first;
	}
	m->oldest = 0;
}

/* Takes a sample in place of the oldest and gives the median. */
static int
median(median_t *m, int sample)
{
	int leaving = m->recent[m->oldest];
	int i = 0;

	m->recent[m->oldest] = sample;
	m->oldest = m->oldest + 1 == MEDIAN_WIDTH ? 0 : m->oldest + 1;
	while (m->sorted[i] != leaving)
		i++;
	/* sorted has a gap at i, which moves to where the sample belongs. */
	for (; i > 0 && m->sorted[i - 1] > sample; i--)
		m->sorted[i] = m->sorted[i - 1];
	for (; i < MEDIAN_WIDTH - 1 && m->sorted[i + 1] < sample; i++)
		m->sorted[i] = m->sorted[i + 1];
	m->sorted[i] = sample;
	return m->sorted[MEDIAN_WIDTH / 2];
}

static void
start_average(average_t *a, int first)
{
	for (int i = 0; i < AVERAGE_WIDTH; i++)
		a->window[i] = first;
	a->next = 0;
	a->sum = AVERAGE_WIDTH * first;
}

static int
average(average_t *a, int sample)
{
	a->sum += sample - a->window[a->next];
	a->window[a->next] = sample;
	a->next = a->next + 1 == AVERAGE_WIDTH ? 0 : a->next + 1;
	return (a->sum + AVERAGE_WIDTH / 2) / AVERAGE_WIDTH;
}

/*
 * A sensor of 12 bits: a slow triangle wave, with noise and, now and then, a
 * spike. *state is that of the random numbers.
 */
static int
sensor(int *state, int time)
{
	int phase = time % 1000;
	int wave = 1000 + 4 * (phase < 500 ? phase : 1000 - phase);
	int random = (*state * 3877 + 29573) % 139968;

	*state = random;
	if (random % 97 == 0)
		return 4095;
	if (random % 89 == 0)
		return 0;
	return wave + random / 7 % 64 - 32;
}

/*
 * The number of samples is read from a volatile variable, so that the
 * compiler cannot make one run serve every iteration.
 */
static int
benchmark(void)
{
	static volatile int size = SAMPLES;
	int samples = size;
	int state = 42;
	int first = sensor(&state, 0);
	int sum = 0;
	median_t spikes;
	average_t noise;

	start_median(&spikes, first);
	start_average(&noise, first);
	for (int time = 1; time <= samples; time++) {
		int level = average(&noise, median(&spikes, sensor(&state, time)));

		sum = (sum * 31 + level) % 65521;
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
		fprintf(stderr, "usage: sensor-filter [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
