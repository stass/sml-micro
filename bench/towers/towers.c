/*
 * Towers, ported from Are We Fast Yet's Towers.java.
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
 * Usage: towers [INNER_ITERATIONS]. Runs the benchmark INNER_ITERATIONS
 * times (default 1), prints 8191, the number of moves, when every run
 * verifies, or -1 when one does not, and exits 0 only in the first case.
 * A disk placed on a smaller one, or taken from an empty pile, aborts,
 * where the original throws. The disks are freed at the end of each run.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct disk {
	int		 size;
	struct disk	*next;
} disk_t;

typedef struct towers {
	disk_t	*piles[3];
	int	 moves_done;
} towers_t;

static void
push_disk(towers_t *t, disk_t *disk, int pile)
{
	disk_t *top = t->piles[pile];

	if (top != NULL && disk->size >= top->size)
		abort();
	disk->next = top;
	t->piles[pile] = disk;
}

static disk_t *
pop_disk_from(towers_t *t, int pile)
{
	disk_t *top = t->piles[pile];

	if (top == NULL)
		abort();
	t->piles[pile] = top->next;
	top->next = NULL;
	return top;
}

static void
move_top_disk(towers_t *t, int from_pile, int to_pile)
{
	push_disk(t, pop_disk_from(t, from_pile), to_pile);
	t->moves_done++;
}

static void
build_tower_at(towers_t *t, int pile, int disks)
{
	for (int i = disks; i >= 0; i--) {
		disk_t *disk = malloc(sizeof(*disk));

		if (disk == NULL)
			abort();
		disk->size = i;
		disk->next = NULL;
		push_disk(t, disk, pile);
	}
}

static void
move_disks(towers_t *t, int disks, int from_pile, int to_pile)
{
	if (disks == 1)
		move_top_disk(t, from_pile, to_pile);
	else {
		int other_pile = (3 - from_pile) - to_pile;

		move_disks(t, disks - 1, from_pile, other_pile);
		move_top_disk(t, from_pile, to_pile);
		move_disks(t, disks - 1, other_pile, to_pile);
	}
}

static int
benchmark(void)
{
	towers_t t = { .piles = { NULL, NULL, NULL }, .moves_done = 0 };

	build_tower_at(&t, 0, 13);
	t.moves_done = 0;
	move_disks(&t, 13, 0, 1);
	for (int pile = 0; pile < 3; pile++) {
		while (t.piles[pile] != NULL)
			free(pop_disk_from(&t, pile));
	}
	return t.moves_done;
}

static int
inner_benchmark_loop(int n)
{
	for (; n > 0; n--) {
		if (benchmark() != 8191)
			return -1;
	}
	return 8191;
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
		fputs("usage: towers [ITERATIONS], a count from 1\n", stderr);
		return 2;
	}
	result = inner_benchmark_loop(n);

	printf("%d\n", result);
	return result == 8191 ? 0 : 1;
}
