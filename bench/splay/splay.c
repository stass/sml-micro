/*
 * Splay, ported from Octane's splay.js, with the random numbers of its
 * base.js.
 *
 * Copyright 2009 the V8 project authors (splay.js).
 * Copyright 2013 the V8 project authors (base.js). All rights reserved.
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 *     * Redistributions of source code must retain the above copyright
 *       notice, this list of conditions and the following disclaimer.
 *     * Redistributions in binary form must reproduce the above
 *       copyright notice, this list of conditions and the following
 *       disclaimer in the documentation and/or other materials provided
 *       with the distribution.
 *     * Neither the name of Google Inc. nor the names of its
 *       contributors may be used to endorse or promote products derived
 *       from this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
 * A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
 * OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
 * SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
 * LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: splay [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 47373, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration
 * builds a splay tree of 100 nodes, replaces 80 of them and takes a checksum
 * of its keys.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 47373 };

enum { TREE_SIZE = 100, TREE_MODIFICATIONS = 80, PAYLOAD_DEPTH = 5 };

static void *
allocate(size_t size)
{
	void *p = malloc(size);

	if (p == NULL)
		abort();
	return p;
}

/*
 * The suite's random numbers: Robert Jenkins' 32 bit integer hash function
 * of the number before, the low 28 bits read as a fraction.
 */
static double
random_key(uint32_t *seed)
{
	uint32_t x = *seed;

	x = (x + 0x7ed55d16) + (x << 12);
	x = (x ^ 0xc761c23c) ^ (x >> 19);
	x = (x + 0x165667b1) + (x << 5);
	x = (x + 0xd3a2646c) ^ (x << 9);
	x = (x + 0xfd7046c5) + (x << 3);
	x = (x ^ 0xb55a4f09) ^ (x >> 16);
	*seed = x;
	return (x & 0xfffffff) / 268435456.0;
}

enum { ARRAY_LENGTH = 10, KEY_TEXT = 11 };

/* A branch holds two payloads, a leaf an array and a text. */
typedef struct payload {
	struct payload *left, *right;
	int *array;
	char *text;
} payload_t;

static const char text_before[] = "String for key ";
static const char text_after[] = " in leaf node";

/* A key from 0 to 1 as text, with nine decimals. */
static void
key_text(double key, char text[KEY_TEXT])
{
	text[0] = '0';
	text[1] = '.';
	for (int i = 2; i < KEY_TEXT; i++) {
		int digit;

		key *= 10.0;
		digit = (int)key;
		text[i] = (char)('0' + digit);
		key -= digit;
	}
}

static payload_t *
generate_payload_tree(int depth, const char tag[KEY_TEXT])
{
	enum { BEFORE = sizeof(text_before) - 1 };
	payload_t *p = allocate(sizeof(*p));

	*p = (payload_t){ 0 };
	if (depth > 0) {
		p->left = generate_payload_tree(depth - 1, tag);
		p->right = generate_payload_tree(depth - 1, tag);
		return p;
	}
	p->array = allocate(ARRAY_LENGTH * sizeof(p->array[0]));
	for (int i = 0; i < ARRAY_LENGTH; i++)
		p->array[i] = i;
	p->text = allocate(BEFORE + KEY_TEXT + sizeof(text_after));
	memcpy(p->text, text_before, BEFORE);
	memcpy(p->text + BEFORE, tag, KEY_TEXT);
	memcpy(p->text + BEFORE + KEY_TEXT, text_after, sizeof(text_after));
	return p;
}

static void
free_payload(payload_t *p)
{
	if (p->left != NULL) {
		free_payload(p->left);
		free_payload(p->right);
	}
	free(p->array);
	free(p->text);
	free(p);
}

/* A node owns its payload and its children. */
typedef struct node {
	double key;
	payload_t *value;
	struct node *left, *right;
} node_t;

/*
 * Moves the node with key, or the last one on the search path for it, to
 * the root of the tree, which is not empty. The nodes below key and those
 * above it that the path leaves behind are linked into two trees; below and
 * above are the links where the next of each goes.
 */
static node_t *
splay(node_t *current, double key)
{
	node_t *smaller = NULL, *larger = NULL;
	node_t **below = &smaller, **above = &larger;

	for (;;) {
		node_t *child;

		if (key < current->key) {
			child = current->left;
			if (child == NULL)
				break;
			if (key < child->key) {
				/* rotate right */
				current->left = child->right;
				child->right = current;
				current = child;
				if (current->left == NULL)
					break;
			}
			*above = current;
			above = &current->left;
			current = current->left;
		} else if (key > current->key) {
			child = current->right;
			if (child == NULL)
				break;
			if (key > child->key) {
				/* rotate left */
				current->right = child->left;
				child->left = current;
				current = child;
				if (current->right == NULL)
					break;
			}
			*below = current;
			below = &current->right;
			current = current->right;
		} else {
			break;
		}
	}
	*below = current->left;
	*above = current->right;
	current->left = smaller;
	current->right = larger;
	return current;
}

static void
insert(node_t **root, double key, payload_t *value)
{
	node_t *old, *node;

	if (*root != NULL)
		*root = splay(*root, key);
	old = *root;
	if (old != NULL && old->key == key) {
		free_payload(value);
		return;
	}
	node = allocate(sizeof(*node));
	*node = (node_t){ .key = key, .value = value };
	if (old != NULL && key > old->key) {
		node->left = old;
		node->right = old->right;
		old->right = NULL;
	} else if (old != NULL) {
		node->right = old;
		node->left = old->left;
		old->left = NULL;
	}
	*root = node;
}

/* Removes key, which the tree holds. */
static void
remove_key(node_t **root, double key)
{
	node_t *removed = splay(*root, key);

	if (removed->left == NULL) {
		*root = removed->right;
	} else {
		/* Leaves the new root without a right child. */
		*root = splay(removed->left, key);
		(*root)->right = removed->right;
	}
	free_payload(removed->value);
	free(removed);
}

static bool
contains(node_t **root, double key)
{
	if (*root == NULL)
		return false;
	*root = splay(*root, key);
	return (*root)->key == key;
}

/* The greatest key below key in a tree that is not empty, or key itself. */
static double
greatest_less_than(node_t **root, double key)
{
	const node_t *n;

	*root = splay(*root, key);
	if ((*root)->key < key)
		return (*root)->key;
	n = (*root)->left;
	if (n == NULL)
		return key;
	while (n->right != NULL)
		n = n->right;
	return n->key;
}

/* Inserts a node with a new key; the answer is the key. */
static double
insert_new_node(node_t **root, uint32_t *seed)
{
	char tag[KEY_TEXT];
	double key;

	do {
		key = random_key(seed);
	} while (contains(root, key));
	key_text(key, tag);
	insert(root, key, generate_payload_tree(PAYLOAD_DEPTH, tag));
	return key;
}

typedef struct check {
	int count, sum;
	bool sorted;
	double last;
} check_t;

static void
check_keys(const node_t *n, check_t *c)
{
	for (; n != NULL; n = n->right) {
		check_keys(n->left, c);
		c->count++;
		c->sorted = c->sorted && c->last < n->key;
		c->last = n->key;
		c->sum = (c->sum * 31 + (int)(n->key * 65536.0)) % 65521;
	}
}

static void
free_tree(node_t *n)
{
	while (n != NULL) {
		node_t *right = n->right;

		free_tree(n->left);
		free_payload(n->value);
		free(n);
		n = right;
	}
}

/*
 * Builds the tree, then replaces some of its nodes. The answer is a
 * checksum of the keys, or -1 when the tree has not its size or its keys
 * are not in order.
 */
static int
benchmark(void)
{
	node_t *root = NULL;
	uint32_t seed = 49734321;
	check_t check = { .sorted = true, .last = -1.0 };

	for (int i = 0; i < TREE_SIZE; i++)
		insert_new_node(&root, &seed);
	for (int i = 0; i < TREE_MODIFICATIONS; i++) {
		double key = insert_new_node(&root, &seed);

		remove_key(&root, greatest_less_than(&root, key));
	}
	check_keys(root, &check);
	free_tree(root);
	return check.sorted && check.count == TREE_SIZE ? check.sum : -1;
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
		fprintf(stderr, "usage: splay [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
