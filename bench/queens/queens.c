/*
 * Queens, ported from Are We Fast Yet's Queens.java.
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
 * Usage: queens [INNER_ITERATIONS]. Runs the benchmark INNER_ITERATIONS
 * times (default 1), prints 20884, the checksum, when every run verifies,
 * or -1 when one does not, and exits 0 only in the first case. Each solve
 * allocates its four arrays, as the original does, and frees them.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct queens {
	bool	*free_maxs;
	bool	*free_rows;
	bool	*free_mins;
	int	*queen_rows;
	int	 count;
	int	 checksum;
} queens_t;

static void *
allocate(size_t size)
{
	void *p = malloc(size);

	if (p == NULL)
		abort();
	return p;
}

static bool
get_row_column(const queens_t *q, int r, int c)
{
	return q->free_rows[r] && q->free_maxs[c + r] &&
	    q->free_mins[c - r + 7];
}

static void
set_row_column(queens_t *q, int r, int c, bool v)
{
	q->free_rows[r] = v;
	q->free_maxs[c + r] = v;
	q->free_mins[c - r + 7] = v;
}

static bool
place_queen(queens_t *q, int c)
{
	q->count++;
	for (int r = 0; r < 8; r++) {
		if (get_row_column(q, r, c)) {
			q->queen_rows[r] = c;
			set_row_column(q, r, c, false);
			if (c == 7)
				return true;
			if (place_queen(q, c + 1))
				return true;
			set_row_column(q, r, c, true);
		}
	}
	return false;
}

static bool
solve(queens_t *q)
{
	bool result;

	q->free_rows = allocate(8 * sizeof(bool));
	for (int i = 0; i < 8; i++)
		q->free_rows[i] = true;
	q->free_maxs = allocate(16 * sizeof(bool));
	for (int i = 0; i < 16; i++)
		q->free_maxs[i] = true;
	q->free_mins = allocate(16 * sizeof(bool));
	for (int i = 0; i < 16; i++)
		q->free_mins[i] = true;
	q->queen_rows = allocate(8 * sizeof(int));
	for (int i = 0; i < 8; i++)
		q->queen_rows[i] = -1;
	result = place_queen(q, 0);
	q->checksum = ((((q->checksum * 31) + q->queen_rows[0]) * 31) +
	    q->queen_rows[7]) & 65535;
	free(q->free_rows);
	free(q->free_maxs);
	free(q->free_mins);
	free(q->queen_rows);
	return result;
}

static bool
benchmark(queens_t *q)
{
	bool result = true;

	q->count = 0;
	q->checksum = 0;
	for (int i = 0; i < 10; i++)
		result = result && solve(q);
	return result;
}

static bool
verify_result(const queens_t *q, bool result)
{
	return result && q->count == 1130 && q->checksum == 20884;
}

static int
inner_benchmark_loop(int n)
{
	queens_t q = { 0 };

	for (; n > 0; n--) {
		bool result = benchmark(&q);

		if (!verify_result(&q, result))
			return -1;
	}
	return 20884;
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
		fputs("usage: queens [ITERATIONS], a count from 1\n", stderr);
		return 2;
	}
	result = inner_benchmark_loop(n);

	printf("%d\n", result);
	return result == 20884 ? 0 : 1;
}
