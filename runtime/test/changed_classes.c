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

smlm_admission_outcome_t
meddling_admit(smlm_isa_role_t role, const smlm_sections_t *sections,
    void *scratch, size_t scratch_bytes, smlm_code_storage_t *storage,
    const smlm_code_t **code, smlm_refusal_t *refusal)
{
	smlm_admission_outcome_t outcome = smlm_admit(role, sections, scratch,
	    scratch_bytes, storage, code, refusal);

	memcpy(loaded, changed, sizeof(loaded));
	return (outcome);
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
 * Writes the image of one instruction and two classes to out, with the
 * descriptor if the last has registration slots.
 */
static size_t
image_of(const smlm_class_t *first, const smlm_class_t *last,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	static const uint8_t table[] = { 0, 0, 0, 0 };
	const smlm_class_t classes[] = { *first, *last };
	smlm_asm_t p = { .size = 0 };

	smlm_op_ret(&p, 0, 1);
	return (smlm_sample_messaging_app(p.bytes, smlm_asm_finish(&p),
	    table, sizeof(table), classes, 2,
	    last->registrations != 0 ? schemas : NULL,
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
	const smlm_config_t cfg = { .apps = 1, .fast_bytes = 1u << 17,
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
 * NORMAL reservation, also where a pointer takes four bytes.
 */
static void
test_split_class(smlm_unit_t *unit)
{
	smlm_class_t many = class_in(SMLM_IMAGE_PROCESS_MEMORY_FAST, 1, 64);

	many.start = many.slots = 80;
	check_change(unit, class_in(SMLM_IMAGE_PROCESS_MEMORY_FAST, 1,
	    100000), many);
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

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_grown_class),
	SMLM_UNIT_CASE(test_grown_fast_class),
	SMLM_UNIT_CASE(test_split_class),
	SMLM_UNIT_CASE(test_changed_start),
	SMLM_UNIT_CASE(test_new_services),
	SMLM_UNIT_CASE(test_new_mailbox),
	SMLM_UNIT_CASE(test_grown_registrations),
	SMLM_UNIT_CASE(test_grown_timers),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
