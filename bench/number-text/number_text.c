/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * number-text: integers and real numbers written as text and read back.
 *
 * Usage: number-text [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 4123, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration writes and reads COUNT integers, and as many real numbers in
 * two forms, and takes a checksum of the integers and of the texts of fixed
 * form. The other form is each language's own, so only the value it reads
 * back as is checked.
 */

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 4123, COUNT = 200, TEXT_SIZE = 32 };

/* The numbers of 31 bits of a pseudorandom sequence. */
static int
next_random(uint32_t *state)
{
	*state = *state * 1103515245 + 12345;
	return (int)(*state >> 1);
}

static int
mix(int sum, int x)
{
	int term = x % 65521;

	return (sum * 31 + (term < 0 ? term + 65521 : term)) % 65521;
}

static int
mix_text(int sum, const char *text)
{
	for (size_t i = 0; text[i] != '\0'; i++)
		sum = mix(sum, text[i]);
	return sum;
}

static bool
is_digit(char c)
{
	return c >= '0' && c <= '9';
}

/*
 * Reads a decimal number: a sign or none, digits, a point with more digits or
 * none, and an exponent of ten or none. With 15 digits or fewer and a power
 * of ten of the table, both are exact, so one operation gives the nearest
 * double. False for anything else.
 */
static bool
read_real(const char *text, double *result)
{
	static const double powers[] = {1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6,
	    1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15};
	bool negative = *text == '~';
	double value = 0.0;
	long power = 0;
	int read = 0;

	if (negative)
		text++;
	for (; is_digit(*text); text++, read++)
		value = value * 10.0 + (*text - '0');
	if (*text == '.') {
		for (text++; is_digit(*text); text++, read++, power--)
			value = value * 10.0 + (*text - '0');
	}
	if (*text == 'e') {
		char *end;
		long exponent = strtol(text + 1, &end, 10);

		if (exponent < -100 || exponent > 100)
			return false;
		if (end == text + 1)
			return false;
		text = end;
		power += exponent;
	}
	if (read == 0 || read > 15 || power < -15 || power > 15 ||
	    *text != '\0')
		return false;
	value = power < 0 ? value / powers[-power] : value * powers[power];
	*result = negative ? -value : value;
	return true;
}

/* Reads an integer with ~ for a sign; false for anything else. */
static bool
read_integer(const char *text, int *result)
{
	bool negative = *text == '~';
	const char *digits = negative ? text + 1 : text;
	char *end;
	long value;

	if (!is_digit(*digits))
		return false;
	errno = 0;
	value = strtol(digits, &end, 10);
	if (errno != 0 || *end != '\0' || value > INT_MAX)
		return false;
	*result = negative ? (int)-value : (int)value;
	return true;
}

/* A number is written with ~ for a sign, as the SMLMicro program does. */
static void
write_integer(char text[TEXT_SIZE], int x)
{
	snprintf(text, TEXT_SIZE, "%s%d", x < 0 ? "~" : "", abs(x));
}

static void
write_fixed(char text[TEXT_SIZE], double x)
{
	snprintf(text, TEXT_SIZE, "%s%.3f", signbit(x) ? "~" : "", fabs(x));
}

/* At most twelve digits, no more than the value needs. */
static void
write_shortest(char text[TEXT_SIZE], double x)
{
	snprintf(text, TEXT_SIZE, "%s%.12g", signbit(x) ? "~" : "", fabs(x));
}

/* An integer of any size, more often a small one. */
static int
integer(uint32_t *state)
{
	int shift = next_random(state) % 31;
	int x = next_random(state) >> shift;

	return next_random(state) % 2 == 0 ? x : -x;
}

/* The check value of the texts, or a negative number for a wrong value. */
static int
benchmark(void)
{
	uint32_t state = 42;
	char text[TEXT_SIZE];
	int sum = 0;

	for (int i = 0; i < COUNT; i++) {
		int x = integer(&state);
		int y;

		write_integer(text, x);
		if (!read_integer(text, &y))
			return -1;
		if (y != x)
			return -2;
		sum = mix(mix_text(sum, text), y);
	}
	for (int i = 0; i < COUNT; i++) {
		/* Three decimal places: each form keeps the number whole. */
		double x = integer(&state) % 100000000 / 1000.0;
		char shortest[TEXT_SIZE];
		double y, z;

		write_fixed(text, x);
		write_shortest(shortest, x);
		if (!read_real(text, &y) || !read_real(shortest, &z))
			return -4;
		if (x != y || x != z)
			return -3;
		sum = mix_text(sum, text);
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
		fprintf(stderr, "usage: number-text [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
