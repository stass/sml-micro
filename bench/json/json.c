/*
 * Json, ported from Are We Fast Yet's Json.
 *
 * Copyright (c) 2015-2016 Stefan Marr <git@stefan-marr.de>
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
 */

/*
 * Usage: json [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 156, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration parses a text of 25,820 characters into a tree of values and
 * counts the operations at its top.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 156 };

/*
 * A string: a view of the text that was parsed, or, if it had an escape, of a
 * copy of its own, which owned then points to.
 */
typedef struct string {
	const char *bytes;
	size_t size;
	char *owned;
} string_t;

typedef enum { NONE, FALSE, TRUE, NUMBER, TEXT, ELEMENTS, OBJECT } kind_t;

enum { SLOTS = 32 };

/*
 * A value of the text. A number stays the text it is. An object holds its
 * names and values in the order of the text, and slots, a table over the
 * names' hashes: a slot is the position after that of the last name with its
 * hash, or 0. It holds the positions a byte holds; a later name leaves its
 * slot empty.
 */
typedef struct value {
	kind_t kind;
	string_t text;		/* of NUMBER and TEXT */
	struct value *values;	/* of ELEMENTS and OBJECT, size of them */
	string_t *names;	/* of OBJECT */
	unsigned char *slots;	/* of OBJECT, SLOTS of them */
	int size;
	int room;
} value_t;

typedef struct parser {
	const char *text;
	int size;
	int index;
	const char *expected;	/* what an error at index is about, or NULL */
} parser_t;

/* The memory malloc, calloc or realloc gave; ends the program without. */
static void *
checked(void *memory)
{
	if (memory == NULL)
		abort();
	return memory;
}

static bool
equal_strings(string_t a, string_t b)
{
	return a.size == b.size && memcmp(a.bytes, b.bytes, a.size) == 0;
}

/* The hash is the source's: of the size alone, for portability. */
static unsigned int
slot_of(string_t name)
{
	return (unsigned int)name.size * 1402589U % SLOTS;
}

static void
free_value(value_t *value)
{
	for (int i = 0; i < value->size; i++) {
		free_value(&value->values[i]);
		if (value->kind == OBJECT)
			free(value->names[i].owned);
	}
	free(value->values);
	free(value->names);
	free(value->slots);
	free(value->text.owned);
}

/* Makes room for one more value, and its name if value is an object. */
static void
reserve(value_t *value)
{
	size_t room;

	if (value->size < value->room)
		return;
	value->room = value->room == 0 ? 4 : 2 * value->room;
	room = (size_t)value->room;
	value->values = checked(realloc(value->values,
	    room * sizeof(*value->values)));
	if (value->kind == OBJECT)
		value->names = checked(realloc(value->names,
		    room * sizeof(*value->names)));
}

/* Adds an element, or a member with its name, which value takes over. */
static void
add_value(value_t *value, string_t name, value_t added)
{
	int i = value->size;

	reserve(value);
	if (value->kind == OBJECT) {
		value->slots[slot_of(name)] =
		    (unsigned char)(i < 255 ? i + 1 : 0);
		value->names[i] = name;
	}
	value->values[i] = added;
	value->size = i + 1;
}

/* The value of the last member with the name, or NULL. */
static const value_t *
member(const value_t *object, const char *text)
{
	string_t name = {.bytes = text, .size = strlen(text)};
	int guess;

	if (object->kind != OBJECT)
		return NULL;
	guess = object->slots[slot_of(name)] - 1;
	if (guess >= 0 && equal_strings(object->names[guess], name))
		return &object->values[guess];
	for (int i = object->size - 1; i >= 0; i--) {
		if (equal_strings(object->names[i], name))
			return &object->values[i];
	}
	return NULL;
}

/* The character the parser stands at, a zero after the last. */
static char
current(const parser_t *parser)
{
	return parser->index < parser->size ? parser->text[parser->index] :
	    '\0';
}

static bool
read_char(parser_t *parser, char c)
{
	if (parser->index >= parser->size || current(parser) != c)
		return false;
	parser->index++;
	return true;
}

static bool
is_digit(char c)
{
	return c >= '0' && c <= '9';
}

static bool
read_digit(parser_t *parser)
{
	if (!is_digit(current(parser)))
		return false;
	parser->index++;
	return true;
}

static void
skip_digits(parser_t *parser)
{
	while (read_digit(parser))
		;
}

static void
skip_white_space(parser_t *parser)
{
	for (;;) {
		switch (current(parser)) {
		case ' ':
		case '\t':
		case '\n':
		case '\r':
			parser->index++;
			break;
		default:
			return;
		}
	}
}

/* Records what the parser expected where it stands; always false. */
static bool
expected(parser_t *parser, const char *what)
{
	parser->expected = what;
	return false;
}

/* The text from start up to where the parser stands. */
static string_t
captured(const parser_t *parser, int start)
{
	return (string_t){.bytes = &parser->text[start],
	    .size = (size_t)(parser->index - start)};
}

/*
 * The functions that read a part of the text give false after an error; what
 * they were to fill in then owns nothing.
 */

static bool
read_word(parser_t *parser, const char *word)
{
	int size = (int)strlen(word);

	if (size > parser->size - parser->index ||
	    memcmp(&parser->text[parser->index], word, (size_t)size) != 0)
		return expected(parser, word);
	parser->index += size;
	return true;
}

/* The character an escape's letter stands for, or a zero for none. */
static char
escaped(char c)
{
	switch (c) {
	case '"':
	case '/':
	case '\\':
		return c;
	case 'b':
		return '\b';
	case 'f':
		return '\f';
	case 'n':
		return '\n';
	case 'r':
		return '\r';
	case 't':
		return '\t';
	default:
		return '\0';
	}
}

/*
 * The characters of a string that has an escape, where the parser stands.
 * The copy needs no more room than the text up to the closing quote.
 */
static bool
read_escapes(parser_t *parser, int start, string_t *string)
{
	char *copy = checked(malloc((size_t)(parser->size - start) + 1));
	size_t size = (size_t)(parser->index - start);

	memcpy(copy, &parser->text[start], size);
	while (parser->index < parser->size) {
		char c = parser->text[parser->index];

		if (c == '"') {
			parser->index++;
			*string = (string_t){.bytes = copy, .size = size,
			    .owned = copy};
			return true;
		}
		if (c == '\\') {
			parser->index++;
			c = escaped(current(parser));
			if (c == '\0') {
				free(copy);
				return expected(parser, "valid escape sequence");
			}
		}
		copy[size++] = c;
		parser->index++;
	}
	free(copy);
	return expected(parser, "end of string");
}

/* A string's characters; the parser stands at its opening quote. */
static bool
read_text(parser_t *parser, string_t *string)
{
	int start = ++parser->index;

	while (parser->index < parser->size) {
		char c = parser->text[parser->index];

		if (c == '\\')
			return read_escapes(parser, start, string);
		if (c == '"') {
			*string = captured(parser, start);
			parser->index++;
			return true;
		}
		parser->index++;
	}
	return expected(parser, "end of string");
}

static bool
read_number(parser_t *parser, string_t *string)
{
	int start = parser->index;
	bool zero;

	read_char(parser, '-');
	zero = current(parser) == '0';
	if (!read_digit(parser))
		return expected(parser, "digit");
	if (!zero)
		skip_digits(parser);
	if (read_char(parser, '.')) {
		if (!read_digit(parser))
			return expected(parser, "digit");
		skip_digits(parser);
	}
	if (read_char(parser, 'e') || read_char(parser, 'E')) {
		if (!read_char(parser, '+'))
			read_char(parser, '-');
		if (!read_digit(parser))
			return expected(parser, "digit");
		skip_digits(parser);
	}
	*string = captured(parser, start);
	return true;
}

static bool
read_name(parser_t *parser, string_t *name)
{
	skip_white_space(parser);
	if (current(parser) != '"')
		return expected(parser, "name");
	if (!read_text(parser, name))
		return false;
	skip_white_space(parser);
	if (read_char(parser, ':'))
		return true;
	free(name->owned);
	return expected(parser, "':'");
}

static bool read_value(parser_t *parser, value_t *value);

/* The elements of an array or the members of an object, up to close. */
static bool
read_values(parser_t *parser, value_t *value, kind_t kind, char close)
{
	*value = (value_t){.kind = kind};
	if (kind == OBJECT)
		value->slots = checked(calloc(SLOTS, 1));
	parser->index++;
	skip_white_space(parser);
	if (read_char(parser, close))
		return true;
	do {
		string_t name = {0};
		value_t added;

		if (kind == OBJECT && !read_name(parser, &name)) {
			free_value(value);
			return false;
		}
		skip_white_space(parser);
		if (!read_value(parser, &added)) {
			free(name.owned);
			free_value(value);
			return false;
		}
		add_value(value, name, added);
		skip_white_space(parser);
	} while (read_char(parser, ','));
	if (read_char(parser, close))
		return true;
	free_value(value);
	return expected(parser, kind == OBJECT ? "',' or '}'" : "',' or ']'");
}

static bool
read_value(parser_t *parser, value_t *value)
{
	char c = current(parser);

	switch (c) {
	case 'n':
		*value = (value_t){.kind = NONE};
		return read_word(parser, "null");
	case 't':
		*value = (value_t){.kind = TRUE};
		return read_word(parser, "true");
	case 'f':
		*value = (value_t){.kind = FALSE};
		return read_word(parser, "false");
	case '"':
		*value = (value_t){.kind = TEXT};
		return read_text(parser, &value->text);
	case '[':
		return read_values(parser, value, ELEMENTS, ']');
	case '{':
		return read_values(parser, value, OBJECT, '}');
	default:
		if (c != '-' && !is_digit(c))
			return expected(parser, "value");
		*value = (value_t){.kind = NUMBER};
		return read_number(parser, &value->text);
	}
}

static bool
parse_text(parser_t *parser, value_t *value)
{
	skip_white_space(parser);
	if (!read_value(parser, value))
		return false;
	skip_white_space(parser);
	if (parser->index >= parser->size)
		return true;
	free_value(value);
	return expected(parser, "end of text");
}

/* The messages of a user interface's server to its client. */
static const char messages[] =
    "{\"head\":{\"requestCounter\":4},\"operations\":[[\"destroy\",\"w54\"],["
    "\"set\",\"w2\",{\"activeControl\":\"w99\"}],[\"set\",\"w21\",{\"customVa"
    "riant\":\"variant_navigation\"}],[\"set\",\"w28\",{\"customVariant\":\"v"
    "ariant_selected\"}],[\"set\",\"w53\",{\"children\":[\"w95\"]}],[\"create"
    "\",\"w95\",\"rwt.widgets.Composite\",{\"parent\":\"w53\",\"style\":[\"NO"
    "NE\"],\"bounds\":[0,0,1008,586],\"children\":[\"w96\",\"w97\"],\"tabInde"
    "x\":-1,\"clientArea\":[0,0,1008,586]}],[\"create\",\"w96\",\"rwt.widgets"
    ".Label\",{\"parent\":\"w95\",\"style\":[\"NONE\"],\"bounds\":[10,30,112,"
    "26],\"tabIndex\":-1,\"customVariant\":\"variant_pageHeadline\",\"text\":"
    "\"TableViewer\"}],[\"create\",\"w97\",\"rwt.widgets.Composite\",{\"paren"
    "t\":\"w95\",\"style\":[\"NONE\"],\"bounds\":[0,61,1008,525],\"children\""
    ":[\"w98\",\"w99\",\"w226\",\"w228\"],\"tabIndex\":-1,\"clientArea\":[0,0"
    ",1008,525]}],[\"create\",\"w98\",\"rwt.widgets.Text\",{\"parent\":\"w97"
    "\",\"style\":[\"LEFT\",\"SINGLE\",\"BORDER\"],\"bounds\":[10,10,988,32],"
    "\"tabIndex\":22,\"activeKeys\":[\"#13\",\"#27\",\"#40\"]}],[\"listen\","
    "\"w98\",{\"KeyDown\":true,\"Modify\":true}],[\"create\",\"w99\",\"rwt.wi"
    "dgets.Grid\",{\"parent\":\"w97\",\"style\":[\"SINGLE\",\"BORDER\"],\"app"
    "earance\":\"table\",\"indentionWidth\":0,\"treeColumn\":-1,\"markupEnabl"
    "ed\":false}],[\"create\",\"w100\",\"rwt.widgets.ScrollBar\",{\"parent\":"
    "\"w99\",\"style\":[\"HORIZONTAL\"]}],[\"create\",\"w101\",\"rwt.widgets."
    "ScrollBar\",{\"parent\":\"w99\",\"style\":[\"VERTICAL\"]}],[\"set\",\"w9"
    "9\",{\"bounds\":[10,52,988,402],\"children\":[],\"tabIndex\":23,\"active"
    "Keys\":[\"CTRL+#70\",\"CTRL+#78\",\"CTRL+#82\",\"CTRL+#89\",\"CTRL+#83\""
    ",\"CTRL+#71\",\"CTRL+#69\"],\"cancelKeys\":[\"CTRL+#70\",\"CTRL+#78\",\""
    "CTRL+#82\",\"CTRL+#89\",\"CTRL+#83\",\"CTRL+#71\",\"CTRL+#69\"]}],[\"lis"
    "ten\",\"w99\",{\"MouseDown\":true,\"MouseUp\":true,\"MouseDoubleClick\":"
    "true,\"KeyDown\":true}],[\"set\",\"w99\",{\"itemCount\":118,\"itemHeight"
    "\":28,\"itemMetrics\":[[0,0,50,3,0,3,44],[1,50,50,53,0,53,44],[2,100,140"
    ",103,0,103,134],[3,240,180,243,0,243,174],[4,420,50,423,0,423,44],[5,470"
    ",50,473,0,473,44]],\"columnCount\":6,\"headerHeight\":35,\"headerVisible"
    "\":true,\"linesVisible\":true,\"focusItem\":\"w108\",\"selection\":[\"w1"
    "08\"]}],[\"listen\",\"w99\",{\"Selection\":true,\"DefaultSelection\":tru"
    "e}],[\"set\",\"w99\",{\"enableCellToolTip\":true}],[\"listen\",\"w100\","
    "{\"Selection\":true}],[\"set\",\"w101\",{\"visibility\":true}],[\"listen"
    "\",\"w101\",{\"Selection\":true}],[\"create\",\"w102\",\"rwt.widgets.Gri"
    "dColumn\",{\"parent\":\"w99\",\"text\":\"Nr.\",\"width\":50,\"moveable\""
    ":true}],[\"listen\",\"w102\",{\"Selection\":true}],[\"create\",\"w103\","
    "\"rwt.widgets.GridColumn\",{\"parent\":\"w99\",\"text\":\"Sym.\",\"index"
    "\":1,\"left\":50,\"width\":50,\"moveable\":true}],[\"listen\",\"w103\",{"
    "\"Selection\":true}],[\"create\",\"w104\",\"rwt.widgets.GridColumn\",{\""
    "parent\":\"w99\",\"text\":\"Name\",\"index\":2,\"left\":100,\"width\":14"
    "0,\"moveable\":true}],[\"listen\",\"w104\",{\"Selection\":true}],[\"crea"
    "te\",\"w105\",\"rwt.widgets.GridColumn\",{\"parent\":\"w99\",\"text\":\""
    "Series\",\"index\":3,\"left\":240,\"width\":180,\"moveable\":true}],[\"l"
    "isten\",\"w105\",{\"Selection\":true}],[\"create\",\"w106\",\"rwt.widget"
    "s.GridColumn\",{\"parent\":\"w99\",\"text\":\"Group\",\"index\":4,\"left"
    "\":420,\"width\":50,\"moveable\":true}],[\"listen\",\"w106\",{\"Selectio"
    "n\":true}],[\"create\",\"w107\",\"rwt.widgets.GridColumn\",{\"parent\":"
    "\"w99\",\"text\":\"Period\",\"index\":5,\"left\":470,\"width\":50,\"move"
    "able\":true}],[\"listen\",\"w107\",{\"Selection\":true}],[\"create\",\"w"
    "108\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":0,\"texts\""
    ":[\"1\",\"H\",\"Hydrogen\",\"Nonmetal\",\"1\",\"1\"],\"cellBackgrounds\""
    ":[null,null,null,[138,226,52,255],null,null]}],[\"create\",\"w109\",\"rw"
    "t.widgets.GridItem\",{\"parent\":\"w99\",\"index\":1,\"texts\":[\"2\",\""
    "He\",\"Helium\",\"Noble gas\",\"18\",\"1\"],\"cellBackgrounds\":[null,nu"
    "ll,null,[114,159,207,255],null,null]}],[\"create\",\"w110\",\"rwt.widget"
    "s.GridItem\",{\"parent\":\"w99\",\"index\":2,\"texts\":[\"3\",\"Li\",\"L"
    "ithium\",\"Alkali metal\",\"1\",\"2\"],\"cellBackgrounds\":[null,null,nu"
    "ll,[239,41,41,255],null,null]}],[\"create\",\"w111\",\"rwt.widgets.GridI"
    "tem\",{\"parent\":\"w99\",\"index\":3,\"texts\":[\"4\",\"Be\",\"Berylliu"
    "m\",\"Alkaline earth metal\",\"2\",\"2\"],\"cellBackgrounds\":[null,null"
    ",null,[233,185,110,255],null,null]}],[\"create\",\"w112\",\"rwt.widgets."
    "GridItem\",{\"parent\":\"w99\",\"index\":4,\"texts\":[\"5\",\"B\",\"Boro"
    "n\",\"Metalloid\",\"13\",\"2\"],\"cellBackgrounds\":[null,null,null,[156"
    ",159,153,255],null,null]}],[\"create\",\"w113\",\"rwt.widgets.GridItem\""
    ",{\"parent\":\"w99\",\"index\":5,\"texts\":[\"6\",\"C\",\"Carbon\",\"Non"
    "metal\",\"14\",\"2\"],\"cellBackgrounds\":[null,null,null,[138,226,52,25"
    "5],null,null]}],[\"create\",\"w114\",\"rwt.widgets.GridItem\",{\"parent"
    "\":\"w99\",\"index\":6,\"texts\":[\"7\",\"N\",\"Nitrogen\",\"Nonmetal\","
    "\"15\",\"2\"],\"cellBackgrounds\":[null,null,null,[138,226,52,255],null,"
    "null]}],[\"create\",\"w115\",\"rwt.widgets.GridItem\",{\"parent\":\"w99"
    "\",\"index\":7,\"texts\":[\"8\",\"O\",\"Oxygen\",\"Nonmetal\",\"16\",\"2"
    "\"],\"cellBackgrounds\":[null,null,null,[138,226,52,255],null,null]}],["
    "\"create\",\"w116\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index"
    "\":8,\"texts\":[\"9\",\"F\",\"Fluorine\",\"Halogen\",\"17\",\"2\"],\"cel"
    "lBackgrounds\":[null,null,null,[252,233,79,255],null,null]}],[\"create\""
    ",\"w117\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":9,\"tex"
    "ts\":[\"10\",\"Ne\",\"Neon\",\"Noble gas\",\"18\",\"2\"],\"cellBackgroun"
    "ds\":[null,null,null,[114,159,207,255],null,null]}],[\"create\",\"w118\""
    ",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":10,\"texts\":[\""
    "11\",\"Na\",\"Sodium\",\"Alkali metal\",\"1\",\"3\"],\"cellBackgrounds\""
    ":[null,null,null,[239,41,41,255],null,null]}],[\"create\",\"w119\",\"rwt"
    ".widgets.GridItem\",{\"parent\":\"w99\",\"index\":11,\"texts\":[\"12\","
    "\"Mg\",\"Magnesium\",\"Alkaline earth metal\",\"2\",\"3\"],\"cellBackgro"
    "unds\":[null,null,null,[233,185,110,255],null,null]}],[\"create\",\"w120"
    "\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":12,\"texts\":["
    "\"13\",\"Al\",\"Aluminium\",\"Poor metal\",\"13\",\"3\"],\"cellBackgroun"
    "ds\":[null,null,null,[238,238,236,255],null,null]}],[\"create\",\"w121\""
    ",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":13,\"texts\":[\""
    "14\",\"Si\",\"Silicon\",\"Metalloid\",\"14\",\"3\"],\"cellBackgrounds\":"
    "[null,null,null,[156,159,153,255],null,null]}],[\"create\",\"w122\",\"rw"
    "t.widgets.GridItem\",{\"parent\":\"w99\",\"index\":14,\"texts\":[\"15\","
    "\"P\",\"Phosphorus\",\"Nonmetal\",\"15\",\"3\"],\"cellBackgrounds\":[nul"
    "l,null,null,[138,226,52,255],null,null]}],[\"create\",\"w123\",\"rwt.wid"
    "gets.GridItem\",{\"parent\":\"w99\",\"index\":15,\"texts\":[\"16\",\"S\""
    ",\"Sulfur\",\"Nonmetal\",\"16\",\"3\"],\"cellBackgrounds\":[null,null,nu"
    "ll,[138,226,52,255],null,null]}],[\"create\",\"w124\",\"rwt.widgets.Grid"
    "Item\",{\"parent\":\"w99\",\"index\":16,\"texts\":[\"17\",\"Cl\",\"Chlor"
    "ine\",\"Halogen\",\"17\",\"3\"],\"cellBackgrounds\":[null,null,null,[252"
    ",233,79,255],null,null]}],[\"create\",\"w125\",\"rwt.widgets.GridItem\","
    "{\"parent\":\"w99\",\"index\":17,\"texts\":[\"18\",\"Ar\",\"Argon\",\"No"
    "ble gas\",\"18\",\"3\"],\"cellBackgrounds\":[null,null,null,[114,159,207"
    ",255],null,null]}],[\"create\",\"w126\",\"rwt.widgets.GridItem\",{\"pare"
    "nt\":\"w99\",\"index\":18,\"texts\":[\"19\",\"K\",\"Potassium\",\"Alkali"
    " metal\",\"1\",\"4\"],\"cellBackgrounds\":[null,null,null,[239,41,41,255"
    "],null,null]}],[\"create\",\"w127\",\"rwt.widgets.GridItem\",{\"parent\""
    ":\"w99\",\"index\":19,\"texts\":[\"20\",\"Ca\",\"Calcium\",\"Alkaline ea"
    "rth metal\",\"2\",\"4\"],\"cellBackgrounds\":[null,null,null,[233,185,11"
    "0,255],null,null]}],[\"create\",\"w128\",\"rwt.widgets.GridItem\",{\"par"
    "ent\":\"w99\",\"index\":20,\"texts\":[\"21\",\"Sc\",\"Scandium\",\"Trans"
    "ition metal\",\"3\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175,"
    "62,255],null,null]}],[\"create\",\"w129\",\"rwt.widgets.GridItem\",{\"pa"
    "rent\":\"w99\",\"index\":21,\"texts\":[\"22\",\"Ti\",\"Titanium\",\"Tran"
    "sition metal\",\"4\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175"
    ",62,255],null,null]}],[\"create\",\"w130\",\"rwt.widgets.GridItem\",{\"p"
    "arent\":\"w99\",\"index\":22,\"texts\":[\"23\",\"V\",\"Vanadium\",\"Tran"
    "sition metal\",\"5\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175"
    ",62,255],null,null]}],[\"create\",\"w131\",\"rwt.widgets.GridItem\",{\"p"
    "arent\":\"w99\",\"index\":23,\"texts\":[\"24\",\"Cr\",\"Chromium\",\"Tra"
    "nsition metal\",\"6\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,17"
    "5,62,255],null,null]}],[\"create\",\"w132\",\"rwt.widgets.GridItem\",{\""
    "parent\":\"w99\",\"index\":24,\"texts\":[\"25\",\"Mn\",\"Manganese\",\"T"
    "ransition metal\",\"7\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,"
    "175,62,255],null,null]}],[\"create\",\"w133\",\"rwt.widgets.GridItem\",{"
    "\"parent\":\"w99\",\"index\":25,\"texts\":[\"26\",\"Fe\",\"Iron\",\"Tran"
    "sition metal\",\"8\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175"
    ",62,255],null,null]}],[\"create\",\"w134\",\"rwt.widgets.GridItem\",{\"p"
    "arent\":\"w99\",\"index\":26,\"texts\":[\"27\",\"Co\",\"Cobalt\",\"Trans"
    "ition metal\",\"9\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175,"
    "62,255],null,null]}],[\"create\",\"w135\",\"rwt.widgets.GridItem\",{\"pa"
    "rent\":\"w99\",\"index\":27,\"texts\":[\"28\",\"Ni\",\"Nickel\",\"Transi"
    "tion metal\",\"10\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175,"
    "62,255],null,null]}],[\"create\",\"w136\",\"rwt.widgets.GridItem\",{\"pa"
    "rent\":\"w99\",\"index\":28,\"texts\":[\"29\",\"Cu\",\"Copper\",\"Transi"
    "tion metal\",\"11\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175,"
    "62,255],null,null]}],[\"create\",\"w137\",\"rwt.widgets.GridItem\",{\"pa"
    "rent\":\"w99\",\"index\":29,\"texts\":[\"30\",\"Zn\",\"Zinc\",\"Transiti"
    "on metal\",\"12\",\"4\"],\"cellBackgrounds\":[null,null,null,[252,175,62"
    ",255],null,null]}],[\"create\",\"w138\",\"rwt.widgets.GridItem\",{\"pare"
    "nt\":\"w99\",\"index\":30,\"texts\":[\"31\",\"Ga\",\"Gallium\",\"Poor me"
    "tal\",\"13\",\"4\"],\"cellBackgrounds\":[null,null,null,[238,238,236,255"
    "],null,null]}],[\"create\",\"w139\",\"rwt.widgets.GridItem\",{\"parent\""
    ":\"w99\",\"index\":31,\"texts\":[\"32\",\"Ge\",\"Germanium\",\"Metalloid"
    "\",\"14\",\"4\"],\"cellBackgrounds\":[null,null,null,[156,159,153,255],n"
    "ull,null]}],[\"create\",\"w140\",\"rwt.widgets.GridItem\",{\"parent\":\""
    "w99\",\"index\":32,\"texts\":[\"33\",\"As\",\"Arsenic\",\"Metalloid\",\""
    "15\",\"4\"],\"cellBackgrounds\":[null,null,null,[156,159,153,255],null,n"
    "ull]}],[\"create\",\"w141\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\""
    ",\"index\":33,\"texts\":[\"34\",\"Se\",\"Selenium\",\"Nonmetal\",\"16\","
    "\"4\"],\"cellBackgrounds\":[null,null,null,[138,226,52,255],null,null]}]"
    ",[\"create\",\"w142\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"ind"
    "ex\":34,\"texts\":[\"35\",\"Br\",\"Bromine\",\"Halogen\",\"17\",\"4\"],"
    "\"cellBackgrounds\":[null,null,null,[252,233,79,255],null,null]}],[\"cre"
    "ate\",\"w143\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":35"
    ",\"texts\":[\"36\",\"Kr\",\"Krypton\",\"Noble gas\",\"18\",\"4\"],\"cell"
    "Backgrounds\":[null,null,null,[114,159,207,255],null,null]}],[\"create\""
    ",\"w144\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":36,\"te"
    "xts\":[\"37\",\"Rb\",\"Rubidium\",\"Alkali metal\",\"1\",\"5\"],\"cellBa"
    "ckgrounds\":[null,null,null,[239,41,41,255],null,null]}],[\"create\",\"w"
    "145\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":37,\"texts"
    "\":[\"38\",\"Sr\",\"Strontium\",\"Alkaline earth metal\",\"2\",\"5\"],\""
    "cellBackgrounds\":[null,null,null,[233,185,110,255],null,null]}],[\"crea"
    "te\",\"w146\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":38,"
    "\"texts\":[\"39\",\"Y\",\"Yttrium\",\"Transition metal\",\"3\",\"5\"],\""
    "cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}],[\"creat"
    "e\",\"w147\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":39,"
    "\"texts\":[\"40\",\"Zr\",\"Zirconium\",\"Transition metal\",\"4\",\"5\"]"
    ",\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}],[\"cr"
    "eate\",\"w148\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":4"
    "0,\"texts\":[\"41\",\"Nb\",\"Niobium\",\"Transition metal\",\"5\",\"5\"]"
    ",\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}],[\"cr"
    "eate\",\"w149\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":4"
    "1,\"texts\":[\"42\",\"Mo\",\"Molybdenum\",\"Transition metal\",\"6\",\"5"
    "\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}],["
    "\"create\",\"w150\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index"
    "\":42,\"texts\":[\"43\",\"Tc\",\"Technetium\",\"Transition metal\",\"7\""
    ",\"5\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}"
    "],[\"create\",\"w151\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"in"
    "dex\":43,\"texts\":[\"44\",\"Ru\",\"Ruthenium\",\"Transition metal\",\"8"
    "\",\"5\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null"
    "]}],[\"create\",\"w152\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\""
    "index\":44,\"texts\":[\"45\",\"Rh\",\"Rhodium\",\"Transition metal\",\"9"
    "\",\"5\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null"
    "]}],[\"create\",\"w153\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\""
    "index\":45,\"texts\":[\"46\",\"Pd\",\"Palladium\",\"Transition metal\","
    "\"10\",\"5\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,"
    "null]}],[\"create\",\"w154\",\"rwt.widgets.GridItem\",{\"parent\":\"w99"
    "\",\"index\":46,\"texts\":[\"47\",\"Ag\",\"Silver\",\"Transition metal\""
    ",\"11\",\"5\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null"
    ",null]}],[\"create\",\"w155\",\"rwt.widgets.GridItem\",{\"parent\":\"w99"
    "\",\"index\":47,\"texts\":[\"48\",\"Cd\",\"Cadmium\",\"Transition metal"
    "\",\"12\",\"5\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],nu"
    "ll,null]}],[\"create\",\"w156\",\"rwt.widgets.GridItem\",{\"parent\":\"w"
    "99\",\"index\":48,\"texts\":[\"49\",\"In\",\"Indium\",\"Poor metal\",\"1"
    "3\",\"5\"],\"cellBackgrounds\":[null,null,null,[238,238,236,255],null,nu"
    "ll]}],[\"create\",\"w157\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\","
    "\"index\":49,\"texts\":[\"50\",\"Sn\",\"Tin\",\"Poor metal\",\"14\",\"5"
    "\"],\"cellBackgrounds\":[null,null,null,[238,238,236,255],null,null]}],["
    "\"create\",\"w158\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index"
    "\":50,\"texts\":[\"51\",\"Sb\",\"Antimony\",\"Metalloid\",\"15\",\"5\"],"
    "\"cellBackgrounds\":[null,null,null,[156,159,153,255],null,null]}],[\"cr"
    "eate\",\"w159\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":5"
    "1,\"texts\":[\"52\",\"Te\",\"Tellurium\",\"Metalloid\",\"16\",\"5\"],\"c"
    "ellBackgrounds\":[null,null,null,[156,159,153,255],null,null]}],[\"creat"
    "e\",\"w160\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":52,"
    "\"texts\":[\"53\",\"I\",\"Iodine\",\"Halogen\",\"17\",\"5\"],\"cellBackg"
    "rounds\":[null,null,null,[252,233,79,255],null,null]}],[\"create\",\"w16"
    "1\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":53,\"texts\":"
    "[\"54\",\"Xe\",\"Xenon\",\"Noble gas\",\"18\",\"5\"],\"cellBackgrounds\""
    ":[null,null,null,[114,159,207,255],null,null]}],[\"create\",\"w162\",\"r"
    "wt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":54,\"texts\":[\"55\""
    ",\"Cs\",\"Caesium\",\"Alkali metal\",\"1\",\"6\"],\"cellBackgrounds\":[n"
    "ull,null,null,[239,41,41,255],null,null]}],[\"create\",\"w163\",\"rwt.wi"
    "dgets.GridItem\",{\"parent\":\"w99\",\"index\":55,\"texts\":[\"56\",\"Ba"
    "\",\"Barium\",\"Alkaline earth metal\",\"2\",\"6\"],\"cellBackgrounds\":"
    "[null,null,null,[233,185,110,255],null,null]}],[\"create\",\"w164\",\"rw"
    "t.widgets.GridItem\",{\"parent\":\"w99\",\"index\":56,\"texts\":[\"57\","
    "\"La\",\"Lanthanum\",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[nu"
    "ll,null,null,[173,127,168,255],null,null]}],[\"create\",\"w165\",\"rwt.w"
    "idgets.GridItem\",{\"parent\":\"w99\",\"index\":57,\"texts\":[\"58\",\"C"
    "e\",\"Cerium\",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,nul"
    "l,null,[173,127,168,255],null,null]}],[\"create\",\"w166\",\"rwt.widgets"
    ".GridItem\",{\"parent\":\"w99\",\"index\":58,\"texts\":[\"59\",\"Pr\",\""
    "Praseodymium\",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,nul"
    "l,null,[173,127,168,255],null,null]}],[\"create\",\"w167\",\"rwt.widgets"
    ".GridItem\",{\"parent\":\"w99\",\"index\":59,\"texts\":[\"60\",\"Nd\",\""
    "Neodymium\",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,n"
    "ull,[173,127,168,255],null,null]}],[\"create\",\"w168\",\"rwt.widgets.Gr"
    "idItem\",{\"parent\":\"w99\",\"index\":60,\"texts\":[\"61\",\"Pm\",\"Pro"
    "methium\",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,nul"
    "l,[173,127,168,255],null,null]}],[\"create\",\"w169\",\"rwt.widgets.Grid"
    "Item\",{\"parent\":\"w99\",\"index\":61,\"texts\":[\"62\",\"Sm\",\"Samar"
    "ium\",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,null,[1"
    "73,127,168,255],null,null]}],[\"create\",\"w170\",\"rwt.widgets.GridItem"
    "\",{\"parent\":\"w99\",\"index\":62,\"texts\":[\"63\",\"Eu\",\"Europium"
    "\",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,null,[173,"
    "127,168,255],null,null]}],[\"create\",\"w171\",\"rwt.widgets.GridItem\","
    "{\"parent\":\"w99\",\"index\":63,\"texts\":[\"64\",\"Gd\",\"Gadolinium\""
    ",\"Lanthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,null,[173,12"
    "7,168,255],null,null]}],[\"create\",\"w172\",\"rwt.widgets.GridItem\",{"
    "\"parent\":\"w99\",\"index\":64,\"texts\":[\"65\",\"Tb\",\"Terbium\",\"L"
    "anthanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,null,[173,127,16"
    "8,255],null,null]}],[\"create\",\"w173\",\"rwt.widgets.GridItem\",{\"par"
    "ent\":\"w99\",\"index\":65,\"texts\":[\"66\",\"Dy\",\"Dysprosium\",\"Lan"
    "thanide\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,null,[173,127,168,"
    "255],null,null]}],[\"create\",\"w174\",\"rwt.widgets.GridItem\",{\"paren"
    "t\":\"w99\",\"index\":66,\"texts\":[\"67\",\"Ho\",\"Holmium\",\"Lanthani"
    "de\",\"3\",\"6\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],"
    "null,null]}],[\"create\",\"w175\",\"rwt.widgets.GridItem\",{\"parent\":"
    "\"w99\",\"index\":67,\"texts\":[\"68\",\"Er\",\"Erbium\",\"Lanthanide\","
    "\"3\",\"6\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,"
    "null]}],[\"create\",\"w176\",\"rwt.widgets.GridItem\",{\"parent\":\"w99"
    "\",\"index\":68,\"texts\":[\"69\",\"Tm\",\"Thulium\",\"Lanthanide\",\"3"
    "\",\"6\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,nul"
    "l]}],[\"create\",\"w177\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\","
    "\"index\":69,\"texts\":[\"70\",\"Yb\",\"Ytterbium\",\"Lanthanide\",\"3\""
    ",\"6\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,null]"
    "}],[\"create\",\"w178\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"i"
    "ndex\":70,\"texts\":[\"71\",\"Lu\",\"Lutetium\",\"Lanthanide\",\"3\",\"6"
    "\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,null]}],["
    "\"create\",\"w179\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index"
    "\":71,\"texts\":[\"72\",\"Hf\",\"Hafnium\",\"Transition metal\",\"4\",\""
    "6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}],["
    "\"create\",\"w180\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index"
    "\":72,\"texts\":[\"73\",\"Ta\",\"Tantalum\",\"Transition metal\",\"5\","
    "\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}]"
    ",[\"create\",\"w181\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"ind"
    "ex\":73,\"texts\":[\"74\",\"W\",\"Tungsten\",\"Transition metal\",\"6\","
    "\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}]"
    ",[\"create\",\"w182\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"ind"
    "ex\":74,\"texts\":[\"75\",\"Re\",\"Rhenium\",\"Transition metal\",\"7\","
    "\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}]"
    ",[\"create\",\"w183\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"ind"
    "ex\":75,\"texts\":[\"76\",\"Os\",\"Osmium\",\"Transition metal\",\"8\","
    "\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}]"
    ",[\"create\",\"w184\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"ind"
    "ex\":76,\"texts\":[\"77\",\"Ir\",\"Iridium\",\"Transition metal\",\"9\","
    "\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}]"
    ",[\"create\",\"w185\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"ind"
    "ex\":77,\"texts\":[\"78\",\"Pt\",\"Platinum\",\"Transition metal\",\"10"
    "\",\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null"
    "]}],[\"create\",\"w186\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\""
    "index\":78,\"texts\":[\"79\",\"Au\",\"Gold\",\"Transition metal\",\"11\""
    ",\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}"
    "],[\"create\",\"w187\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"in"
    "dex\":79,\"texts\":[\"80\",\"Hg\",\"Mercury\",\"Transition metal\",\"12"
    "\",\"6\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null"
    "]}],[\"create\",\"w188\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\""
    "index\":80,\"texts\":[\"81\",\"Tl\",\"Thallium\",\"Poor metal\",\"13\","
    "\"6\"],\"cellBackgrounds\":[null,null,null,[238,238,236,255],null,null]}"
    "],[\"create\",\"w189\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"in"
    "dex\":81,\"texts\":[\"82\",\"Pb\",\"Lead\",\"Poor metal\",\"14\",\"6\"],"
    "\"cellBackgrounds\":[null,null,null,[238,238,236,255],null,null]}],[\"cr"
    "eate\",\"w190\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":8"
    "2,\"texts\":[\"83\",\"Bi\",\"Bismuth\",\"Poor metal\",\"15\",\"6\"],\"ce"
    "llBackgrounds\":[null,null,null,[238,238,236,255],null,null]}],[\"create"
    "\",\"w191\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":83,\""
    "texts\":[\"84\",\"Po\",\"Polonium\",\"Metalloid\",\"16\",\"6\"],\"cellBa"
    "ckgrounds\":[null,null,null,[156,159,153,255],null,null]}],[\"create\","
    "\"w192\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":84,\"tex"
    "ts\":[\"85\",\"At\",\"Astatine\",\"Halogen\",\"17\",\"6\"],\"cellBackgro"
    "unds\":[null,null,null,[252,233,79,255],null,null]}],[\"create\",\"w193"
    "\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":85,\"texts\":["
    "\"86\",\"Rn\",\"Radon\",\"Noble gas\",\"18\",\"6\"],\"cellBackgrounds\":"
    "[null,null,null,[114,159,207,255],null,null]}],[\"create\",\"w194\",\"rw"
    "t.widgets.GridItem\",{\"parent\":\"w99\",\"index\":86,\"texts\":[\"87\","
    "\"Fr\",\"Francium\",\"Alkali metal\",\"1\",\"7\"],\"cellBackgrounds\":[n"
    "ull,null,null,[239,41,41,255],null,null]}],[\"create\",\"w195\",\"rwt.wi"
    "dgets.GridItem\",{\"parent\":\"w99\",\"index\":87,\"texts\":[\"88\",\"Ra"
    "\",\"Radium\",\"Alkaline earth metal\",\"2\",\"7\"],\"cellBackgrounds\":"
    "[null,null,null,[233,185,110,255],null,null]}],[\"create\",\"w196\",\"rw"
    "t.widgets.GridItem\",{\"parent\":\"w99\",\"index\":88,\"texts\":[\"89\","
    "\"Ac\",\"Actinium\",\"Actinide\",\"3\",\"7\"],\"cellBackgrounds\":[null,"
    "null,null,[173,127,168,255],null,null]}],[\"create\",\"w197\",\"rwt.widg"
    "ets.GridItem\",{\"parent\":\"w99\",\"index\":89,\"texts\":[\"90\",\"Th\""
    ",\"Thorium\",\"Actinide\",\"3\",\"7\"],\"cellBackgrounds\":[null,null,nu"
    "ll,[173,127,168,255],null,null]}],[\"create\",\"w198\",\"rwt.widgets.Gri"
    "dItem\",{\"parent\":\"w99\",\"index\":90,\"texts\":[\"91\",\"Pa\",\"Prot"
    "actinium\",\"Actinide\",\"3\",\"7\"],\"cellBackgrounds\":[null,null,null"
    ",[173,127,168,255],null,null]}],[\"create\",\"w199\",\"rwt.widgets.GridI"
    "tem\",{\"parent\":\"w99\",\"index\":91,\"texts\":[\"92\",\"U\",\"Uranium"
    "\",\"Actinide\",\"3\",\"7\"],\"cellBackgrounds\":[null,null,null,[173,12"
    "7,168,255],null,null]}],[\"create\",\"w200\",\"rwt.widgets.GridItem\",{"
    "\"parent\":\"w99\",\"index\":92,\"texts\":[\"93\",\"Np\",\"Neptunium\","
    "\"Actinide\",\"3\",\"7\"],\"cellBackgrounds\":[null,null,null,[173,127,1"
    "68,255],null,null]}],[\"create\",\"w201\",\"rwt.widgets.GridItem\",{\"pa"
    "rent\":\"w99\",\"index\":93,\"texts\":[\"94\",\"Pu\",\"Plutonium\",\"Act"
    "inide\",\"3\",\"7\"],\"cellBackgrounds\":[null,null,null,[173,127,168,25"
    "5],null,null]}],[\"create\",\"w202\",\"rwt.widgets.GridItem\",{\"parent"
    "\":\"w99\",\"index\":94,\"texts\":[\"95\",\"Am\",\"Americium\",\"Actinid"
    "e\",\"3\",\"7\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],n"
    "ull,null]}],[\"create\",\"w203\",\"rwt.widgets.GridItem\",{\"parent\":\""
    "w99\",\"index\":95,\"texts\":[\"96\",\"Cm\",\"Curium\",\"Actinide\",\"3"
    "\",\"7\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,nul"
    "l]}],[\"create\",\"w204\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\","
    "\"index\":96,\"texts\":[\"97\",\"Bk\",\"Berkelium\",\"Actinide\",\"3\","
    "\"7\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,null]}"
    "],[\"create\",\"w205\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"in"
    "dex\":97,\"texts\":[\"98\",\"Cf\",\"Californium\",\"Actinide\",\"3\",\"7"
    "\"],\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,null]}],["
    "\"create\",\"w206\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index"
    "\":98,\"texts\":[\"99\",\"Es\",\"Einsteinium\",\"Actinide\",\"3\",\"7\"]"
    ",\"cellBackgrounds\":[null,null,null,[173,127,168,255],null,null]}],[\"c"
    "reate\",\"w207\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":"
    "99,\"texts\":[\"100\",\"Fm\",\"Fermium\",\"Actinide\",\"3\",\"7\"],\"cel"
    "lBackgrounds\":[null,null,null,[173,127,168,255],null,null]}],[\"create"
    "\",\"w208\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":100,"
    "\"texts\":[\"101\",\"Md\",\"Mendelevium\",\"Actinide\",\"3\",\"7\"],\"ce"
    "llBackgrounds\":[null,null,null,[173,127,168,255],null,null]}],[\"create"
    "\",\"w209\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":101,"
    "\"texts\":[\"102\",\"No\",\"Nobelium\",\"Actinide\",\"3\",\"7\"],\"cellB"
    "ackgrounds\":[null,null,null,[173,127,168,255],null,null]}],[\"create\","
    "\"w210\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":102,\"te"
    "xts\":[\"103\",\"Lr\",\"Lawrencium\",\"Actinide\",\"3\",\"7\"],\"cellBac"
    "kgrounds\":[null,null,null,[173,127,168,255],null,null]}],[\"create\",\""
    "w211\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":103,\"text"
    "s\":[\"104\",\"Rf\",\"Rutherfordium\",\"Transition metal\",\"4\",\"7\"],"
    "\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}],[\"cre"
    "ate\",\"w212\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":10"
    "4,\"texts\":[\"105\",\"Db\",\"Dubnium\",\"Transition metal\",\"5\",\"7\""
    "],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}],[\"c"
    "reate\",\"w213\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"index\":"
    "105,\"texts\":[\"106\",\"Sg\",\"Seaborgium\",\"Transition metal\",\"6\","
    "\"7\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null]}]"
    ",[\"create\",\"w214\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\"ind"
    "ex\":106,\"texts\":[\"107\",\"Bh\",\"Bohrium\",\"Transition metal\",\"7"
    "\",\"7\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,null"
    "]}],[\"create\",\"w215\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\",\""
    "index\":107,\"texts\":[\"108\",\"Hs\",\"Hassium\",\"Transition metal\","
    "\"8\",\"7\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],null,n"
    "ull]}],[\"create\",\"w216\",\"rwt.widgets.GridItem\",{\"parent\":\"w99\""
    ",\"index\":108,\"texts\":[\"109\",\"Mt\",\"Meitnerium\",\"Transition met"
    "al\",\"9\",\"7\"],\"cellBackgrounds\":[null,null,null,[252,175,62,255],n"
    "ull,null]}],[\"create\",\"w217\",\"rwt.widgets.GridItem\",{\"parent\":\""
    "w99\",\"index\":109,\"texts\":[\"110\",\"Ds\",\"Darmstadtium\",\"Transit"
    "ion metal\",\"10\",\"7\"],\"cellBackgrounds\":[null,null,null,[252,175,6"
    "2,255],null,null]}],[\"create\",\"w218\",\"rwt.widgets.GridItem\",{\"par"
    "ent\":\"w99\",\"index\":110,\"texts\":[\"111\",\"Rg\",\"Roentgenium\",\""
    "Transition metal\",\"11\",\"7\"],\"cellBackgrounds\":[null,null,null,[25"
    "2,175,62,255],null,null]}],[\"create\",\"w219\",\"rwt.widgets.GridItem\""
    ",{\"parent\":\"w99\",\"index\":111,\"texts\":[\"112\",\"Uub\",\"Ununbium"
    "\",\"Transition metal\",\"12\",\"7\"],\"cellBackgrounds\":[null,null,nul"
    "l,[252,175,62,255],null,null]}],[\"create\",\"w220\",\"rwt.widgets.GridI"
    "tem\",{\"parent\":\"w99\",\"index\":112,\"texts\":[\"113\",\"Uut\",\"Unu"
    "ntrium\",\"Poor metal\",\"13\",\"7\"],\"cellBackgrounds\":[null,null,nul"
    "l,[238,238,236,255],null,null]}],[\"create\",\"w221\",\"rwt.widgets.Grid"
    "Item\",{\"parent\":\"w99\",\"index\":113,\"texts\":[\"114\",\"Uuq\",\"Un"
    "unquadium\",\"Poor metal\",\"14\",\"7\"],\"cellBackgrounds\":[null,null,"
    "null,[238,238,236,255],null,null]}],[\"create\",\"w222\",\"rwt.widgets.G"
    "ridItem\",{\"parent\":\"w99\",\"index\":114,\"texts\":[\"115\",\"Uup\","
    "\"Ununpentium\",\"Poor metal\",\"15\",\"7\"],\"cellBackgrounds\":[null,n"
    "ull,null,[238,238,236,255],null,null]}],[\"create\",\"w223\",\"rwt.widge"
    "ts.GridItem\",{\"parent\":\"w99\",\"index\":115,\"texts\":[\"116\",\"Uuh"
    "\",\"Ununhexium\",\"Poor metal\",\"16\",\"7\"],\"cellBackgrounds\":[null"
    ",null,null,[238,238,236,255],null,null]}],[\"create\",\"w224\",\"rwt.wid"
    "gets.GridItem\",{\"parent\":\"w99\",\"index\":116,\"texts\":[\"117\",\"U"
    "us\",\"Ununseptium\",\"Halogen\",\"17\",\"7\"],\"cellBackgrounds\":[null"
    ",null,null,[252,233,79,255],null,null]}],[\"create\",\"w225\",\"rwt.widg"
    "ets.GridItem\",{\"parent\":\"w99\",\"index\":117,\"texts\":[\"118\",\"Uu"
    "o\",\"Ununoctium\",\"Noble gas\",\"18\",\"7\"],\"cellBackgrounds\":[null"
    ",null,null,[114,159,207,255],null,null]}],[\"create\",\"w226\",\"rwt.wid"
    "gets.Composite\",{\"parent\":\"w97\",\"style\":[\"BORDER\"],\"bounds\":["
    "10,464,988,25],\"children\":[\"w227\"],\"tabIndex\":-1,\"clientArea\":[0"
    ",0,986,23]}],[\"create\",\"w227\",\"rwt.widgets.Label\",{\"parent\":\"w2"
    "26\",\"style\":[\"NONE\"],\"bounds\":[10,10,966,3],\"tabIndex\":-1,\"tex"
    "t\":\"Hydrogen (H)\"}],[\"create\",\"w228\",\"rwt.widgets.Label\",{\"par"
    "ent\":\"w97\",\"style\":[\"WRAP\"],\"bounds\":[10,499,988,16],\"tabIndex"
    "\":-1,\"foreground\":[150,150,150,255],\"font\":[[\"Verdana\",\"Lucida S"
    "ans\",\"Arial\",\"Helvetica\",\"sans-serif\"],10,false,false],\"text\":"
    "\"Shortcuts: [CTRL+F] - Filter | Sort by: [CTRL+R] - Number, [CTRL+Y] - "
    "Symbol, [CTRL+N] - Name, [CTRL+S] - Series, [CTRL+G] - Group, [CTRL+E] -"
    " Period\"}],[\"set\",\"w1\",{\"focusControl\":\"w99\"}],[\"call\",\"rwt."
    "client.BrowserNavigation\",\"addToHistory\",{\"entries\":[[\"tableviewer"
    "\",\"TableViewer\"]]}]]}";

/* The number of operations, or a negative number for another value. */
static int
benchmark(void)
{
	parser_t parser = {.text = messages, .size = sizeof(messages) - 1};
	const value_t *head, *operations;
	value_t value;
	int result = -1;

	if (!parse_text(&parser, &value))
		return -2 - parser.index;
	head = member(&value, "head");
	operations = member(&value, "operations");
	if (head != NULL && head->kind == OBJECT && operations != NULL &&
	    operations->kind == ELEMENTS)
		result = operations->size;
	free_value(&value);
	return result;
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
		fprintf(stderr, "usage: json [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
