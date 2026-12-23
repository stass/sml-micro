/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * oscillator: a tone from a table of one wave, with a harmonic added to it.
 *
 * Usage: oscillator [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 1433752, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration makes
 * 4 buffers of 512 samples one after the other, each of a tone of 440 Hz and
 * its third harmonic at 0.3 of the strength, and gives the sum of the samples'
 * absolute values in thousandths.
 */

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

/* A product and a sum are two operations, rounded each, as in SMLMicro. */
#pragma STDC FP_CONTRACT OFF

enum { CHECK = 1433752, SAMPLES = 512, BUFFERS = 4, WAVE_SIZE = 256 };

/* The steps of one wave. */
static const double turn = (double)WAVE_SIZE;

/* One wave of the sine in WAVE_SIZE steps, and its first value again. */
static double wave[WAVE_SIZE + 1];

static void
make_wave(void)
{
	for (int i = 0; i <= WAVE_SIZE; i++)
		wave[i] = sin(6.283185307179586 * i / turn);
}

typedef struct oscillator {
	double step;	/* how many steps of the wave a sample moves on */
	double strength;
	double position;	/* where in the wave the next sample is */
} oscillator_t;

static oscillator_t
oscillator(double frequency, double strength)
{
	return (oscillator_t){ frequency * turn / 48000.0, strength, 0.0 };
}

/*
 * Adds the next samples of an oscillator to buffer; between two steps of the
 * wave the value is on the line that joins them.
 */
static void
add_to(double buffer[SAMPLES], oscillator_t *o)
{
	double position = o->position;

	for (int i = 0; i < SAMPLES; i++) {
		int left = (int)position;
		double a = wave[left], b = wave[left + 1];
		double value = a + (b - a) * (position - left);

		buffer[i] += o->strength * value;
		position += o->step;
		if (position >= turn)
			position -= turn;
	}
	o->position = position;
}

/* The tone's frequency in hertz, read anew by every iteration. */
static volatile double tone_frequency = 440.0;

static int
benchmark(void)
{
	double base = tone_frequency, sum = 0.0;
	oscillator_t tone = oscillator(base, 1.0);
	oscillator_t harmonic = oscillator(3.0 * base, 0.3);

	for (int n = 0; n < BUFFERS; n++) {
		double buffer[SAMPLES] = { 0.0 };

		add_to(buffer, &tone);
		add_to(buffer, &harmonic);
		for (int i = 0; i < SAMPLES; i++)
			sum += fabs(buffer[i]);
	}
	return (int)(sum * 1000.0);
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
		fprintf(stderr, "usage: oscillator [ITERATIONS]\n");
		return 2;
	}
	make_wave();
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
