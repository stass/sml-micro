/*
 * psdes-random, ported from MLton's benchmark/tests/psdes-random.sml,
 * written by Stephen Weeks after page 302 of Numerical Recipes in C.
 *
 * Copyright (C) 1999-2025 Henry Cejtin, Matthew Fluet, Suresh
 *    Jagannathan, and Stephen Weeks.
 * Copyright (C) 1997-2000 by the NEC Research Institute
 *
 * Permission to use, copy, modify, and distribute this software and its
 * documentation for any purpose and without fee is hereby granted,
 * provided that the above copyright notice appear in all copies and that
 * both the copyright notice and this permission notice and warranty
 * disclaimer appear in supporting documentation, and that the name of
 * the above copyright holders, or their entities, not be used in
 * advertising or publicity pertaining to distribution of the software
 * without specific, written prior permission.
 *
 * The above copyright holders disclaim all warranties with regard to
 * this software, including all implied warranties of merchantability and
 * fitness. In no event shall the above copyright holders be liable for
 * any special, indirect or consequential damages or any damages
 * whatsoever resulting from loss of use, data or profits, whether in an
 * action of contract, negligence or other tortious action, arising out
 * of or in connection with the use or performance of this software.
 *
 * Usage: psdes-random [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 329601077, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration adds the first 5,000 numbers of a random number generator,
 * modulo 2^32, and reads the sum as a signed number.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 329601077 };

enum { NITER = 4 };

static const uint32_t c1[NITER] = {
	0xbaa96887, 0x1e17d32c, 0x03bdcd3c, 0x0f33d1b2
};
static const uint32_t c2[NITER] = {
	0x4b0f3b58, 0xe874f0c3, 0x6955c5a6, 0x55a7ca46
};

static uint32_t
reverse(uint32_t w)
{
	return w >> 16 | w << 16;
}

static void
psdes(uint32_t *lword, uint32_t *irword)
{
	for (int i = 0; i < NITER; i++) {
		uint32_t ia = *irword ^ c1[i];
		uint32_t itmpl = ia & 0xffff;
		uint32_t itmph = ia >> 16;
		uint32_t ib = itmpl * itmpl + ~(itmph * itmph);
		uint32_t next = *lword ^
		    (itmpl * itmph + (c2[i] ^ reverse(ib)));

		*lword = *irword;
		*irword = next;
	}
}

typedef struct generator {
	uint32_t lword, irword;
	bool need_to;
} generator_t;

static uint32_t
word(generator_t *g)
{
	if (g->need_to) {
		psdes(&g->lword, &g->irword);
		g->need_to = false;
		return g->lword;
	}
	g->need_to = true;
	return g->irword;
}

/* The sum of the first n numbers. */
static uint32_t
sum(int n)
{
	generator_t g = { 13, 14, true };
	uint32_t w = 0;

	for (; n > 0; n--)
		w += word(&g);
	return w;
}

/* How many numbers, read anew by every iteration. */
static volatile int numbers = 5000;

static int
benchmark(void)
{
	return (int)sum(numbers);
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
		fprintf(stderr, "usage: psdes-random [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
