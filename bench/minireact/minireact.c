/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the LICENSE
 * file in the directory of this source file.
 */

/*
 * MiniReact: a small renderer of component trees, written from the MiniReact
 * benchmark of Hermes.
 *
 * Usage: minireact [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 85914225, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration
 * makes a root ROUNDS times. In each round a form with a closed dialog is
 * rendered to a string, two events change its state, and it is rendered again.
 *
 * An element belongs to who holds it: reconciling or mounting it takes it
 * apart, and a component's children belong to its properties until its render
 * takes them. A fiber that no element keeps is freed with those below it.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 85914225, ROUNDS = 24 };

static void *
allocate(size_t size)
{
	void *p = malloc(size);

	if (p == NULL)
		abort();
	return p;
}

typedef enum tag {
	BUTTON, DIV, HEADING1, HEADING2, HEADING3, INPUT, OPTION, PARAGRAPH,
	SELECT, TEXTAREA
} tag_t;

static const char *const tag_names[] = {
	"button", "div", "h1", "h2", "h3", "input", "option", "p", "select",
	"textarea"
};

/* The hosts that an event can be sent to by name. */
typedef enum host_id { TOGGLE_MODAL, UPDATE_TEXT, IDS } host_id_t;

static const char *const id_names[IDS] = { "toggle-modal", "update-text" };

enum { TEXT_SIZE = 40 };

static void
copy_text(char to[TEXT_SIZE], const char *text)
{
	if (strlen(text) >= TEXT_SIZE)
		abort();
	strcpy(to, text);
}

/* A state's value, in the member that its hook asks for. */
typedef struct value {
	char text[TEXT_SIZE];
	int number;
	bool flag;
} value_t;

/* The states of one component, in the order its render asks for them. */
typedef struct state {
	enum { TEXT_STATE, NUMBER_STATE, FLAG_STATE } kind;
	value_t value;
	struct state *next;
} state_t;

/* What the user did to a control: gave it a text, or switched it. */
typedef struct change {
	const char *text;
	bool is_switched;
} change_t;

typedef struct root root_t;

/*
 * A handler: what it calls, with the state it sets and, for a click, the flag
 * it sets it to.
 */
typedef struct handler {
	void (*call)(root_t *root, state_t *state, const change_t *change,
	    bool flag);
	state_t *state;
	bool flag;
} handler_t;

/* A property of a host. */
typedef struct property {
	enum {
		ID, KIND, TEXT_VALUE, NUMBER_VALUE, CHECKED, MIN, MAX, STEP,
		WIDTH, CLASS_NAME, ON_CLICK, ON_CHANGE
	} name;
	union {
		int number;			/* also ID and CHECKED */
		const char *constant;		/* KIND, CLASS_NAME */
		char text[TEXT_SIZE];		/* TEXT_VALUE */
		handler_t handler;		/* ON_CLICK, ON_CHANGE */
	} of;
} property_t;

enum { PROPERTIES = 6 };

typedef struct properties {
	int count;
	property_t at[PROPERTIES];
} properties_t;

typedef struct element element_t;

enum { OPTIONS = 3 };

/* An option of a select. */
typedef struct choice {
	const char *label;
	int value;
} choice_t;

/* A component with its properties. */
typedef struct component {
	enum {
		APP, BUTTON_OF, INPUT_OF, TEXTAREA_OF, SELECT_OF, CHECKBOX,
		RADIO, SLIDER, PROGRESS_BAR, SPINNER, MODAL, TOOLTIP
	} kind;
	host_id_t id;
	char text[TEXT_SIZE];
	int number, min, max, step;
	bool flag;
	choice_t options[OPTIONS];
	handler_t handler;
	element_t *children;
} component_t;

/* A list of elements goes by next. */
struct element {
	enum { WORDS, HOST, COMPONENT } kind;
	bool has_key;
	int key;
	element_t *next;
	union {
		char words[TEXT_SIZE];
		struct {
			tag_t tag;
			properties_t properties;
			element_t *children;
		} host;
		component_t component;
	} of;
};

/*
 * A fiber: the work for one element. parent, child and sibling link the fibers
 * into a tree; same_bucket links those with keys while they are looked up.
 */
typedef struct fiber {
	int kind;
	bool has_key, is_kept;
	int key;
	struct fiber *parent, *child, *sibling, *same_bucket;
	union {
		char words[TEXT_SIZE];
		struct {
			tag_t tag;
			properties_t properties;
		} host;
		struct {
			component_t component;
			state_t *states;
		} component;
	} of;
} fiber_t;

typedef struct counts {
	int rendered, mounted, kept, texts_changed, updates;
} counts_t;

/* An update of a state that waits for the next render. */
typedef struct update {
	state_t *state;
	value_t value;
	struct update *next;
} update_t;

/* A root: the tree of fibers, the updates that wait and the handlers. */
struct root {
	fiber_t *tree;
	update_t *waiting, **waiting_end;
	handler_t clicks[IDS], changes[IDS];
	counts_t *counts;
};

static update_t *
update_later(root_t *root, state_t *state)
{
	update_t *update = allocate(sizeof(*update));

	*update = (update_t){ .state = state };
	*root->waiting_end = update;
	root->waiting_end = &update->next;
	return update;
}

/*
 * The state hooks: the state at *place, made at the first render, after which
 * place moves to the link to the next one.
 */
static state_t *
use_state(state_t ***place, int kind, value_t initial)
{
	state_t *state = **place;

	if (state == NULL) {
		state = allocate(sizeof(*state));
		*state = (state_t){ .kind = kind, .value = initial };
		**place = state;
	} else if (state->kind != (typeof(state->kind))kind) {
		abort();
	}
	*place = &state->next;
	return state;
}

static void
set_flag(root_t *root, state_t *state, const change_t *change, bool flag)
{
	(void)change;
	update_later(root, state)->value.flag = flag;
}

static void
text_changed(root_t *root, state_t *state, const change_t *change, bool flag)
{
	(void)flag;
	if (change->text != NULL)
		copy_text(update_later(root, state)->value.text, change->text);
}

static void
number_changed(root_t *root, state_t *state, const change_t *change, bool flag)
{
	(void)flag;
	if (change->text != NULL)
		update_later(root, state)->value.number = atoi(change->text);
}

static void
switched(root_t *root, state_t *state, const change_t *change, bool flag)
{
	(void)flag;
	if (change->text == NULL)
		update_later(root, state)->value.flag = change->is_switched;
}

static element_t *
new_element(int kind)
{
	element_t *element = allocate(sizeof(*element));

	element->kind = kind;
	element->has_key = false;
	element->key = 0;
	element->next = NULL;
	return element;
}

static element_t *
words(const char *text)
{
	element_t *element = new_element(WORDS);

	copy_text(element->of.words, text);
	return element;
}

/* Puts rest behind element and gives element. */
static element_t *
then(element_t *element, element_t *rest)
{
	element->next = rest;
	return element;
}

/* A host with the list children below it. */
static element_t *
host(tag_t tag, element_t *children)
{
	element_t *element = new_element(HOST);

	element->of.host.tag = tag;
	element->of.host.properties.count = 0;
	element->of.host.children = children;
	return element;
}

static property_t *
new_property(element_t *element, int name)
{
	properties_t *properties = &element->of.host.properties;
	property_t *property;

	if (properties->count == PROPERTIES)
		abort();
	property = &properties->at[properties->count++];
	property->name = name;
	return property;
}

static element_t *
with_number(element_t *element, int name, int number)
{
	new_property(element, name)->of.number = number;
	return element;
}

static element_t *
with_constant(element_t *element, int name, const char *constant)
{
	new_property(element, name)->of.constant = constant;
	return element;
}

static element_t *
with_text(element_t *element, const char *text)
{
	strcpy(new_property(element, TEXT_VALUE)->of.text, text);
	return element;
}

static element_t *
with_handler(element_t *element, int name, handler_t handler)
{
	new_property(element, name)->of.handler = handler;
	return element;
}

static component_t *
new_component(element_t **element, int kind)
{
	*element = new_element(COMPONENT);
	(*element)->of.component = (component_t){ .kind = kind };
	return &(*element)->of.component;
}

/* Puts a new component at the end of a list and moves end behind it. */
static component_t *
append_component(element_t ***end, int kind)
{
	component_t *component = new_component(*end, kind);

	*end = &(**end)->next;
	return component;
}

static element_t *
render_app(state_t ***place)
{
	state_t *text = use_state(place, TEXT_STATE, (value_t){ .text = "" });
	state_t *number = use_state(place, NUMBER_STATE,
	    (value_t){ .number = 0 });
	state_t *is_checked = use_state(place, FLAG_STATE,
	    (value_t){ .flag = false });
	state_t *is_selected = use_state(place, FLAG_STATE,
	    (value_t){ .flag = false });
	state_t *is_open = use_state(place, FLAG_STATE,
	    (value_t){ .flag = false });
	state_t *is_tooltip_open = use_state(place, FLAG_STATE,
	    (value_t){ .flag = true });
	element_t *form = words("Form Elements"), *body, *button, *modal;
	element_t *tooltip, **end;
	component_t *c;

	form = host(HEADING2, form);
	end = &form->next;
	c = append_component(&end, INPUT_OF);
	c->id = UPDATE_TEXT;
	strcpy(c->text, text->value.text);
	c->handler = (handler_t){ text_changed, text, false };
	c = append_component(&end, TEXTAREA_OF);
	strcpy(c->text, text->value.text);
	c->handler = (handler_t){ text_changed, text, false };
	c = append_component(&end, SELECT_OF);
	c->options[0] = (choice_t){ "Option 1", 1 };
	c->options[1] = (choice_t){ "Option 2", 2 };
	c->options[2] = (choice_t){ "Option 3", 3 };
	c->handler = (handler_t){ number_changed, number, false };
	c = append_component(&end, CHECKBOX);
	c->flag = is_checked->value.flag;
	c->handler = (handler_t){ switched, is_checked, false };
	c = append_component(&end, RADIO);
	c->flag = is_selected->value.flag;
	c->handler = (handler_t){ switched, is_selected, false };
	c = append_component(&end, SLIDER);
	c->min = 0;
	c->max = 100;
	c->step = 1;
	c->number = number->value.number;
	c->handler = (handler_t){ number_changed, number, false };
	append_component(&end, PROGRESS_BAR)->number = number->value.number;
	append_component(&end, SPINNER);

	c = new_component(&tooltip, TOOLTIP);
	c->flag = is_tooltip_open->value.flag;
	c->handler = (handler_t){ set_flag, is_tooltip_open, false };
	c->children = then(host(HEADING3, words("Tooltip Content")),
	    host(PARAGRAPH, words("This is some tooltip content.")));
	c = new_component(&modal, MODAL);
	c->flag = is_open->value.flag;
	c->handler = (handler_t){ set_flag, is_open, false };
	c->children = then(host(HEADING2, words("Modal Content")),
	    then(host(PARAGRAPH, words("This is some modal content.")),
	    tooltip));
	c = new_component(&button, BUTTON_OF);
	c->id = TOGGLE_MODAL;
	c->handler = (handler_t){ set_flag, is_open, !is_open->value.flag };

	body = then(button, then(modal, host(DIV, form)));
	return host(DIV, then(host(HEADING1, words("React Benchmark")), body));
}

static element_t *
render_select(const component_t *c)
{
	element_t *options = NULL;

	for (int i = OPTIONS; i-- > 0;) {
		const choice_t *choice = &c->options[i];
		element_t *option = with_number(host(OPTION,
		    words(choice->label)), NUMBER_VALUE, choice->value);

		if (choice->value < 0)
			abort();
		option->has_key = true;
		option->key = choice->value;
		options = then(option, options);
	}
	return with_handler(host(SELECT, options), ON_CHANGE, c->handler);
}

static element_t *
class_div(const char *class, element_t *children)
{
	return with_constant(host(DIV, children), CLASS_NAME, class);
}

static void
free_elements(element_t *element)
{
	while (element != NULL) {
		element_t *next = element->next;

		if (element->kind == HOST)
			free_elements(element->of.host.children);
		else if (element->kind == COMPONENT)
			free_elements(element->of.component.children);
		free(element);
		element = next;
	}
}

/* The element that c gives for its properties and its states. */
static element_t *
render(component_t *c, state_t ***place)
{
	element_t *view, *children = c->children;

	c->children = NULL;
	switch (c->kind) {
	case APP:
		return render_app(place);
	case BUTTON_OF:
		view = with_number(host(BUTTON, words("Click me")), ID, c->id);
		return with_handler(view, ON_CLICK, c->handler);
	case INPUT_OF:
		view = with_number(host(INPUT, NULL), ID, c->id);
		with_constant(view, KIND, "text");
		with_handler(view, ON_CHANGE, c->handler);
		return with_text(view, c->text);
	case TEXTAREA_OF:
		return with_handler(host(TEXTAREA, words(c->text)), ON_CHANGE,
		    c->handler);
	case SELECT_OF:
		return render_select(c);
	case CHECKBOX:
	case RADIO:
		view = with_constant(host(INPUT, NULL), KIND,
		    c->kind == RADIO ? "radio" : "checkbox");
		with_number(view, CHECKED, c->flag);
		return with_handler(view, ON_CHANGE, c->handler);
	case SLIDER:
		view = with_constant(host(INPUT, NULL), KIND, "range");
		with_number(with_number(view, MIN, c->min), MAX,
		    c->max);
		with_number(with_number(view, STEP, c->step),
		    NUMBER_VALUE, c->number);
		return with_handler(view, ON_CHANGE, c->handler);
	case PROGRESS_BAR:
		return with_number(host(DIV, NULL), WIDTH, c->number);
	case SPINNER:
		return class_div("spinner", words("Loading..."));
	case MODAL:
		if (!c->flag) {
			free_elements(children);
			return class_div("modal closed", NULL);
		}
		view = with_handler(class_div("overlay", words("X")), ON_CLICK,
		    c->handler);
		return class_div("modal open",
		    then(view, class_div("content", children)));
	case TOOLTIP:
		if (!c->flag) {
			free_elements(children);
			return class_div("tooltip closed", NULL);
		}
		return class_div("tooltip open", then(class_div("arrow", NULL),
		    class_div("content", children)));
	}
	abort();
}

static void
free_fiber(fiber_t *fiber)
{
	while (fiber->child != NULL) {
		fiber_t *child = fiber->child;

		fiber->child = child->sibling;
		free_fiber(child);
	}
	if (fiber->kind == COMPONENT) {
		free_elements(fiber->of.component.component.children);
		while (fiber->of.component.states != NULL) {
			state_t *state = fiber->of.component.states;

			fiber->of.component.states = state->next;
			free(state);
		}
	}
	free(fiber);
}

/*
 * A new fiber for element, and for those below it as far as its hosts reach.
 * Frees element.
 */
static fiber_t *
mount(counts_t *counts, element_t *element, fiber_t *parent)
{
	fiber_t *fiber = allocate(sizeof(*fiber)), **link = &fiber->child;
	element_t *next, *child = NULL;

	counts->mounted++;
	fiber->kind = element->kind;
	fiber->has_key = element->has_key;
	fiber->key = element->key;
	fiber->parent = parent;
	fiber->child = fiber->sibling = fiber->same_bucket = NULL;
	fiber->is_kept = false;
	switch (element->kind) {
	case WORDS:
		strcpy(fiber->of.words, element->of.words);
		break;
	case HOST:
		fiber->of.host.tag = element->of.host.tag;
		fiber->of.host.properties = element->of.host.properties;
		child = element->of.host.children;
		break;
	case COMPONENT:
		fiber->of.component.component = element->of.component;
		fiber->of.component.states = NULL;
		break;
	}
	free(element);
	for (; child != NULL; child = next) {
		next = child->next;
		*link = mount(counts, child, fiber);
		link = &(*link)->sibling;
	}
	return fiber;
}

static void	reconcile_children(counts_t *counts, fiber_t *parent,
		    element_t *children);

/*
 * The fiber for element where former stood: the same one if its type is
 * element's, with element's properties, or a new one. Frees element and marks
 * former if it is kept.
 */
static fiber_t *
reconcile(counts_t *counts, fiber_t *parent, fiber_t *former,
    element_t *element)
{
	if (former == NULL || former->kind != (int)element->kind)
		return mount(counts, element, parent);
	switch (element->kind) {
	case WORDS:
		if (strcmp(former->of.words, element->of.words) != 0) {
			counts->texts_changed++;
			strcpy(former->of.words, element->of.words);
		}
		break;
	case HOST:
		if (former->of.host.tag != element->of.host.tag)
			return mount(counts, element, parent);
		former->of.host.properties = element->of.host.properties;
		reconcile_children(counts, former, element->of.host.children);
		break;
	case COMPONENT:
		if (former->of.component.component.kind !=
		    element->of.component.kind)
			return mount(counts, element, parent);
		free_elements(former->of.component.component.children);
		former->of.component.component = element->of.component;
		break;
	}
	counts->kept++;
	former->is_kept = true;
	free(element);
	return former;
}

enum { BUCKETS = 8 };

/*
 * A child with a key takes the fiber of that key, and one without takes the
 * fiber in its place if that has no key either. The fibers with keys are in
 * buckets by key if there is more than one child.
 */
static void
reconcile_children(counts_t *counts, fiber_t *parent, element_t *children)
{
	fiber_t *first = parent->child, *in_place = first, *next_fiber;
	fiber_t *buckets[BUCKETS] = { NULL }, **link = &parent->child;
	fiber_t *made[BUCKETS + 1], *former;
	bool is_only = children != NULL && children->next == NULL;
	int count = 0;

	if (children != NULL && !is_only) {
		for (fiber_t *f = first; f != NULL; f = f->sibling) {
			if (f->has_key) {
				f->same_bucket = buckets[f->key % BUCKETS];
				buckets[f->key % BUCKETS] = f;
			}
		}
	}
	for (element_t *e = children, *next; e != NULL; e = next) {
		next = e->next;
		if (is_only) {
			former = first;
		} else if (e->has_key) {
			former = buckets[e->key % BUCKETS];
			while (former != NULL && former->key != e->key)
				former = former->same_bucket;
		} else {
			former = in_place != NULL && !in_place->has_key ?
			    in_place : NULL;
		}
		if (in_place != NULL)
			in_place = in_place->sibling;
		if (count == BUCKETS + 1)
			abort();
		made[count++] = reconcile(counts, parent, former, e);
	}
	for (fiber_t *f = first; f != NULL; f = next_fiber) {
		next_fiber = f->sibling;
		if (!f->is_kept)
			free_fiber(f);
		else
			f->is_kept = false;
	}
	for (int i = 0; i < count; i++) {
		*link = made[i];
		link = &made[i]->sibling;
	}
	*link = NULL;
}

static void
render_fiber(root_t *root, fiber_t *fiber)
{
	const properties_t *properties = &fiber->of.host.properties;
	int id = IDS;

	if (fiber->kind == COMPONENT) {
		state_t **place = &fiber->of.component.states;
		fiber_t *child = fiber->child;

		root->counts->rendered++;
		fiber->child = reconcile(root->counts, fiber, child,
		    render(&fiber->of.component.component, &place));
		if (child != NULL && child != fiber->child)
			free_fiber(child);
		fiber->child->is_kept = false;
	}
	if (fiber->kind != HOST)
		return;
	for (int i = 0; i < properties->count && id == IDS; i++) {
		if (properties->at[i].name == ID)
			id = properties->at[i].of.number;
	}
	for (int i = 0; i < properties->count && id != IDS; i++) {
		const property_t *property = &properties->at[i];

		if (property->name == ON_CLICK)
			root->clicks[id] = property->of.handler;
		else if (property->name == ON_CHANGE)
			root->changes[id] = property->of.handler;
	}
}

/* The next fiber in preorder that is not below fiber. */
static fiber_t *
after(fiber_t *fiber)
{
	while (fiber != NULL && fiber->sibling == NULL)
		fiber = fiber->parent;
	return fiber == NULL ? NULL : fiber->sibling;
}

/* Applies an update and tells whether it changed its state. */
static bool
apply(const update_t *update)
{
	value_t *value = &update->state->value;
	bool changed = false;

	switch (update->state->kind) {
	case TEXT_STATE:
		changed = strcmp(value->text, update->value.text) != 0;
		break;
	case NUMBER_STATE:
		changed = value->number != update->value.number;
		break;
	case FLAG_STATE:
		changed = value->flag != update->value.flag;
		break;
	}
	*value = update->value;
	return changed;
}

/*
 * Applies the updates that wait and renders the tree if one changed a state,
 * or if there is no tree yet.
 */
static void
work(root_t *root)
{
	bool must_render = root->tree == NULL;

	while (root->waiting != NULL) {
		update_t *update = root->waiting;

		root->counts->updates++;
		if (apply(update))
			must_render = true;
		root->waiting = update->next;
		free(update);
	}
	root->waiting_end = &root->waiting;
	if (root->tree == NULL) {
		element_t *app;

		new_component(&app, APP);
		root->tree = mount(root->counts, app, NULL);
	}
	if (!must_render)
		return;
	for (fiber_t *fiber = root->tree; fiber != NULL;
	    fiber = fiber->child != NULL ? fiber->child : after(fiber))
		render_fiber(root, fiber);
}

/* A text that grows at its end. */
typedef struct output {
	char *text;
	size_t size, room;
} output_t;

static void
put_bytes(output_t *out, const char *text, size_t size)
{
	if (out->room - out->size < size) {
		out->room = (out->room + size) * 2;
		out->text = realloc(out->text, out->room);
		if (out->text == NULL)
			abort();
	}
	memcpy(out->text + out->size, text, size);
	out->size += size;
}

static void
put(output_t *out, const char *text)
{
	put_bytes(out, text, strlen(text));
}

static void
start_line(output_t *out, int level)
{
	if (out->size != 0)
		put(out, "\n");
	while (level-- > 0)
		put(out, " ");
}

/* Puts a property after the tag's name; a handler has no text. */
static void
put_property(output_t *out, const property_t *property)
{
	static const char *const names[] = {
		[ID] = "id", [KIND] = "type", [TEXT_VALUE] = "value",
		[NUMBER_VALUE] = "value", [CHECKED] = "checked",
		[MIN] = "min", [MAX] = "max", [STEP] = "step",
		[WIDTH] = "style", [CLASS_NAME] = "className"
	};
	char number[16];

	if (property->name == ON_CLICK || property->name == ON_CHANGE)
		return;
	put(out, " ");
	put(out, names[property->name]);
	put(out, "=");
	switch (property->name) {
	case ID:
	case KIND:
	case CLASS_NAME:
	case TEXT_VALUE:
		put(out, "\"");
		put(out, property->name == ID ?
		    id_names[property->of.number] :
		    property->name == TEXT_VALUE ? property->of.text :
		    property->of.constant);
		put(out, "\"");
		break;
	case CHECKED:
		put(out, property->of.number != 0 ? "true" : "false");
		break;
	default:
		snprintf(number, sizeof(number), "%d", property->of.number);
		if (property->name == WIDTH)
			put(out, "{\"width\":\"");
		put(out, number);
		if (property->name == WIDTH)
			put(out, "%\"}");
		break;
	}
}

static void
print(output_t *out, const fiber_t *fiber, int level)
{
	const properties_t *properties = &fiber->of.host.properties;
	const char *name;

	if (fiber->kind == WORDS) {
		if (fiber->of.words[0] != '\0') {
			start_line(out, level);
			put(out, fiber->of.words);
		}
		return;
	}
	if (fiber->kind == COMPONENT) {
		for (fiber_t *f = fiber->child; f != NULL; f = f->sibling)
			print(out, f, level);
		return;
	}
	name = tag_names[fiber->of.host.tag];
	start_line(out, level);
	put(out, "<");
	put(out, name);
	for (int i = 0; i < properties->count; i++)
		put_property(out, &properties->at[i]);
	if (fiber->child == NULL) {
		put(out, " />");
		return;
	}
	put(out, ">");
	for (fiber_t *f = fiber->child; f != NULL; f = f->sibling)
		print(out, f, level + 1);
	start_line(out, level);
	put(out, "</");
	put(out, name);
	put(out, ">");
}

static output_t
render_to_string(root_t *root)
{
	output_t out = { NULL, 0, 0 };

	work(root);
	print(&out, root->tree, 0);
	return out;
}

static uint32_t
mix(uint32_t sum, int n)
{
	return sum * 31 + (uint32_t)n;
}

static uint32_t
mix_output(uint32_t sum, const output_t *out)
{
	for (size_t i = 0; i < out->size; i++)
		sum = mix(sum, (unsigned char)out->text[i]);
	return sum;
}

static void
call(root_t *root, handler_t handler, const change_t *change)
{
	if (handler.call == NULL)
		abort();
	handler.call(root, handler.state, change, handler.flag);
}

static int
benchmark(void)
{
	counts_t counts = { 0 };
	uint32_t sum = 0;

	for (int round = 1; round <= ROUNDS; round++) {
		root_t root = { .counts = &counts };
		output_t closed, opened;

		root.waiting_end = &root.waiting;
		closed = render_to_string(&root);
		call(&root, root.clicks[TOGGLE_MODAL], NULL);
		call(&root, root.changes[UPDATE_TEXT],
		    &(change_t){ .text = "!!!!! some text !!!!!" });
		opened = render_to_string(&root);
		sum = mix(mix(sum, (int)closed.size), (int)opened.size);
		if (round == ROUNDS)
			sum = mix_output(mix_output(sum, &closed), &opened);
		free(closed.text);
		free(opened.text);
		free_fiber(root.tree);
	}
	sum = mix(mix(sum, counts.rendered), counts.mounted);
	sum = mix(mix(sum, counts.kept), counts.texts_changed);
	return (int)(mix(sum, counts.updates) & 0x3fffffff);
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
		fprintf(stderr, "usage: minireact [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
