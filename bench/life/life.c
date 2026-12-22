/*
 * Life, ported from the SML/NJ benchmark suite's programs/life, which is
 * from Reade's book.
 *
 * COPYRIGHT (c) 2021 The Fellowship of SML/NJ (https://smlnj.org)
 * All rights reserved.
 *
 * Copyright (c) 2024, Standard ML of New Jersey
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * 1. Redistributions of source code must retain the above copyright notice, this
 *    list of conditions and the following disclaimer.
 *
 * 2. Redistributions in binary form must reproduce the above copyright notice,
 *    this list of conditions and the following disclaimer in the documentation
 *    and/or other materials provided with the distribution.
 *
 * 3. Neither the name of the copyright holder nor the names of its
 *    contributors may be used to endorse or promote products derived from
 *    this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
 * CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: life [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 27271, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration runs
 * 10 generations of a glider gun and takes a checksum of the live cells.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 27271 };

typedef struct cell {
	int x, y;
	const struct cell *next;
} cell_t;

/*
 * The cells of a run, taken from blocks in order and released together at
 * its end: the program shares list tails, so no one list owns a cell.
 */
enum { BLOCK_CELLS = 4096 };

typedef struct block {
	struct block *next;
	cell_t cells[BLOCK_CELLS];
} block_t;

static block_t *blocks;
static size_t used = BLOCK_CELLS;

static const cell_t *
cons(int x, int y, const cell_t *next)
{
	cell_t *cell;

	if (used == BLOCK_CELLS) {
		block_t *block = malloc(sizeof(*block));

		if (block == NULL)
			abort();
		block->next = blocks;
		blocks = block;
		used = 0;
	}
	cell = &blocks->cells[used++];
	*cell = (cell_t){ x, y, next };
	return cell;
}

static void
release_cells(void)
{
	while (blocks != NULL) {
		block_t *next = blocks->next;

		free(blocks);
		blocks = next;
	}
	used = BLOCK_CELLS;
}

static const cell_t *
rev(const cell_t *l)
{
	const cell_t *r = NULL;

	for (; l != NULL; l = l->next)
		r = cons(l->x, l->y, r);
	return r;
}

static const cell_t *
append(const cell_t *a, const cell_t *b)
{
	for (a = rev(a); a != NULL; a = a->next)
		b = cons(a->x, a->y, b);
	return b;
}

static bool
member(const cell_t *l, const cell_t *a)
{
	for (; l != NULL; l = l->next) {
		if (l->x == a->x && l->y == a->y)
			return true;
	}
	return false;
}

static bool
lexless(const cell_t *a, const cell_t *b)
{
	return a->x < b->x || (a->x == b->x && a->y < b->y);
}

/* A test of a cell, with the value it captured. */
typedef struct test {
	bool (*holds)(const void *, const cell_t *);
	const void *captured;
} test_t;

static const cell_t *
filter(test_t p, const cell_t *l)
{
	const cell_t *r = NULL;

	for (; l != NULL; l = l->next) {
		if (p.holds(p.captured, l))
			r = cons(l->x, l->y, r);
	}
	return rev(r);
}

static bool
is_member(const void *l, const cell_t *c)
{
	return member(l, c);
}

static bool
is_not_member(const void *l, const cell_t *c)
{
	return !member(l, c);
}

static bool
is_less(const void *than, const cell_t *c)
{
	return lexless(c, than);
}

static bool
is_greater(const void *than, const cell_t *c)
{
	return lexless(than, c);
}

static int
length(const cell_t *l)
{
	int n = 0;

	for (; l != NULL; l = l->next)
		n++;
	return n;
}

/* The set of l's cells in order, by quicksort. */
static const cell_t *
lexordset(const cell_t *l)
{
	const cell_t *less, *greater;

	if (l == NULL)
		return NULL;
	less = lexordset(filter((test_t){ is_less, l }, l->next));
	greater = lexordset(filter((test_t){ is_greater, l }, l->next));
	return append(less, cons(l->x, l->y, greater));
}

/* The cells that occur exactly 3 times in l. */
static const cell_t *
occurs3(const cell_t *l)
{
	const cell_t *over = NULL, *x3 = NULL, *x2 = NULL, *x1 = NULL;

	for (; l != NULL; l = l->next) {
		if (member(over, l))
			continue;
		if (member(x3, l))
			over = cons(l->x, l->y, over);
		else if (member(x2, l))
			x3 = cons(l->x, l->y, x3);
		else if (member(x1, l))
			x2 = cons(l->x, l->y, x2);
		else
			x1 = cons(l->x, l->y, x1);
	}
	return filter((test_t){ is_not_member, over }, x3);
}

static const cell_t *
neighbors(const cell_t *c)
{
	const cell_t *l = NULL;

	for (int i = 1; i >= -1; i--) {
		for (int j = 1; j >= -1; j--) {
			if (i != 0 || j != 0)
				l = cons(c->x + i, c->y + j, l);
		}
	}
	return l;
}

static const cell_t *
next_generation(const cell_t *living)
{
	const test_t alive = { is_member, living };
	const test_t dead = { is_not_member, living };
	const cell_t *survivors = NULL, *fresh = NULL;

	for (const cell_t *c = living; c != NULL; c = c->next) {
		int live = length(filter(alive, neighbors(c)));

		if (live == 2 || live == 3)
			survivors = cons(c->x, c->y, survivors);
	}
	for (const cell_t *c = living; c != NULL; c = c->next) {
		const cell_t *n = filter(dead, neighbors(c));

		for (; n != NULL; n = n->next)
			fresh = cons(n->x, n->y, fresh);
	}
	return lexordset(append(rev(survivors), occurs3(fresh)));
}

/* A glider gun, in order. */
static const int gun[][2] = {
	{2,20},{3,19},{3,21},{4,18},{4,22},{4,23},{4,32},{5,7},{5,8},{5,18},
	{5,22},{5,23},{5,29},{5,30},{5,31},{5,32},{5,36},{6,7},{6,8},{6,18},
	{6,22},{6,23},{6,28},{6,29},{6,30},{6,31},{6,36},{7,19},{7,21},{7,28},
	{7,31},{7,40},{7,41},{8,20},{8,28},{8,29},{8,30},{8,31},{8,40},{8,41},
	{9,29},{9,30},{9,31},{9,32}
};

/* A checksum of the live cells, which are in order. */
static int
benchmark(void)
{
	const cell_t *cells = NULL;
	int sum = 0;

	for (size_t i = sizeof(gun) / sizeof(gun[0]); i-- > 0;)
		cells = cons(gun[i][0], gun[i][1], cells);
	for (int i = 0; i < 10; i++)
		cells = next_generation(cells);
	for (; cells != NULL; cells = cells->next)
		sum = (sum * 31 + cells->x * 64 + cells->y) % 65521;
	release_cells();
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
		fprintf(stderr, "usage: life [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
