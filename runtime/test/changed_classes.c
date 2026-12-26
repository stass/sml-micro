/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * An image whose class table changes inside a load, after its blocks were
 * reserved: the load is refused, leaves the engine as it was and writes no
 * byte past what it reserved.  The loader is compiled with its call of
 * admission renamed to the one here, which writes another image over the one
 * being loaded once the code is admitted.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "sample_devices.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

#define	PATTERN	0xA5

smlm_admission_outcome_t meddling_admit(smlm_isa_role_t role,
    const smlm_sections_t *sections, void *scratch, size_t scratch_bytes,
    smlm_code_storage_t *storage, const smlm_code_t **code,
    smlm_refusal_t *refusal);

/* The image being loaded, and the one of as many bytes to write over it. */
static uint8_t loaded[SMLM_SAMPLE_MAX];
static uint8_t changed[SMLM_SAMPLE_MAX];

/* Whether the next admission reads the greatest message limit in the image. */
static bool raise_limit;

smlm_admission_outcome_t
meddling_admit(smlm_isa_role_t role, const smlm_sections_t *sections,
    void *scratch, size_t scratch_bytes, smlm_code_storage_t *storage,
    const smlm_code_t **code, smlm_refusal_t *refusal)
{
	smlm_admission_outcome_t outcome;
	uint8_t *limit = &loaded[sections->quotas - loaded +
	    SMLM_IMAGE_APP_QUOTA_MAX_MESSAGE_BYTES_OFFSET];

	if (raise_limit) {
		limit[0] = SMLM_IMAGE_GREATEST_MESSAGE_LIMIT & UINT8_MAX;
		limit[1] = SMLM_IMAGE_GREATEST_MESSAGE_LIMIT >> 8;
	}
	raise_limit = false;
	outcome = smlm_admit(role, sections, scratch, scratch_bytes, storage,
	    code, refusal);
	memcpy(loaded, changed, sizeof(loaded));
	return (outcome);
}

/* Whether the image changes once its quotas are judged, before its needs bind. */
static bool change_quotas;

bool	meddling_quotas_stated(const smlm_sections_t *sections,
	    smlm_app_figures_t *app, smlm_refusal_t *refusal);

bool
meddling_quotas_stated(const smlm_sections_t *sections,
    smlm_app_figures_t *app, smlm_refusal_t *refusal)
{
	const bool stated = smlm_quotas_stated(sections, app, refusal);

	if (change_quotas)
		memcpy(loaded, changed, sizeof(loaded));
	change_quotas = false;
	return (stated);
}

/* How many kinds are looked up before the image changes, or 0 for no change. */
static uint32_t change_kinds;

const smlm_kind_t *meddling_kind_identified(const smlm_kind_t kinds[],
    uint32_t count, const uint8_t *identification);

const smlm_kind_t *
meddling_kind_identified(const smlm_kind_t kinds[], uint32_t count,
    const uint8_t *identification)
{
	const smlm_kind_t *kind = smlm_kind_identified(kinds, count,
	    identification);

	if (change_kinds != 0 && --change_kinds == 0)
		memcpy(loaded, changed, sizeof(loaded));
	return (kind);
}

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* A class of one slot in memory, started or not, with the least heap. */
static smlm_class_t
class_in(smlm_image_process_memory_t memory, uint32_t start,
    uint32_t stack_bytes)
{
	return ((smlm_class_t){ .stack_bytes = stack_bytes,
	    .heap_space_bytes = 64, .start = start, .slots = 1,
	    .memory = memory });
}

/* The schema section of one descriptor, of a u32. */
static const uint32_t schemas[] = { 1,
    4, 1, 4 | 4 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_U32 << 16 };

/*
 * The restart limits that the first class has in the image that is loaded and in
 * the one that takes its place, or 0; its classes have no mailbox then.
 */
static uint32_t history[2];

/*
 * Writes the image of one instruction and two classes to out, with the
 * descriptor if either has registration slots.
 */
static size_t
image_of(const smlm_class_t *first, const smlm_class_t *last,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	static const uint8_t table[] = { 0, 0, 0, 0 };
	const smlm_class_t classes[] = { *first, *last };
	smlm_asm_t p = { .size = 0 };

	smlm_op_ret(&p, 0, 1);
	if (history[out == changed] != 0)
		return (smlm_sample_restarting_app(p.bytes, smlm_asm_finish(&p),
		    table, sizeof(table), classes, 2, NULL,
		    history[out == changed], out));
	return (smlm_sample_messaging_app(p.bytes, smlm_asm_finish(&p),
	    table, sizeof(table), classes, 2,
	    first->registrations != 0 || last->registrations != 0 ?
	    schemas : NULL,
	    sizeof(schemas) / sizeof(schemas[0]), out));
}

/* Whether the bytes from from to the end of an arena are untouched. */
static bool
untouched(const smlm_arena_t *arena, size_t from)
{
	const uint8_t *bytes = arena->base;

	for (size_t i = from; i < arena->bytes; i++)
		if (bytes[i] != PATTERN)
			return (false);
	return (from < arena->bytes);
}

/*
 * A load of an image of class first and a last class, which is before and
 * becomes after inside the load, is refused with nothing written past its
 * reservation; and the image that keeps its table is then loaded into the same
 * engine.
 */
static void
check_change_behind(smlm_unit_t *unit, smlm_class_t first, smlm_class_t before,
    smlm_class_t after)
{
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	/* Far more than the image takes, so that what is added fits too. */
	const smlm_config_t cfg = { .apps = 1, .fast_bytes = 1u << 18,
	    .normal_bytes = 1u << 18 };
	smlm_arena_t arenas[] = {
		{ .memory_class = SMLM_MEMORY_NORMAL },
		{ .memory_class = SMLM_MEMORY_FAST },
	};
	smlm_image_t image = { .bytes = loaded };
	smlm_container_t container;
	smlm_sections_t sections;
	smlm_demand_t demand;
	smlm_layout_t layout;
	smlm_engine_t *e;
	uint8_t *tables;

	image.size = image_of(&first, &before, loaded);
	SMLM_CHECK(unit, image_of(&first, &after, changed) == image.size);
	SMLM_CHECK_EQ(unit, smlm_container_read(loaded, image.size,
	    &container), SMLM_CONTAINER_ACCEPTED);
	sections = smlm_image_sections(&container);
	SMLM_CHECK_EQ(unit, smlm_load_demand(&sections, &demand), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_size_arenas(arenas, 2, &cfg), SMLM_OK);
	for (size_t i = 0; i < 2; i++) {
		arenas[i].base = smlm_unit_alloc(arenas[i].bytes);
		memset(arenas[i].base, PATTERN, arenas[i].bytes);
	}
	SMLM_CHECK_EQ(unit, smlm_init(&e, arenas, 2, &cfg, &port), SMLM_OK);
	SMLM_CHECK(unit, smlm_engine_layout(&cfg, SIZE_MAX, &layout));
	tables = smlm_unit_alloc(layout.tables_end);
	memcpy(tables, arenas[0].base, layout.tables_end);

	SMLM_CHECK_EQ(unit, smlm_load(e, &image, NULL, NULL), SMLM_ERR_IMAGE);
	SMLM_CHECK(unit,
	    memcmp(tables, arenas[0].base, layout.tables_end) == 0);
	SMLM_CHECK(unit, untouched(&arenas[0], layout.tables_end +
	    demand.normal + demand.scratch + 2 * SMLM_ARENA_ALIGN));
	SMLM_CHECK(unit, untouched(&arenas[1],
	    demand.fast + SMLM_ARENA_ALIGN));

	(void)image_of(&first, &before, loaded);
	memcpy(changed, loaded, sizeof(changed));
	SMLM_CHECK_EQ(unit, smlm_load(e, &image, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(e, 0),
	    first.start + before.start);
	free(tables);
	for (size_t i = 0; i < 2; i++)
		free(arenas[i].base);
}

/* The same, behind a class of one process without a mailbox. */
static void
check_change(smlm_unit_t *unit, smlm_class_t before, smlm_class_t after)
{
	check_change_behind(unit, class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1,
	    64), before, after);
}

/* A larger stack, which a start clears, past what either arena reserved. */
static void
test_grown_class(smlm_unit_t *unit)
{
	check_change(unit, class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64),
	    class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 8192));
}

static void
test_grown_fast_class(smlm_unit_t *unit)
{
	check_change(unit, class_in(SMLM_IMAGE_PROCESS_MEMORY_FAST, 1, 64),
	    class_in(SMLM_IMAGE_PROCESS_MEMORY_FAST, 1, 8192));
}

/*
 * One large block that becomes many small ones: they fit the bytes reserved
 * for it, and their slots pass the table of slots by more than the rest of the
 * NORMAL reservation, also where a pointer takes four bytes.  The
 * registration slots of a class that a spawn starts leave entries enough for
 * their due times.
 */
static void
test_split_class(smlm_unit_t *unit)
{
	smlm_class_t many = class_in(SMLM_IMAGE_PROCESS_MEMORY_FAST, 1, 64);
	smlm_class_t first = class_in(SMLM_IMAGE_PROCESS_MEMORY_FAST, 0, 64);

	first.mailbox = 1;
	first.mailbox_bytes = 2048;
	first.registrations = 100;
	many.start = many.slots = 80;
	check_change_behind(unit, first,
	    class_in(SMLM_IMAGE_PROCESS_MEMORY_FAST, 1, 100000), many);
}

/*
 * A spawned class that becomes started has no slot counted for its process,
 * and a started one that becomes spawned leaves a counted slot without one.
 */
static void
test_changed_start(smlm_unit_t *unit)
{
	const smlm_class_t spawned =
	    class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 0, 64);
	const smlm_class_t started =
	    class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64);

	check_change(unit, spawned, started);
	check_change(unit, started, spawned);
}

/* A class of two processes that becomes a service, for which no word counts. */
static void
test_new_services(smlm_unit_t *unit)
{
	const smlm_class_t started =
	    class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64);
	smlm_class_t two = started;

	two.start = two.slots = 2;
	check_change(unit, two, started);
}

/*
 * A class that gains a mailbox, of a descriptor that the image has not, and
 * loses more of its stack than that takes, so that its bytes fit.
 */
static void
test_new_mailbox(smlm_unit_t *unit)
{
	smlm_class_t after = class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64);

	after.mailbox = 99;
	after.mailbox_bytes = 4;
	check_change(unit, class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 1024),
	    after);
}

/*
 * A class that gains registration slots, in a ring that held the markers of so
 * many from the start, and loses more of its stack than they take: its bytes
 * fit, but the slots of the app are more than were judged.
 */
static void
test_grown_registrations(smlm_unit_t *unit)
{
	smlm_class_t before = class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64);
	smlm_class_t after, first;

	before.mailbox = 1;
	before.mailbox_bytes = 512;
	before.registrations = 1;
	/* Slots of a class that a spawn starts, whose entries are room enough. */
	first = before;
	first.start = 0;
	first.slots = 40;
	first.registrations = 0;
	after = before;
	after.registrations = 40;
	before.stack_bytes += 8192;
	check_change_behind(unit, first, before, after);
}

/*
 * A message limit that grows between the plan, which sizes the registration
 * slots by it, and the admission, which holds every walk to it.
 */
static void
test_grown_limit(smlm_unit_t *unit)
{
	smlm_class_t c = class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64);

	c.mailbox = 1;
	c.mailbox_bytes = 512;
	c.registrations = 1;
	raise_limit = true;
	check_change(unit, c, c);
	SMLM_CHECK(unit, !raise_limit);
}

/*
 * More registration slots than the class was judged with, but no more than
 * another class has, in bytes that a smaller stack leaves: the due times of the
 * app would pass their table.
 */
static void
test_grown_timers(smlm_unit_t *unit)
{
	smlm_class_t before = class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64);
	smlm_class_t after, first;

	before.mailbox = 1;
	before.mailbox_bytes = 512;
	first = before;
	first.registrations = 50;
	before.registrations = 1;
	after = before;
	after.registrations = 50;
	before.stack_bytes += 8192;
	check_change_behind(unit, first, before, after);
}

/* A longer history than was reserved: the restarts of the slot pass their table. */
static void
test_grown_history(smlm_unit_t *unit)
{
	const smlm_class_t c = class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 1, 64);

	history[0] = SMLM_IMAGE_LEAST_RESTART_LIMIT;
	history[1] = SMLM_IMAGE_GREATEST_RESTART_LIMIT;
	check_change(unit, c, c);
	history[0] = history[1] = 0;
}

/*
 * Where the count of the needs of class index stands in the loaded image, whose
 * quota section holds the message limit and then the classes.
 */
static size_t
class_needs_at(size_t size, uint32_t index)
{
	smlm_container_t container;
	smlm_sections_t sections;

	if (smlm_container_read(loaded, size, &container) !=
	    SMLM_CONTAINER_ACCEPTED)
		abort();
	sections = smlm_image_sections(&container);
	return ((size_t)(sections.quotas - loaded) + SMLM_IMAGE_APP_QUOTA_SIZE +
	    index * SMLM_IMAGE_PROCESS_CLASS_SIZE +
	    SMLM_IMAGE_PROCESS_CLASS_NEEDS_OFFSET);
}

static uint64_t
drive(void *state SMLM_UNUSED, uint32_t first, uint32_t second SMLM_UNUSED,
    uint32_t third SMLM_UNUSED)
{
	return (first);
}

static void
quiet(void *state SMLM_UNUSED)
{
}

/* A class of slots started processes that hold needs pins each. */
static smlm_class_t
class_with_pins(uint32_t needs, uint32_t slots, uint32_t stack_bytes)
{
	smlm_class_t class = class_in(SMLM_IMAGE_PROCESS_MEMORY_NORMAL, slots,
	    stack_bytes);

	class.slots = slots;
	class.needs = needs;
	return (class);
}

/*
 * Writes to out the image of two classes that hold three pins between them,
 * whose fields have the names at names in order.
 */
static size_t
image_with_pins(const smlm_class_t classes[2], const char *const names[3],
    uint8_t out[SMLM_SAMPLE_MAX])
{
	/* Three slots in the frame of each entry. */
	static const uint8_t table[] = { 0, 0, 0, 2 };
	smlm_sample_need_t needs[3];
	smlm_asm_t p = { .size = 0 };

	for (uint32_t i = 0; i < 3; i++)
		needs[i] = (smlm_sample_need_t){ .kind = PIN_BYTES, .field = names[i] };
	smlm_op_ret(&p, 0, 1);
	return (smlm_sample_devices_app(p.bytes, smlm_asm_finish(&p), table,
	    sizeof(table), classes, 2, needs, out));
}

static void
configure(void *state SMLM_UNUSED, const int64_t parameters[] SMLM_UNUSED,
    const uint8_t strings[] SMLM_UNUSED, uint32_t end SMLM_UNUSED)
{
}

/* Makes *e, for one app with a table of three pins, in *arena. */
static void
engine_with_pins(smlm_unit_t *unit, smlm_arena_t *arena, smlm_engine_t **e)
{
	static smlm_device_call_t *const calls[] = { drive };
	static const smlm_device_t devices[] = {
	    { SAMPLE_DEVICE(PIN, "D0", calls, configure, quiet, NULL, 4),
		.places = 1 },
	    { SAMPLE_DEVICE(PIN, "D1", calls, configure, quiet, NULL, 4),
		.places = 1 },
	    { SAMPLE_DEVICE(PIN, "D2", calls, configure, quiet, NULL, 4),
		.places = 1 } };
	static const smlm_unit_t unit_of_all;
	static const smlm_board_t board = { .devices = devices,
	    .units = &unit_of_all, .device_count = 3, .unit_count = 1 };
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1u << 15,
	    .kinds = sample_kinds, .kind_count = SAMPLE_KINDS,
	    .board = &board };

	*arena = (smlm_arena_t){ .memory_class = SMLM_MEMORY_NORMAL };
	SMLM_CHECK_EQ(unit, smlm_size_arenas(arena, 1, &cfg), SMLM_OK);
	arena->base = smlm_unit_alloc(arena->bytes);
	SMLM_CHECK_EQ(unit, smlm_init(e, arena, 1, &cfg, &port), SMLM_OK);
}

/*
 * Needs that change once they were judged: a class that counts more or fewer,
 * the others of the app making up for it or not.  A smaller stack leaves room for
 * what is added.  No process is handed a device that was not bound to it alone,
 * and the image that keeps its needs is then loaded.
 */
static void
test_changed_needs(smlm_unit_t *unit)
{
	static const smlm_binding_t bindings[] = { BIND("led", 0, 0),
	    BIND("aux", 0, 1), BIND("led", 1, 2) };
	static const char *const names[] = { "led", "aux", "led" };
	const struct {
		uint32_t	first, last;
		const char *const *names;
		smlm_err	err;
	} changes[] = {
		{ 1, 2, names, SMLM_ERR_IMAGE },
		{ 1, 1, names, SMLM_ERR_IMAGE },
		{ 2, 0, names, SMLM_ERR_IMAGE },
		{ 1, 0, names, SMLM_ERR_IMAGE },
		{ 2, 2, names, SMLM_ERR_IMAGE },
		{ 2, 1, names, SMLM_OK },
	};
	const smlm_class_t before[] = { class_with_pins(2, 1, 1024),
	    class_with_pins(1, 1, 1024) };
	const smlm_class_t after[] = { class_with_pins(2, 1, 64),
	    class_with_pins(1, 1, 64) };
	const smlm_policy_t policy = { .bindings = bindings,
	    .binding_count = 3 };
	smlm_image_t image = { .bytes = loaded };
	smlm_arena_t arena;
	smlm_engine_t *e;

	engine_with_pins(unit, &arena, &e);
	for (size_t i = 0; i < sizeof(changes) / sizeof(changes[0]); i++) {
		image.size = image_with_pins(before, names, loaded);
		SMLM_CHECK(unit, image.size != 0);
		SMLM_CHECK(unit, image_with_pins(after, changes[i].names,
		    changed) == image.size);
		changed[class_needs_at(image.size, 0)] =
		    (uint8_t)changes[i].first;
		changed[class_needs_at(image.size, 1)] =
		    (uint8_t)changes[i].last;
		SMLM_CHECK_EQ(unit, smlm_load(e, &image, &policy, NULL),
		    changes[i].err);
	}
	free(arena.base);
}

/*
 * Two needs of a class that come to have one name once their quotas are judged:
 * one binding serves one of them.
 */
static void
test_needs_alike(smlm_unit_t *unit)
{
	static const smlm_binding_t bindings[] = { BIND("led", 0, 0),
	    BIND("led", 1, 2) };
	static const char *const names[] = { "led", "aux", "led" };
	static const char *const alike[] = { "led", "led", "led" };
	const smlm_class_t classes[] = { class_with_pins(2, 1, 64),
	    class_with_pins(1, 1, 64) };
	const smlm_policy_t policy = { .bindings = bindings,
	    .binding_count = 2 };
	smlm_image_t image = { .bytes = loaded };
	smlm_health_report_t report;
	smlm_arena_t arena;
	smlm_engine_t *e;

	engine_with_pins(unit, &arena, &e);
	image.size = image_with_pins(classes, names, loaded);
	SMLM_CHECK(unit, image.size != 0);
	SMLM_CHECK(unit, image_with_pins(classes, alike, changed) ==
	    image.size);
	change_quotas = true;
	SMLM_CHECK_EQ(unit, smlm_load(e, &image, &policy, NULL),
	    SMLM_ERR_CATALOG);
	smlm_health(e, &report);
	SMLM_CHECK(unit, report.refusal.rule == SMLM_RULE_BINDING_WITHOUT_NEED &&
	    report.refusal.need == 1);
	free(arena.base);
}

/*
 * A class with devices that gains a second slot, which another class loses: no
 * two processes hold one device.
 */
static void
test_changed_holders(smlm_unit_t *unit)
{
	static const smlm_binding_t bindings[] = { BIND("led", 0, 0),
	    BIND("aux", 0, 1), BIND("pwr", 0, 2) };
	static const char *const names[] = { "led", "aux", "pwr" };
	const smlm_class_t before[] = { class_with_pins(3, 1, 1024),
	    class_with_pins(0, 2, 1024) };
	const smlm_class_t after[] = { class_with_pins(3, 2, 64),
	    class_with_pins(0, 1, 64) };
	const smlm_policy_t policy = { .bindings = bindings,
	    .binding_count = 3 };
	smlm_image_t image = { .bytes = loaded };
	smlm_arena_t arena;
	smlm_engine_t *e;

	engine_with_pins(unit, &arena, &e);
	image.size = image_with_pins(before, names, loaded);
	SMLM_CHECK(unit, image.size != 0);
	SMLM_CHECK(unit, image_with_pins(after, names, changed) == image.size);
	SMLM_CHECK_EQ(unit, smlm_load(e, &image, &policy, NULL),
	    SMLM_ERR_IMAGE);
	(void)image_with_pins(before, names, loaded);
	memcpy(changed, loaded, sizeof(changed));
	SMLM_CHECK_EQ(unit, smlm_load(e, &image, &policy, NULL), SMLM_OK);
	free(arena.base);
}

/*
 * An app of one pin in a field and of a note as its setting, whose class comes
 * to count the setting too, or no need, or whose setting comes to be a pin once
 * settings were judged: no setting reaches a process, and none is of a kind
 * that admits none.
 */
static void
test_changed_settings(smlm_unit_t *unit)
{
	static const uint8_t table[] = { 0, 0, 0, 2 };
	static const uint8_t pin[] = PIN_BYTES;
	const smlm_class_t class = class_with_pins(1, 1, 64);
	const smlm_sample_need_t needs[] = {
		{ .kind = PIN_BYTES, .field = "led", .asked = "D0", .end = 1 },
		{ .kind = NOTE_BYTES, .field = "key", .asked = "D1",
		    .end = 1 } };
	const smlm_policy_t policy = { .entry_count = SMLM_EVERY_ENTRY };
	smlm_image_t image = { .bytes = loaded };
	smlm_health_report_t report;
	smlm_asm_t p = { .size = 0 };
	smlm_arena_t arena;
	smlm_engine_t *e;
	uint32_t bytes;
	size_t kind;

	smlm_op_ret(&p, 0, 1);
	bytes = smlm_asm_finish(&p);
	engine_with_pins(unit, &arena, &e);
	for (uint32_t i = 0; i < 3; i++) {
		image.size = smlm_sample_settings_app(p.bytes, bytes, table,
		    sizeof(table), &class, 1, needs, 1, 0, loaded);
		SMLM_CHECK(unit, image.size != 0);
		memcpy(changed, loaded, sizeof(changed));
		/* The settings of the image, and the kind of the one. */
		kind = class_needs_at(image.size, 0) -
		    SMLM_IMAGE_PROCESS_CLASS_NEEDS_OFFSET +
		    SMLM_IMAGE_PROCESS_CLASS_SIZE +
		    SMLM_IMAGE_APP_SETTINGS_SIZE +
		    SMLM_IMAGE_PROCESS_NEED_SIZE +
		    SMLM_IMAGE_PROCESS_NEED_KIND_OFFSET;
		memcpy(changed + kind, pin, sizeof(pin));
		if (i < 2)
			changed[class_needs_at(image.size, 0)] = i == 0 ? 2 : 0;
		/* The setting's kind is judged first, and then the field's. */
		change_kinds = i == 2 ? 2 : 1;
		SMLM_CHECK_EQ(unit, smlm_load(e, &image, &policy, NULL),
		    SMLM_ERR_IMAGE);
		smlm_health(e, &report);
		SMLM_CHECK_EQ(unit, report.refusal.rule, SMLM_RULE_NONE);
	}
	free(arena.base);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_grown_class),
	SMLM_UNIT_CASE(test_grown_fast_class),
	SMLM_UNIT_CASE(test_split_class),
	SMLM_UNIT_CASE(test_changed_start),
	SMLM_UNIT_CASE(test_new_services),
	SMLM_UNIT_CASE(test_new_mailbox),
	SMLM_UNIT_CASE(test_grown_registrations),
	SMLM_UNIT_CASE(test_grown_limit),
	SMLM_UNIT_CASE(test_grown_timers),
	SMLM_UNIT_CASE(test_grown_history),
	SMLM_UNIT_CASE(test_changed_needs),
	SMLM_UNIT_CASE(test_needs_alike),
	SMLM_UNIT_CASE(test_changed_holders),
	SMLM_UNIT_CASE(test_changed_settings),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
