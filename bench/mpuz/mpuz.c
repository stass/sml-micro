/*
 * mpuz, ported from MLton's benchmark/tests/mpuz.sml, written by Stephen
 * Weeks, loosely after a solution by Laurent Vaucher.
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
 * Usage: mpuz [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 2841, or the first result that differs from it, and
 * exits 0 only when every run gave the check value. One iteration solves the
 * multiplication puzzle AB * CD = AABC, whose rows are EDC and AAD, by
 * trying every assignment of digits to its letters.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 2841 };

typedef struct puzzle {
	const char *a, *b, *c, *d, *e;
	char letters[27];		/* the letters used, ending in 0 */
	int letter_values[256];
	bool taken[10];			/* values some letter has */
	int found;
} puzzle_t;

static int
letter_value(const puzzle_t *p, char c)
{
	return p->letter_values[(unsigned char)c];
}

static int
string_value(const puzzle_t *p, const char *s)
{
	int v = 0;

	for (; *s != '\0'; s++)
		v = v * 10 + letter_value(p, *s);
	return v;
}

static void
test_ok(puzzle_t *p)
{
	int b0 = letter_value(p, p->b[1]);
	int b1 = letter_value(p, p->b[0]);
	int a = string_value(p, p->a);
	int b = string_value(p, p->b);
	int c = string_value(p, p->c);
	int d = string_value(p, p->d);
	int e = string_value(p, p->e);

	if (a * b0 == c && a * b1 == d && a * b == e && c + d * 10 == e)
		p->found += string_value(p, p->letters);
}

/* Tries all assignments of values to letters. */
static void
loop(puzzle_t *p, const char *letters)
{
	if (*letters == '\0') {
		test_ok(p);
		return;
	}
	for (int v = 0; v < 10; v++) {
		if (p->taken[v])
			continue;
		p->taken[v] = true;
		p->letter_values[(unsigned char)*letters] = v;
		loop(p, letters + 1);
		p->taken[v] = false;
	}
}

/*
 * Solves the multiplication a * b, where c is a times b's last letter, d is
 * a times b's first letter and e the product. Returns the sum over the
 * solutions of the letters' values read as one decimal number, the letter
 * met last first.
 */
static int
solve(const char *a, const char *b, const char *c, const char *d,
    const char *e)
{
	puzzle_t p = { .a = a, .b = b, .c = c, .d = d, .e = e };
	const char *const rows[] = { a, b, c, d, e };

	for (int i = 0; i < 5; i++) {
		for (const char *s = rows[i]; *s != '\0'; s++) {
			if (strchr(p.letters, *s) != NULL)
				continue;
			memmove(p.letters + 1, p.letters, strlen(p.letters));
			p.letters[0] = *s;
		}
	}
	loop(&p, p.letters);
	return p.found;
}

/* The first factor, read anew by every iteration. */
static const char *volatile factor = "AB";

static int
benchmark(void)
{
	return solve(factor, "CD", "EDC", "AAD", "AABC");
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
		fprintf(stderr, "usage: mpuz [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
