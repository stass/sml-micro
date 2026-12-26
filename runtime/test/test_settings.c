/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Devices whose parameters are strings of bytes, settings, which belong to an
 * app and to no process of it, and the check of a unit whose devices must fit
 * together: what a load admits, what it refuses and says, and what a driver and
 * a check are handed.
 */

#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "bound.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "peers.h"
#include "refusal_text.h"
#include "smlm_image.h"
#include "smlmicro.h"
#include "unit.h"

#define	COUNT(a)	(sizeof(a) / sizeof((a)[0]))
#define	STRING(length)	SMLM_SAMPLE_STRING(length)

/*
 * A row of a table, told apart by a string behind another one; a tag of the
 * same table, told apart by a string alone; a label, which may be a setting;
 * and a pin.
 */
enum { ROW, TAG, LABEL, PIN, KINDS };

#define	ROW_ID		{ 'r', 'o', 'w', 0, 0, 0, 0, 1 }
#define	TAG_ID		{ 't', 'a', 'g', 0, 0, 0, 0, 2 }
#define	LABEL_ID	{ 'l', 'a', 'b', 'e', 'l', 0, 0, 3 }
#define	PIN_ID		{ 'p', 'i', 'n', 0, 0, 0, 0, 4 }

static const smlm_operation_t one_operation[] = { { .arguments = 0 } };
static const smlm_parameter_t row_parameters[] = {
	{ .least = 1, .greatest = 20 },
	{ .least = 0, .greatest = 8, .sort = SMLM_SORT_STRING },
	{ .least = 2, .greatest = 16, .sort = SMLM_SORT_STRING,
	    .identity = 1 } };
static const smlm_parameter_t tag_parameters[] = {
	{ .least = 2, .greatest = 16, .sort = SMLM_SORT_STRING,
	    .identity = 1 } };
static const smlm_parameter_t label_parameters[] = {
	{ .least = 1, .greatest = SMLM_STRING_BYTES_MAX,
	    .sort = SMLM_SORT_STRING } };

#define	KIND(id)							\
	.operations = one_operation, .operation_count = 1, .end_count = 1, \
	    .identification = id

static const smlm_kind_t kinds[KINDS] = {
	[ROW] = { KIND(ROW_ID), .parameters = row_parameters,
	    .parameter_count = 3 },
	[TAG] = { KIND(TAG_ID), .parameters = tag_parameters,
	    .parameter_count = 1 },
	[LABEL] = { KIND(LABEL_ID), .parameters = label_parameters,
	    .parameter_count = 1, .setting = 1 },
	[PIN] = { KIND(PIN_ID) } };

/* A place of an entry, as its driver was told it. */
typedef struct {
	uint32_t	configured, resets, calls;
	int64_t		values[3];
	uint8_t		strings[16];
	bool		no_strings;
} place_t;

enum { TABLE_AT, TAG_AT = TABLE_AT + 3, LABEL_AT, LED_AT, PLACES };

static place_t states[PLACES];

static uint64_t
operate(void *state, uint32_t a SMLM_UNUSED, uint32_t b SMLM_UNUSED,
    uint32_t c SMLM_UNUSED)
{
	((place_t *)state)->calls++;
	return (0);
}

static void
reset(void *state)
{
	((place_t *)state)->resets++;
}

static void
told(place_t *p, const smlm_kind_t *kind, const int64_t values[],
    const uint8_t strings[])
{
	size_t bytes = 0;

	p->configured++;
	p->no_strings = strings == NULL;
	for (uint32_t i = 0; i < kind->parameter_count; i++) {
		p->values[i] = values[i];
		if (kind->parameters[i].sort == SMLM_SORT_STRING)
			bytes += (size_t)values[i];
	}
	if (bytes > sizeof(p->strings))
		abort();
	if (bytes != 0)
		memcpy(p->strings, strings, bytes);
}

static void
configure_row(void *state, const int64_t values[], const uint8_t strings[],
    uint32_t end SMLM_UNUSED)
{
	told(state, &kinds[ROW], values, strings);
}

static void
configure_text(void *state, const int64_t values[], const uint8_t strings[],
    uint32_t end SMLM_UNUSED)
{
	told(state, &kinds[LABEL], values, strings);
}

static void
configure_pin(void *state, const int64_t values[], const uint8_t strings[],
    uint32_t end SMLM_UNUSED)
{
	told(state, &kinds[PIN], values, strings);
}

/* What the check of the table's unit was last handed, and what it answers. */
static struct {
	uint32_t		calls, answer, index, count;
	smlm_unit_binding_t	seen[8];
	uint8_t			first[8];	/* of each one's strings */
} checked;

static uint32_t
check_table(const smlm_unit_bindings_t *bindings, uint32_t *index)
{
	checked.calls++;
	checked.count = bindings->count;
	for (uint32_t i = 0; i < bindings->count && i < 8; i++) {
		bindings->at(bindings->of, i, &checked.seen[i]);
		checked.first[i] = checked.seen[i].strings[0];
	}
	*index = checked.index;
	return (checked.answer);
}

static smlm_device_call_t *const calls[] = { operate };
static const uint8_t ends[] = { 1 };
/* Narrower than the kinds. */
static const smlm_range_t row_admits[] = { { 1, 20 }, { 0, 5 }, { 2, 4 } };
static const smlm_range_t tag_admits[] = { { 2, 4 } };
static const smlm_range_t label_admits[] = { { 1, 8 } };

enum { TABLE, TAGS, NAME, D1, ENTRIES };
enum { U_TABLE, U_D1, UNITS };

#define	ENTRY(row, printed, at, on, count)				\
	.kind = &kinds[(row)], .name = (printed), .calls = calls,	\
	    .reset = reset, .state = &states[(at)], .unit = (on),	\
	    .places = (count), .place_bytes = sizeof(place_t),		\
	    .ends = ends, .end_count = 1

static const smlm_device_t entries[ENTRIES] = {
	[TABLE] = { ENTRY(ROW, "TABLE", TABLE_AT, U_TABLE, 3),
	    .configure = configure_row, .admits = row_admits },
	[TAGS] = { ENTRY(TAG, "TABLE", TAG_AT, U_TABLE, 1),
	    .configure = configure_text, .admits = tag_admits },
	[NAME] = { ENTRY(LABEL, "NAME", LABEL_AT, U_TABLE, 1),
	    .configure = configure_text, .admits = label_admits },
	[D1] = { ENTRY(PIN, "D1", LED_AT, U_D1, 1),
	    .configure = configure_pin } };
static const uint16_t pins[] = { 0 };
static const smlm_unit_t units[UNITS] = {
	[U_TABLE] = { .check = check_table },
	[U_D1] = { .pins = pins, .pin_count = 1 } };
static const smlm_board_t board = { .devices = entries, .units = units,
    .device_count = ENTRIES, .unit_count = UNITS, .pin_count = 1 };

/* -------------------------------------------------------------- an engine */

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm_at(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static const smlm_port_t port = { .now = now, .alarm = alarm_at,
    .tick_hz = 1000000 };

typedef struct {
	smlm_engine_t	*e;
	uint8_t		*normal;
	size_t		 tables;
} host_t;

static void
host_open(smlm_unit_t *unit, host_t *h)
{
	const smlm_config_t cfg = { .apps = 3, .normal_bytes = 1u << 15,
	    .kinds = kinds, .kind_count = KINDS, .board = &board };
	smlm_config_t none = cfg;
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

	memset(states, 0, sizeof(states));
	memset(&checked, 0, sizeof(checked));
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	arena.base = h->normal = smlm_unit_alloc(arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
	none.normal_bytes = 0;
	h->tables = smlm_required(&none, SMLM_MEMORY_NORMAL);
}

typedef struct {
	uint8_t	image[SMLM_SAMPLE_MAX];
	size_t	size;
} app_t;

/*
 * An app of one class whose process holds the first fields of needs and returns
 * at once; the rest are its settings.  An app of no field has no class.
 */
static void
app_of(smlm_unit_t *unit, app_t *a, const smlm_sample_need_t *needs,
    uint32_t fields, uint32_t settings)
{
	/* One function at 0, of the last slot 15. */
	static const uint8_t table[] = { 0, 0, 0, 15 };
	const smlm_class_t class = { .stack_bytes = 64, .heap_space_bytes = 64,
	    SMLM_STARTS(1), .needs = fields };
	const uint32_t classes = fields != 0;
	smlm_asm_t code = { .size = 0 };

	smlm_op_ret(&code, 0, 0);
	a->size = settings == 0 ?
	    smlm_sample_devices_app(code.bytes, smlm_asm_finish(&code), table,
	    sizeof(table), &class, classes, needs, a->image) :
	    smlm_sample_settings_app(code.bytes, smlm_asm_finish(&code), table,
	    sizeof(table), &class, classes, needs, settings, 0, a->image);
	SMLM_CHECK(unit, a->size != 0);
}

static smlm_err
load(host_t *h, const app_t *a, const smlm_policy_t *policy)
{
	return (smlm_load(h->e, &(smlm_image_t){ .bytes = a->image,
	    .size = a->size }, policy, NULL));
}

static const smlm_policy_t any = { .entry_count = SMLM_EVERY_ENTRY };

static smlm_device_refusal_t
refusal_of(const host_t *h)
{
	smlm_health_report_t report;

	smlm_health(h->e, &report);
	return (report.refusal);
}

/* Whether the line of the refusal is text. */
static bool
says(const smlm_device_refusal_t *refusal, const char *text)
{
	const smlm_refusal_words_t words = { .kinds = kinds, .board = &board,
	    .app = "lamp", .holder = "weather" };
	char line[512];

	smlm_refusal_put(refusal, &words, line, sizeof(line));
	return (strcmp(line, text) == 0);
}

static bool
named(const smlm_name_t *name, const char *text)
{
	return (name->bytes == strlen(text) &&
	    memcmp(name->untrusted, text, name->bytes) == 0);
}

/* Requests, their strings one after another. */
#define	VALUES(...)							\
	.values = (const int64_t[]){ __VA_ARGS__ },			\
	    .value_count = COUNT(((const int64_t[]){ __VA_ARGS__ }))
#define	ASK_ROW(name, width, note, id, bytes)				\
	{ .kind = ROW_ID, .field = (name), .asked = "TABLE", .end = 1,	\
	    VALUES((width), STRING(note), STRING(id)),			\
	    .strings = (const uint8_t *)(bytes),			\
	    .strings_bytes = (note) + (id) }
#define	ASK_TEXT(id, name, asks, length, bytes)				\
	{ .kind = id, .field = (name), .asked = (asks), .end = 1,	\
	    VALUES(STRING(length)),					\
	    .strings = (const uint8_t *)(bytes), .strings_bytes = (length) }
#define	ASK_PIN(name)							\
	{ .kind = PIN_ID, .field = (name), .asked = "D1", .end = 1 }

/* ----------------------------------------------------------------- strings */

/*
 * A string reaches the driver by its length, any byte in it, from a request and
 * from policy's binding alike, whatever became of the bytes that stated it; and
 * the longest of each entry have room beside each other.
 */
static void
test_strings_reach_the_driver(smlm_unit_t *unit)
{
	const smlm_sample_need_t needs[] = {
		ASK_ROW("a", 7, 3, 3, "x\0y\xff\0z"),
		{ .kind = ROW_ID, .field = "b" },
		ASK_ROW("c", 20, 5, 4, "abcdefghi"),
		ASK_TEXT(TAG_ID, "t", "TABLE", 4, "tags"),
		ASK_TEXT(LABEL_ID, "n", "NAME", 8, "longname"),
		ASK_PIN("led") };
	int64_t values[] = { 9, 0, 2 };
	uint8_t bytes[] = { 0, 1 };
	const smlm_binding_t binding = { .field = "b", .parameters = values,
	    .strings = bytes, .parameter_count = 3, .end = 1, .device = TABLE };
	const smlm_policy_t policy = { .bindings = &binding,
	    .binding_count = 1, .entry_count = SMLM_EVERY_ENTRY };
	host_t h;
	app_t a;

	host_open(unit, &h);
	app_of(unit, &a, needs, COUNT(needs), 0);
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_OK);
	SMLM_CHECK(unit, states[0].configured == 0);
	memset(values, 0xff, sizeof(values));
	memset(bytes, 0xff, sizeof(bytes));
	memset(a.image, 0xff, sizeof(a.image));
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	/* Policy's binding has its place before any request. */
	SMLM_CHECK(unit, states[0].values[0] == 9 && states[0].values[1] == 0 &&
	    states[0].values[2] == 2 &&
	    memcmp(states[0].strings, "\0\1", 2) == 0);
	SMLM_CHECK(unit, states[1].values[0] == 7 && states[1].values[1] == 3 &&
	    states[1].values[2] == 3 &&
	    memcmp(states[1].strings, "x\0y\xff\0z", 6) == 0);
	SMLM_CHECK(unit, states[2].values[0] == 20 &&
	    states[2].values[1] == 5 && states[2].values[2] == 4 &&
	    memcmp(states[2].strings, "abcdefghi", 9) == 0);
	SMLM_CHECK(unit, states[TAG_AT].values[0] == 4 &&
	    memcmp(states[TAG_AT].strings, "tags", 4) == 0);
	SMLM_CHECK(unit, states[LABEL_AT].values[0] == 8 &&
	    memcmp(states[LABEL_AT].strings, "longname", 8) == 0);
	for (uint32_t i = 0; i < PLACES; i++)
		SMLM_CHECK(unit, states[i].configured == 1 &&
		    states[i].no_strings == (i == LED_AT));
	free(h.normal);
}

/* What a request states of its strings, and the value that is refused. */
static const struct {
	smlm_sample_need_t	need;
	uint32_t		value;
	const char		*line;
} refused_strings[] = {
	{ ASK_ROW("a", 7, 0, 1, "x"), 2,
	    "lamp: a = \"TABLE\": the value of parameter 3 is not one that "
	    "TABLE admits" },
	{ ASK_ROW("a", 7, 0, 5, "vwxyz"), 2, NULL },
	{ ASK_ROW("a", 7, 6, 2, "abcdefgh"), 1, NULL },
	/* Within the kind's lengths, which the entry narrows. */
	{ ASK_ROW("a", 7, 0, 16, "0123456789abcdef"), 2, NULL },
	/* A number for a string, and a string for a number. */
	{ { .kind = ROW_ID, .field = "a", .asked = "TABLE", .end = 1,
	    VALUES(7, STRING(0), 2) }, 2, NULL },
	{ { .kind = ROW_ID, .field = "a", .asked = "TABLE", .end = 1,
	    VALUES(STRING(1), STRING(0), STRING(2)),
	    .strings = (const uint8_t *)"abc", .strings_bytes = 3 }, 0, NULL },
	{ { .kind = ROW_ID, .field = "a", .asked = "TABLE", .end = 1,
	    VALUES(7, STRING(2)), .strings = (const uint8_t *)"ab",
	    .strings_bytes = 2 }, SMLM_NONE, NULL },
};

/* Each is refused for its value and leaves the tables as they were. */
static void
test_strings_refused(smlm_unit_t *unit)
{
	const smlm_sample_need_t past = { .kind = ROW_ID, .field = "a",
	    .asked = "TABLE", .end = 1, VALUES(7, STRING(0), STRING(4)),
	    .strings = (const uint8_t *)"abc", .strings_bytes = 3 };
	const smlm_sample_need_t open = { .kind = ROW_ID, .field = "a" };
	const int64_t long_one[] = { 7, 0, 5 }, fits[] = { 7, 0, 2 };
	const smlm_binding_t bindings[] = {
		{ .field = "a", .parameters = long_one, .parameter_count = 3,
		    .strings = (const uint8_t *)"vwxyz", .end = 1 },
		{ .field = "a", .parameters = fits, .parameter_count = 3,
		    .end = 1 } };
	smlm_policy_t policy = { .binding_count = 1 };
	smlm_device_refusal_t r;
	uint8_t *before;
	host_t h;
	app_t a;

	host_open(unit, &h);
	before = smlm_unit_alloc(h.tables);
	for (size_t i = 0; i < COUNT(refused_strings); i++) {
		app_of(unit, &a, &refused_strings[i].need, 1, 0);
		/* Twice, so that the second finds the first one's report. */
		for (int turn = 0; turn < 2; turn++) {
			if (turn == 1)
				memcpy(before, h.normal, h.tables);
			SMLM_CHECK_EQ(unit, load(&h, &a, &any),
			    SMLM_ERR_CATALOG);
			SMLM_CHECK(unit, turn == 0 ||
			    memcmp(before, h.normal, h.tables) == 0);
		}
		r = refusal_of(&h);
		SMLM_CHECK(unit, r.rule == SMLM_RULE_REQUESTED_VALUE_REFUSED &&
		    r.value == refused_strings[i].value && r.setting == 0);
		if (refused_strings[i].line != NULL)
			SMLM_CHECK(unit, says(&r, refused_strings[i].line));
	}
	/* One that runs past its request is no request. */
	app_of(unit, &a, &past, 1, 0);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_IMAGE);
	app_of(unit, &a, &open, 1, 0);
	for (size_t i = 0; i < COUNT(bindings); i++) {
		policy.bindings = &bindings[i];
		SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
		SMLM_CHECK_EQ(unit, refusal_of(&h).rule,
		    SMLM_RULE_BINDING_REFUSED);
	}
	SMLM_CHECK_EQ(unit, checked.calls, 0);
	free(before);
	free(h.normal);
}

/*
 * A request whose lengths were judged beside fewer bytes than they say by now
 * reads none past those.
 */
static void
test_lengths_grown(smlm_unit_t *unit)
{
	static const uint8_t values[3 * SMLM_IMAGE_REQUEST_VALUE_SIZE] = { 7, 0,
	    0, 0, 0, 0, 0, 0, 2, 0, 0, 0, SMLM_IMAGE_STRING_VALUE, 0, 0, 0,
	    3, 0, 0, 0, SMLM_IMAGE_STRING_VALUE };
	smlm_held_t rows[1] = { 0 };
	int64_t record[8] = { 0 };
	smlm_bound_t bound = { .board = &board, .rows = rows,
	    .values = record };
	smlm_ask_t ask = { .kind = &kinds[ROW], .field = (const uint8_t *)"a",
	    .field_bytes = 1, .values = values, .value_count = 3,
	    .name = (const uint8_t *)"TABLE", .name_bytes = 5, .end = 1,
	    .has_request = true };
	smlm_device_refusal_t r;
	uint8_t *bytes;

	for (uint32_t have = 0; have <= 5; have++) {
		smlm_binding_load_t one = { .bound = &bound, .policy = &any };

		bytes = smlm_unit_alloc(have);
		memset(bytes, 'x', have);
		ask.strings = bytes;
		ask.strings_bytes = have;
		SMLM_CHECK(unit, smlm_need_binds(&one, &ask, &r) ==
		    (have == 5));
		if (have < 5)
			SMLM_CHECK(unit, r.value == (have < 2 ? 1 : 2) &&
			    r.rule == SMLM_RULE_REQUESTED_VALUE_REFUSED);
		free(bytes);
	}
}

/*
 * Two devices of the unit are one where the strings of their identity are, byte
 * for byte, whatever else is stated of them, and of two kinds too.
 */
static void
test_identity_of_strings(smlm_unit_t *unit)
{
	const smlm_sample_need_t first = ASK_ROW("a", 7, 2, 3, "nnabc");
	const smlm_sample_need_t others[] = {
		ASK_ROW("b", 9, 3, 3, "mmmabc"),
		ASK_TEXT(TAG_ID, "b", "TABLE", 3, "abc"),
		ASK_ROW("b", 7, 2, 3, "nnabd"),
		ASK_ROW("c", 7, 0, 2, "ab") };
	const int64_t values[] = { 1, 1, 3 };
	const smlm_binding_t same = { .field = "z", .parameters = values,
	    .strings = (const uint8_t *)"nabc", .parameter_count = 3,
	    .end = 1, .device = TABLE };
	const smlm_policy_t policy = { .bindings = &same, .binding_count = 1 };
	const smlm_sample_need_t open = { .kind = ROW_ID, .field = "z" };
	smlm_device_refusal_t r;
	host_t h;
	app_t a, of_first;

	host_open(unit, &h);
	app_of(unit, &of_first, &first, 1, 0);
	SMLM_CHECK_EQ(unit, load(&h, &of_first, &any), SMLM_OK);
	for (size_t i = 0; i < 2; i++) {
		app_of(unit, &a, &others[i], 1, 0);
		SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_CATALOG);
		r = refusal_of(&h);
		SMLM_CHECK(unit,
		    r.rule == SMLM_RULE_REQUESTED_IDENTITY_IN_USE &&
		    r.holder == SMLM_HOLDER_APP && r.holder_app == 0);
	}
	app_of(unit, &a, &open, 1, 0);
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, refusal_of(&h).rule,
	    SMLM_RULE_IDENTITY_BOUND_TWICE);
	app_of(unit, &a, &others[2], 2, 0);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_OK);
	free(h.normal);
}

/* A string counts at its entry's greatest length, in whole values. */
static void
test_room(smlm_unit_t *unit)
{
	uint32_t rows, values;

	SMLM_CHECK(unit, smlm_bound_room(&board, &rows, &values));
	SMLM_CHECK_EQ(unit, rows, 3 + 1 + 1 + 1);
	SMLM_CHECK_EQ(unit, values, 3 * (3 + 2) + (1 + 1) + (1 + 1) + (3 + 2));
}

/* ---------------------------------------------------------------- settings */

/*
 * A setting is configured with the devices of the processes, no process has it,
 * and the end of one resets its own devices alone; an app may be settings and
 * nothing else.
 */
static void
test_settings_bound(smlm_unit_t *unit)
{
	const smlm_sample_need_t needs[] = { ASK_PIN("led"),
		ASK_TEXT(LABEL_ID, "led", "NAME", 4, "lamp") };
	const smlm_held_t *held;
	host_t h;
	app_t a;

	for (uint32_t fields = 0; fields <= 1; fields++) {
		host_open(unit, &h);
		app_of(unit, &a, &needs[1 - fields], fields, 1);
		SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
		SMLM_CHECK(unit, states[LABEL_AT].configured == 1 &&
		    states[LABEL_AT].values[0] == 4 &&
		    memcmp(states[LABEL_AT].strings, "lamp", 4) == 0);
		SMLM_CHECK_EQ(unit, states[LED_AT].configured, fields);
		if (fields != 0) {
			held = smlm_engine_peers(h.e, 0)->slots[0].held;
			SMLM_CHECK(unit, held->devices == 1 &&
			    held->entry == &entries[D1]);
		}
		SMLM_CHECK_EQ(unit, smlm_run(h.e, 10000, SMLM_NEVER).reason,
		    SMLM_RUN_IDLE);
		SMLM_CHECK_EQ(unit, states[LED_AT].resets, fields);
		SMLM_CHECK_EQ(unit, states[LABEL_AT].resets, 0);
		smlm_reset_devices(h.e);
		SMLM_CHECK_EQ(unit, states[LABEL_AT].resets, 1);
		free(h.normal);
	}
}

/*
 * Policy binds a setting by its key and a field by its name, each as a need of
 * its owner, though the two are one text; and a binding of the one finds no
 * need of the other.
 */
static void
test_settings_by_owner(smlm_unit_t *unit)
{
	const smlm_sample_need_t needs[] = { { .kind = PIN_ID, .field = "x" },
		{ .kind = LABEL_ID, .field = "x" },
		{ .kind = LABEL_ID, .field = "key" } };
	const int64_t length[] = { 2 };
#define	TO_NAME(name, of)						\
	{ .field = (name), .parameters = length,			\
	    .strings = (const uint8_t *)"hi", .parameter_count = 1,	\
	    .end = 1, .device = NAME, .owner = (of) }
	const smlm_binding_t both[] = { TO_NAME("x", SMLM_OWNER_APP),
		{ .field = "x", .end = 1, .device = D1 } };
	const smlm_binding_t of_field = TO_NAME("key", 0);
	const smlm_binding_t of_app = { .field = "x", .end = 1, .device = D1,
	    .owner = SMLM_OWNER_APP };
#undef	TO_NAME
	smlm_policy_t policy = { .bindings = &of_field, .binding_count = 1 };
	smlm_device_refusal_t r;
	host_t h;
	app_t a;

	host_open(unit, &h);
	/* A key that no field has, and a field's name that no key is. */
	app_of(unit, &a, (const smlm_sample_need_t[]){ needs[0], needs[2] }, 1,
	    1);
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
	r = refusal_of(&h);
	SMLM_CHECK(unit, r.rule == SMLM_RULE_BINDING_WITHOUT_NEED &&
	    r.setting == 0);
	policy.bindings = &of_app;
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
	r = refusal_of(&h);
	SMLM_CHECK(unit, r.rule == SMLM_RULE_BINDING_WITHOUT_NEED &&
	    r.setting == 1);
	app_of(unit, &a, needs, 1, 1);
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, refusal_of(&h).rule,
	    SMLM_RULE_BINDING_OF_ANOTHER_KIND);
	policy = (smlm_policy_t){ .bindings = both, .binding_count = 2 };
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK(unit, states[LABEL_AT].configured == 1 &&
	    states[LED_AT].configured == 1);
	free(h.normal);
}

/*
 * A setting of a kind that admits none is refused before a need is decided,
 * whoever binds it; and what a setting has is in use, for a setting and for a
 * field of another app.
 */
static void
test_settings_refused(smlm_unit_t *unit)
{
	const smlm_sample_need_t pin[] = { { .kind = ROW_ID, .field = "open" },
		ASK_PIN("led") };
	const smlm_sample_need_t name[] = {
		ASK_TEXT(LABEL_ID, "key", "NAME", 2, "hi") };
	const smlm_sample_need_t again =
	    ASK_TEXT(LABEL_ID, "other", "NAME", 2, "ho");
	const smlm_binding_t to_pin = { .field = "led", .end = 1,
	    .device = D1, .owner = SMLM_OWNER_APP };
	const smlm_policy_t policy = { .bindings = &to_pin,
	    .binding_count = 1 };
	smlm_device_refusal_t r;
	host_t h;
	app_t a, first;

	host_open(unit, &h);
	app_of(unit, &a, pin, 1, 1);
	for (int bound = 0; bound <= 1; bound++) {
		SMLM_CHECK_EQ(unit, load(&h, &a, bound ? &policy : &any),
		    SMLM_ERR_CATALOG);
		r = refusal_of(&h);
		SMLM_CHECK(unit, r.rule == SMLM_RULE_SETTING_NOT_ADMITTED &&
		    r.need == 1 && r.setting == 1 && r.kind == PIN &&
		    r.entry == SMLM_NONE && named(&r.field, "led"));
		SMLM_CHECK(unit, says(&r, "lamp: led: only a program can use a "
		    "device of its kind"));
	}
	app_of(unit, &first, name, 0, 1);
	SMLM_CHECK_EQ(unit, load(&h, &first, &any), SMLM_OK);
	for (uint32_t fields = 0; fields <= 1; fields++) {
		app_of(unit, &a, &again, fields, 1 - fields);
		SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_CATALOG);
		r = refusal_of(&h);
		SMLM_CHECK(unit, r.rule == SMLM_RULE_REQUESTED_PLACES_TAKEN &&
		    r.setting == 1 - fields && r.holder == SMLM_HOLDER_APP &&
		    r.holder_app == 0 && r.holder_setting == 1 &&
		    named(&r.holder_field, "key"));
		SMLM_CHECK(unit, says(&r, "lamp: other = \"NAME\": NAME is in "
		    "use by the app weather (key)"));
	}
	free(h.normal);
}

/* No instruction names a setting, by its number among the needs either. */
static void
test_settings_unnamed(smlm_unit_t *unit)
{
	static const uint8_t table[] = { 0, 0, 0, 15 };
	const smlm_sample_need_t needs[] = { ASK_PIN("led"),
		ASK_TEXT(LABEL_ID, "key", "NAME", 2, "hi") };
	const smlm_class_t class = { .stack_bytes = 64, .heap_space_bytes = 64,
	    SMLM_STARTS(1), .needs = 1 };
	host_t h;
	app_t a;

	host_open(unit, &h);
	for (uint32_t i = 0; i < 2; i++) {
		const uint32_t need = 1 - i;
		smlm_asm_t code = { .size = 0 };

		smlm_op_device(&code, 0, 0, need, 0);
		smlm_op_ret(&code, 0, 0);
		a.size = smlm_sample_settings_app(code.bytes,
		    smlm_asm_finish(&code), table, sizeof(table), &class, 1,
		    needs, 1, 0, a.image);
		SMLM_CHECK_EQ(unit, load(&h, &a, &any),
		    need == 1 ? SMLM_ERR_IMAGE : SMLM_OK);
	}
	free(h.normal);
}

/*
 * ------------------------------------------------------------ a unit's check
 */

static bool
saw(uint32_t index, uint32_t entry, uint32_t app, uint32_t policy,
    uint32_t setting, uint8_t first)
{
	const smlm_unit_binding_t *b = &checked.seen[index];

	return (b->entry == &entries[entry] && b->app == app &&
	    b->policy == policy && b->setting == setting && b->end == 1 &&
	    checked.first[index] == first);
}

/*
 * A check sees the devices of its unit alone, of every kind, of the apps that
 * are loaded and of the one being judged; one that it refuses holds nothing, is
 * told its rule and its need, and is not among those that the next app is
 * judged beside.
 */
static void
test_unit_check(smlm_unit_t *unit)
{
	const smlm_sample_need_t first[] = { ASK_PIN("led"),
		{ .kind = ROW_ID, .field = "a" },
		ASK_TEXT(LABEL_ID, "key", "NAME", 2, "hi") };
	const smlm_sample_need_t second[] = { ASK_ROW("b", 7, 0, 2, "BB"),
		ASK_TEXT(TAG_ID, "t", "TABLE", 2, "TT") };
	const smlm_sample_need_t third = ASK_ROW("c", 7, 0, 2, "CC");
	const int64_t values[] = { 7, 0, 2 };
	const smlm_binding_t binding = { .field = "a", .parameters = values,
	    .strings = (const uint8_t *)"AA", .parameter_count = 3, .end = 1,
	    .device = TABLE };
	const smlm_policy_t policy = { .bindings = &binding,
	    .binding_count = 1, .entry_count = SMLM_EVERY_ENTRY };
	smlm_device_refusal_t r;
	host_t h;
	app_t a[3];

	host_open(unit, &h);
	app_of(unit, &a[0], first, 2, 1);
	SMLM_CHECK_EQ(unit, load(&h, &a[0], &policy), SMLM_OK);
	SMLM_CHECK(unit, checked.calls == 1 && checked.count == 2 &&
	    saw(0, TABLE, 0, 1, 0, 'A') && saw(1, NAME, 0, 0, 1, 'h'));
	app_of(unit, &a[1], second, 2, 0);
	checked.answer = 7;
	/* The app's first, its second, and one that is none of its own. */
	for (uint32_t i = 0; i < 3; i++) {
		checked.index = i == 0 ? 2 : i == 1 ? 3 : 0;
		SMLM_CHECK_EQ(unit, load(&h, &a[1], &any), SMLM_ERR_CATALOG);
		SMLM_CHECK(unit, checked.count == 4 &&
		    saw(2, TABLE, 1, 0, 0, 'B') && saw(3, TAGS, 1, 0, 0, 'T'));
		r = refusal_of(&h);
		SMLM_CHECK(unit, r.rule == SMLM_RULE_UNIT_CHECK_REFUSED &&
		    r.check == 7 && r.need == (i == 0 ? 0 : 1) &&
		    r.kind == (i == 0 ? ROW : TAG) && r.setting == 0 &&
		    r.entry == (i == 0 ? TABLE : TAGS));
		if (i == 0)
			SMLM_CHECK(unit, says(&r, "lamp: b: TABLE cannot have "
			    "it as it is stated, by its rule 7"));
	}
	checked.answer = 0;
	app_of(unit, &a[2], &third, 1, 0);
	SMLM_CHECK_EQ(unit, load(&h, &a[2], &any), SMLM_OK);
	SMLM_CHECK(unit, checked.count == 3 && saw(0, TABLE, 0, 1, 0, 'A') &&
	    saw(1, NAME, 0, 0, 1, 'h') && saw(2, TABLE, 1, 0, 0, 'C'));
	for (uint32_t i = 0; i < PLACES; i++)
		SMLM_CHECK_EQ(unit, states[i].configured, 0);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK_EQ(unit, checked.calls, 5);
	SMLM_CHECK(unit, states[TAG_AT].configured == 0 &&
	    states[1].configured == 1 && states[1].strings[0] == 'C');
	free(h.normal);
}

/*
 * An app that was refused once, for another device than the unit's, has no
 * device among those that the check is handed for the app after it.
 */
static void
test_check_after_refusal(smlm_unit_t *unit)
{
	const smlm_sample_need_t refused[] = { ASK_ROW("a", 7, 0, 2, "AA"),
		{ .kind = PIN_ID, .field = "open" } };
	const smlm_sample_need_t next = ASK_ROW("b", 7, 0, 2, "BB");
	host_t h;
	app_t a;

	host_open(unit, &h);
	app_of(unit, &a, refused, 2, 0);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, checked.calls, 0);
	app_of(unit, &a, &next, 1, 0);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_OK);
	SMLM_CHECK(unit, checked.calls == 1 && checked.count == 1 &&
	    saw(0, TABLE, 0, 0, 0, 'B'));
	free(h.normal);
}

/* A load that has no device of the unit asks its check nothing. */
static void
test_check_of_others(smlm_unit_t *unit)
{
	const smlm_sample_need_t name = ASK_TEXT(LABEL_ID, "key", "NAME", 2,
	    "hi");
	const smlm_sample_need_t led = ASK_PIN("led");
	host_t h;
	app_t a, b;

	host_open(unit, &h);
	app_of(unit, &a, &name, 0, 1);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_OK);
	checked.answer = 1;
	app_of(unit, &b, &led, 1, 0);
	SMLM_CHECK_EQ(unit, load(&h, &b, &any), SMLM_OK);
	SMLM_CHECK_EQ(unit, checked.calls, 1);
	free(h.normal);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_room),
	SMLM_UNIT_CASE(test_strings_reach_the_driver),
	SMLM_UNIT_CASE(test_strings_refused),
	SMLM_UNIT_CASE(test_lengths_grown),
	SMLM_UNIT_CASE(test_identity_of_strings),
	SMLM_UNIT_CASE(test_settings_bound),
	SMLM_UNIT_CASE(test_settings_by_owner),
	SMLM_UNIT_CASE(test_settings_refused),
	SMLM_UNIT_CASE(test_settings_unnamed),
	SMLM_UNIT_CASE(test_unit_check),
	SMLM_UNIT_CASE(test_check_after_refusal),
	SMLM_UNIT_CASE(test_check_of_others),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
