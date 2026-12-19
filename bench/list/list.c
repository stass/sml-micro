/*
 * List, ported from Are We Fast Yet's List.java.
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
 * A list-based version of tak. Usage: list [INNER_ITERATIONS]. Runs the
 * benchmark INNER_ITERATIONS times (default 1), prints 65, the result's
 * length plus its sum, when every run verifies, or -1 when one does not,
 * and exits 0 only in the first case. The three lists made by a run are
 * freed at its end; tak only shares them.
 */

#include <errno.h>
#include <limits.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct element {
	int			 val;
	struct element		*next;
} element_t;

static int
sum(const element_t *e)
{
	return e->next == NULL ? e->val : e->val + sum(e->next);
}

static int
length(const element_t *e)
{
	return e->next == NULL ? 1 : 1 + length(e->next);
}

static element_t *
make_list(int len)
{
	element_t *e;

	if (len == 0)
		return NULL;
	e = malloc(sizeof(*e));
	if (e == NULL)
		abort();
	e->val = len;
	e->next = make_list(len - 1);
	return e;
}

static void
free_list(element_t *e)
{
	while (e != NULL) {
		element_t *next = e->next;

		free(e);
		e = next;
	}
}

static int
is_shorter_than(const element_t *x, const element_t *y)
{
	const element_t *x_tail = x;
	const element_t *y_tail = y;

	while (y_tail != NULL) {
		if (x_tail == NULL)
			return 1;
		x_tail = x_tail->next;
		y_tail = y_tail->next;
	}
	return 0;
}

static const element_t *
tak(int *tak_count, const element_t *x, const element_t *y,
    const element_t *z)
{
	*tak_count += 1;
	if (is_shorter_than(y, x)) {
		/* The original's null pointer exception; a correct run never gets here. */
		if (x == NULL || y == NULL || z == NULL)
			abort();
		return tak(tak_count, tak(tak_count, x->next, y, z),
		    tak(tak_count, y->next, z, x),
		    tak(tak_count, z->next, x, y));
	}
	return z;
}

static int
benchmark(int *tak_count)
{
	element_t *x, *y, *z;
	const element_t *result;
	int value;

	*tak_count = 0;
	x = make_list(15);
	y = make_list(10);
	z = make_list(6);
	result = tak(tak_count, x, y, z);
	value = length(result) + sum(result);
	free_list(x);
	free_list(y);
	free_list(z);
	return value;
}

static int
inner_benchmark_loop(int n)
{
	int tak_count = 0;

	for (; n > 0; n--) {
		int result = benchmark(&tak_count);

		if (!(result == 65 && tak_count == 2809))
			return -1;
	}
	return 65;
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
		fputs("usage: list [ITERATIONS], a count from 1\n", stderr);
		return 2;
	}
	result = inner_benchmark_loop(n);

	printf("%d\n", result);
	return result == 65 ? 0 : 1;
}
