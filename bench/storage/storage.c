/*
 * Storage, ported from Are We Fast Yet's Storage.java and som/Random.java.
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
 * Usage: storage [INNER_ITERATIONS]. Runs the benchmark INNER_ITERATIONS
 * times (default 1), prints 22420, the sum of the leaf lengths, when every
 * run verifies, or -1 when one does not, and exits 0 only in the first
 * case. A node is an array of pointers: a leaf's are null, an inner
 * node's point to its four children. Each run frees its tree at its end.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

/* AWFY's random generator: a seed advanced on each call. */
static int
next(int *seed)
{
	*seed = ((*seed * 1309) + 13849) & 65535;
	return *seed;
}

typedef struct storage {
	int	count;
	int	leaf_sum;
} storage_t;

static void **
build_tree_depth(storage_t *s, int depth, int *random)
{
	void **arr;

	s->count++;
	if (depth == 1) {
		int len = next(random) % 10 + 1;

		arr = calloc((size_t)len, sizeof(void *));
		if (arr == NULL)
			abort();
		s->leaf_sum += len;
		return arr;
	}
	arr = calloc(4, sizeof(void *));
	if (arr == NULL)
		abort();
	for (int i = 0; i < 4; i++)
		arr[i] = build_tree_depth(s, depth - 1, random);
	return arr;
}

static void
free_tree(void **arr, int depth)
{
	if (depth > 1) {
		for (int i = 0; i < 4; i++)
			free_tree(arr[i], depth - 1);
	}
	free(arr);
}

static int
benchmark(storage_t *s)
{
	int random = 74755;

	s->count = 0;
	s->leaf_sum = 0;
	free_tree(build_tree_depth(s, 7, &random), 7);
	return s->leaf_sum;
}

static int
inner_benchmark_loop(int n)
{
	storage_t s = { 0 };

	for (; n > 0; n--) {
		int result = benchmark(&s);

		if (!(result == 22420 && s.count == 5461))
			return -1;
	}
	return 22420;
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
		fputs("usage: storage [ITERATIONS], a count from 1\n", stderr);
		return 2;
	}
	result = inner_benchmark_loop(n);

	printf("%d\n", result);
	return result == 22420 ? 0 : 1;
}
