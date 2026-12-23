/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * components: user interfaces of components. The view of a state is a tree
 * of elements made afresh for each state; replace() compares it with the last
 * one and applies the changes to a document, moving children by React's rule.
 *
 * A program defines part_t, a component with its properties, event_t, what
 * the user can do, and state_t, includes this file, and then defines the four
 * functions page, render, compare and update and calls run() from main.
 *
 * An element owns its text and the elements below it. An element that is
 * shown has the node that shows it. A shown element makes way for the one it
 * is compared with, which takes its node, and is freed; only a part that is
 * the same stays, and the new one is freed.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void *
allocate(size_t size)
{
	void *p = malloc(size == 0 ? 1 : size);

	if (p == NULL)
		abort();
	return p;
}

/* The numbers of the tags are part of the check value. */
typedef enum tag {
	ANCHOR = 1, BUTTON, CELL, DIVISION, FOOTER, HEADER, HEADING, IMAGE,
	INPUT, ITEM, LABEL, LIST, PARAGRAPH, ROW, SPAN, STRONG, TABLE,
	CHARACTERS
} tag_t;

/* The numbers of the names are part of the check value. */
typedef enum name { CLASS = 1, VALUE, SOURCE, CHECKED, HEIGHT } name_t;

enum { ATTRIBUTE_SIZE = 40, ATTRIBUTES = 2, HANDLERS = 2 };

/* A text for a class, value or source, and a number for the others. */
typedef struct attribute {
	name_t name;
	int number;
	char text[ATTRIBUTE_SIZE];
} attribute_t;

typedef struct attributes {
	int count;
	attribute_t at[ATTRIBUTES];
} attributes_t;

/*
 * A node of the document. The children of an element are a list linked both
 * ways. The text of characters is the shown element's.
 */
typedef struct node {
	tag_t tag;
	attributes_t attributes;
	const char *text;
	struct node *first, *last, *previous, *next;
} node_t;

static node_t *
new_node(tag_t tag)
{
	node_t *node = allocate(sizeof(*node));

	*node = (node_t){ .tag = tag };
	return node;
}

static void
node_unlink(node_t *parent, node_t *node)
{
	if (node->previous == NULL)
		parent->first = node->next;
	else
		node->previous->next = node->next;
	if (node->next == NULL)
		parent->last = node->previous;
	else
		node->next->previous = node->previous;
}

/*
 * Puts node, which stands nowhere, ahead of follower among parent's children,
 * or at their end if follower is NULL.
 */
static void
node_link(node_t *parent, node_t *node, node_t *follower)
{
	node_t *leader = follower == NULL ? parent->last : follower->previous;

	node->previous = leader;
	node->next = follower;
	if (leader == NULL)
		parent->first = node;
	else
		leader->next = node;
	if (follower == NULL)
		parent->last = node;
	else
		follower->previous = node;
}

static attribute_t *
find_attribute(attributes_t *attributes, name_t name)
{
	for (int i = 0; i < attributes->count; i++) {
		if (attributes->at[i].name == name)
			return &attributes->at[i];
	}
	return NULL;
}

static bool
same_attribute(const attribute_t *a, const attribute_t *b)
{
	return a->number == b->number && strcmp(a->text, b->text) == 0;
}

static void
set_attribute(attributes_t *attributes, const attribute_t *attribute)
{
	attribute_t *old = find_attribute(attributes, attribute->name);

	if (old == NULL) {
		if (attributes->count == ATTRIBUTES)
			abort();
		old = &attributes->at[attributes->count++];
	}
	*old = *attribute;
}

static void
remove_attribute(attributes_t *attributes, name_t name)
{
	attribute_t *old = find_attribute(attributes, name);

	if (old != NULL)
		*old = attributes->at[--attributes->count];
}

/* What the user does to an element of the document. */
typedef enum gesture { CLICK, DOUBLE_CLICK, ESCAPE, ENTER } gesture_t;

/* The event of a gesture; event_of() puts the text of ENTER in the event. */
typedef struct handler {
	gesture_t gesture;
	event_t event;
} handler_t;

typedef struct element {
	enum { TEXT, HOST, PART } kind;
	/* What tells it from its siblings: its place, or its key. */
	bool has_key;
	int key;
	/* A host's children, or a part's one child once it is shown. */
	struct element *first, *last, *next;
	node_t *node;
	union {
		char *text;
		struct {
			tag_t tag;
			attributes_t attributes;
			int handler_count;
			handler_t handlers[HANDLERS];
		} host;
		part_t part;
	} of;
} element_t;

/*
 * What a part is to the part that stood in its place: the same with the same
 * properties, so its view is kept; the same with others; or another component.
 */
typedef enum likeness { SAME, CHANGED, ANOTHER } likeness_t;

/* The work done, in the order the check value takes it. */
typedef enum count {
	ELEMENTS, COMPARED, SKIPPED, INSERTED, MOVED, REMOVED, TEXTS_CHANGED,
	ATTRIBUTES_CHANGED, COUNTS
} count_t;

static int counts[COUNTS];

/* The page of a state, as a part. */
static part_t	page(const state_t *state);
static element_t *render(const part_t *part);
static likeness_t compare(const part_t *shown, const part_t *part);
/* Changes state as event asks. */
static void	update(state_t *state, const event_t *event);

static element_t *
new_element(int kind)
{
	element_t *element = allocate(sizeof(*element));

	element->kind = kind;
	element->has_key = false;
	element->key = 0;
	element->first = element->last = element->next = NULL;
	element->node = NULL;
	return element;
}

/* An element of the first size bytes of text. */
static element_t *
text_prefix_element(const char *text, size_t size)
{
	element_t *element = new_element(TEXT);

	element->of.text = allocate(size + 1);
	memcpy(element->of.text, text, size);
	element->of.text[size] = '\0';
	return element;
}

static element_t *
text_element(const char *text)
{
	return text_prefix_element(text, strlen(text));
}

static element_t *
number_element(int n)
{
	char text[16];

	snprintf(text, sizeof(text), "%d", n);
	return text_element(text);
}

static element_t *
part_element(part_t part)
{
	element_t *element = new_element(PART);

	element->of.part = part;
	return element;
}

/* A host without children, with a class if class is not NULL. */
static element_t *
host(tag_t tag, const char *class)
{
	element_t *element = new_element(HOST);

	element->of.host.tag = tag;
	element->of.host.attributes.count = 0;
	element->of.host.handler_count = 0;
	if (class != NULL) {
		attribute_t attribute = { .name = CLASS };

		if (strlen(class) >= ATTRIBUTE_SIZE)
			abort();
		strcpy(attribute.text, class);
		set_attribute(&element->of.host.attributes, &attribute);
	}
	return element;
}

static element_t *
with_text(element_t *element, name_t name, const char *text)
{
	attribute_t attribute = { .name = name };

	if (strlen(text) >= ATTRIBUTE_SIZE)
		abort();
	strcpy(attribute.text, text);
	set_attribute(&element->of.host.attributes, &attribute);
	return element;
}

static element_t *
with_number(element_t *element, name_t name, int number)
{
	attribute_t attribute = { .name = name, .number = number };

	set_attribute(&element->of.host.attributes, &attribute);
	return element;
}

static element_t *
with_key(element_t *element, int key)
{
	if (key < 0)
		abort();
	element->has_key = true;
	element->key = key;
	return element;
}

static element_t *
on(element_t *element, gesture_t gesture, event_t event)
{
	if (element->of.host.handler_count == HANDLERS)
		abort();
	element->of.host.handlers[element->of.host.handler_count++] =
	    (handler_t){ gesture, event };
	return element;
}

/* Puts child at the end of parent's children; gives parent. */
static element_t *
add(element_t *parent, element_t *child)
{
	if (parent->first == NULL)
		parent->first = child;
	else
		parent->last->next = child;
	parent->last = child;
	return parent;
}

/* A host with one element below it. */
static element_t *
around(tag_t tag, const char *class, element_t *child)
{
	return add(host(tag, class), child);
}

/* Frees element, but neither those below it nor its node. */
static void
free_element(element_t *element)
{
	if (element->kind == TEXT)
		free(element->of.text);
	free(element);
}

/* Frees element with those below it and the nodes that show them. */
static void
free_tree(element_t *element)
{
	while (element->first != NULL) {
		element_t *next = element->first->next;

		free_tree(element->first);
		element->first = next;
	}
	if (element->kind != PART)
		free(element->node);
	free_element(element);
}

static void
insert_element(node_t *parent, element_t *element, node_t *follower)
{
	counts[INSERTED]++;
	node_link(parent, element->node, follower);
}

static void
remove_element(node_t *parent, element_t *element)
{
	counts[REMOVED]++;
	node_unlink(parent, element->node);
	free_tree(element);
}

static void	mount(element_t *element);

/* Shows element anew, in nodes that stand nowhere yet. */
static void
show(element_t *element)
{
	switch (element->kind) {
	case TEXT:
		element->node = new_node(CHARACTERS);
		element->node->text = element->of.text;
		break;
	case HOST:
		element->node = new_node(element->of.host.tag);
		element->node->attributes = element->of.host.attributes;
		for (element_t *c = element->first; c != NULL; c = c->next) {
			mount(c);
			insert_element(element->node, c, NULL);
		}
		break;
	case PART:
		add(element, render(&element->of.part));
		mount(element->first);
		element->node = element->first->node;
		break;
	}
}

/* Shows an element that nothing was compared with. */
static void
mount(element_t *element)
{
	counts[ELEMENTS]++;
	show(element);
}

/* Changes the attributes of node from old to new. */
static void
change_attributes(node_t *node, attributes_t *old, attributes_t *new)
{
	for (int i = 0; i < new->count; i++) {
		const attribute_t *was = find_attribute(old, new->at[i].name);

		if (was == NULL || !same_attribute(was, &new->at[i])) {
			counts[ATTRIBUTES_CHANGED]++;
			set_attribute(&node->attributes, &new->at[i]);
		}
	}
	for (int i = 0; i < old->count; i++) {
		if (find_attribute(new, old->at[i].name) == NULL) {
			counts[ATTRIBUTES_CHANGED]++;
			remove_attribute(&node->attributes, old->at[i].name);
		}
	}
}

/*
 * The children that are shown and not matched yet, each with its place, in
 * buckets by key; one without a key goes by its place.
 */
typedef struct entry {
	int place;
	element_t *element;
	struct entry *next;
} entry_t;

typedef struct table {
	int size;
	entry_t **buckets;
	entry_t *entries;
} table_t;

static entry_t **
bucket_of(const table_t *table, const element_t *element, int place)
{
	int number = element->has_key ? element->key : place;

	return &table->buckets[number % table->size];
}

static table_t
table_of(element_t *shown, int place)
{
	table_t table = { 0 };
	int i = 0;

	for (const element_t *c = shown; c != NULL; c = c->next)
		table.size++;
	table.buckets = allocate(table.size * sizeof(*table.buckets));
	table.entries = allocate(table.size * sizeof(*table.entries));
	for (int b = 0; b < table.size; b++)
		table.buckets[b] = NULL;
	for (element_t *c = shown; c != NULL; c = c->next, i++) {
		entry_t **bucket = bucket_of(&table, c, place + i);

		table.entries[i] = (entry_t){ place + i, c, *bucket };
		*bucket = &table.entries[i];
	}
	return table;
}

static bool
same_key(const element_t *a, const element_t *b)
{
	return a->has_key == b->has_key && a->key == b->key;
}

/* Takes the entry for element at place out of table, or gives NULL. */
static entry_t *
take(table_t *table, const element_t *element, int place)
{
	for (entry_t **link = bucket_of(table, element, place); *link != NULL;
	    link = &(*link)->next) {
		entry_t *entry = *link;

		if (same_key(entry->element, element) &&
		    (element->has_key || entry->place == place)) {
			*link = entry->next;
			return entry;
		}
	}
	return NULL;
}

static element_t *change(node_t *parent, element_t *old, element_t *element);

/*
 * Shows element where old stands and gives the one that is shown then:
 * element, or old if it is the same.
 */
static element_t *
replace(node_t *parent, element_t *old, element_t *element)
{
	element_t *shown = change(parent, old, element);

	if (shown == NULL) {
		show(element);
		insert_element(parent, element, old->node);
		remove_element(parent, old);
		shown = element;
	}
	return shown;
}

/* An element to show, and what becomes of its node. */
typedef struct chosen {
	element_t *element;
	enum { STAYS, MOVES, IS_NEW } move;
} chosen_t;

/*
 * Shows the children of element where those of old stand below the node of
 * both, in two passes as React does. The first goes along both lists while
 * their keys agree; once no old child is left, the rest are new. The second
 * finds the old child of each element that is left by its key. A child stays
 * in its place if it stood behind every one that stayed before it, and moves
 * otherwise. The children of old are freed or become element's.
 */
static void
change_children(node_t *node, element_t *old, element_t *element)
{
	element_t *was = old->first;
	element_t *next = element->first;
	node_t *follower = NULL;
	chosen_t *chosen;
	table_t table;
	int place = 0, last, count = 0, i = 0;

	old->first = element->first = element->last = NULL;
	while (next != NULL && (was == NULL || same_key(was, next))) {
		element_t *after = next->next;

		next->next = NULL;
		if (was == NULL) {
			mount(next);
			insert_element(node, next, NULL);
			add(element, next);
		} else {
			element_t *rest = was->next;

			was->next = NULL;
			add(element, replace(node, was, next));
			was = rest;
		}
		next = after;
		place++;
	}
	if (next == NULL) {
		while (was != NULL) {
			element_t *rest = was->next;

			remove_element(node, was);
			was = rest;
		}
		return;
	}
	table = table_of(was, place);
	for (const element_t *e = next; e != NULL; e = e->next)
		count++;
	chosen = allocate(count * sizeof(*chosen));
	last = place;
	for (; next != NULL; place++, i++) {
		element_t *after = next->next;
		entry_t *entry = take(&table, next, place);

		next->next = NULL;
		chosen[i] = (chosen_t){ next, IS_NEW };
		if (entry == NULL) {
			mount(next);
		} else {
			element_t *shown;

			shown = change(node, entry->element, next);
			if (shown == NULL) {
				remove_element(node, entry->element);
				show(next);
			} else {
				chosen[i] = (chosen_t){ shown,
				    entry->place >= last ? STAYS : MOVES };
				if (entry->place > last)
					last = entry->place;
			}
		}
		next = after;
	}
	for (int b = 0; b < table.size; b++) {
		for (entry_t *e = table.buckets[b]; e != NULL; e = e->next)
			remove_element(node, e->element);
	}
	while (i-- > 0) {
		element_t *shown = chosen[i].element;

		if (chosen[i].move == IS_NEW) {
			insert_element(node, shown, follower);
		} else if (chosen[i].move == MOVES) {
			counts[MOVED]++;
			node_unlink(node, shown->node);
			node_link(node, shown->node, follower);
		}
		follower = shown->node;
	}
	for (i = 0; i < count; i++) {
		chosen[i].element->next = NULL;
		add(element, chosen[i].element);
	}
	free(chosen);
	free(table.buckets);
	free(table.entries);
}

/*
 * Shows element by changes to what shows old and gives the one that is shown
 * then, freeing the other; or gives NULL, with both as they were, if the two
 * are not of one kind.
 */
static element_t *
change(node_t *parent, element_t *old, element_t *element)
{
	counts[ELEMENTS]++;
	counts[COMPARED]++;
	if (old->kind != element->kind)
		return NULL;
	switch (element->kind) {
	case TEXT:
		if (strcmp(old->of.text, element->of.text) != 0)
			counts[TEXTS_CHANGED]++;
		element->node = old->node;
		element->node->text = element->of.text;
		break;
	case HOST:
		if (old->of.host.tag != element->of.host.tag)
			return NULL;
		element->node = old->node;
		change_attributes(element->node, &old->of.host.attributes,
		    &element->of.host.attributes);
		change_children(element->node, old, element);
		break;
	case PART:
		switch (compare(&old->of.part, &element->of.part)) {
		case ANOTHER:
			return NULL;
		case SAME:
			counts[SKIPPED]++;
			free_element(element);
			return old;
		case CHANGED:
			add(element, replace(parent, old->first,
			    render(&element->of.part)));
			element->node = element->first->node;
			break;
		}
		break;
	}
	free_element(old);
	return element;
}

/* The longest path that a step takes from the root of the page. */
enum { PATH = 5 };

/*
 * A step of a session: what the user does to the element that a path leads
 * to, a child's place for each host on the way; or, with a depth of SENT, an
 * event that comes from no element.
 */
enum { SENT = -1 };

typedef struct step {
	int depth;
	int path[PATH];
	gesture_t gesture;
	const char *text;
	event_t event;
} step_t;

static event_t
event_of(const element_t *shown, const step_t *step)
{
	for (int i = 0;; i++) {
		while (shown->kind == PART)
			shown = shown->first;
		if (i == step->depth)
			break;
		shown = shown->first;
		for (int n = step->path[i]; n > 0; n--)
			shown = shown->next;
	}
	for (int i = 0; i < shown->of.host.handler_count; i++) {
		const handler_t *handler = &shown->of.host.handlers[i];

		if (handler->gesture == step->gesture) {
			event_t event = handler->event;

			event.text = step->text;
			return event;
		}
	}
	abort();
}

static uint32_t
mix(uint32_t sum, int n)
{
	return sum * 31 + (uint32_t)n;
}

static uint32_t
mix_text(uint32_t sum, const char *text)
{
	for (; *text != '\0'; text++)
		sum = mix(sum, (unsigned char)*text);
	return sum;
}

/* Mixes node, those below it and those behind it into sum. */
static uint32_t
mix_document(uint32_t sum, const node_t *node)
{
	for (; node != NULL; node = node->next) {
		sum = mix(sum, node->tag);
		if (node->tag == CHARACTERS) {
			sum = mix_text(sum, node->text);
			continue;
		}
		for (int i = 0; i < node->attributes.count; i++) {
			const attribute_t *a = &node->attributes.at[i];

			sum += a->name == CHECKED || a->name == HEIGHT ?
			    mix((uint32_t)a->name, a->number) :
			    mix_text((uint32_t)a->name, a->text);
		}
		sum = mix_document(sum, node->first);
	}
	return mix(sum, 0);
}

/* The document is summed after every seventh step. */
enum { STEPS_TO_SUM = 7 };

/*
 * Opens the page of state in an empty document and plays session to it rounds
 * times. Gives a checksum of the sums of the document and of the counts.
 */
static int
play(state_t *state, const step_t *session, int steps, int rounds)
{
	node_t *document = new_node(DIVISION);
	element_t *shown;
	uint32_t sum = 0;

	memset(counts, 0, sizeof(counts));
	shown = part_element(page(state));
	mount(shown);
	insert_element(document, shown, NULL);
	for (int i = 0; i < steps * rounds; i++) {
		const step_t *step = &session[i % steps];
		event_t event = step->depth == SENT ? step->event :
		    event_of(shown, step);

		update(state, &event);
		shown = replace(document, shown, part_element(page(state)));
		if (i % STEPS_TO_SUM == STEPS_TO_SUM - 1)
			sum = mix_document(sum, document);
	}
	free_tree(shown);
	free(document);
	for (int i = 0; i < COUNTS; i++)
		sum = mix(sum, counts[i]);
	return (int)(sum & 0x3fffffff);
}

/*
 * The iteration count: the one argument, a decimal from 1 to INT_MAX, or
 * 1 without one; 0 for anything else, which run refuses.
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

/*
 * The main function of a program: runs benchmark as often as its argument
 * says, prints check, or the first result that differs from it, and gives 0
 * only when every run gave check.
 */
static int
run(int argc, char *argv[], int (*benchmark)(void), int check)
{
	int iterations = count_argument(argc, argv);
	int result = check;

	if (iterations == 0) {
		fprintf(stderr, "usage: %s [ITERATIONS]\n", argv[0]);
		return 2;
	}
	for (int i = 0; i < iterations && result == check; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == check ? 0 : 1;
}
