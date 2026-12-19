/*
 * Tak, ported from MLton's benchmark/tests/tak.sml.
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
 * Usage: tak [ITERATIONS]. Runs tak (33, 22, 11) ITERATIONS times
 * (default 1), prints the check value 22, or the first result that differs
 * from it, and exits 0 only when every run gave 22.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

static int
tak(int x, int y, int z)
{
	if (!(y < x))
		return z;
	return tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y));
}

/*
 * The arguments, read anew by every iteration: tak is pure, so with
 * constant arguments the compiler would make one call for the whole loop.
 */
static volatile int x0 = 33, y0 = 22, z0 = 11;

static int
doit(int n)
{
	for (; n > 0; n--) {
		int result = tak(x0, y0, z0);

		if (result != 22)
			return result;
	}
	return 22;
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
	if (end == argv[1] || *end != '\0' || errno != 0 || n < 1 ||
	    n > INT_MAX)
		return 0;
	return (int)n;
}

int
main(int argc, char *argv[])
{
	int n = count_argument(argc, argv);
	int result;

	if (n == 0) {
		fputs("usage: tak [ITERATIONS], a count from 1\n", stderr);
		return 2;
	}
	result = doit(n);

	printf("%d\n", result);
	return result == 22 ? 0 : 1;
}
