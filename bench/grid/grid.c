/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * grid: a table of cells, of which few change at each step.
 *
 * Usage: grid [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 586369476, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration opens
 * the page and plays STEPS steps to it: a tick, which changes three cells, or
 * a click on a cell.
 */

#include <stdint.h>

enum { CHECK = 586369476 };
enum { STEPS = 120, WIDTH = 14, HEIGHT_OF_GRID = 10 };

/*
 * The levels of the cells, each from 0 to 9; random is the state of the
 * generator of changes.
 */
typedef struct state {
	int levels[HEIGHT_OF_GRID][WIDTH];
	uint32_t random;
} state_t;

typedef struct event {
	enum { TICK, RAISE } kind;
	int row, column;
	const char *text;
} event_t;

typedef struct part {
	enum { BOARD, LINE, FIELD } kind;
	const state_t *state;		/* BOARD */
	int row, column, level;		/* LINE: row; FIELD */
	int levels[WIDTH];		/* LINE */
} part_t;

#include "../components/components.h"

/* The generator's next number below bound, from its high bits. */
static int
draw(state_t *state, int bound)
{
	state->random = state->random * 1103515245u + 12345u;
	return (int)(state->random >> 16) % bound;
}

static void
raise_level(state_t *state, int row, int column)
{
	int *level = &state->levels[row][column];

	*level = (*level + 1) % 10;
}

static void
update(state_t *state, const event_t *event)
{
	switch (event->kind) {
	case RAISE:
		raise_level(state, event->row, event->column);
		break;
	case TICK:
		for (int i = 0; i < 3; i++) {
			int row = draw(state, HEIGHT_OF_GRID);

			raise_level(state, row, draw(state, WIDTH));
		}
		break;
	}
}

static part_t
page(const state_t *state)
{
	return (part_t){ .kind = BOARD, .state = state };
}

static const char *
class_of(int level)
{
	return level < 4 ? "low" : level < 8 ? "middle" : "high";
}

static element_t *
render(const part_t *part)
{
	element_t *view;

	switch (part->kind) {
	case BOARD:
		view = host(TABLE, "grid");
		for (int row = 0; row < HEIGHT_OF_GRID; row++) {
			part_t line = { .kind = LINE, .row = row };

			memcpy(line.levels, part->state->levels[row],
			    sizeof(line.levels));
			add(view, part_element(line));
		}
		return view;
	case LINE:
		view = host(ROW, NULL);
		for (int column = 0; column < WIDTH; column++)
			add(view, part_element((part_t){ .kind = FIELD,
			    .row = part->row, .column = column,
			    .level = part->levels[column] }));
		return view;
	case FIELD:
		view = around(CELL, class_of(part->level),
		    number_element(part->level));
		return on(view, CLICK, (event_t){ .kind = RAISE,
		    .row = part->row, .column = part->column });
	}
	abort();
}

static likeness_t
compare(const part_t *shown, const part_t *part)
{
	bool same = false;

	if (shown->kind != part->kind)
		return ANOTHER;
	switch (part->kind) {
	case BOARD:
		break;
	case LINE:
		same = shown->row == part->row && memcmp(shown->levels,
		    part->levels, sizeof(part->levels)) == 0;
		break;
	case FIELD:
		same = shown->level == part->level &&
		    shown->column == part->column && shown->row == part->row;
		break;
	}
	return same ? SAME : CHANGED;
}

static int
benchmark(void)
{
	state_t state = { .random = 1 };
	step_t session[STEPS];

	for (int row = 0; row < HEIGHT_OF_GRID; row++) {
		for (int column = 0; column < WIDTH; column++)
			state.levels[row][column] = row * column % 10;
	}
	for (int i = 0; i < STEPS; i++) {
		if (i % 4 == 3)
			session[i] = (step_t){ .depth = 2, .gesture = CLICK,
			    .path = { i % HEIGHT_OF_GRID, i % WIDTH } };
		else
			session[i] = (step_t){ .depth = SENT,
			    .event = { .kind = TICK } };
	}
	return play(&state, session, STEPS, 1);
}

int
main(int argc, char *argv[])
{
	return run(argc, argv, benchmark, CHECK);
}
