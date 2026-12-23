/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * astar: shortest paths over a grid with walls, by A*.
 *
 * Usage: astar [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 7482, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration makes a grid, finds the paths between its corners and takes a
 * checksum of their lengths and of the nodes the searches settled.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

/* A grid of SIDE by SIDE nodes. */
enum { CHECK = 7482, SIDE = 32, NODES = SIDE * SIDE };

/* Where a node stands in a search. */
typedef enum { UNSEEN, OPEN, SETTLED } standing_t;

/*
 * steps is the length of the shortest path found so far from the start,
 * whose last step came from the node from.
 */
typedef struct node {
	int x, y;
	bool wall;
	standing_t standing;
	int steps;
	struct node *from;
} node_t;

/*
 * The nodes to settle next: a heap of entries, the least cost first. A node
 * whose cost falls while it waits is added again; the entry with the old cost
 * comes up after it is settled and is passed over. A node enters the queue at
 * most once from each neighbor.
 */
enum { ENTRIES = 4 * NODES + 1 };

typedef struct entry {
	int cost;
	node_t *node;
} entry_t;

typedef struct queue {
	entry_t entries[ENTRIES];
	int size;
} queue_t;

static int
next_random(int *state)
{
	*state = (*state * 3877 + 29573) % 139968;
	return *state;
}

/* The nodes row by row, one of four a wall. No corner is a wall. */
static void
make_grid(node_t grid[NODES], int *state)
{
	for (int i = 0; i < NODES; i++) {
		int x = i % SIDE;
		int y = i / SIDE;
		bool corner = (x == 0 || x == SIDE - 1) &&
		    (y == 0 || y == SIDE - 1);

		grid[i] = (node_t){.x = x, .y = y,
		    .wall = next_random(state) < 139968 / 4 && !corner};
	}
}

static void
add(queue_t *queue, entry_t entry)
{
	entry_t *entries = queue->entries;
	int i = queue->size++;

	while (i > 0 && entries[(i - 1) / 2].cost > entry.cost) {
		entries[i] = entries[(i - 1) / 2];
		i = (i - 1) / 2;
	}
	entries[i] = entry;
}

/* Takes the entry of the least cost out of a queue that has one. */
static entry_t
take_least(queue_t *queue)
{
	entry_t *entries = queue->entries;
	entry_t least = entries[0];
	entry_t moved = entries[--queue->size];
	int i = 0;

	for (;;) {
		int child = 2 * i + 1;

		if (child + 1 < queue->size &&
		    entries[child + 1].cost < entries[child].cost)
			child++;
		if (child >= queue->size || entries[child].cost >= moved.cost)
			break;
		entries[i] = entries[child];
		i = child;
	}
	entries[i] = moved;
	return least;
}

/* No path between two nodes is shorter. */
static int
at_least(const node_t *node, const node_t *goal)
{
	return abs(node->x - goal->x) + abs(node->y - goal->y);
}

static void
reach(queue_t *queue, node_t *node, int length, node_t *last,
    const node_t *goal)
{
	if (node->standing == SETTLED || (node->standing == UNSEEN && node->wall) ||
	    (node->standing == OPEN && length >= node->steps))
		return;
	node->standing = OPEN;
	node->steps = length;
	node->from = last;
	add(queue, (entry_t){.cost = length + at_least(node, goal),
	    .node = node});
}

/*
 * The length of the shortest path between two nodes, -1 if there is none;
 * *settled becomes the number of nodes the search settled.
 */
static int
search(node_t grid[NODES], node_t *start, const node_t *goal, int *settled)
{
	queue_t *queue = malloc(sizeof(*queue));
	int length = -1;

	if (queue == NULL)
		abort();
	queue->size = 0;
	*settled = 0;
	for (int i = 0; i < NODES; i++) {
		grid[i].standing = UNSEEN;
		grid[i].steps = 0;
		grid[i].from = NULL;
	}
	start->standing = OPEN;
	add(queue, (entry_t){.cost = at_least(start, goal), .node = start});
	while (queue->size > 0) {
		node_t *node = take_least(queue).node;

		if (node->standing == SETTLED)
			continue;
		node->standing = SETTLED;
		++*settled;
		if (node == goal) {
			length = 0;
			for (; node->from != NULL; node = node->from)
				length++;
			break;
		}
		if (node->x > 0)
			reach(queue, node - 1, node->steps + 1, node, goal);
		if (node->x < SIDE - 1)
			reach(queue, node + 1, node->steps + 1, node, goal);
		if (node->y > 0)
			reach(queue, node - SIDE, node->steps + 1, node, goal);
		if (node->y < SIDE - 1)
			reach(queue, node + SIDE, node->steps + 1, node, goal);
	}
	free(queue);
	return length;
}

static int
benchmark(void)
{
	/* The numbers of the corners that each path starts and ends at. */
	enum { TOP_LEFT = 0, TOP_RIGHT = SIDE - 1,
	    BOTTOM_LEFT = NODES - SIDE, BOTTOM_RIGHT = NODES - 1 };
	static const int paths[][2] = {
		{TOP_LEFT, BOTTOM_RIGHT}, {TOP_RIGHT, BOTTOM_LEFT},
		{BOTTOM_LEFT, BOTTOM_RIGHT},
	};
	node_t *grid = malloc(NODES * sizeof(*grid));
	int state = 42;
	int sum = 0;

	if (grid == NULL)
		abort();
	make_grid(grid, &state);
	for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
		int settled;
		int length = search(grid, &grid[paths[i][0]],
		    &grid[paths[i][1]], &settled);

		sum = ((sum * 31 + length) * 31 + settled) % 65521;
	}
	free(grid);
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
		fprintf(stderr, "usage: astar [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
