/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What an app's needs are bound to at a load: by the request in the image where
 * the policy lets the app name the entry, or by the policy's binding; what each
 * refusal says, as a value and as the line that a person reads; and that a
 * refused load has taken nothing.
 */

#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "bound.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "refusal_text.h"
#include "smlm_image.h"
#include "smlmicro.h"
#include "unit.h"

#define	COUNT(a)	(sizeof(a) / sizeof((a)[0]))

/*
 * A pin, a bus's part and a meter on it, both told apart by an address, a kind
 * without an identity, and one of many parameters that the board has no device of.
 */
enum { PIN, PART, METER, LINE, ABSENT, KINDS };

#define	PIN_ID		{ 'p', 'i', 'n', 0, 0, 0, 0, 1 }
#define	PART_ID		{ 'p', 'a', 'r', 't', 0, 0, 0, 2 }
#define	METER_ID	{ 'm', 'e', 't', 'e', 'r', 0, 0, 3 }
#define	LINE_ID		{ 'l', 'i', 'n', 'e', 0, 0, 0, 4 }
#define	ABSENT_ID	{ 'n', 'o', 'n', 'e', 0, 0, 0, 5 }

static const smlm_operation_t one_operation[] = { { .arguments = 1 } };
static const smlm_parameter_t part_parameters[] = {
	{ .least = 8, .greatest = 119, .identity = 1 },
	{ .least = INT32_MIN, .greatest = UINT32_MAX } };

static const smlm_parameter_t absent_parameters[256];

#define	KIND(id, ends)							\
	.operations = one_operation, .operation_count = 1,		\
	    .end_count = (ends), .identification = id

static const smlm_kind_t kinds[KINDS] = {
	[PIN] = { KIND(PIN_ID, 4) },
	[PART] = { KIND(PART_ID, 1), .parameters = part_parameters,
	    .parameter_count = 2 },
	[METER] = { KIND(METER_ID, 1), .parameters = part_parameters,
	    .parameter_count = 1 },
	[LINE] = { KIND(LINE_ID, 1) },
	[ABSENT] = { KIND(ABSENT_ID, 1), .parameters = absent_parameters,
	    .parameter_count = 256 } };
static const char *const nouns[KINDS] = { [PIN] = "output pin" };

/* A place of an entry, as its driver sees it. */
typedef struct {
	uint32_t	configured, resets, calls, end;
	int64_t		first, second;
} place_t;

static place_t states[16];

static uint64_t
operate(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	(void)a;
	(void)b;
	(void)c;
	((place_t *)state)->calls++;
	return (0);
}

static void
reset(void *state)
{
	((place_t *)state)->resets++;
}

static void
configure_pin(void *state, const int64_t values[],
    const uint8_t strings[], uint32_t end)
{
	place_t *p = state;

	(void)strings;
	(void)values;
	p->configured++;
	p->end = end;
}

static void
configure_part(void *state, const int64_t values[],
    const uint8_t strings[], uint32_t end)
{
	place_t *p = state;

	(void)strings;
	configure_pin(state, values, strings, end);
	p->first = values[0];
	p->second = values[1];
}

static smlm_device_call_t *const calls[] = { operate };
static const uint8_t every_end[] = { 1, 2, 3, 4 }, only_last[] = { 4 };
static const smlm_range_t part_admits[] = { { 8, 100 }, { -5, UINT32_MAX } };

/* The entries, each on the unit of its row and the states from its row on. */
enum { D2, D7, A0, D14, TX, D1, I2C0, METERS, RX, TX2, CLOCK, ENTRIES };
enum { U_D2, U_D7, U_A0, U_D14, U_CONSOLE, U_D1, U_I2C, U_UART, U_CLOCK, UNITS };

#define	ENTRY(row, printed, at, on, count, bytes, ends_at, n)		\
	.kind = &kinds[(row)], .name = (printed), .calls = calls,	\
	    .reset = reset, .configure = (row) == PART ? configure_part : \
	    configure_pin, .state = &states[(at)], .unit = (on),	\
	    .places = (count), .place_bytes = (bytes), .ends = (ends_at), \
	    .end_count = (n)

static const smlm_device_t entries[ENTRIES] = {
	[D2] = { ENTRY(PIN, "D2", 0, U_D2, 1, 0, every_end, 4) },
	[D7] = { ENTRY(PIN, "D7", 1, U_D7, 1, 0, only_last, 1) },
	[A0] = { ENTRY(PIN, "A0", 2, U_A0, 1, 0, every_end, 4) },
	[D14] = { ENTRY(PIN, "D14", 3, U_D14, 1, 0, every_end, 4) },
	[TX] = { ENTRY(PIN, "TX", 4, U_CONSOLE, 1, 0, every_end, 4) },
	[D1] = { ENTRY(PIN, "D1", 5, U_D1, 1, 0, every_end, 4) },
	[I2C0] = { ENTRY(PART, "I2C0", 6, U_I2C, 2, sizeof(place_t), every_end,
	    1), .admits = part_admits },
	[METERS] = { ENTRY(METER, "I2C0", 8, U_I2C, 1, 0, every_end, 1),
	    .admits = part_admits },
	[RX] = { ENTRY(LINE, "RX", 9, U_UART, 1, 0, every_end, 1) },
	[TX2] = { ENTRY(LINE, "TX", 10, U_UART, 1, 0, every_end, 1) },
	[CLOCK] = { ENTRY(LINE, "CLOCK", 11, U_CLOCK, 3, 0, every_end, 1) } };

static const uint16_t pins[] = { 0, 1, 2, 3, 4, 5 };
static const smlm_unit_t units[UNITS] = {
	[U_D2] = { .pins = &pins[2], .pin_count = 1 },
	[U_D7] = { .pins = &pins[4], .pin_count = 1 },
	[U_A0] = { .pins = &pins[5], .pin_count = 1 },
	[U_D14] = { .pins = &pins[5], .pin_count = 1 },
	[U_CONSOLE] = { .pins = &pins[0], .pin_count = 2, .firmware = 1 },
	[U_D1] = { .pins = &pins[1], .pin_count = 1 },
	[U_I2C] = { .pins = &pins[2], .pin_count = 2 } };
static const smlm_board_t board = { .devices = entries, .units = units,
    .device_count = ENTRIES, .unit_count = UNITS, .pin_count = 6 };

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
	size_t		 tables, bytes;
} host_t;

static void
host_open(smlm_unit_t *unit, host_t *h)
{
	const smlm_config_t cfg = { .apps = 3, .normal_bytes = 1u << 15,
	    .kinds = kinds, .kind_count = KINDS, .board = &board };
	smlm_config_t none = cfg;
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

	memset(states, 0, sizeof(states));
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	arena.base = h->normal = smlm_unit_alloc(arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
	h->bytes = arena.bytes;
	none.normal_bytes = 0;
	h->tables = smlm_required(&none, SMLM_MEMORY_NORMAL);
}

/* An app of one class, whose process holds needs and returns at once. */
typedef struct {
	uint8_t	image[SMLM_SAMPLE_MAX];
	size_t	size;
} app_t;

static void
app_of(smlm_unit_t *unit, app_t *a, const smlm_sample_need_t *needs,
    uint32_t count)
{
	/* One function at 0, of the last slot 15. */
	static const uint8_t table[] = { 0, 0, 0, 15 };
	const smlm_class_t class = { .stack_bytes = 64, .heap_space_bytes = 64,
	    SMLM_STARTS(1), .needs = count };
	smlm_asm_t code = { .size = 0 };

	smlm_op_ret(&code, 0, 0);
	a->size = smlm_sample_devices_app(code.bytes, smlm_asm_finish(&code),
	    table, sizeof(table), &class, 1, needs, a->image);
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

/* The line of the refusal, as a string. */
typedef struct {
	char	text[512];
} line_t;

static line_t
line_of(const smlm_device_refusal_t *refusal)
{
	const smlm_refusal_words_t words = { .kinds = kinds, .board = &board,
	    .nouns = nouns, .app = "lamp", .holder = "weather" };
	line_t l;

	smlm_refusal_put(refusal, &words, l.text, sizeof(l.text));
	return (l);
}

/* ---------------------------------------------------------------- requests */

#define	ASK(id, name, asks, last)					\
	{ .kind = id, .field = (name), .asked = (asks), .end = (last) }
#define	ASK_PART(id, name, count, ...)					\
	{ .kind = id, .field = (name), .asked = "I2C0", .end = 1,	\
	    .values = (const int64_t[]){ __VA_ARGS__ }, .value_count = (count) }

static const struct {
	smlm_sample_need_t	needs[4];
	uint32_t		count, rule, entry, holder, holder_need;
	const char		*line;
	bool			listed;
} refused_alone[] = {
	{ { { .kind = PIN_ID, .field = "led" } }, 1,
	    SMLM_RULE_NEED_UNBOUND, SMLM_NONE, 0, 0,
	    "lamp: led: nothing says which device it is", false },
	{ { ASK(PIN_ID, "led", "D77", 4) }, 1,
	    SMLM_RULE_REQUEST_FINDS_NO_ENTRY, SMLM_NONE, 0, 0,
	    "lamp: led = \"D77\": this board has no output pin D77. "
	    "It has: D2 D7 A0 D14 TX D1", false },
	/* A name that begins another, one longer, and another kind's. */
	{ { ASK(PIN_ID, "led", "D", 4) }, 1,
	    SMLM_RULE_REQUEST_FINDS_NO_ENTRY, SMLM_NONE, 0, 0, NULL,
	    false },
	{ { ASK(PIN_ID, "led", "D22", 4) }, 1,
	    SMLM_RULE_REQUEST_FINDS_NO_ENTRY, SMLM_NONE, 0, 0, NULL,
	    false },
	{ { ASK(LINE_ID, "led", "D2", 1) }, 1,
	    SMLM_RULE_REQUEST_FINDS_NO_ENTRY, SMLM_NONE, 0, 0,
	    "lamp: led = \"D2\": this board has no device of its kind "
	    "called D2. It has: RX TX CLOCK", false },
	{ { ASK(PIN_ID, "led", "D7", 4) }, 1,
	    SMLM_RULE_REQUEST_FINDS_NO_ENTRY, D7, 0, 0,
	    "lamp: led = \"D7\": this firmware does not let this app "
	    "ask for D7", true },
	{ { ASK_PART(PART_ID, "t", 1, 72) }, 1,
	    SMLM_RULE_REQUESTED_VALUE_REFUSED, I2C0, 0, 0, 
	    "lamp: t = \"I2C0\": it does not state as many values as I2C0 "
	    "has parameters", false },
	{ { ASK_PART(PART_ID, "t", 3, 72, 0, 0) }, 1,
	    SMLM_RULE_REQUESTED_VALUE_REFUSED, I2C0, 0, 0, NULL, false },
	{ { ASK_PART(PART_ID, "t", 2, 101, 0) }, 1,
	    SMLM_RULE_REQUESTED_VALUE_REFUSED, I2C0, 0, 0,
	    "lamp: t = \"I2C0\": the value of parameter 1 is not one "
	    "that I2C0 admits", false },
	{ { ASK_PART(PART_ID, "t", 2, 72, -6) }, 1,
	    SMLM_RULE_REQUESTED_VALUE_REFUSED, I2C0, 0, 0,
	    "lamp: t = \"I2C0\": the value of parameter 2 is not one "
	    "that I2C0 admits", false },
	{ { ASK_PART(PART_ID, "t", 2, 72, INT64_C(2) << 32) }, 1,
	    SMLM_RULE_REQUESTED_VALUE_REFUSED, I2C0, 0, 0, NULL, false },
	/* A string of no bytes where the kind has a number. */
	{ { ASK_PART(PART_ID, "t", 2, 72,
	    (int64_t)SMLM_IMAGE_STRING_VALUE << 32) }, 1,
	    SMLM_RULE_REQUESTED_VALUE_REFUSED, I2C0, 0, 0,
	    "lamp: t = \"I2C0\": the value of parameter 2 is not one "
	    "that I2C0 admits", false },
	/* An end policy left out, one of the kind's alone, and none. */
	{ { ASK(PIN_ID, "led", "D2", 0) }, 1,
	    SMLM_RULE_REQUESTED_END_REFUSED, D2, 0, 0, NULL, false },
	{ { ASK(PIN_ID, "led", "D7", 1) }, 1,
	    SMLM_RULE_REQUESTED_END_REFUSED, D7, 0, 0,
	    "lamp: led = \"D7\": its end policy is not one that D7 "
	    "admits", false },
	{ { ASK(PIN_ID, "led", "D2", 5) }, 1,
	    SMLM_RULE_REQUESTED_END_REFUSED, D2, 0, 0, NULL, false },
	{ { ASK(PIN_ID, "led", "TX", 4) }, 1,
	    SMLM_RULE_FIRMWARE_UNIT_REQUESTED, TX, SMLM_HOLDER_FIRMWARE,
	    0, "lamp: led = \"TX\": TX is in use by the firmware",
	    false },
	{ { ASK(PIN_ID, "led", "D1", 4) }, 1,
	    SMLM_RULE_FIRMWARE_UNIT_REQUESTED, D1, SMLM_HOLDER_FIRMWARE,
	    0, NULL, false },
	/* The app's own needs, one beside another. */
	{ { ASK(PIN_ID, "led", "D7", 4), ASK(PIN_ID, "fan", "D7", 4) },
	    2, SMLM_RULE_REQUESTED_PLACES_TAKEN, D7,
	    SMLM_HOLDER_THIS_APP, 0, "lamp: fan = \"D7\": D7 is in use "
	    "by this app itself (led)", false },
	{ { ASK(PIN_ID, "x", "D7", 4), ASK(PIN_ID, "led", "A0", 4),
	    ASK(PIN_ID, "fan", "D14", 4) }, 3,
	    SMLM_RULE_REQUESTED_PIN_IN_USE, D14, SMLM_HOLDER_THIS_APP, 1,
	    "lamp: fan = \"D14\": D14 is the same pin as A0, which this "
	    "app itself uses (led)", false },
	{ { ASK_PART(PART_ID, "t", 2, 72, 0), ASK(PIN_ID, "led", "D2",
	    4) }, 2, SMLM_RULE_REQUESTED_PIN_IN_USE, D2,
	    SMLM_HOLDER_THIS_APP, 0, NULL, false },
	{ { ASK_PART(PART_ID, "t", 2, 72, 0),
	    ASK_PART(METER_ID, "u", 1, 72) }, 2,
	    SMLM_RULE_REQUESTED_IDENTITY_IN_USE, METERS,
	    SMLM_HOLDER_THIS_APP, 0, "lamp: u = \"I2C0\": it is the same "
	    "device of I2C0 that this app itself uses (t)", false },
	{ { ASK_PART(PART_ID, "t", 2, 72, 0),
	    ASK_PART(PART_ID, "u", 2, 73, 0),
	    ASK_PART(PART_ID, "v", 2, 74, 0) }, 3,
	    SMLM_RULE_REQUESTED_PLACES_TAKEN, I2C0,
	    SMLM_HOLDER_THIS_APP, 0, "lamp: v = \"I2C0\": I2C0 has no "
	    "free place: all 2 are taken, one by this app itself (t)",
	    false },
};

/*
 * One app, refused with each rule on a request, what it says, and the engine's
 * tables, but for the report itself, as they were.
 */
static void
test_requests_refused(smlm_unit_t *unit)
{
	static const uint32_t listed[] = { D2, I2C0 };
	const smlm_policy_t some = { .entries = listed,
	    .entry_count = COUNT(listed) };
	smlm_device_refusal_t r;
	uint8_t *before;
	host_t h;
	app_t a;

	host_open(unit, &h);
	before = smlm_unit_alloc(h.tables);
	/* Twice, so that the second refusal finds the first one's report. */
	for (size_t i = 0; i < COUNT(refused_alone); i++) {
		app_of(unit, &a, refused_alone[i].needs, refused_alone[i].count);
		for (int turn = 0; turn < 2; turn++) {
			if (turn == 1)
				memcpy(before, h.normal, h.tables);
			SMLM_CHECK_EQ(unit, load(&h, &a, refused_alone[i].listed ?
			    &some : &any), SMLM_ERR_CATALOG);
			SMLM_CHECK(unit, turn == 0 ||
			    memcmp(before, h.normal, h.tables) == 0);
		}
		r = refusal_of(&h);
		SMLM_CHECK_EQ(unit, r.rule, refused_alone[i].rule);
		SMLM_CHECK_EQ(unit, r.need, refused_alone[i].count - 1);
		SMLM_CHECK_EQ(unit, r.entry, refused_alone[i].entry);
		SMLM_CHECK_EQ(unit, r.holder, refused_alone[i].holder);
		SMLM_CHECK_EQ(unit, r.holder_need, refused_alone[i].holder_need);
		if (refused_alone[i].line != NULL)
			SMLM_CHECK(unit, strcmp(line_of(&r).text,
			    refused_alone[i].line) == 0);
	}
	for (size_t i = 0; i < COUNT(states); i++)
		SMLM_CHECK(unit, states[i].configured == 0 &&
		    states[i].resets == 0);
	free(before);
	free(h.normal);
}

static const smlm_sample_need_t weather[] = {
	ASK_PART(PART_ID, "thermo", 2, 72, INT64_C(4294967295)),
	ASK(LINE_ID, "in", "RX", 1), ASK(LINE_ID, "at", "CLOCK", 1) };
static const smlm_sample_need_t blink[] = { ASK(PIN_ID, "led", "D7", 4),
	ASK_PART(PART_ID, "hygro", 2, 73, -5),
	ASK(LINE_ID, "at", "CLOCK", 1), ASK(LINE_ID, "out", "TX", 1) };
static const struct {
	smlm_sample_need_t	need;
	uint32_t		rule, app, holder_need;
	const char		*line;
} refused_beside[] = {
	{ ASK(PIN_ID, "led", "D2", 4), SMLM_RULE_REQUESTED_PIN_IN_USE, 0,
	    0, "lamp: led = \"D2\": D2 shares a pin with I2C0, which the app "
	    "weather uses (thermo)" },
	{ ASK(PIN_ID, "power", "D7", 4),
	    SMLM_RULE_REQUESTED_PLACES_TAKEN, 1, 0,
	    "lamp: power = \"D7\": D7 is in use by the app weather "
	    "(led)" },
	{ ASK_PART(METER_ID, "m", 1, 73),
	    SMLM_RULE_REQUESTED_IDENTITY_IN_USE, 1, 1, NULL },
	{ ASK_PART(PART_ID, "p", 2, 74, 0),
	    SMLM_RULE_REQUESTED_PLACES_TAKEN, 0, 0, NULL },
};
static const smlm_sample_need_t rest[] = { ASK_PART(METER_ID, "m", 1, 74),
    ASK(LINE_ID, "at", "CLOCK", 1), ASK(PIN_ID, "led", "A0", 2) };

/*
 * Three apps on one engine: what the first two took, the third is refused, with
 * the app that holds it and its need; and it is admitted to the rest.
 */
static void
test_requests_of_apps(smlm_unit_t *unit)
{
	smlm_device_refusal_t r;
	host_t h;
	app_t a, first, second;

	host_open(unit, &h);
	app_of(unit, &first, weather, COUNT(weather));
	SMLM_CHECK_EQ(unit, load(&h, &first, &any), SMLM_OK);
	app_of(unit, &second, blink, COUNT(blink));
	SMLM_CHECK_EQ(unit, load(&h, &second, &any), SMLM_OK);
	for (size_t i = 0; i < COUNT(refused_beside); i++) {
		app_of(unit, &a, &refused_beside[i].need, 1);
		SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_CATALOG);
		r = refusal_of(&h);
		SMLM_CHECK(unit, r.rule == refused_beside[i].rule &&
		    r.holder == SMLM_HOLDER_APP &&
		    r.holder_app == refused_beside[i].app &&
		    r.holder_need == refused_beside[i].holder_need);
		if (refused_beside[i].line != NULL)
			SMLM_CHECK(unit, strcmp(line_of(&r).text,
			    refused_beside[i].line) == 0);
	}
	/* One that takes what is free and then what is not gives all back. */
	app_of(unit, &a, (const smlm_sample_need_t[]){
	    ASK(PIN_ID, "led", "A0", 2), ASK(PIN_ID, "fan", "D7", 4) }, 2);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_CATALOG);
	app_of(unit, &a, rest, COUNT(rest));
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	/* Each place has its state, and is told its own values, once. */
	SMLM_CHECK(unit, states[6].first == 72 && states[6].second == 4294967295 &&
	    states[7].first == 73 && states[7].second == -5);
	SMLM_CHECK_EQ(unit, states[1].end, 4);
	SMLM_CHECK_EQ(unit, states[2].end, 2);
	for (size_t i = 0; i < COUNT(states); i++)
		SMLM_CHECK_EQ(unit, states[i].configured, i == 11 ? 3 :
		    i == 1 || i == 2 || (i >= 6 && i <= 10) ? 1 : 0);
	smlm_reset_devices(h.e);
	/* A started engine takes no app, whatever it asks, and reports no device. */
	app_of(unit, &a, &refused_beside[0].need, 1);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_UNSUPPORTED);
	SMLM_CHECK_EQ(unit, refusal_of(&h).rule, SMLM_RULE_NONE);
	SMLM_CHECK(unit, states[6].resets == 1 && states[7].resets == 1 &&
	    states[11].resets == 3 && states[0].resets == 0);
	free(h.normal);
}

/*
 * A request for a kind that the board has no device of, whose values the record
 * has no room for, changes nothing of the app that is there.
 */
static void
test_absent_kind(smlm_unit_t *unit)
{
	const smlm_sample_need_t led = ASK(PIN_ID, "led", "D7", 4);
	const smlm_sample_need_t absent = ASK(ABSENT_ID, "x", "D7", 1);
	uint8_t *before;
	host_t h;
	app_t a, b;

	host_open(unit, &h);
	app_of(unit, &a, &led, 1);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_OK);
	before = smlm_unit_alloc(h.bytes);
	memcpy(before, h.normal, h.bytes);
	app_of(unit, &b, &absent, 1);
	SMLM_CHECK_EQ(unit, load(&h, &b, &any), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, refusal_of(&h).rule,
	    SMLM_RULE_REQUEST_FINDS_NO_ENTRY);
	SMLM_CHECK(unit, memcmp(before + h.tables, h.normal + h.tables,
	    h.bytes - h.tables) == 0);
	free(before);
	free(h.normal);
}

/* Policy's binding stands whatever the image asks, and keeps others off. */
static void
test_policy_first(smlm_unit_t *unit)
{
	static const smlm_sample_need_t two[] = { ASK(PIN_ID, "led", "D7", 4),
		ASK(PIN_ID, "fan", "D2", 4) };
	static const smlm_sample_need_t same[] = { ASK(PIN_ID, "fan", "D2", 4),
		ASK(PIN_ID, "led", "D77", 0) };
	const smlm_binding_t to_a0 = { .field = "led", .device = A0, .end = 3 };
	const smlm_binding_t to_d2 = { .field = "led", .device = D2, .end = 3 };
	const smlm_binding_t twice[] = { to_a0, { .field = "fan",
	    .device = D14, .end = 1 } };
	smlm_policy_t policy = { .bindings = &to_a0, .binding_count = 1,
	    .entry_count = SMLM_EVERY_ENTRY };
	smlm_device_refusal_t r;
	host_t h;
	app_t a;

	host_open(unit, &h);
	app_of(unit, &a, two, 2);
	/* A policy that states nothing lets no request through. */
	SMLM_CHECK_EQ(unit, load(&h, &a, NULL), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, refusal_of(&h).entry, D7);
	/* A request, first among the needs, for what policy binds after it. */
	app_of(unit, &a, same, 2);
	policy.bindings = &to_d2;
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
	r = refusal_of(&h);
	SMLM_CHECK(unit, r.rule == SMLM_RULE_REQUESTED_PLACES_TAKEN &&
	    r.holder == SMLM_HOLDER_THIS_APP && r.holder_need == SMLM_NONE);
	SMLM_CHECK(unit, r.holder_field.bytes == 3 &&
	    memcmp(r.holder_field.untrusted, "led", 3) == 0);
	/* Bindings against each other: one pad under two names. */
	policy.bindings = twice;
	policy.binding_count = 2;
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, refusal_of(&h).rule, SMLM_RULE_PIN_BOUND_TWICE);
	/* A binding that no need is of. */
	policy.bindings = &(smlm_binding_t){ .field = "lamp", .device = A0,
	    .end = 3 };
	policy.binding_count = 1;
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, refusal_of(&h).rule, SMLM_RULE_BINDING_WITHOUT_NEED);
	policy.bindings = &to_a0;
	SMLM_CHECK_EQ(unit, load(&h, &a, &policy), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK(unit, states[2].configured == 1 && states[2].end == 3 &&
	    states[0].configured == 1 && states[0].end == 4);
	free(h.normal);
}

/*
 * The names of an image go through the escape, a long one is cut, and so is a line
 * in too little room, to nothing where there is room for its end alone.
 */
static void
test_names_escaped(smlm_unit_t *unit)
{
	const smlm_sample_need_t odd = ASK(PIN_ID, "l\x1b[2J\\\xc3 \x7f", "D77",
	    4);
	const smlm_sample_need_t longest = ASK(PIN_ID,
	    "abcdefghijklmnopqrstuvwxyz0123456789", "D2", 0);
	smlm_device_refusal_t r;
	line_t l;
	host_t h;
	app_t a;

	host_open(unit, &h);
	app_of(unit, &a, &odd, 1);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_CATALOG);
	r = refusal_of(&h);
	l = line_of(&r);
	SMLM_CHECK(unit, strncmp(l.text,
	    "lamp: l\\x1b[2J\\x5c\\xc3\\x20\\x7f = \"D77\": ", 40) == 0);
	for (size_t i = 0; l.text[i] != '\0'; i++)
		SMLM_CHECK(unit, l.text[i] >= ' ' && l.text[i] <= '~');
	for (size_t room = 1; room <= 41; room++) {
		char *few = smlm_unit_alloc(room);
		const size_t dots = room > 3 ? 3 : room - 1;

		smlm_refusal_put(&r, &(smlm_refusal_words_t){ .kinds = kinds,
		    .board = &board, .app = "lamp" }, few, room);
		SMLM_CHECK(unit, strlen(few) == room - 1 &&
		    strncmp(few, l.text, room - 1 - dots) == 0 &&
		    strncmp(few + room - 1 - dots, "...", dots) == 0);
		free(few);
	}
	app_of(unit, &a, &longest, 1);
	SMLM_CHECK_EQ(unit, load(&h, &a, &any), SMLM_ERR_CATALOG);
	r = refusal_of(&h);
	SMLM_CHECK(unit, strncmp(line_of(&r).text,
	    "lamp: abcdefghijklmnopqrstuvwxyz01234... = ", 43) == 0);
	free(h.normal);
}

/*
 * The record has room for what can be bound at one time: the bus's three places and
 * not D2, which has its pin; one of A0 and D14, which are one; and every place of the
 * units that have no pin.
 */
static void
test_room(smlm_unit_t *unit)
{
	uint32_t rows, values;

	SMLM_CHECK(unit, smlm_bound_room(&board, &rows, &values));
	SMLM_CHECK_EQ(unit, rows, 3 + 1 + 1 + 1 + 1 + 2 + 3);
	SMLM_CHECK_EQ(unit, values, (2 * 2 + 1) + 2);
	SMLM_CHECK(unit, smlm_bound_room(NULL, &rows, &values));
	SMLM_CHECK_EQ(unit, rows, 0);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_room),
	SMLM_UNIT_CASE(test_requests_refused),
	SMLM_UNIT_CASE(test_requests_of_apps),
	SMLM_UNIT_CASE(test_absent_kind),
	SMLM_UNIT_CASE(test_policy_first),
	SMLM_UNIT_CASE(test_names_escaped),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
