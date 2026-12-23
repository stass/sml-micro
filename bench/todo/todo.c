/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * todo: a list of things to do, after the specification of TodoMVC.
 *
 * Usage: todo [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 63761917, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration opens
 * the page and plays a session to it ROUNDS times, each step an action on an
 * element of the document: entries are added, completed, edited, filtered and
 * cleared.
 */

#include <stdbool.h>
#include <stdint.h>

enum { CHECK = 63761917, ROUNDS = 6 };
enum { TITLE_SIZE = 40, TODOS_MAX = 16, NONE = -1 };

typedef struct todo {
	int id;
	char title[TITLE_SIZE];
	bool is_done;
} todo_t;

typedef enum filter { ALL, ACTIVE, COMPLETED } filter_t;

/* The state of the page; editing is a todo's id or NONE. */
typedef struct state {
	int count;
	todo_t todos[TODOS_MAX];
	int next_id;
	filter_t filter;
	int editing;
} state_t;

/* text is what ADD and SAVE take. */
typedef struct event {
	enum {
		ADD, TOGGLE, TOGGLE_EVERY, DESTROY, EDIT, SAVE, CANCEL, SHOW,
		CLEAR_COMPLETED
	} kind;
	int id;
	filter_t filter;
	const char *text;
} event_t;

typedef struct part {
	enum { PAGE, ENTRY, TODO, SUMMARY } kind;
	union {
		const state_t *page;
		struct {
			todo_t todo;
			bool is_edited;
		} todo;
		struct {
			int active;
			bool has_completed;
			filter_t filter;
		} summary;
	} of;
} part_t;

#include "../components/components.h"

/* Puts text without the spaces at its ends in title; tells if any is left. */
static bool
trim(char title[TITLE_SIZE], const char *text)
{
	size_t size;

	while (*text == ' ')
		text++;
	size = strlen(text);
	while (size > 0 && text[size - 1] == ' ')
		size--;
	if (size == 0)
		return false;
	if (size >= TITLE_SIZE)
		abort();
	memcpy(title, text, size);
	title[size] = '\0';
	return true;
}

static todo_t *
find_todo(state_t *state, int id)
{
	for (int i = 0; i < state->count; i++) {
		if (state->todos[i].id == id)
			return &state->todos[i];
	}
	abort();
}

/* Keeps the todos that are not completed, or that are not of id. */
static void
keep(state_t *state, bool drop_completed, int id)
{
	int kept = 0;

	for (int i = 0; i < state->count; i++) {
		const todo_t *todo = &state->todos[i];

		if (drop_completed ? !todo->is_done : todo->id != id)
			state->todos[kept++] = *todo;
	}
	state->count = kept;
}

static int
active_count(const state_t *state)
{
	int active = 0;

	for (int i = 0; i < state->count; i++)
		active += !state->todos[i].is_done;
	return active;
}

static void
update(state_t *state, const event_t *event)
{
	char title[TITLE_SIZE];
	todo_t *todo;
	bool is_done;

	switch (event->kind) {
	case ADD:
		if (!trim(title, event->text))
			return;
		if (state->count == TODOS_MAX)
			abort();
		todo = &state->todos[state->count++];
		*todo = (todo_t){ .id = state->next_id++ };
		strcpy(todo->title, title);
		break;
	case TOGGLE:
		todo = find_todo(state, event->id);
		todo->is_done = !todo->is_done;
		break;
	case TOGGLE_EVERY:
		is_done = active_count(state) > 0;
		for (int i = 0; i < state->count; i++)
			state->todos[i].is_done = is_done;
		break;
	case DESTROY:
		keep(state, false, event->id);
		break;
	case EDIT:
		state->editing = event->id;
		return;
	case SAVE:
		if (trim(title, event->text))
			strcpy(find_todo(state, event->id)->title, title);
		else
			keep(state, false, event->id);
		break;
	case CANCEL:
		break;
	case SHOW:
		state->filter = event->filter;
		break;
	case CLEAR_COMPLETED:
		keep(state, true, NONE);
		break;
	}
	state->editing = NONE;
}

static part_t
page(const state_t *state)
{
	return (part_t){ .kind = PAGE, .of.page = state };
}

static bool
is_shown(filter_t filter, bool is_done)
{
	return filter == ALL || (filter == COMPLETED) == is_done;
}

static element_t *
render_page(const state_t *state)
{
	element_t *view = around(DIVISION, "todoapp",
	    part_element((part_t){ .kind = ENTRY }));
	element_t *all, *list;
	int active;

	if (state->count == 0)
		return view;
	active = active_count(state);
	all = with_number(host(INPUT, "toggle-all"), CHECKED, active == 0);
	on(all, CLICK, (event_t){ .kind = TOGGLE_EVERY });
	list = host(LIST, "todo-list");
	for (int i = 0; i < state->count; i++) {
		const todo_t *todo = &state->todos[i];

		if (is_shown(state->filter, todo->is_done))
			add(list, with_key(part_element((part_t){
			    .kind = TODO, .of.todo = { *todo,
			    todo->id == state->editing } }), todo->id));
	}
	add(view, add(around(DIVISION, "main", all), list));
	return add(view, part_element((part_t){ .kind = SUMMARY,
	    .of.summary = { active, active < state->count,
	    state->filter } }));
}

static element_t *
filter_link(const char *label, filter_t to, filter_t filter)
{
	element_t *link = around(ANCHOR, to == filter ? "selected" : NULL,
	    text_element(label));

	return around(ITEM, NULL,
	    on(link, CLICK, (event_t){ .kind = SHOW, .filter = to }));
}

static element_t *
render_summary(int active, bool has_completed, filter_t filter)
{
	element_t *left = around(SPAN, "todo-count",
	    around(STRONG, NULL, number_element(active)));
	element_t *filters = host(LIST, "filters");
	element_t *view;

	add(left, text_element(active == 1 ? " item left" : " items left"));
	add(filters, filter_link("All", ALL, filter));
	add(filters, filter_link("Active", ACTIVE, filter));
	add(filters, filter_link("Completed", COMPLETED, filter));
	view = add(around(FOOTER, "footer", left), filters);
	if (has_completed)
		add(view, on(around(BUTTON, "clear-completed",
		    text_element("Clear completed")), CLICK,
		    (event_t){ .kind = CLEAR_COMPLETED }));
	return view;
}

static element_t *
render_todo(const todo_t *todo, bool is_edited)
{
	element_t *toggle = with_number(host(INPUT, "toggle"), CHECKED,
	    todo->is_done);
	element_t *label = around(LABEL, NULL, text_element(todo->title));
	element_t *button = host(BUTTON, "destroy");
	element_t *line, *view, *editor;

	on(toggle, CLICK, (event_t){ .kind = TOGGLE, .id = todo->id });
	on(label, DOUBLE_CLICK, (event_t){ .kind = EDIT, .id = todo->id });
	on(button, CLICK, (event_t){ .kind = DESTROY, .id = todo->id });
	line = add(add(around(DIVISION, "view", toggle), label), button);
	view = around(ITEM, is_edited ? "editing" :
	    todo->is_done ? "completed" : NULL, line);
	if (!is_edited)
		return view;
	editor = with_text(host(INPUT, "edit"), VALUE, todo->title);
	on(editor, ENTER, (event_t){ .kind = SAVE, .id = todo->id });
	on(editor, ESCAPE, (event_t){ .kind = CANCEL });
	return add(view, editor);
}

static element_t *
render(const part_t *part)
{
	switch (part->kind) {
	case PAGE:
		return render_page(part->of.page);
	case ENTRY:
		return add(around(HEADER, "header", around(HEADING, NULL,
		    text_element("todos"))), on(host(INPUT, "new-todo"),
		    ENTER, (event_t){ .kind = ADD }));
	case TODO:
		return render_todo(&part->of.todo.todo,
		    part->of.todo.is_edited);
	case SUMMARY:
		return render_summary(part->of.summary.active,
		    part->of.summary.has_completed, part->of.summary.filter);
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
	case ENTRY:
		same = true;
		break;
	case TODO: {
		const todo_t *was = &shown->of.todo.todo;
		const todo_t *is = &part->of.todo.todo;

		same = was->id == is->id && was->is_done == is->is_done &&
		    shown->of.todo.is_edited == part->of.todo.is_edited &&
		    strcmp(was->title, is->title) == 0;
		break;
	}
	case SUMMARY:
		same = shown->of.summary.active == part->of.summary.active &&
		    shown->of.summary.has_completed ==
		    part->of.summary.has_completed &&
		    shown->of.summary.filter == part->of.summary.filter;
		break;
	}
	return same ? SAME : CHANGED;
}

/* The elements that the session acts on: a depth and a path. */
#define	THE_ENTRY		2, { 0, 1 }
#define	TOGGLE_ALL		2, { 1, 0 }
#define	TOGGLE_OF(place)	5, { 1, 1, (place), 0, 0 }
#define	TITLE_OF(place)		5, { 1, 1, (place), 0, 1 }
#define	DESTROY_OF(place)	5, { 1, 1, (place), 0, 2 }
#define	EDITOR_OF(place)	4, { 1, 1, (place), 1 }
#define	SHOW_ALL		4, { 2, 1, 0, 0 }
#define	SHOW_ACTIVE		4, { 2, 1, 1, 0 }
#define	SHOW_COMPLETED		4, { 2, 1, 2, 0 }
#define	CLEAR_ALL		2, { 2, 2 }

static const step_t session[] = {
	{ THE_ENTRY, ENTER, "  water the plants " },
	{ THE_ENTRY, ENTER, "call the plumber" },
	{ THE_ENTRY, ENTER, "   " },
	{ THE_ENTRY, ENTER, "buy bread and milk" },
	{ THE_ENTRY, ENTER, "return the library books" },
	{ TOGGLE_OF(1), CLICK },
	{ THE_ENTRY, ENTER, " sweep the stairs" },
	{ THE_ENTRY, ENTER, "mend the gate " },
	{ THE_ENTRY, ENTER, "write to Anna" },
	{ TOGGLE_OF(3), CLICK },
	{ TOGGLE_OF(1), CLICK },
	{ TITLE_OF(2), DOUBLE_CLICK },
	{ EDITOR_OF(2), ENTER, " buy bread, milk and eggs " },
	{ TITLE_OF(5), DOUBLE_CLICK },
	{ EDITOR_OF(5), ESCAPE },
	{ SHOW_ACTIVE, CLICK },
	{ TOGGLE_OF(0), CLICK },
	{ TOGGLE_OF(2), CLICK },
	{ THE_ENTRY, ENTER, "feed the cat" },
	{ SHOW_COMPLETED, CLICK },
	{ TOGGLE_OF(1), CLICK },
	{ SHOW_ALL, CLICK },
	{ THE_ENTRY, ENTER, "clean the windows" },
	{ THE_ENTRY, ENTER, "sort the tools" },
	{ DESTROY_OF(4), CLICK },
	{ CLEAR_ALL, CLICK },
	{ TOGGLE_OF(0), CLICK },
	{ TITLE_OF(1), DOUBLE_CLICK },
	{ EDITOR_OF(1), ENTER, "  " },
	{ TOGGLE_ALL, CLICK },
	{ TOGGLE_ALL, CLICK },
	{ SHOW_COMPLETED, CLICK },
	{ SHOW_ACTIVE, CLICK },
	{ TOGGLE_ALL, CLICK },
	{ SHOW_ALL, CLICK },
	{ CLEAR_ALL, CLICK },
};

static int
benchmark(void)
{
	state_t state = { .next_id = 1, .filter = ALL, .editing = NONE };

	return play(&state, session, sizeof(session) / sizeof(session[0]),
	    ROUNDS);
}

int
main(int argc, char *argv[])
{
	return run(argc, argv, benchmark, CHECK);
}
