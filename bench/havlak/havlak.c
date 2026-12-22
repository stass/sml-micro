/*
 * Havlak's loop finder, ported from the Are We Fast Yet suite's version (its
 * Java port) and changed: it is written anew in this language, on a smaller
 * graph. The notice of the loop finder, the graph and the builder:
 *
 * Copyright 2011 Google Inc.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * The notices of the benchmark's shape and of the suite's vector, set and
 * dictionary, over the same terms:
 *
 * Copyright (c) 2001-2016 Stefan Marr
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
 * Usage: havlak [ITERATIONS]. Builds a control flow graph and finds its
 * loops, ITERATIONS times (default 1), prints the check value 1650525,
 * 10000 times the number of loops plus the number of blocks, or the first
 * result that differs from it, and exits 0 only when every run gave the check
 * value.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 1650525 };

/*
 * The shape of the graph: trees of loops in a row, the outer loops of each,
 * and the loops with two diamonds in each outer one.
 */
enum { PARALLEL_TREES = 2, OUTER_LOOPS = 5, INNER_LOOPS = 5 };

/*
 * How often the loops of the graph are found: into the loop structure that is
 * checked, DUMMY_LOOPS times those of the first few blocks and once those of
 * the whole graph; and FIND_LOOP_ITERATIONS times those of the whole graph
 * into a structure of their own.
 */
enum { DUMMY_LOOPS = 1, FIND_LOOP_ITERATIONS = 5 };

/* An array of count zeroed elements. */
static void *
allocate(int count, size_t size)
{
	void *p = calloc((size_t)count, size);

	if (p == NULL)
		abort();
	return p;
}

/*
 * The suite's growable vector, of pointers it does not own. Taking the first
 * element off leaves its place empty; the storage is made by the first
 * append, with initial places or DEFAULT_CAPACITY, and doubles when full.
 */
typedef struct {
	void **storage;
	int initial, capacity;
	int first, last;
} growable_t;

enum { DEFAULT_CAPACITY = 10 };

/* The capacity of a vector whose storage of capacity places is full. */
static int
grown(int initial, int capacity)
{
	if (capacity > 0)
		return 2 * capacity;
	return initial > 0 ? initial : DEFAULT_CAPACITY;
}

static void
append(growable_t *v, void *x)
{
	if (v->last == v->capacity) {
		void **old = v->storage;
		size_t used = (size_t)v->last * sizeof(old[0]);

		v->capacity = grown(v->initial, v->capacity);
		v->storage = allocate(v->capacity, sizeof(old[0]));
		if (used > 0)
			memcpy(v->storage, old, used);
		free(old);
	}
	v->storage[v->last++] = x;
}

static int
size(const growable_t *v)
{
	return v->last - v->first;
}

/* The first element, taken off, or NULL when there is none. */
static void *
remove_first(growable_t *v)
{
	return v->first == v->last ? NULL : v->storage[v->first++];
}

static bool
contains(const growable_t *v, const void *x)
{
	for (int i = v->first; i < v->last; i++) {
		if (v->storage[i] == x)
			return true;
	}
	return false;
}

/* The suite's identity set: a vector whose elements differ. */
static void
add(growable_t *set, void *x)
{
	if (!contains(set, x))
		append(set, x);
}

/* The same vector and set of integers. */
typedef struct {
	int *storage;
	int capacity;
	int last;
} integers_t;

static void
append_integer(integers_t *v, int x)
{
	if (v->last == v->capacity) {
		int *old = v->storage;
		size_t used = (size_t)v->last * sizeof(old[0]);

		v->capacity = grown(0, v->capacity);
		v->storage = allocate(v->capacity, sizeof(old[0]));
		if (used > 0)
			memcpy(v->storage, old, used);
		free(old);
	}
	v->storage[v->last++] = x;
}

static void
add_integer(integers_t *set, int x)
{
	for (int i = 0; i < set->last; i++) {
		if (set->storage[i] == x)
			return;
	}
	append_integer(set, x);
}

/* A basic block; its name is an index. */
typedef struct {
	int name;
	growable_t in_edges, out_edges;
} block_t;

/*
 * The suite's identity dictionary, here from blocks to integers: buckets of
 * linked entries, twice as many once there are more entries than buckets.
 */
typedef struct entry {
	uint32_t hash;
	const block_t *key;
	int value;
	struct entry *next;
} entry_t;

typedef struct {
	entry_t **buckets;
	int length;
	int count;
} dictionary_t;

enum { INITIAL_BUCKETS = 16 };

static dictionary_t
new_dictionary(void)
{
	return (dictionary_t){
		.buckets = allocate(INITIAL_BUCKETS, sizeof(entry_t *)),
		.length = INITIAL_BUCKETS,
	};
}

static void
free_dictionary(dictionary_t *d)
{
	for (int i = 0; i < d->length; i++) {
		entry_t *e = d->buckets[i];

		while (e != NULL) {
			entry_t *next = e->next;

			free(e);
			e = next;
		}
	}
	free(d->buckets);
}

static uint32_t
hash_of(const block_t *key)
{
	uint32_t h = (uint32_t)key->name;

	return h ^ h >> 16;
}

static uint32_t
bucket_index(const dictionary_t *d, uint32_t hash)
{
	return (uint32_t)(d->length - 1) & hash;
}

/* The value of key, or absent. */
static int
look_up(const dictionary_t *d, const block_t *key, int absent)
{
	uint32_t hash = hash_of(key);
	const entry_t *e = d->buckets[bucket_index(d, hash)];

	for (; e != NULL; e = e->next) {
		if (e->hash == hash && e->key == key)
			return e->value;
	}
	return absent;
}

/*
 * Doubles the buckets. The entries of each go to the bucket of the same index
 * or to the one as far above it as there were buckets, in order.
 */
static void
resize(dictionary_t *d)
{
	entry_t **old = d->buckets;
	int old_length = d->length;

	d->length = 2 * old_length;
	d->buckets = allocate(d->length, sizeof(old[0]));
	for (int i = 0; i < old_length; i++) {
		entry_t **low = &d->buckets[i];
		entry_t **high = &d->buckets[i + old_length];

		for (entry_t *e = old[i]; e != NULL; e = e->next) {
			if ((e->hash & (uint32_t)old_length) == 0) {
				*low = e;
				low = &e->next;
			} else {
				*high = e;
				high = &e->next;
			}
		}
		*low = NULL;
		*high = NULL;
	}
	free(old);
}

static void
insert(dictionary_t *d, const block_t *key, int value)
{
	uint32_t hash = hash_of(key);
	entry_t **link = &d->buckets[bucket_index(d, hash)];
	entry_t *e;

	for (; *link != NULL; link = &(*link)->next) {
		if ((*link)->hash == hash && (*link)->key == key) {
			(*link)->value = value;
			return;
		}
	}
	e = allocate(1, sizeof(*e));
	*e = (entry_t){ .hash = hash, .key = key, .value = value };
	*link = e;
	d->count++;
	if (d->count > d->length)
		resize(d);
}

/* An edge of the graph. */
typedef struct {
	block_t *from, *to;
} edge_t;

/*
 * The control flow graph, which owns its blocks and its edges. The blocks
 * are in the order of their names; it starts at the first.
 */
typedef struct {
	growable_t blocks, edges;
} graph_t;

static void
free_graph(graph_t *graph)
{
	block_t *block;
	edge_t *edge;

	while ((block = remove_first(&graph->blocks)) != NULL) {
		free(block->in_edges.storage);
		free(block->out_edges.storage);
		free(block);
	}
	while ((edge = remove_first(&graph->edges)) != NULL)
		free(edge);
	free(graph->blocks.storage);
	free(graph->edges.storage);
}

/* The block of that name, made if it is new; names are given in order. */
static block_t *
create_node(graph_t *graph, int name)
{
	block_t *block;

	if (name < size(&graph->blocks))
		return graph->blocks.storage[name];
	block = allocate(1, sizeof(*block));
	*block = (block_t){
		.name = name, .in_edges.initial = 2, .out_edges.initial = 2,
	};
	append(&graph->blocks, block);
	return block;
}

static void
connect(graph_t *graph, int from, int to)
{
	edge_t *edge = allocate(1, sizeof(*edge));

	edge->from = create_node(graph, from);
	edge->to = create_node(graph, to);
	append(&edge->from->out_edges, edge->to);
	append(&edge->to->in_edges, edge->from);
	append(&graph->edges, edge);
}

/*
 * A loop: its basic blocks, the loops directly inside it and the one around
 * it. As in the original, a loop is the root when its nesting level was set
 * to 0.
 */
typedef struct loop {
	int counter;
	const block_t *header;
	bool reducible;
	growable_t blocks, children;
	struct loop *parent;
	bool is_root;
	int nesting_level, depth_level;
} loop_t;

/* The loops found, which it owns; the first is an artificial root of all. */
typedef struct {
	loop_t *root;
	growable_t loops;
} forest_t;

static loop_t *
create_loop(forest_t *forest, block_t *header, bool reducible)
{
	loop_t *loop = allocate(1, sizeof(*loop));

	*loop = (loop_t){
		.counter = size(&forest->loops), .header = header,
		.reducible = reducible,
	};
	if (header != NULL)
		append(&loop->blocks, header);
	append(&forest->loops, loop);
	return loop;
}

static void
set_parent(loop_t *child, loop_t *around)
{
	child->parent = around;
	add(&around->children, child);
}

static void
set_nesting_level(loop_t *loop, int level)
{
	loop->nesting_level = level;
	if (level == 0)
		loop->is_root = true;
}

static forest_t
new_forest(void)
{
	forest_t forest = { 0 };

	forest.root = create_loop(&forest, NULL, true);
	set_nesting_level(forest.root, 0);
	return forest;
}

static void
free_forest(forest_t *forest)
{
	loop_t *loop;

	while ((loop = remove_first(&forest->loops)) != NULL) {
		free(loop->blocks.storage);
		free(loop->children.storage);
		free(loop);
	}
	free(forest->loops.storage);
}

static void
set_levels(loop_t *loop, int depth)
{
	loop->depth_level = depth;
	for (int i = 0; i < loop->children.last; i++) {
		loop_t *child = loop->children.storage[i];
		int level;

		set_levels(child, depth + 1);
		level = 1 + child->nesting_level;
		if (level < loop->nesting_level)
			level = loop->nesting_level;
		set_nesting_level(loop, level);
	}
}

/*
 * Links the outermost loops to the root, then sets the levels of all from the
 * root down.
 */
static void
calculate_nesting_level(forest_t *forest)
{
	for (int i = 0; i < forest->loops.last; i++) {
		loop_t *loop = forest->loops.storage[i];

		if (!loop->is_root && loop->parent == NULL)
			set_parent(loop, forest->root);
	}
	set_levels(forest->root, 0);
}

/*
 * A node of the union-find structure, one for each number of the depth-first
 * search. Its parent is NULL while it represents its set; its block is NULL
 * when the search did not reach a block for the number.
 */
typedef struct node {
	int dfs_number;
	struct node *parent;
	block_t *block;
	loop_t *loop;
} node_t;

/*
 * The node that represents the set of node. The nodes on the way get the
 * parent of node, as in the original.
 */
static node_t *
find_set(node_t *node)
{
	growable_t passed = { 0 };
	node_t *n = node;

	for (; n->parent != NULL; n = n->parent) {
		if (n->parent->parent != NULL)
			append(&passed, n);
	}
	for (int i = 0; i < passed.last; i++) {
		node_t *p = passed.storage[i];

		p->parent = node->parent;
	}
	free(passed.storage);
	return n;
}

typedef enum {
	TOP,		/* not set */
	NON_HEADER,	/* a regular block */
	REDUCIBLE,	/* the header of a reducible loop */
	SELF,		/* a loop of one block */
	IRREDUCIBLE,	/* the header of an irreducible loop */
	DEAD,		/* not reached */
} block_class_t;

enum { UNVISITED = INT_MAX };

/* Safeguard against pathological behavior of the algorithm. */
enum { MAX_NON_BACK_PREDS = 32 * 1024 };

/*
 * What the algorithm keeps for each number of the depth-first search, and the
 * number of each block. header is the header of the loop that the node is in,
 * last the last number given below it in the search.
 */
typedef struct {
	int count;
	integers_t *non_back_preds, *back_preds;
	dictionary_t number;
	int *header;
	block_class_t *class;
	int *last;
	node_t *nodes;
} finder_t;

static finder_t
new_finder(int count)
{
	finder_t f = {
		.count = count,
		.non_back_preds = allocate(count, sizeof(integers_t)),
		.back_preds = allocate(count, sizeof(integers_t)),
		.number = new_dictionary(),
		.header = allocate(count, sizeof(int)),
		.class = allocate(count, sizeof(block_class_t)),
		.last = allocate(count, sizeof(int)),
		.nodes = allocate(count, sizeof(node_t)),
	};

	for (int i = 0; i < count; i++)
		f.nodes[i].dfs_number = i;
	return f;
}

static void
free_finder(finder_t *f)
{
	for (int i = 0; i < f->count; i++) {
		free(f->non_back_preds[i].storage);
		free(f->back_preds[i].storage);
	}
	free(f->non_back_preds);
	free(f->back_preds);
	free_dictionary(&f->number);
	free(f->header);
	free(f->class);
	free(f->last);
	free(f->nodes);
}

/*
 * Whether w is an ancestor of v in the tree of the depth-first search, whose
 * preorder the numbers are.
 */
static bool
is_ancestor(const finder_t *f, int w, int v)
{
	return w <= v && v <= f->last[w];
}

/*
 * Numbers block and what it reaches first from current on; the answer is the
 * last number given.
 */
static int
search(finder_t *f, block_t *block, int current)
{
	int last_id = current;

	f->nodes[current].block = block;
	insert(&f->number, block, current);
	for (int i = 0; i < block->out_edges.last; i++) {
		block_t *target = block->out_edges.storage[i];

		if (look_up(&f->number, target, UNVISITED) == UNVISITED)
			last_id = search(f, target, last_id + 1);
	}
	f->last[current] = last_id;
	return last_id;
}

/* Step a: numbers the nodes; what is not reached stays unvisited. */
static void
init_all_nodes(finder_t *f, const growable_t *blocks)
{
	for (int i = 0; i < blocks->last; i++)
		insert(&f->number, blocks->storage[i], UNVISITED);
	search(f, blocks->storage[0], 0);
}

/*
 * Step b: tells the edges into node w that come from a descendant, the back
 * edges, from the others.
 */
static void
identify_edges(finder_t *f, int w)
{
	const block_t *block = f->nodes[w].block;

	if (block == NULL) {
		f->class[w] = DEAD;
		return;
	}
	f->class[w] = NON_HEADER;
	for (int i = 0; i < block->in_edges.last; i++) {
		const block_t *source = block->in_edges.storage[i];
		int v = look_up(&f->number, source, UNVISITED);

		if (v == UNVISITED)
			continue;
		if (is_ancestor(f, w, v))
			append_integer(&f->back_preds[w], v);
		else
			add_integer(&f->non_back_preds[w], v);
	}
}

/* Step d: the pool starts with the sources of the back edges to w. */
static void
step_d(finder_t *f, int w, growable_t *pool)
{
	const integers_t *preds = &f->back_preds[w];

	for (int i = 0; i < preds->last; i++) {
		int v = preds->storage[i];

		if (v != w)
			append(pool, find_set(&f->nodes[v]));
		else
			f->class[w] = SELF;
	}
}

/*
 * Step e: goes up from node x of the pool. A node found there that is no
 * descendant of w is another way into the loop, which makes it irreducible;
 * the others belong to the loop.
 */
static void
step_e(finder_t *f, int w, growable_t *pool, growable_t *work_list, int x)
{
	const integers_t *preds = &f->non_back_preds[x];

	for (int i = 0; i < preds->last; i++) {
		node_t *y = find_set(&f->nodes[preds->storage[i]]);

		if (!is_ancestor(f, w, y->dfs_number)) {
			f->class[w] = IRREDUCIBLE;
			add_integer(&f->non_back_preds[w], y->dfs_number);
		} else if (y->dfs_number != w && !contains(pool, y)) {
			append(work_list, y);
			append(pool, y);
		}
	}
}

/*
 * Collapses the pool into w, whose loop is new: the pool's blocks belong to
 * it, and the loops they head are inside it.
 */
static void
set_loop_attributes(finder_t *f, int w, const growable_t *pool, loop_t *loop)
{
	f->nodes[w].loop = loop;
	for (int i = 0; i < pool->last; i++) {
		node_t *node = pool->storage[i];

		f->header[node->dfs_number] = w;
		node->parent = &f->nodes[w];
		if (node->loop != NULL)
			set_parent(node->loop, loop);
		else
			add(&loop->blocks, node->block);
	}
}

/*
 * Fills the pool with the nodes of the loop that w heads; false when the
 * safeguard ends the search.
 */
static bool
collect_pool(finder_t *f, int w, growable_t *pool)
{
	growable_t work_list = { 0 };
	const node_t *x;
	bool complete = true;

	step_d(f, w, pool);
	for (int i = 0; i < pool->last; i++)
		append(&work_list, pool->storage[i]);
	if (size(pool) != 0)
		f->class[w] = REDUCIBLE;
	while (complete && (x = remove_first(&work_list)) != NULL) {
		complete = f->non_back_preds[x->dfs_number].last <=
		    MAX_NON_BACK_PREDS;
		if (complete)
			step_e(f, w, pool, &work_list, x->dfs_number);
	}
	free(work_list.storage);
	return complete;
}

/*
 * Finds the loops of graph and builds their forest with Havlak's algorithm,
 * which is derived from Tarjan's; the names of the steps are those of his
 * paper.
 */
static void
find_loops(const graph_t *graph, forest_t *forest)
{
	finder_t f = new_finder(size(&graph->blocks));
	bool complete = true;

	init_all_nodes(&f, &graph->blocks);
	for (int w = 0; w < f.count; w++)
		identify_edges(&f, w);
	/*
	 * Step c: in the reverse of the numbering, so that inner headers come
	 * before those of the loops around them.
	 */
	for (int w = f.count - 1; w >= 0 && complete; w--) {
		growable_t pool = { 0 };

		if (f.nodes[w].block == NULL)
			continue;
		complete = collect_pool(&f, w, &pool);
		if (complete && f.class[w] != NON_HEADER) {
			bool reducible = f.class[w] != IRREDUCIBLE;

			set_loop_attributes(&f, w, &pool, create_loop(forest,
			    f.nodes[w].block, reducible));
		}
		free(pool.storage);
	}
	free_finder(&f);
}

/*
 * The builders below extend the graph from a block and give the last one they
 * made.
 */

/* The four blocks of an if with two branches. */
static int
build_diamond(graph_t *graph, int start)
{
	connect(graph, start, start + 1);
	connect(graph, start, start + 2);
	connect(graph, start + 1, start + 3);
	connect(graph, start + 2, start + 3);
	return start + 3;
}

/* A chain of n more blocks. */
static int
build_straight(graph_t *graph, int start, int n)
{
	for (int i = 0; i < n; i++)
		connect(graph, start + i, start + i + 1);
	return start + n;
}

/* A loop with two diamonds in it, each in a loop of its own. */
static int
build_base_loop(graph_t *graph, int from)
{
	int header = build_straight(graph, from, 1);
	int diamond1 = build_diamond(graph, header);
	int d11 = build_straight(graph, diamond1, 1);
	int diamond2 = build_diamond(graph, d11);
	int footer = build_straight(graph, diamond2, 1);

	connect(graph, diamond2, d11);
	connect(graph, diamond1, header);
	connect(graph, footer, from);
	return build_straight(graph, footer, 1);
}

static void
construct_simple_graph(graph_t *graph)
{
	build_base_loop(graph, 0);
	connect(graph, 0, 2);
}

static void
construct_graph(graph_t *graph)
{
	int n = 2;

	for (int tree = 0; tree < PARALLEL_TREES; tree++) {
		connect(graph, 2, n + 1);
		n++;
		for (int i = 0; i < OUTER_LOOPS; i++) {
			int top = n, bottom;

			n = build_straight(graph, n, 1);
			for (int j = 0; j < INNER_LOOPS; j++)
				n = build_base_loop(graph, n);
			bottom = build_straight(graph, n, 1);
			connect(graph, n, top);
			n = bottom;
		}
		connect(graph, n, 1);
	}
}

/*
 * The suite's two results in one: 10000 times the number of loops found, the
 * root included, plus the number of blocks.
 */
static int
benchmark(void)
{
	graph_t graph = { 0 };
	forest_t found = new_forest();
	int result;

	create_node(&graph, 0);
	construct_simple_graph(&graph);
	for (int i = 0; i < DUMMY_LOOPS; i++)
		find_loops(&graph, &found);
	construct_graph(&graph);
	find_loops(&graph, &found);
	for (int i = 0; i < FIND_LOOP_ITERATIONS; i++) {
		forest_t forest = new_forest();

		find_loops(&graph, &forest);
		free_forest(&forest);
	}
	calculate_nesting_level(&found);
	result = size(&found.loops) * 10000 + size(&graph.blocks);
	free_forest(&found);
	free_graph(&graph);
	return result;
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
		fprintf(stderr, "usage: havlak [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
