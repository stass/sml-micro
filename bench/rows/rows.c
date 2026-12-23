/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause AND Apache-2.0
 */

/*
 * rows: a table of rows with keys, after the operations of
 * js-framework-benchmark.
 *
 * Its page, operations and texts follow js-framework-benchmark, licensed
 * under the Apache License, Version 2.0; see LICENSE-APACHE. Written anew
 * for SMLMicro with fewer rows, other words and a library of its own.
 *
 * Usage: rows [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 84113199, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration opens
 * the page and plays the operations to it ROUNDS times, each a click in the
 * document: create, replace, update every tenth row, select, swap, remove,
 * append and clear.
 */

#include <stdbool.h>
#include <stdint.h>

enum { CHECK = 84113199, ROUNDS = 4 };

/* The rows that a click creates or appends, and the most there are. */
enum { CREATED = 24, APPENDED = 12, ROWS_MAX = CREATED + APPENDED };

enum { LABEL_SIZE = 32, NONE = -1 };

typedef struct row {
	int id;
	char label[LABEL_SIZE];
} row_t;

/*
 * The state of the page; selected is a row's id or NONE, and random the state
 * of the generator of labels.
 */
typedef struct state {
	int count;
	row_t rows[ROWS_MAX];
	int selected, next_id;
	uint32_t random;
} state_t;

typedef struct event {
	enum { CREATE, APPEND, UPDATE_SOME, CLEAR, SWAP, SELECT, REMOVE } kind;
	int id;				/* SELECT, REMOVE */
	const char *text;
} event_t;

typedef struct part {
	enum { PAGE, COMMAND, ROW_OF } kind;
	union {
		const state_t *page;
		struct {
			const char *label;
			event_t event;
		} command;
		struct {
			row_t row;
			bool selected;
		} row;
	} of;
} part_t;

#include "../components/components.h"

enum { WORDS = 8 };

static const char *const adjectives[WORDS] = {
	"quiet", "narrow", "bright", "heavy", "simple", "round", "early",
	"plain"
};
static const char *const colors[WORDS] = {
	"red", "green", "blue", "gray", "white", "black", "yellow", "brown"
};
static const char *const nouns[WORDS] = {
	"lamp", "door", "clock", "bridge", "stone", "ladder", "wheel", "basket"
};

/* The word that the high bits of the generator's next state pick. */
static const char *
pick(const char *const words[WORDS], uint32_t *random)
{
	*random = *random * 1103515245u + 12345u;
	return words[(*random >> 16) % WORDS];
}

static void
new_rows(state_t *state, int count)
{
	for (int i = 0; i < count; i++) {
		row_t *row = &state->rows[state->count++];
		const char *adjective = pick(adjectives, &state->random);
		const char *color = pick(colors, &state->random);
		const char *noun = pick(nouns, &state->random);

		row->id = state->next_id++;
		snprintf(row->label, sizeof(row->label), "%s %s %s", adjective,
		    color, noun);
	}
}

static void
update(state_t *state, const event_t *event)
{
	row_t row;

	switch (event->kind) {
	case CREATE:
		state->count = 0;
		state->selected = NONE;
		new_rows(state, CREATED);
		break;
	case APPEND:
		new_rows(state, APPENDED);
		break;
	case UPDATE_SOME:
		for (int i = 0; i < state->count; i += 10) {
			char *label = state->rows[i].label;

			if (strlen(label) + sizeof(" !!!") > LABEL_SIZE)
				abort();
			strcat(label, " !!!");
		}
		break;
	case CLEAR:
		state->count = 0;
		state->selected = NONE;
		break;
	case SWAP:
		/* The second row and the last but one change places. */
		row = state->rows[1];
		state->rows[1] = state->rows[state->count - 2];
		state->rows[state->count - 2] = row;
		break;
	case SELECT:
		state->selected = event->id;
		break;
	case REMOVE:
		for (int i = 0; i < state->count; i++) {
			if (state->rows[i].id != event->id)
				continue;
			memmove(&state->rows[i], &state->rows[i + 1],
			    (state->count - i - 1) * sizeof(row_t));
			state->count--;
		}
		break;
	}
}

static part_t
page(const state_t *state)
{
	return (part_t){ .kind = PAGE, .of.page = state };
}

static element_t *
command(const char *label, int kind)
{
	return part_element((part_t){ .kind = COMMAND,
	    .of.command = { label, { .kind = kind } } });
}

static element_t *
render_page(const state_t *state)
{
	element_t *header = around(HEADER, NULL, around(HEADING, NULL,
	    text_element("SMLMicro rows")));
	element_t *table = host(TABLE, "table");

	add(header, command("Create rows", CREATE));
	add(header, command("Append rows", APPEND));
	add(header, command("Update every 10th row", UPDATE_SOME));
	add(header, command("Clear", CLEAR));
	add(header, command("Swap rows", SWAP));
	for (int i = 0; i < state->count; i++) {
		const row_t *row = &state->rows[i];

		add(table, with_key(part_element((part_t){ .kind = ROW_OF,
		    .of.row = { *row, row->id == state->selected } }),
		    row->id));
	}
	return add(around(DIVISION, "container", header), table);
}

static element_t *
render_row(const row_t *row, bool selected)
{
	event_t selects = { .kind = SELECT, .id = row->id };
	event_t removes = { .kind = REMOVE, .id = row->id };
	element_t *label = on(around(ANCHOR, NULL, text_element(row->label)),
	    CLICK, selects);
	element_t *cross = on(around(ANCHOR, NULL, host(SPAN, "cross")), CLICK,
	    removes);
	element_t *view = host(ROW, selected ? "danger" : NULL);

	add(view, around(CELL, "number", number_element(row->id)));
	add(view, around(CELL, "label", label));
	add(view, around(CELL, "action", cross));
	return add(view, host(CELL, "rest"));
}

static element_t *
render(const part_t *part)
{
	switch (part->kind) {
	case PAGE:
		return render_page(part->of.page);
	case COMMAND:
		return on(around(BUTTON, "command",
		    text_element(part->of.command.label)), CLICK,
		    part->of.command.event);
	case ROW_OF:
		return render_row(&part->of.row.row, part->of.row.selected);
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
	case PAGE:
		break;
	case COMMAND:
		same = strcmp(shown->of.command.label,
		    part->of.command.label) == 0;
		break;
	case ROW_OF:
		same = shown->of.row.row.id == part->of.row.row.id &&
		    shown->of.row.selected == part->of.row.selected &&
		    strcmp(shown->of.row.row.label,
		    part->of.row.row.label) == 0;
		break;
	}
	return same ? SAME : CHANGED;
}

/* The elements that the session clicks. */
#define	THE_COMMAND(place)	{ .depth = 2, .path = { 0, (place) + 1 } }
#define	THE_LABEL(place)	{ .depth = 4, .path = { 1, (place), 1, 0 } }
#define	THE_CROSS(place)	{ .depth = 4, .path = { 1, (place), 2, 0 } }

static const step_t session[] = {
	THE_COMMAND(0), THE_COMMAND(0), THE_COMMAND(2), THE_LABEL(1),
	THE_LABEL(5), THE_COMMAND(4), THE_CROSS(3), THE_CROSS(10),
	THE_COMMAND(1), THE_COMMAND(2), THE_COMMAND(3)
};

static int
benchmark(void)
{
	state_t state = { .selected = NONE, .next_id = 1, .random = 1 };

	return play(&state, session, sizeof(session) / sizeof(session[0]),
	    ROUNDS);
}

int
main(int argc, char *argv[])
{
	return run(argc, argv, benchmark, CHECK);
}
