/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * ui: a small user interface, a thermostat's panel, from input events to
 * pixels.
 *
 * Usage: ui [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 40137, or the first result that differs from it, and
 * exits 0 only when every run gave the check value. One iteration makes the
 * panel, plays a recorded stream of touches and clock ticks to it, drawing
 * what changed after each, and takes a checksum of the framebuffer.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 40137 };

/*
 * A rectangle of pixels, from left and top up to but not including right and
 * bottom.
 */
typedef struct {
	int left, top, right, bottom;
} rect_t;

static int
min(int a, int b)
{
	return a < b ? a : b;
}

static int
max(int a, int b)
{
	return a > b ? a : b;
}

static bool
is_empty(rect_t r)
{
	return r.left >= r.right || r.top >= r.bottom;
}

static rect_t
intersection(rect_t a, rect_t b)
{
	return (rect_t){
		.left = max(a.left, b.left), .top = max(a.top, b.top),
		.right = min(a.right, b.right),
		.bottom = min(a.bottom, b.bottom),
	};
}

/* The smallest rectangle around both. */
static rect_t
around(rect_t a, rect_t b)
{
	return (rect_t){
		.left = min(a.left, b.left), .top = min(a.top, b.top),
		.right = max(a.right, b.right),
		.bottom = max(a.bottom, b.bottom),
	};
}

static bool
overlaps(rect_t a, rect_t b)
{
	return !is_empty(intersection(a, b));
}

static bool
contains(rect_t r, int x, int y)
{
	return r.left <= x && x < r.right && r.top <= y && y < r.bottom;
}

static bool
same_rect(rect_t a, rect_t b)
{
	return a.left == b.left && a.top == b.top && a.right == b.right &&
	    a.bottom == b.bottom;
}

static rect_t
inset(rect_t r, int by)
{
	return (rect_t){ r.left + by, r.top + by, r.right - by, r.bottom - by };
}

enum { SCREEN_WIDTH = 96, SCREEN_HEIGHT = 64 };

static const rect_t screen = { 0, 0, SCREEN_WIDTH, SCREEN_HEIGHT };

/*
 * The framebuffer: rows of pixels, each a color of 5 bits of red, 6 of green
 * and 5 of blue in two bytes, the high one first, as a display takes them.
 */
enum { FRAMEBUFFER_BYTES = 2 * SCREEN_WIDTH * SCREEN_HEIGHT };

enum {
	BLACK = 0x0000,
	DARK = 0x2124,
	GRAY = 0x7bef,
	WHITE = 0xffff,
	ORANGE = 0xfc00,
	BLUE = 0x041f,
};

static void
set_pixel(uint8_t *pixels, int x, int y, int color)
{
	int i = 2 * (y * SCREEN_WIDTH + x);

	pixels[i] = (uint8_t)(color / 256);
	pixels[i + 1] = (uint8_t)(color % 256);
}

/* Drawing changes only pixels inside clip. */
static void
fill(uint8_t *pixels, rect_t clip, rect_t rect, int color)
{
	rect_t r = intersection(clip, rect);

	for (int y = r.top; y < r.bottom; y++) {
		for (int x = r.left; x < r.right; x++)
			set_pixel(pixels, x, y, color);
	}
}

enum { GLYPH_WIDTH = 5, GLYPH_HEIGHT = 7 };

/*
 * The glyphs that the panel shows, 5 pixels wide and 7 high: a byte for each
 * column, whose bit 0 is the top row.
 */
static const uint8_t font[128][GLYPH_WIDTH] = {
	[' '] = { 0x00, 0x00, 0x00, 0x00, 0x00 },
	['+'] = { 0x08, 0x08, 0x3e, 0x08, 0x08 },
	['-'] = { 0x08, 0x08, 0x08, 0x08, 0x08 },
	['0'] = { 0x3e, 0x41, 0x41, 0x41, 0x3e },
	['1'] = { 0x00, 0x42, 0x7f, 0x40, 0x00 },
	['2'] = { 0x62, 0x51, 0x49, 0x49, 0x46 },
	['3'] = { 0x41, 0x49, 0x49, 0x49, 0x36 },
	['4'] = { 0x0f, 0x08, 0x08, 0x7f, 0x08 },
	['5'] = { 0x27, 0x45, 0x45, 0x45, 0x39 },
	['6'] = { 0x3e, 0x49, 0x49, 0x49, 0x30 },
	['7'] = { 0x01, 0x01, 0x71, 0x0d, 0x03 },
	['8'] = { 0x36, 0x49, 0x49, 0x49, 0x36 },
	['9'] = { 0x06, 0x49, 0x49, 0x49, 0x3e },
	['A'] = { 0x7c, 0x12, 0x11, 0x12, 0x7c },
	['C'] = { 0x3e, 0x41, 0x41, 0x41, 0x41 },
	['D'] = { 0x7f, 0x41, 0x41, 0x41, 0x3e },
	['E'] = { 0x7f, 0x49, 0x49, 0x49, 0x41 },
	['F'] = { 0x7f, 0x09, 0x09, 0x09, 0x01 },
	['H'] = { 0x7f, 0x08, 0x08, 0x08, 0x7f },
	['I'] = { 0x00, 0x41, 0x7f, 0x41, 0x00 },
	['L'] = { 0x7f, 0x40, 0x40, 0x40, 0x40 },
	['M'] = { 0x7f, 0x02, 0x0c, 0x02, 0x7f },
	['N'] = { 0x7f, 0x06, 0x08, 0x30, 0x7f },
	['O'] = { 0x3e, 0x41, 0x41, 0x41, 0x3e },
	['R'] = { 0x7f, 0x09, 0x19, 0x29, 0x46 },
	['T'] = { 0x01, 0x01, 0x7f, 0x01, 0x01 },
};

static void
draw_glyph(uint8_t *pixels, rect_t clip, int x, int y, char c, int color)
{
	const uint8_t *columns = font[(unsigned char)c];

	for (int i = 0; i < GLYPH_WIDTH; i++) {
		for (int j = 0; j < GLYPH_HEIGHT; j++) {
			if ((columns[i] & 1 << j) != 0 &&
			    contains(clip, x + i, y + j))
				set_pixel(pixels, x + i, y + j, color);
		}
	}
}

/* The longest text, with its end. */
enum { TEXT = 8 };

/* Each character of a text takes its glyph and a column of space. */
static int
text_width(const char *text)
{
	return (int)strlen(text) * (GLYPH_WIDTH + 1);
}

/* Draws a text in the middle of a rectangle. */
static void
draw_centered(uint8_t *pixels, rect_t clip, rect_t r, const char *text,
    int color)
{
	int x = r.left + (r.right - r.left - text_width(text) + 1) / 2;
	int y = r.top + (r.bottom - r.top - GLYPH_HEIGHT) / 2;

	for (; *text != '\0'; text++) {
		draw_glyph(pixels, clip, x, y, *text, color);
		x += GLYPH_WIDTH + 1;
	}
}

/* Writes a natural number below 1000 in decimal; the answer is its end. */
static char *
digits(char *text, int n)
{
	if (n >= 10)
		text = digits(text, n / 10);
	*text = (char)('0' + n % 10);
	text[1] = '\0';
	return text + 1;
}

/*
 * What the thermostat keeps: temperatures in degrees Celsius, and the speed
 * of its fan from 0 to 100.
 */
typedef struct {
	bool on;
	int target, room, fan;
} thermostat_t;

typedef enum { COLUMN, ROW, LABEL, BUTTON, GAUGE, SLIDER } kind_t;

enum { MAX_CHILDREN = 4 };

/*
 * A widget has the bounds that the layout gives it, and what it was last
 * drawn with: a widget is drawn again when that is no longer what its
 * function answers. A level goes from 0 to 100.
 */
typedef struct widget {
	kind_t kind;
	rect_t bounds;
	/* A column or a row. */
	int count;
	struct widget *children[MAX_CHILDREN];
	/* A label or a button. */
	void (*text)(const thermostat_t *t, char text[TEXT]);
	char shown_text[TEXT];
	/* A button. */
	bool pressed;
	void (*action)(thermostat_t *t);
	/* A gauge or a slider. */
	int (*level)(const thermostat_t *t);
	int shown_level;
	/* A slider. */
	void (*set)(thermostat_t *t, int level);
} widget_t;

/*
 * The damage: rectangles to draw again, none of which overlap, linked from
 * the last one added.
 */
typedef struct damage {
	rect_t rect;
	struct damage *next;
} damage_t;

/*
 * The panel, which it owns, the widget that took the last press, the damage
 * and the framebuffer.
 */
typedef struct {
	thermostat_t thermostat;
	widget_t *root;
	widget_t *captured;
	damage_t *damaged;
	uint8_t pixels[FRAMEBUFFER_BYTES];
} ui_t;

static void *
allocate(size_t size)
{
	void *p = malloc(size);

	if (p == NULL)
		abort();
	return p;
}

/*
 * Adds a rectangle to the damage. One that overlaps others takes their place
 * and is grown around them.
 */
static void
damage(ui_t *ui, rect_t rect)
{
	damage_t **link = &ui->damaged, *new;

	if (is_empty(rect))
		return;
	while (*link != NULL) {
		damage_t *other = *link;

		if (!overlaps(rect, other->rect)) {
			link = &other->next;
			continue;
		}
		rect = around(rect, other->rect);
		*link = other->next;
		free(other);
		link = &ui->damaged;
	}
	new = allocate(sizeof(*new));
	*new = (damage_t){ .rect = rect, .next = ui->damaged };
	ui->damaged = new;
}

/*
 * Asks every widget what it has to show, and damages those where that
 * changed. The answer is whether a text has another length, so that the
 * layout may change.
 */
static bool
refresh(ui_t *ui, widget_t *w)
{
	bool resized = false;

	switch (w->kind) {
	case COLUMN:
	case ROW:
		for (int i = 0; i < w->count; i++) {
			if (refresh(ui, w->children[i]))
				resized = true;
		}
		break;
	case LABEL:
	case BUTTON: {
		char text[TEXT];

		w->text(&ui->thermostat, text);
		if (strcmp(text, w->shown_text) != 0) {
			resized = strlen(text) != strlen(w->shown_text);
			memcpy(w->shown_text, text, TEXT);
			damage(ui, w->bounds);
		}
		break;
	}
	case GAUGE:
	case SLIDER: {
		int level = w->level(&ui->thermostat);

		if (level != w->shown_level) {
			w->shown_level = level;
			damage(ui, w->bounds);
		}
		break;
	}
	}
	return resized;
}

enum { GAP = 2, LEVEL_WIDTH = 24 };

typedef struct {
	int width, height;
} extent_t;

/* The width and the height that a widget needs. */
static extent_t
needs(const widget_t *w)
{
	extent_t e = { 0, 0 };

	switch (w->kind) {
	case COLUMN:
		for (int i = 0; i < w->count; i++) {
			extent_t child = needs(w->children[i]);

			e.width = max(e.width, child.width);
			e.height += child.height;
		}
		break;
	case ROW:
		for (int i = 0; i < w->count; i++) {
			extent_t child = needs(w->children[i]);

			e.width += child.width;
			e.height = max(e.height, child.height);
		}
		break;
	case LABEL:
		e.width = text_width(w->shown_text) + GAP;
		e.height = GLYPH_HEIGHT + GAP;
		break;
	case BUTTON:
		e.width = text_width(w->shown_text) + 4 * GAP;
		e.height = GLYPH_HEIGHT + 2 * GAP;
		break;
	case GAUGE:
	case SLIDER:
		e.width = LEVEL_WIDTH;
		e.height = GLYPH_HEIGHT + GAP;
		break;
	}
	return e;
}

static bool
stretches(const widget_t *w)
{
	return w->kind == GAUGE || w->kind == SLIDER;
}

/*
 * Gives a widget its bounds. The rows of a column share the height that is
 * left over, and the gauges and sliders of a row the width.
 */
static void
place(ui_t *ui, widget_t *w, rect_t rect)
{
	extent_t e = needs(w);
	rect_t r = rect;
	int stretched = 0, extra = 0;

	if (!same_rect(w->bounds, rect)) {
		damage(ui, w->bounds);
		damage(ui, rect);
		w->bounds = rect;
	}
	if (w->kind == COLUMN) {
		if (w->count > 0)
			extra = (rect.bottom - rect.top - e.height) / w->count;
		for (int i = 0; i < w->count; i++) {
			widget_t *child = w->children[i];

			r.bottom = r.top + needs(child).height + extra;
			place(ui, child, r);
			r.top = r.bottom;
		}
	} else if (w->kind == ROW) {
		for (int i = 0; i < w->count; i++) {
			if (stretches(w->children[i]))
				stretched++;
		}
		if (stretched > 0)
			extra = (rect.right - rect.left - e.width) / stretched;
		for (int i = 0; i < w->count; i++) {
			widget_t *child = w->children[i];

			r.right = r.left + needs(child).width +
			    (stretches(child) ? extra : 0);
			place(ui, child, r);
			r.left = r.right;
		}
	}
}

/* The pixel column of a level between the ends of a rectangle. */
static int
level_to_x(rect_t r, int level)
{
	return r.left + level * (r.right - r.left - 1) / 100;
}

static int
x_to_level(rect_t r, int x)
{
	return max(0, min(100, (x - r.left) * 100 / (r.right - r.left - 1)));
}

/* Draws the part of a widget that is inside clip. */
static void
draw(uint8_t *pixels, rect_t clip, const widget_t *w)
{
	rect_t face, track;
	int x, middle;

	if (!overlaps(clip, w->bounds))
		return;
	switch (w->kind) {
	case COLUMN:
	case ROW:
		for (int i = 0; i < w->count; i++)
			draw(pixels, clip, w->children[i]);
		break;
	case LABEL:
		draw_centered(pixels, clip, w->bounds, w->shown_text, WHITE);
		break;
	case BUTTON:
		face = inset(w->bounds, 1);
		fill(pixels, clip, face, WHITE);
		fill(pixels, clip, inset(face, 1), w->pressed ? ORANGE : GRAY);
		draw_centered(pixels, clip, face, w->shown_text,
		    w->pressed ? BLACK : WHITE);
		break;
	case GAUGE:
		track = inset(w->bounds, 2);
		x = level_to_x(track, w->shown_level);
		fill(pixels, clip, track, DARK);
		track.right = x + 1;
		fill(pixels, clip, track, ORANGE);
		break;
	case SLIDER:
		track = inset(w->bounds, 2);
		x = level_to_x(track, w->shown_level);
		middle = (track.top + track.bottom) / 2;
		fill(pixels, clip, (rect_t){ track.left, middle, track.right,
		    middle + 1 }, GRAY);
		fill(pixels, clip, (rect_t){ x - 1, track.top, x + 2,
		    track.bottom }, BLUE);
		break;
	}
}

/* The innermost button or slider at a point, or NULL. */
static widget_t *
find(widget_t *w, int x, int y)
{
	if (!contains(w->bounds, x, y))
		return NULL;
	if (w->kind == BUTTON || w->kind == SLIDER)
		return w;
	for (int i = 0; i < w->count; i++) {
		widget_t *found = find(w->children[i], x, y);

		if (found != NULL)
			return found;
	}
	return NULL;
}

static void
room_label(const thermostat_t *t, char text[TEXT])
{
	(void)t;
	strcpy(text, "ROOM");
}

static void
fan_label(const thermostat_t *t, char text[TEXT])
{
	(void)t;
	strcpy(text, "FAN");
}

static void
minus_label(const thermostat_t *t, char text[TEXT])
{
	(void)t;
	strcpy(text, "-");
}

static void
plus_label(const thermostat_t *t, char text[TEXT])
{
	(void)t;
	strcpy(text, "+");
}

static void
room_degrees(const thermostat_t *t, char text[TEXT])
{
	strcpy(digits(text, t->room), "C");
}

static void
target_degrees(const thermostat_t *t, char text[TEXT])
{
	strcpy(digits(text, t->target), "C");
}

static void
fan_speed(const thermostat_t *t, char text[TEXT])
{
	digits(text, t->fan);
}

static void
status(const thermostat_t *t, char text[TEXT])
{
	if (!t->on)
		strcpy(text, "OFF");
	else if (t->room < t->target)
		strcpy(text, "HEAT");
	else if (t->room > t->target)
		strcpy(text, "COOL");
	else
		strcpy(text, "IDLE");
}

static void
switch_label(const thermostat_t *t, char text[TEXT])
{
	strcpy(text, t->on ? "OFF" : "ON");
}

static void
lower_target(thermostat_t *t)
{
	t->target = max(5, t->target - 1);
}

static void
raise_target(thermostat_t *t)
{
	t->target = min(35, t->target + 1);
}

static void
switch_power(thermostat_t *t)
{
	t->on = !t->on;
}

static int
room_level(const thermostat_t *t)
{
	return t->room * 2;
}

static int
fan_level(const thermostat_t *t)
{
	return t->fan;
}

static int
fan_running(const thermostat_t *t)
{
	return t->on ? t->fan : 0;
}

static void
set_fan(thermostat_t *t, int level)
{
	t->fan = level;
}

static widget_t *
new_widget(widget_t widget)
{
	widget_t *w = allocate(sizeof(*w));

	*w = widget;
	return w;
}

static void
free_widget(widget_t *w)
{
	for (int i = 0; i < w->count; i++)
		free_widget(w->children[i]);
	free(w);
}

/* The panel for a thermostat. */
static widget_t *
new_panel(void)
{
	widget_t *room = new_widget((widget_t){
		.kind = ROW, .count = 3, .children = {
			new_widget((widget_t){
			    .kind = LABEL, .text = room_label }),
			new_widget((widget_t){
			    .kind = LABEL, .text = room_degrees }),
			new_widget((widget_t){
			    .kind = LABEL, .text = status }),
		},
	});
	widget_t *target = new_widget((widget_t){
		.kind = ROW, .count = 4, .children = {
			new_widget((widget_t){
			    .kind = BUTTON, .text = minus_label,
			    .action = lower_target }),
			new_widget((widget_t){
			    .kind = LABEL, .text = target_degrees }),
			new_widget((widget_t){
			    .kind = BUTTON, .text = plus_label,
			    .action = raise_target }),
			new_widget((widget_t){
			    .kind = GAUGE, .level = room_level }),
		},
	});
	widget_t *fan = new_widget((widget_t){
		.kind = ROW, .count = 3, .children = {
			new_widget((widget_t){
			    .kind = LABEL, .text = fan_label }),
			new_widget((widget_t){
			    .kind = SLIDER, .level = fan_level,
			    .set = set_fan }),
			new_widget((widget_t){
			    .kind = LABEL, .text = fan_speed }),
		},
	});
	widget_t *power = new_widget((widget_t){
		.kind = ROW, .count = 2, .children = {
			new_widget((widget_t){
			    .kind = BUTTON, .text = switch_label,
			    .action = switch_power }),
			new_widget((widget_t){
			    .kind = GAUGE, .level = fan_running }),
		},
	});

	return new_widget((widget_t){
		.kind = COLUMN, .count = 4,
		.children = { room, target, fan, power },
	});
}

enum { OUTSIDE = 12 };

/*
 * A second passes: the room gets warmer or colder, faster with the fan.
 */
static void
tick(thermostat_t *t)
{
	int goal = t->on ? t->target : OUTSIDE;
	int step = t->on ? 1 + t->fan / 50 : 1;

	if (t->room < goal)
		t->room = min(goal, t->room + step);
	else
		t->room = max(goal, t->room - step);
}

typedef struct {
	enum { PRESS, MOVE, RELEASE, TICK } type;
	int x, y;
} event_t;

/*
 * The recorded events: the target is raised and lowered, the fan's slider is
 * dragged past its ends, a button is let go of outside it, and the thermostat
 * is turned off and on.
 */
static const event_t events[] = {
	{ TICK, 0, 0 }, { PRESS, 40, 22 }, { RELEASE, 41, 23 },
	{ PRESS, 41, 23 }, { RELEASE, 42, 24 }, { PRESS, 42, 22 },
	{ RELEASE, 43, 23 }, { PRESS, 40, 23 }, { RELEASE, 41, 24 },
	{ TICK, 0, 0 }, { PRESS, 38, 40 }, { MOVE, 44, 40 }, { MOVE, 51, 39 },
	{ MOVE, 59, 38 }, { MOVE, 68, 40 }, { MOVE, 77, 39 }, { MOVE, 88, 38 },
	{ MOVE, 95, 40 }, { TICK, 0, 0 }, { RELEASE, 95, 38 }, { TICK, 0, 0 },
	{ TICK, 0, 0 }, { PRESS, 6, 23 }, { RELEASE, 7, 24 }, { PRESS, 7, 24 },
	{ RELEASE, 8, 25 }, { PRESS, 8, 23 }, { RELEASE, 9, 24 },
	{ PRESS, 9, 24 }, { RELEASE, 10, 25 }, { PRESS, 6, 23 },
	{ RELEASE, 7, 24 }, { PRESS, 7, 24 }, { RELEASE, 8, 25 },
	{ TICK, 0, 0 }, { TICK, 0, 0 }, { PRESS, 8, 24 }, { RELEASE, 18, 30 },
	{ PRESS, 70, 39 }, { MOVE, 61, 39 }, { MOVE, 49, 40 },
	{ MOVE, 37, 39 }, { MOVE, 26, 40 }, { MOVE, 14, 39 }, { MOVE, 5, 40 },
	{ RELEASE, 5, 41 }, { TICK, 0, 0 }, { PRESS, 60, 54 },
	{ RELEASE, 61, 55 }, { PRESS, 12, 56 }, { RELEASE, 13, 57 },
	{ TICK, 0, 0 }, { TICK, 0, 0 }, { TICK, 0, 0 }, { TICK, 0, 0 },
	{ TICK, 0, 0 }, { PRESS, 45, 24 }, { RELEASE, 46, 25 },
	{ PRESS, 12, 55 }, { RELEASE, 13, 56 }, { TICK, 0, 0 }, { TICK, 0, 0 },
	{ TICK, 0, 0 }, { PRESS, 33, 41 }, { MOVE, 40, 41 }, { MOVE, 48, 40 },
	{ RELEASE, 50, 40 }, { TICK, 0, 0 }, { TICK, 0, 0 },
};

/* Tells the widget that took the press about the finger at a point. */
static void
drag(ui_t *ui, int x)
{
	const widget_t *w = ui->captured;

	if (w != NULL && w->kind == SLIDER)
		w->set(&ui->thermostat, x_to_level(inset(w->bounds, 2), x));
}

static void
set_pressed(ui_t *ui, bool pressed)
{
	widget_t *w = ui->captured;

	if (w != NULL && w->kind == BUTTON) {
		w->pressed = pressed;
		damage(ui, w->bounds);
	}
}

static void
respond(ui_t *ui, event_t e)
{
	const widget_t *w;

	switch (e.type) {
	case TICK:
		tick(&ui->thermostat);
		break;
	case PRESS:
		ui->captured = find(ui->root, e.x, e.y);
		set_pressed(ui, true);
		drag(ui, e.x);
		break;
	case MOVE:
		drag(ui, e.x);
		break;
	case RELEASE:
		set_pressed(ui, false);
		w = ui->captured;
		if (w != NULL && w->kind == BUTTON &&
		    contains(w->bounds, e.x, e.y))
			w->action(&ui->thermostat);
		ui->captured = NULL;
		break;
	}
}

/* Brings the framebuffer up to date with what the widgets have to show. */
static void
render(ui_t *ui)
{
	if (refresh(ui, ui->root))
		place(ui, ui->root, screen);
	while (ui->damaged != NULL) {
		damage_t *d = ui->damaged;

		fill(ui->pixels, d->rect, d->rect, BLACK);
		draw(ui->pixels, d->rect, ui->root);
		ui->damaged = d->next;
		free(d);
	}
}

static int
benchmark(void)
{
	ui_t *ui = allocate(sizeof(*ui));
	int sum = 0;

	*ui = (ui_t){
		.thermostat = {
			.on = true, .target = 21, .room = 18, .fan = 30,
		},
		.root = new_panel(),
	};
	render(ui);
	for (size_t i = 0; i < sizeof(events) / sizeof(events[0]); i++) {
		respond(ui, events[i]);
		render(ui);
	}
	for (int i = 0; i < FRAMEBUFFER_BYTES; i++)
		sum = (sum * 31 + ui->pixels[i]) % 65521;
	free_widget(ui->root);
	free(ui);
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
		fprintf(stderr, "usage: ui [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
