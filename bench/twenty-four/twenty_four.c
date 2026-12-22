/*
 * twenty-four, ported from the SML/NJ benchmark suite's
 * programs/twenty-four.
 *
 * COPYRIGHT (c) 2026 The Fellowship of SML/NJ (https://smlnj.org)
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
 * Usage: twenty-four [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 44, or the first result that differs
 * from it, and exits 0 only when every run gave the check value. One
 * iteration counts the expressions over the cards 4, 7, 8 and 8 that make
 * 24.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 44 };

typedef enum { CONST, SUM, DIFF, PROD, QUOT } op_t;

typedef struct expr {
	op_t op;
	int value;
	const struct expr *left, *right;
} expr_t;

enum { MAX_CARDS = 4 };

static double
eval(const expr_t *e)
{
	switch (e->op) {
	case CONST:
		return e->value;
	case SUM:
		return eval(e->left) + eval(e->right);
	case DIFF:
		return eval(e->left) - eval(e->right);
	case PROD:
		return eval(e->left) * eval(e->right);
	case QUOT:
		return eval(e->left) / eval(e->right); /* div 0 will be inf */
	}
	abort();
}

/*
 * Every generator calls a visitor, a function with the values it captured,
 * once for each result. Where the original resumes a continuation for the
 * next result, the visitor returns.
 */
typedef struct visitor {
	void (*visit)(const struct visitor *, const expr_t *);
} visitor_t;

static void all_trees(const expr_t *const *, int, const visitor_t *);

typedef struct right_visitor {
	visitor_t base;
	const expr_t *left;
	const visitor_t *succ;
} right_visitor_t;

/* Combines two expressions using all four operators. */
static void
visit_right(const visitor_t *self, const expr_t *right)
{
	const right_visitor_t *v = (const right_visitor_t *)self;

	for (op_t op = SUM; op <= QUOT; op++) {
		expr_t *e = malloc(sizeof(*e));

		if (e == NULL)
			abort();
		*e = (expr_t){ op, 0, v->left, right };
		v->succ->visit(v->succ, e);
		free(e);
	}
}

typedef struct left_visitor {
	visitor_t base;
	const expr_t *const *rest;
	int n;
	const visitor_t *succ;
} left_visitor_t;

static void
visit_left(const visitor_t *self, const expr_t *left)
{
	const left_visitor_t *v = (const left_visitor_t *)self;
	right_visitor_t right = { { visit_right }, left, v->succ };

	all_trees(v->rest, v->n, &right.base);
}

/* Generates all possible expression trees from n expressions. */
static void
all_trees(const expr_t *const *xs, int n, const visitor_t *succ)
{
	if (n == 1) {
		succ->visit(succ, xs[0]);
		return;
	}
	for (int i = 1; i < n; i++) {
		left_visitor_t left = { { visit_left }, xs + i, n - i, succ };

		all_trees(xs, i, &left.base);
	}
}

typedef struct counter {
	visitor_t base;
	int *solutions;
} counter_t;

/* Counts an expression that evaluates to 24. */
static void
check_exp(const visitor_t *self, const expr_t *e)
{
	if (eval(e) == 24.0)
		++*((const counter_t *)self)->solutions;
}

typedef void perm_visit_t(const expr_t *const *, void *);

/* Inserts a card into all positions of a permutation of length cards. */
typedef struct inserter {
	const expr_t *card;
	int length;
	perm_visit_t *visit;
	void *arg;
} inserter_t;

static void
insert(const expr_t *const *rest, void *arg)
{
	const inserter_t *v = arg;

	for (int at = 0; at <= v->length; at++) {
		const expr_t *perm[MAX_CARDS];

		for (int i = 0; i < at; i++)
			perm[i] = rest[i];
		perm[at] = v->card;
		for (int i = at; i < v->length; i++)
			perm[i + 1] = rest[i];
		v->visit(perm, v->arg);
	}
}

/* Generates all permutations of the cards from card i on. */
static void
permutations(const expr_t *cards, int i, perm_visit_t *visit, void *arg)
{
	inserter_t v;

	if (i == MAX_CARDS) {
		visit(NULL, arg);
		return;
	}
	v = (inserter_t){ &cards[i], MAX_CARDS - i - 1, visit, arg };
	permutations(cards, i + 1, insert, &v);
}

static void
solve_permutation(const expr_t *const *perm, void *solutions)
{
	counter_t counter = { { check_exp }, solutions };

	all_trees(perm, MAX_CARDS, &counter.base);
}

/* The hand, read anew by every iteration. */
static volatile int hand[MAX_CARDS] = { 4, 7, 8, 8 };

static int
benchmark(void)
{
	expr_t cards[MAX_CARDS];
	int solutions = 0;

	for (int i = 0; i < MAX_CARDS; i++)
		cards[i] = (expr_t){ .op = CONST, .value = hand[i] };
	permutations(cards, 0, solve_permutation, &solutions);
	return solutions;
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
		fprintf(stderr, "usage: twenty-four [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
