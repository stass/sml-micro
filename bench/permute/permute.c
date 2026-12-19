/*
 * Permute, ported from Are We Fast Yet's Permute.java.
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
 * Usage: permute [INNER_ITERATIONS]. Runs the benchmark INNER_ITERATIONS
 * times (default 1), prints 720, the checksum, when every run verifies, or
 * -1 when one does not, and exits 0 only in the first case. Each run
 * allocates its array, as the original does, and frees it.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct permute {
	int	 count;
	int	 checksum;
	int	*v;
} permute_t;

static void
swap(permute_t *p, int i, int j)
{
	int tmp = p->v[i];

	p->v[i] = p->v[j];
	p->v[j] = tmp;
}

static void
permute(permute_t *p, int n)
{
	p->count++;
	if (n != 1) {
		permute(p, n - 1);
		for (int i = n - 2; i >= 0; i--) {
			swap(p, n - 1, i);
			permute(p, n - 1);
			swap(p, n - 1, i);
		}
	} else
		p->checksum = ((p->checksum * 31) + p->v[0]) & 65535;
}

static int
benchmark(permute_t *p)
{
	p->count = 0;
	p->checksum = 0;
	p->v = malloc(7 * sizeof(int));
	if (p->v == NULL)
		abort();
	for (int i = 0; i < 7; i++)
		p->v[i] = i;
	permute(p, 7);
	free(p->v);
	p->v = NULL;
	return p->checksum;
}

static int
inner_benchmark_loop(int n)
{
	permute_t p = { 0 };

	for (; n > 0; n--) {
		int result = benchmark(&p);

		if (!(result == 720 && p.count == 8660))
			return -1;
	}
	return 720;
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
		fputs("usage: permute [ITERATIONS], a count from 1\n", stderr);
		return 2;
	}
	result = inner_benchmark_loop(n);

	printf("%d\n", result);
	return result == 720 ? 0 : 1;
}
