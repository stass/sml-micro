/*
 * Knuth-Bendix completion, ported from the SML/NJ benchmark suite's
 * programs/knuth-bendix, after a program by Gerard Huet in CAML.
 *
 * COPYRIGHT (c) 2024 The Fellowship of SML/NJ (https://smlnj.org)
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
 * Usage: knuth-bendix [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 7819, or the first result that differs
 * from it, and exits 0 only when every run gave the check value. One
 * iteration completes seven axioms of geometry and takes a checksum of the
 * rules found.
 */

#include <errno.h>
#include <limits.h>
#include <stdalign.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 7819 };

/*
 * Everything a run builds is immutable and shared, so no one value owns
 * another: it is taken from blocks and released together at the run's end.
 */
enum { BLOCK_BYTES = 1 << 16 };

typedef struct block {
	struct block *next;
	size_t used;
	alignas(max_align_t) char bytes[BLOCK_BYTES];
} block_t;

static block_t *blocks;

static void *
allocate(size_t size)
{
	void *p;

	size = (size + alignof(max_align_t) - 1) & ~(alignof(max_align_t) - 1);
	if (blocks == NULL || BLOCK_BYTES - blocks->used < size) {
		block_t *block = malloc(sizeof(*block));

		if (block == NULL)
			abort();
		block->next = blocks;
		block->used = 0;
		blocks = block;
	}
	p = blocks->bytes + blocks->used;
	blocks->used += size;
	return p;
}

static void
release_all(void)
{
	while (blocks != NULL) {
		block_t *next = blocks->next;

		free(blocks);
		blocks = next;
	}
}

/* An operator, in the order of its rank. */
typedef enum { U, TIMES, I, B, C, A } oper_t;

/* A variable when var is not 0, else an operator with its sons. */
typedef struct term {
	int var;
	oper_t oper;
	int count;
	const struct term *sons[2];
} term_t;

static const term_t *
new_term(term_t value)
{
	term_t *t = allocate(sizeof(*t));

	*t = value;
	return t;
}

static const term_t *
variable(int n)
{
	return new_term((term_t){ .var = n });
}

static bool
same(const term_t *m, const term_t *n)
{
	if (m->var != 0 || n->var != 0)
		return m->var == n->var;
	if (m->oper != n->oper || m->count != n->count)
		return false;
	for (int i = 0; i < m->count; i++) {
		if (!same(m->sons[i], n->sons[i]))
			return false;
	}
	return true;
}

static bool
occurs(int n, const term_t *t)
{
	if (t->var != 0)
		return t->var == n;
	for (int i = 0; i < t->count; i++) {
		if (occurs(n, t->sons[i]))
			return true;
	}
	return false;
}

/* A list of numbers: variables, or a position, son by son from the root. */
typedef struct numbers {
	int n;
	const struct numbers *next;
} numbers_t;

static const numbers_t *
cons_number(int n, const numbers_t *next)
{
	numbers_t *l = allocate(sizeof(*l));

	*l = (numbers_t){ n, next };
	return l;
}

static bool
member(int n, const numbers_t *l)
{
	for (; l != NULL; l = l->next) {
		if (l->n == n)
			return true;
	}
	return false;
}

/* The numbers of l2 that are not in l1, then l1. */
static const numbers_t *
set_union(const numbers_t *l1, const numbers_t *l2)
{
	if (l2 == NULL)
		return l1;
	if (member(l2->n, l1))
		return set_union(l1, l2->next);
	return cons_number(l2->n, set_union(l1, l2->next));
}

static const numbers_t *
vars(const term_t *t)
{
	const numbers_t *l = NULL;

	if (t->var != 0)
		return cons_number(t->var, NULL);
	for (int i = t->count; i-- > 0;)
		l = set_union(vars(t->sons[i]), l);
	return l;
}

/* A substitution; the first pair for a variable counts. */
typedef struct subst {
	int var;
	const term_t *term;
	const struct subst *next;
} subst_t;

static const subst_t *
bind(int var, const term_t *term, const subst_t *next)
{
	subst_t *s = allocate(sizeof(*s));

	*s = (subst_t){ var, term, next };
	return s;
}

static const term_t *
lookup(int var, const subst_t *s)
{
	for (; s != NULL; s = s->next) {
		if (s->var == var)
			return s->term;
	}
	return NULL;
}

static const term_t *
substitute(const subst_t *s, const term_t *t)
{
	term_t result = *t;

	if (t->var != 0) {
		const term_t *image = lookup(t->var, s);

		return image != NULL ? image : t;
	}
	for (int i = 0; i < t->count; i++)
		result.sons[i] = substitute(s, t->sons[i]);
	return new_term(result);
}

/* m with n at the position u. */
static const term_t *
replace(const term_t *m, const numbers_t *u, const term_t *n)
{
	term_t result = *m;

	if (u == NULL)
		return n;
	result.sons[u->n - 1] = replace(m->sons[u->n - 1], u->next, n);
	return new_term(result);
}

/* Adds to s what makes pattern the term m; false when nothing does. */
static bool
matching(const term_t *pattern, const term_t *m, const subst_t **s)
{
	if (pattern->var != 0) {
		const term_t *t = lookup(pattern->var, *s);

		if (t != NULL)
			return same(m, t);
		*s = bind(pattern->var, m, *s);
		return true;
	}
	if (m->var != 0 || pattern->oper != m->oper ||
	    pattern->count != m->count)
		return false;
	for (int i = 0; i < pattern->count; i++) {
		if (!matching(pattern->sons[i], m->sons[i], s))
			return false;
	}
	return true;
}

/* s2 with s1 applied to its terms, then s1. */
static const subst_t *
compose(const subst_t *s1, const subst_t *s2)
{
	if (s2 == NULL)
		return s1;
	return bind(s2->var, substitute(s1, s2->term), compose(s1, s2->next));
}

/* A naive unification algorithm: false when there is no unifier. */
static bool
unify(const term_t *t1, const term_t *t2, const subst_t **unifier)
{
	const subst_t *s = NULL;

	*unifier = NULL;
	if (t1->var != 0 || t2->var != 0) {
		const term_t *v = t1->var != 0 ? t1 : t2;
		const term_t *t = t1->var != 0 ? t2 : t1;

		if (same(v, t))
			return true;
		if (occurs(v->var, t))
			return false;
		*unifier = bind(v->var, t, NULL);
		return true;
	}
	if (t1->oper != t2->oper || t1->count != t2->count)
		return false;
	for (int i = 0; i < t1->count; i++) {
		const subst_t *s1;

		if (!unify(substitute(s, t1->sons[i]),
		    substitute(s, t2->sons[i]), &s1))
			return false;
		s = compose(s1, s);
	}
	*unifier = s;
	return true;
}

/* A list of equations. */
typedef struct equations {
	const term_t *left, *right;
	const struct equations *next;
} equations_t;

static const equations_t *
cons_equation(const term_t *left, const term_t *right,
    const equations_t *next)
{
	equations_t *e = allocate(sizeof(*e));

	*e = (equations_t){ left, right, next };
	return e;
}

static const equations_t *
append(const equations_t *a, const equations_t *b)
{
	if (a == NULL)
		return b;
	return cons_equation(a->left, a->right, append(a->next, b));
}

/* A list of rules: each its number, its variables' number and its sides. */
typedef struct rules {
	int number, vars;
	const term_t *left, *right;
	const struct rules *next;
} rules_t;

/*
 * The rule left = right with its variables standardized to 1, 2 and so on,
 * before next.
 */
static const rules_t *
make_rule(int number, const term_t *left, const term_t *right,
    const rules_t *next)
{
	const subst_t *s = NULL;
	int count = 0;
	rules_t *rule = allocate(sizeof(*rule));

	for (const numbers_t *l = set_union(vars(left), vars(right));
	    l != NULL; l = l->next) {
		count++;
		s = bind(l->n, variable(count), s);
	}
	*rule = (rules_t){ number, count, substitute(s, left),
	    substitute(s, right), next };
	return rule;
}

static const rules_t *
find_rule(int number, const rules_t *rules)
{
	while (rules != NULL && rules->number != number)
		rules = rules->next;
	return rules;
}

/* Whether left matches m or a term inside it. */
static bool
reducible(const term_t *left, const term_t *m)
{
	const subst_t *s = NULL;

	if (matching(left, m, &s))
		return true;
	for (int i = 0; i < m->count; i++) {
		if (reducible(left, m->sons[i]))
			return true;
	}
	return false;
}

/*
 * One step of rewriting in leftmost-outermost strategy; NULL when there is
 * no redex.
 */
static const term_t *
rewrite1(const rules_t *rules, const term_t *m)
{
	for (const rules_t *r = rules; r != NULL; r = r->next) {
		const subst_t *s = NULL;

		if (matching(r->left, m, &s))
			return substitute(s, r->right);
	}
	for (int i = 0; i < m->count; i++) {
		const term_t *son = rewrite1(rules, m->sons[i]);

		if (son != NULL) {
			term_t result = *m;

			result.sons[i] = son;
			return new_term(result);
		}
	}
	return NULL;
}

/* Repeats rewrite1 to a normal form. */
static const term_t *
rewrite_all(const rules_t *rules, const term_t *m)
{
	for (;;) {
		const term_t *next = rewrite1(rules, m);

		if (next == NULL)
			return m;
		m = next;
	}
}

typedef enum { GREATER, EQUAL, NOT_GE } ordering_t;

static ordering_t path_order(const term_t *m, const term_t *n);

/* GREATER when m is greater than each son of n from the first given on. */
static ordering_t
above_sons(const term_t *m, const term_t *n, int first)
{
	for (int i = first; i < n->count; i++) {
		if (path_order(m, n->sons[i]) != GREATER)
			return NOT_GE;
	}
	return GREATER;
}

/* GREATER when a son of m from the first given on is n or greater. */
static ordering_t
son_above(const term_t *m, const term_t *n, int first)
{
	for (int i = first; i < m->count; i++) {
		if (path_order(m->sons[i], n) != NOT_GE)
			return GREATER;
	}
	return NOT_GE;
}

/* Recursive path ordering, sons compared lexicographically. */
static ordering_t
path_order(const term_t *m, const term_t *n)
{
	if (same(m, n))
		return EQUAL;
	if (m->var != 0)
		return NOT_GE;
	if (n->var != 0)
		return occurs(n->var, m) ? GREATER : NOT_GE;
	if (m->oper > n->oper)
		return above_sons(m, n, 0);
	if (m->oper < n->oper)
		return son_above(m, n, 0);
	/* One operator: as many sons on both sides. */
	for (int i = 0; i < m->count; i++) {
		switch (path_order(m->sons[i], n->sons[i])) {
		case GREATER:
			return above_sons(m, n, i + 1);
		case NOT_GE:
			return son_above(m, n, i + 1);
		case EQUAL:
			break;
		}
	}
	return EQUAL;
}

/* A list of the positions where a term unifies, each with its unifier. */
typedef struct positions {
	const numbers_t *at;
	const subst_t *unifier;
	const struct positions *next;
} positions_t;

static const positions_t *
cons_position(const numbers_t *at, const subst_t *unifier,
    const positions_t *next)
{
	positions_t *p = allocate(sizeof(*p));

	*p = (positions_t){ at, unifier, next };
	return p;
}

/* The positions p, each from son number son of a term, then next. */
static const positions_t *
from_term(int son, const positions_t *p, const positions_t *next)
{
	if (p == NULL)
		return next;
	return cons_position(cons_number(son, p->at), p->unifier,
	    from_term(son, p->next, next));
}

static const positions_t *super(const term_t *m, const term_t *n);

/* The positions inside n, n's own left out, whose term unifies with m. */
static const positions_t *
super_strict(const term_t *m, const term_t *n)
{
	const positions_t *p = NULL;

	for (int i = n->count; i-- > 0;)
		p = from_term(i + 1, super(m, n->sons[i]), p);
	return p;
}

/* The positions in n of the terms, no variables, that unify with m. */
static const positions_t *
super(const term_t *m, const term_t *n)
{
	const positions_t *insides;
	const subst_t *unifier;

	if (n->var != 0)
		return NULL;
	insides = super_strict(m, n);
	return unify(m, n, &unifier) ?
	    cons_position(NULL, unifier, insides) : insides;
}

/*
 * The critical pairs of l1 = r1 with l2 = r2 at the positions p of l2, then
 * next.
 */
static const equations_t *
critical_pairs(const positions_t *p, const term_t *r1, const term_t *l2,
    const term_t *r2, const equations_t *next)
{
	if (p == NULL)
		return next;
	return cons_equation(substitute(p->unifier, replace(l2, p->at, r1)),
	    substitute(p->unifier, r2),
	    critical_pairs(p->next, r1, l2, r2, next));
}

static const term_t *
rename_vars(int n, const term_t *t)
{
	term_t result = *t;

	if (t->var != 0)
		return variable(t->var + n);
	for (int i = 0; i < t->count; i++)
		result.sons[i] = rename_vars(n, t->sons[i]);
	return new_term(result);
}

/*
 * The critical pairs of the rule l with the rule k, whose variables are
 * renamed apart; for one rule with itself, only those strictly inside.
 */
static const equations_t *
rule_pairs(const rules_t *l, const rules_t *k)
{
	const term_t *left = rename_vars(l->vars, k->left);
	const term_t *right = rename_vars(l->vars, k->right);
	const equations_t *others = NULL;

	if (l != k)
		others = critical_pairs(super(left, l->left), right, l->left,
		    l->right, NULL);
	return critical_pairs(super_strict(l->left, left), l->right, left,
	    right, others);
}

/* What completion holds between two equations. */
typedef struct completion {
	int n;				/* the last rule's number */
	const rules_t *rules;
	const equations_t *failures;	/* oriented in neither direction */
	int k, l;			/* the rules whose pairs are in todo */
	const equations_t *todo;
} completion_t;

/* The rules whose left side a term does not match, and the others' sides. */
typedef struct partition {
	const rules_t *kept;
	const equations_t *dropped;
} partition_t;

/* Partitions the rules by left; the dropped equations stand before next. */
static partition_t
partition(const rules_t *r, const term_t *left, const equations_t *next)
{
	partition_t p = { NULL, next };

	if (r == NULL)
		return p;
	p = partition(r->next, left, next);
	if (reducible(left, r->left)) {
		p.dropped = cons_equation(r->left, r->right, p.dropped);
	} else {
		rules_t *kept = allocate(sizeof(*kept));

		*kept = *r;
		kept->next = p.kept;
		p.kept = kept;
	}
	return p;
}

/* The rules with their right sides in normal form. */
static const rules_t *
reduce_rules(const rules_t *r, const rules_t *with)
{
	const term_t *right;

	if (r == NULL)
		return NULL;
	right = rewrite_all(with, r->right);
	return make_rule(r->number, r->left, right,
	    reduce_rules(r->next, with));
}

/* Enters left = right as a rule, and drops the rules it makes reducible. */
static void
enter_rule(completion_t *c, const term_t *left, const term_t *right)
{
	const rules_t *with = make_rule(++c->n, left, right, c->rules);
	partition_t p = partition(c->rules, left, c->failures);
	rules_t *entered = allocate(sizeof(*entered));

	*entered = *with;
	entered->next = reduce_rules(p.kept, with);
	c->todo = append(c->todo, p.dropped);
	c->rules = entered;
	c->failures = NULL;
}

/* Takes up the critical pairs of the next two rules; false after the last. */
static bool
next_criticals(completion_t *c)
{
	if (c->k < c->l) {
		c->k++;
	} else if (c->l < c->n) {
		c->k = 1;
		c->l++;
	} else {
		return false;
	}
	/* A rule that is not found has been deleted. */
	for (;;) {
		const rules_t *l = find_rule(c->l, c->rules);
		const rules_t *k;

		if (l == NULL) {
			c->k = 1;
			c->l++;
			continue;
		}
		k = find_rule(c->k, c->rules);
		if (k != NULL) {
			c->todo = rule_pairs(l, k);
			return true;
		}
		c->k++;
	}
}

/*
 * The improved Knuth-Bendix completion procedure: the completed rules, or
 * NULL when an equation can be oriented in neither direction.
 */
static const rules_t *
complete(const equations_t *equations)
{
	completion_t c = { .todo = equations };

	while (c.todo != NULL || next_criticals(&c)) {
		const term_t *m, *n;

		if (c.todo == NULL)
			continue;
		m = rewrite_all(c.rules, c.todo->left);
		n = rewrite_all(c.rules, c.todo->right);
		c.todo = c.todo->next;
		if (same(m, n))
			continue;
		if (path_order(m, n) == GREATER)
			enter_rule(&c, m, n);
		else if (path_order(n, m) == GREATER)
			enter_rule(&c, n, m);
		else
			c.failures = cons_equation(m, n, c.failures);
	}
	return c.failures == NULL ? c.rules : NULL;
}

static const term_t *
times(const term_t *x, const term_t *y)
{
	return new_term((term_t){ 0, TIMES, 2, { x, y } });
}

static const term_t *
inverse(const term_t *x)
{
	return new_term((term_t){ 0, I, 1, { x } });
}

static const term_t *
constant(oper_t oper)
{
	return new_term((term_t){ .oper = oper });
}

static const equations_t *
geometry(void)
{
	const term_t *u = constant(U), *a = constant(A);
	const term_t *b = constant(B), *c = constant(C);
	const term_t *x = variable(1), *y = variable(2), *z = variable(3);
	const equations_t *e = NULL;

	e = cons_equation(times(c, times(b, inverse(c))), b, e);
	e = cons_equation(times(c, times(a, inverse(c))), inverse(a), e);
	e = cons_equation(times(c, c), u, e);
	e = cons_equation(times(a, b), times(b, a), e);
	e = cons_equation(times(times(x, y), z), times(x, times(y, z)), e);
	e = cons_equation(times(inverse(x), x), u, e);
	return cons_equation(times(u, x), x, e);
}

static int
mix(int sum, int x)
{
	return (sum * 31 + x) % 65521;
}

static int
mix_term(const term_t *t, int sum)
{
	if (t->var != 0)
		return mix(sum, 100 + t->var);
	sum = mix(sum, (int)t->oper);
	for (int i = 0; i < t->count; i++)
		sum = mix_term(t->sons[i], sum);
	return sum;
}

/* A checksum of the rules, the last one entered first; -1 without rules. */
static int
benchmark(void)
{
	const rules_t *rules = complete(geometry());
	int sum = rules == NULL ? -1 : 0;

	for (; rules != NULL; rules = rules->next)
		sum = mix_term(rules->right,
		    mix_term(rules->left, mix(sum, rules->number)));
	release_all();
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
		fprintf(stderr, "usage: knuth-bendix [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
