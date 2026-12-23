/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * text-build: a long text built from pieces, a page of device status.
 *
 * Usage: text-build [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 5103, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration builds a page of ROWS table rows, each from its own pieces,
 * with a line of totals that grows by one piece at a time, and takes a
 * checksum of its characters.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 5103, ROWS = 120 };

static const char *const names[] = {"pump", "valve <in>", "valve <out>",
    "fan & filter", "heater", "door \"A\"", "level"};
static const char *const states[] = {"off", "starting", "on",
    "failed: < 3 V & retrying"};

enum {
	NAMES = sizeof(names) / sizeof(names[0]),
	STATES = sizeof(states) / sizeof(states[0]),
};

/* A text that grows as pieces are added to its end. */
typedef struct text {
	char *bytes;
	size_t size;
	size_t room;
} text_t;

static text_t
new_text(void)
{
	text_t text = {.bytes = malloc(64), .room = 64};

	if (text.bytes == NULL)
		abort();
	return text;
}

static void
add_bytes(text_t *text, const char *piece, size_t size)
{
	if (size > text->room - text->size) {
		text->room = 2 * text->room + size;
		text->bytes = realloc(text->bytes, text->room);
		if (text->bytes == NULL)
			abort();
	}
	memcpy(&text->bytes[text->size], piece, size);
	text->size += size;
}

static void
add(text_t *text, const char *piece)
{
	add_bytes(text, piece, strlen(piece));
}

static void
add_number(text_t *text, int x)
{
	char digits[16];

	add_bytes(text, digits,
	    (size_t)snprintf(digits, sizeof(digits), "%d", x));
}

/* Adds a piece whose characters stand for themselves on the page. */
static void
add_escaped(text_t *text, const char *piece)
{
	for (; *piece != '\0'; piece++) {
		switch (*piece) {
		case '<':
			add(text, "&lt;");
			break;
		case '>':
			add(text, "&gt;");
			break;
		case '&':
			add(text, "&amp;");
			break;
		case '"':
			add(text, "&quot;");
			break;
		default:
			add_bytes(text, piece, 1);
			break;
		}
	}
}

static void
add_row(text_t *text, int i)
{
	add(text, "<tr><td>");
	add_number(text, i);
	add(text, "</td><td>");
	add_escaped(text, names[i % NAMES]);
	add(text, "</td><td>");
	add_escaped(text, states[i * i % STATES]);
	add(text, "</td><td>");
	add_number(text, i * 37 % 1000);
	add(text, ".");
	add_number(text, i % 10);
	add(text, "</td></tr>");
}

/* The rows of each state, as "off 12, starting 40, ". */
static void
add_totals(text_t *text)
{
	for (int state = 0; state < STATES; state++) {
		int count = 0;

		for (int i = 0; i < ROWS; i++)
			count += i * i % STATES == state;
		add_escaped(text, states[state]);
		add(text, " ");
		add_number(text, count);
		add(text, ", ");
	}
}

/* One mark for each row, added to the text one by one. */
static void
add_marks(text_t *text)
{
	for (int i = 0; i < ROWS; i++)
		add(text, i * i % 4 == 0 ? "." : "*");
}

static int
benchmark(void)
{
	text_t page = new_text();
	int sum;

	add(&page, "<html><p>");
	add_totals(&page);
	add(&page, "</p>\n<pre>");
	add_marks(&page);
	add(&page, "</pre>\n<table>");
	for (int i = 0; i < ROWS; i++) {
		if (i > 0)
			add(&page, "\n");
		add_row(&page, i);
	}
	add(&page, "</table></html>");
	sum = (int)(page.size % 65521);
	for (size_t i = 0; i < page.size; i++)
		sum = (sum * 31 + page.bytes[i]) % 65521;
	free(page.bytes);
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
		fprintf(stderr, "usage: text-build [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
