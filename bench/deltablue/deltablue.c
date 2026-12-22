/*
 * DeltaBlue, ported from the Are We Fast Yet suite's version (its Java
 * port). The notice of that version:
 *
 * This benchmark is derived from Mario Wolczko's Java and Smalltalk version of
 * DeltaBlue.
 *
 * It is modified to use the SOM class library and Java 8 features.
 * License details:
 *   http://web.archive.org/web/20050825101121/http://www.sunlabs.com/people/mario/java_benchmarking/index.html
 *
 * The notice of its growable vector:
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
 * DeltaBlue is an incremental solver of one-way dataflow constraints.
 *
 * Usage: deltablue [ITERATIONS]. Runs the suite's two tests ITERATIONS times
 * (default 1), prints the check value 224775, or the first result that
 * differs from it, and exits 0 only when every run gave the check value,
 * which is the sum of the projection test's results. A run that fails a
 * check of the suite gives -1.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 224775 };

/*
 * The number of constraints in the chain and of scaled variables in the
 * projection.
 */
enum { SIZE = 100 };

static void *
allocate(size_t size)
{
	void *p = malloc(size);

	if (p == NULL)
		abort();
	return p;
}

/*
 * The suite's growable vector, of pointers it does not own. Taking the first
 * element off leaves its place empty; the storage is made by the first
 * append, with initial places, and doubles when full.
 */
typedef struct {
	void **storage;
	int initial, capacity;
	int first, last;
} growable_t;

enum { DEFAULT_CAPACITY = 10 };

static void
append(growable_t *v, void *x)
{
	if (v->last == v->capacity) {
		void **old = v->storage;
		size_t used = (size_t)v->last * sizeof(old[0]);

		v->capacity = v->capacity == 0 ? v->initial : 2 * v->capacity;
		v->storage = allocate((size_t)v->capacity * sizeof(old[0]));
		if (used > 0)
			memcpy(v->storage, old, used);
		free(old);
	}
	v->storage[v->last++] = x;
}

static growable_t
growable_with(void *x)
{
	growable_t v = { .initial = 1 };

	append(&v, x);
	return v;
}

/* The first element, taken off, or NULL when there is none. */
static void *
remove_first(growable_t *v)
{
	return v->first == v->last ? NULL : v->storage[v->first++];
}

/* Removes x, keeping the others in order. */
static void
remove_element(growable_t *v, const void *x)
{
	void **storage;
	int kept = 0;

	if (v->first == v->last)
		return;
	storage = allocate((size_t)v->capacity * sizeof(storage[0]));
	for (int i = v->first; i < v->last; i++) {
		if (v->storage[i] != x)
			storage[kept++] = v->storage[i];
	}
	free(v->storage);
	v->storage = storage;
	v->first = 0;
	v->last = kept;
}

/* The strengths of constraints, strongest first. */
typedef enum {
	ABSOLUTE_STRONGEST,
	REQUIRED,
	STRONG_PREFERRED,
	PREFERRED,
	STRONG_DEFAULT,
	DEFAULT,
	WEAK_DEFAULT,
	ABSOLUTE_WEAKEST,
} strength_t;

static int
arithmetic_value(strength_t strength)
{
	static const int values[] = {
		[ABSOLUTE_STRONGEST] = -10000, [REQUIRED] = -800,
		[STRONG_PREFERRED] = -600, [PREFERRED] = -400,
		[STRONG_DEFAULT] = -200, [DEFAULT] = 0,
		[WEAK_DEFAULT] = 500, [ABSOLUTE_WEAKEST] = 10000,
	};

	return values[strength];
}

static bool
stronger(strength_t s, strength_t t)
{
	return arithmetic_value(s) < arithmetic_value(t);
}

static bool
weaker(strength_t s, strength_t t)
{
	return arithmetic_value(s) > arithmetic_value(t);
}

static strength_t
weakest(strength_t s, strength_t t)
{
	return weaker(t, s) ? t : s;
}

/* Which way a binary constraint determines its variables, if it does. */
typedef enum { UNSATISFIED, FORWARD, BACKWARD } direction_t;

typedef struct constraint constraint_t;

/*
 * A constrained variable: its value, the constraints that refer to it, the
 * one that determines it in the current dataflow graph, the planner's mark,
 * its walkabout strength, and whether it is constant when a plan runs.
 */
typedef struct {
	int value;
	growable_t constraints;
	constraint_t *determined_by;
	int mark;
	strength_t walk_strength;
	bool stay;
} variable_t;

/*
 * The operations of a kind of constraint. All but is_satisfied, choose_method
 * and mark_unsatisfied, add_to_graph and remove_from_graph need a satisfied
 * one.
 */
typedef struct {
	bool is_input;
	bool (*is_satisfied)(const constraint_t *c);
	void (*mark_unsatisfied)(constraint_t *c);
	void (*add_to_graph)(constraint_t *c);
	void (*remove_from_graph)(constraint_t *c);
	/*
	 * Decides whether c can be satisfied, and which way it flows, by the
	 * strengths of its variables, and records it. The output must not have
	 * the given mark and must have a walkabout strength below that of c.
	 */
	void (*choose_method)(constraint_t *c, int mark);
	void (*execute)(const constraint_t *c);
	variable_t *(*output)(const constraint_t *c);
	void (*mark_inputs)(const constraint_t *c, int mark);
	/*
	 * Whether the inputs of c are known: a variable is when it is constant,
	 * when an earlier constraint of the plan computes it and so gave it the
	 * mark, or when no constraint determines it.
	 */
	bool (*inputs_known)(const constraint_t *c, int mark);
	/*
	 * Computes the walkabout strength of the output, whether it is
	 * constant, and then its value.
	 */
	void (*recalculate)(const constraint_t *c);
} class_t;

/*
 * A constraint. A unary one has one possible output and is satisfied or not;
 * a binary one has two, v1 and v2, and a direction; a scale constraint also
 * reads a scale and an offset.
 */
struct constraint {
	const class_t *class;
	strength_t strength;
	union {
		struct {
			variable_t *output;
			bool satisfied;
		} unary;
		struct {
			variable_t *v1, *v2;
			direction_t direction;
			variable_t *scale, *offset;
		} binary;
	};
};

static void
refer(variable_t *v, constraint_t *c)
{
	append(&v->constraints, c);
}

static void
forget(variable_t *v, const constraint_t *c)
{
	remove_element(&v->constraints, c);
	if (v->determined_by == c)
		v->determined_by = NULL;
}

static bool
unary_is_satisfied(const constraint_t *c)
{
	return c->unary.satisfied;
}

static void
unary_mark_unsatisfied(constraint_t *c)
{
	c->unary.satisfied = false;
}

static void
unary_add_to_graph(constraint_t *c)
{
	refer(c->unary.output, c);
	c->unary.satisfied = false;
}

static void
unary_remove_from_graph(constraint_t *c)
{
	forget(c->unary.output, c);
	c->unary.satisfied = false;
}

static void
unary_choose_method(constraint_t *c, int mark)
{
	const variable_t *output = c->unary.output;

	c->unary.satisfied = output->mark != mark &&
	    stronger(c->strength, output->walk_strength);
}

/* Stay and edit constraints compute nothing. */
static void
unary_execute(const constraint_t *c)
{
	(void)c;
}

static variable_t *
unary_output(const constraint_t *c)
{
	return c->unary.output;
}

static void
unary_mark_inputs(const constraint_t *c, int mark)
{
	(void)c;
	(void)mark;
}

static bool
unary_inputs_known(const constraint_t *c, int mark)
{
	(void)c;
	(void)mark;
	return true;
}

static void
unary_recalculate(const constraint_t *c)
{
	variable_t *output = c->unary.output;

	output->walk_strength = c->strength;
	output->stay = !c->class->is_input;
	if (output->stay)
		c->class->execute(c);
}

/* Keeps a variable as it is. */
static const class_t stay_class = {
	.is_input = false,
	.is_satisfied = unary_is_satisfied,
	.mark_unsatisfied = unary_mark_unsatisfied,
	.add_to_graph = unary_add_to_graph,
	.remove_from_graph = unary_remove_from_graph,
	.choose_method = unary_choose_method,
	.execute = unary_execute,
	.output = unary_output,
	.mark_inputs = unary_mark_inputs,
	.inputs_known = unary_inputs_known,
	.recalculate = unary_recalculate,
};

/* Marks a variable that the client changes. */
static const class_t edit_class = {
	.is_input = true,
	.is_satisfied = unary_is_satisfied,
	.mark_unsatisfied = unary_mark_unsatisfied,
	.add_to_graph = unary_add_to_graph,
	.remove_from_graph = unary_remove_from_graph,
	.choose_method = unary_choose_method,
	.execute = unary_execute,
	.output = unary_output,
	.mark_inputs = unary_mark_inputs,
	.inputs_known = unary_inputs_known,
	.recalculate = unary_recalculate,
};

static bool
binary_is_satisfied(const constraint_t *c)
{
	return c->binary.direction != UNSATISFIED;
}

static void
binary_mark_unsatisfied(constraint_t *c)
{
	c->binary.direction = UNSATISFIED;
}

static void
binary_add_to_graph(constraint_t *c)
{
	refer(c->binary.v1, c);
	refer(c->binary.v2, c);
	c->binary.direction = UNSATISFIED;
}

static void
binary_remove_from_graph(constraint_t *c)
{
	forget(c->binary.v1, c);
	forget(c->binary.v2, c);
	c->binary.direction = UNSATISFIED;
}

static direction_t
binary_method(const constraint_t *c, int mark)
{
	strength_t walk1 = c->binary.v1->walk_strength;
	strength_t walk2 = c->binary.v2->walk_strength;
	bool marked1 = c->binary.v1->mark == mark;
	bool marked2 = c->binary.v2->mark == mark;

	if (marked1 && marked2)
		return UNSATISFIED;
	if (marked1)
		return stronger(c->strength, walk2) ? FORWARD : UNSATISFIED;
	if (marked2)
		return stronger(c->strength, walk1) ? BACKWARD : UNSATISFIED;
	/* Neither is marked, so there is a choice. */
	if (weaker(walk1, walk2))
		return stronger(c->strength, walk1) ? BACKWARD : UNSATISFIED;
	return stronger(c->strength, walk2) ? FORWARD : UNSATISFIED;
}

static void
binary_choose_method(constraint_t *c, int mark)
{
	c->binary.direction = binary_method(c, mark);
}

static variable_t *
binary_input(const constraint_t *c)
{
	return c->binary.direction == FORWARD ? c->binary.v1 : c->binary.v2;
}

static variable_t *
binary_output(const constraint_t *c)
{
	return c->binary.direction == FORWARD ? c->binary.v2 : c->binary.v1;
}

static void
binary_mark_inputs(const constraint_t *c, int mark)
{
	binary_input(c)->mark = mark;
}

/*
 * As in the original, a scale constraint is asked only about the variable it
 * relates its output to.
 */
static bool
binary_inputs_known(const constraint_t *c, int mark)
{
	const variable_t *input = binary_input(c);

	return input->mark == mark || input->stay ||
	    input->determined_by == NULL;
}

static void
equality_execute(const constraint_t *c)
{
	binary_output(c)->value = binary_input(c)->value;
}

static void
equality_recalculate(const constraint_t *c)
{
	const variable_t *input = binary_input(c);
	variable_t *output = binary_output(c);

	output->walk_strength = weakest(c->strength, input->walk_strength);
	output->stay = input->stay;
	if (output->stay)
		c->class->execute(c);
}

/* v2 = v1. */
static const class_t equality_class = {
	.is_input = false,
	.is_satisfied = binary_is_satisfied,
	.mark_unsatisfied = binary_mark_unsatisfied,
	.add_to_graph = binary_add_to_graph,
	.remove_from_graph = binary_remove_from_graph,
	.choose_method = binary_choose_method,
	.execute = equality_execute,
	.output = binary_output,
	.mark_inputs = binary_mark_inputs,
	.inputs_known = binary_inputs_known,
	.recalculate = equality_recalculate,
};

static void
scale_add_to_graph(constraint_t *c)
{
	refer(c->binary.v1, c);
	refer(c->binary.v2, c);
	refer(c->binary.scale, c);
	refer(c->binary.offset, c);
	c->binary.direction = UNSATISFIED;
}

static void
scale_remove_from_graph(constraint_t *c)
{
	forget(c->binary.v1, c);
	forget(c->binary.v2, c);
	forget(c->binary.scale, c);
	forget(c->binary.offset, c);
	c->binary.direction = UNSATISFIED;
}

static void
scale_execute(const constraint_t *c)
{
	variable_t *v1 = c->binary.v1, *v2 = c->binary.v2;
	int scale = c->binary.scale->value, offset = c->binary.offset->value;

	if (c->binary.direction == FORWARD)
		v2->value = v1->value * scale + offset;
	else
		v1->value = (v2->value - offset) / scale;
}

static void
scale_mark_inputs(const constraint_t *c, int mark)
{
	binary_input(c)->mark = mark;
	c->binary.scale->mark = mark;
	c->binary.offset->mark = mark;
}

static void
scale_recalculate(const constraint_t *c)
{
	const variable_t *input = binary_input(c);
	variable_t *output = binary_output(c);

	output->walk_strength = weakest(c->strength, input->walk_strength);
	output->stay = input->stay && c->binary.scale->stay &&
	    c->binary.offset->stay;
	if (output->stay)
		c->class->execute(c);
}

/*
 * v2 = v1 * scale + offset, where only v1 and v2 may change to maintain the
 * relation.
 */
static const class_t scale_class = {
	.is_input = false,
	.is_satisfied = binary_is_satisfied,
	.mark_unsatisfied = binary_mark_unsatisfied,
	.add_to_graph = scale_add_to_graph,
	.remove_from_graph = scale_remove_from_graph,
	.choose_method = binary_choose_method,
	.execute = scale_execute,
	.output = binary_output,
	.mark_inputs = scale_mark_inputs,
	.inputs_known = binary_inputs_known,
	.recalculate = scale_recalculate,
};

/*
 * The planner owns every variable and constraint made with it. failed is set
 * where the original raises an error, which never happens in these tests.
 */
typedef struct {
	int current_mark;
	bool failed;
	growable_t variables, constraints;
} planner_t;

static planner_t
new_planner(void)
{
	return (planner_t){
		.current_mark = 1,
		.variables.initial = DEFAULT_CAPACITY,
		.constraints.initial = DEFAULT_CAPACITY,
	};
}

static void
free_planner(planner_t *planner)
{
	variable_t *v;
	constraint_t *c;

	while ((v = remove_first(&planner->variables)) != NULL) {
		free(v->constraints.storage);
		free(v);
	}
	while ((c = remove_first(&planner->constraints)) != NULL)
		free(c);
	free(planner->variables.storage);
	free(planner->constraints.storage);
}

static variable_t *
new_variable(planner_t *planner, int value)
{
	variable_t *v = allocate(sizeof(*v));

	*v = (variable_t){
		.value = value, .constraints.initial = 2,
		.walk_strength = ABSOLUTE_WEAKEST, .stay = true,
	};
	append(&planner->variables, v);
	return v;
}

static int
new_mark(planner_t *planner)
{
	return ++planner->current_mark;
}

/* Whether c is a satisfied constraint that reads v, to which it refers. */
static bool
consumes(const constraint_t *c, const variable_t *v)
{
	return c != v->determined_by && c->class->is_satisfied(c);
}

static void
add_constraints_consuming_to(const variable_t *v, growable_t *todo)
{
	for (int i = v->constraints.first; i < v->constraints.last; i++) {
		constraint_t *c = v->constraints.storage[i];

		if (consumes(c, v))
			append(todo, c);
	}
}

/* Sorts constraints by insertion, strongest first. */
static void
sort_by_strength(growable_t *v)
{
	for (int i = v->first + 1; i < v->last; i++) {
		constraint_t *c = v->storage[i];
		int place = i;

		for (; place > v->first; place--) {
			const constraint_t *before = v->storage[place - 1];

			if (!stronger(c->strength, before->strength))
				break;
			v->storage[place] = v->storage[place - 1];
		}
		v->storage[place] = c;
	}
}

/*
 * Updates the walkabout strengths and the stay flags downstream of out, which
 * no constraint determines any longer. The answer is the unsatisfied
 * constraints found there, strongest first.
 */
static growable_t
remove_propagate_from(variable_t *out)
{
	growable_t unsatisfied = { .initial = DEFAULT_CAPACITY };
	growable_t todo = growable_with(out);
	variable_t *v;

	out->determined_by = NULL;
	out->walk_strength = ABSOLUTE_WEAKEST;
	out->stay = true;
	while ((v = remove_first(&todo)) != NULL) {
		const growable_t *readers = &v->constraints;

		for (int i = readers->first; i < readers->last; i++) {
			constraint_t *c = readers->storage[i];

			if (!c->class->is_satisfied(c))
				append(&unsatisfied, c);
		}
		for (int i = readers->first; i < readers->last; i++) {
			const constraint_t *c = readers->storage[i];

			if (consumes(c, v)) {
				c->class->recalculate(c);
				append(&todo, c->class->output(c));
			}
		}
	}
	free(todo.storage);
	sort_by_strength(&unsatisfied);
	return unsatisfied;
}

static void incremental_add(planner_t *planner, constraint_t *c);

/*
 * Takes c, which is satisfied, out of the graph, and tries to satisfy the
 * constraints downstream that it kept from being so, strongest first.
 */
static void
incremental_remove(planner_t *planner, constraint_t *c)
{
	variable_t *out = c->class->output(c);
	growable_t unsatisfied;

	c->class->mark_unsatisfied(c);
	c->class->remove_from_graph(c);
	unsatisfied = remove_propagate_from(out);
	for (int i = unsatisfied.first; i < unsatisfied.last; i++)
		incremental_add(planner, unsatisfied.storage[i]);
	free(unsatisfied.storage);
}

/*
 * Recomputes the strengths, the stay flags and the constant values downstream
 * of c. A marked variable there means a cycle: c is removed and the answer is
 * false.
 */
static bool
add_propagate(planner_t *planner, constraint_t *c, int mark)
{
	growable_t todo = growable_with(c);
	const constraint_t *d;

	while ((d = remove_first(&todo)) != NULL) {
		if (d->class->output(d)->mark == mark) {
			free(todo.storage);
			incremental_remove(planner, c);
			return false;
		}
		d->class->recalculate(d);
		add_constraints_consuming_to(d->class->output(d), &todo);
	}
	free(todo.storage);
	return true;
}

/*
 * Enforces c if it can be, and gives the constraint that it overrides, or
 * NULL.
 */
static constraint_t *
satisfy(planner_t *planner, constraint_t *c, int mark)
{
	variable_t *out;
	constraint_t *overridden;

	c->class->choose_method(c, mark);
	if (!c->class->is_satisfied(c)) {
		if (c->strength == REQUIRED)
			planner->failed = true;
		return NULL;
	}
	/* The marks on the inputs let add_propagate find a cycle. */
	c->class->mark_inputs(c, mark);
	out = c->class->output(c);
	overridden = out->determined_by;
	if (overridden != NULL)
		overridden->class->mark_unsatisfied(overridden);
	out->determined_by = c;
	if (!add_propagate(planner, c, mark))
		planner->failed = true;
	out->mark = mark;
	return overridden;
}

/*
 * Tries to satisfy c and updates the dataflow graph. That may override a
 * weaker constraint on its output, which is then satisfied another way, and
 * so on, until a variable that no constraint determined is reached or a
 * constraint too weak to be satisfied. The variables of the constraints
 * processed get a new mark, so a cycle ends too.
 */
static void
incremental_add(planner_t *planner, constraint_t *c)
{
	int mark = new_mark(planner);

	while (c != NULL)
		c = satisfy(planner, c, mark);
}

static constraint_t *
add_constraint(planner_t *planner, constraint_t constraint)
{
	constraint_t *c = allocate(sizeof(*c));

	*c = constraint;
	append(&planner->constraints, c);
	c->class->add_to_graph(c);
	incremental_add(planner, c);
	return c;
}

static constraint_t *
add_unary(planner_t *planner, const class_t *class, variable_t *v,
    strength_t strength)
{
	return add_constraint(planner, (constraint_t){
		.class = class, .strength = strength, .unary.output = v,
	});
}

static void
destroy_constraint(planner_t *planner, constraint_t *c)
{
	if (c->class->is_satisfied(c))
		incremental_remove(planner, c);
	c->class->remove_from_graph(c);
}

/*
 * The plan, in the order of its execution, that computes what depends on the
 * sources, which are satisfied. A constraint joins it once its inputs are
 * known, and one whose output is constant is left out.
 */
static growable_t
make_plan(planner_t *planner, growable_t *sources)
{
	int mark = new_mark(planner);
	growable_t plan = { .initial = 15 };
	constraint_t *c;

	while ((c = remove_first(sources)) != NULL) {
		variable_t *out = c->class->output(c);

		if (out->mark != mark && c->class->inputs_known(c, mark)) {
			append(&plan, c);
			out->mark = mark;
			add_constraints_consuming_to(out, sources);
		}
	}
	return plan;
}

/* The plan from the one constraint edit, if it is a satisfied input. */
static growable_t
extract_plan(planner_t *planner, constraint_t *edit)
{
	growable_t constraints = growable_with(edit);
	growable_t sources = { .initial = DEFAULT_CAPACITY };
	growable_t plan;

	for (int i = constraints.first; i < constraints.last; i++) {
		constraint_t *c = constraints.storage[i];

		if (c->class->is_input && c->class->is_satisfied(c))
			append(&sources, c);
	}
	plan = make_plan(planner, &sources);
	free(sources.storage);
	free(constraints.storage);
	return plan;
}

static void
execute_plan(const growable_t *plan)
{
	for (int i = plan->first; i < plan->last; i++) {
		const constraint_t *c = plan->storage[i];

		c->class->execute(c);
	}
}

/*
 * A chain of SIZE equality constraints with a stay constraint at one end; an
 * edit constraint is added at the other, and a plan carries a hundred values
 * down the chain. The answer is whether all arrived.
 */
static bool
chain_test(void)
{
	planner_t planner = new_planner();
	variable_t *vars[SIZE + 1];
	constraint_t *edit;
	growable_t plan;
	bool arrived = true;

	for (int i = 0; i <= SIZE; i++)
		vars[i] = new_variable(&planner, 0);
	for (int i = 0; i < SIZE; i++) {
		add_constraint(&planner, (constraint_t){
			.class = &equality_class, .strength = REQUIRED,
			.binary.v1 = vars[i], .binary.v2 = vars[i + 1],
		});
	}
	add_unary(&planner, &stay_class, vars[SIZE], STRONG_DEFAULT);
	edit = add_unary(&planner, &edit_class, vars[0], PREFERRED);
	plan = extract_plan(&planner, edit);
	for (int i = 0; i < 100 && arrived; i++) {
		vars[0]->value = i;
		execute_plan(&plan);
		arrived = vars[SIZE]->value == i;
	}
	free(plan.storage);
	destroy_constraint(&planner, edit);
	arrived = arrived && !planner.failed;
	free_planner(&planner);
	return arrived;
}

/* Sets v to value through an edit constraint. */
static void
change(planner_t *planner, variable_t *v, int value)
{
	constraint_t *edit = add_unary(planner, &edit_class, v, PREFERRED);
	growable_t plan = extract_plan(planner, edit);

	for (int i = 0; i < 10; i++) {
		v->value = value;
		execute_plan(&plan);
	}
	free(plan.storage);
	destroy_constraint(planner, edit);
}

/* Whether every variable of dests but the last has the value scaled so. */
static bool
scaled(variable_t *const dests[SIZE], int factor, int term)
{
	for (int i = 0; i < SIZE - 1; i++) {
		if (dests[i]->value != (i + 1) * factor + term)
			return false;
	}
	return true;
}

/*
 * Two sets of SIZE variables, each pair related by one scale and one offset;
 * a variable on either side is changed, then the scale and the offset. The
 * answer is the sum of the second set, or -1 when a value is wrong.
 */
static int
projection_test(void)
{
	planner_t planner = new_planner();
	variable_t *scale = new_variable(&planner, 10);
	variable_t *offset = new_variable(&planner, 1000);
	variable_t *dests[SIZE], *src = NULL, *dst = NULL;
	bool passed;
	int sum = 0;

	for (int i = 0; i < SIZE; i++) {
		src = new_variable(&planner, i + 1);
		dst = new_variable(&planner, i + 1);
		dests[i] = dst;
		add_unary(&planner, &stay_class, src, DEFAULT);
		add_constraint(&planner, (constraint_t){
			.class = &scale_class, .strength = REQUIRED,
			.binary.v1 = src, .binary.v2 = dst,
			.binary.scale = scale, .binary.offset = offset,
		});
	}
	change(&planner, src, 17);
	passed = dst->value == 1170;
	change(&planner, dst, 1050);
	passed = passed && src->value == 5;
	change(&planner, scale, 5);
	passed = passed && scaled(dests, 5, 1000);
	change(&planner, offset, 2000);
	passed = passed && scaled(dests, 5, 2000) && !planner.failed;
	for (int i = 0; i < SIZE; i++)
		sum += dests[i]->value;
	free_planner(&planner);
	return passed ? sum : -1;
}

static int
benchmark(void)
{
	return chain_test() ? projection_test() : -1;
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
		fprintf(stderr, "usage: deltablue [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
