/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Compiled programs on a port (port_test.h): each image, linked into the
 * firmware, is loaded with smlm_load(), started and run by the engine in
 * grants smaller than its work until its process ends, and must return the
 * word it returned on the host.  The processes of an app that send each other
 * messages return nothing: one that finds a message or the outcome of a send
 * other than it must be faults, and one whose message is missing waits, so
 * that every one returned is the whole of the test.  Then what a load refuses,
 * and a process that faults beside one that returns.
 *
 * Every engine's configuration has the room its images ask for and no more.
 *
 * Seeds: SMLM_APP_SEED_WRONG_WORD expects another word,
 * SMLM_APP_SEED_NO_START never starts the apps, and SMLM_APP_SEED_ROOM_ENOUGH
 * gives the process that must fill its heap one that holds its data.
 * SMLM_APP_FIRST_ALONE runs the first program and nothing after it.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "app_images.h"
#include "container.h"
#include "engine.h"
#include "port_test.h"
#include "run_line.h"
#include "smlm_image.h"
#include "smlm_isa.h"

enum {
	/* The fuel of one grant. */
	GRANT = 10000,
	/* For an app that sends messages, less than one exchange takes. */
	MESSAGES_GRANT = 50,
	/* Room for a copy of the first program's image. */
	COPY_BYTES = 1024,
	/* A byte of no opcode. */
	NO_OPCODE = 0xff,
};
static_assert(NO_OPCODE >= SMLM_ISA_OPCODE_COUNT, "the byte is an opcode");

#ifdef SMLM_APP_SEED_WRONG_WORD
#define	EXPECTED(program)	((program)->returned ^ 1u)
#else
#define	EXPECTED(program)	((program)->returned)
#endif

#ifdef SMLM_APP_FIRST_ALONE
#define	FIRST_ALONE		true
#else
#define	FIRST_ALONE		false
#endif

#ifdef SMLM_APP_SEED_ROOM_ENOUGH
#define	FULL			(&smlm_app_programs[0])
#else
#define	FULL			(&smlm_app_small_heap)
#endif

static uint32_t
round_up(size_t bytes)
{
	return ((uint32_t)((bytes + SMLM_ARENA_ALIGN - 1) &
	    ~(size_t)(SMLM_ARENA_ALIGN - 1)));
}

/*
 * Adds an app of this program, with the room its load asks for, and gives
 * its image as read.
 */
static bool
add_app(smlm_config_t *config, const smlm_app_program_t *program,
    smlm_container_t *container)
{
	smlm_container_rule_t rule;
	smlm_sections_t sections;
	smlm_demand_t demand;
	smlm_err err;

	rule = smlm_container_read(program->image, program->bytes, container);
	if (rule != SMLM_CONTAINER_ACCEPTED)
		return (smlm_port_test_fail(program->name, "container",
		    (uint32_t)rule));
	sections = smlm_image_sections(container);
	err = smlm_load_demand(&sections, &demand);
	if (err != SMLM_OK)
		return (smlm_port_test_fail(program->name, "demand", err));
	config->apps++;
	config->fast_bytes += round_up(demand.fast);
	config->normal_bytes += round_up(demand.normal) +
	    round_up(demand.scratch);
	return (true);
}

static smlm_err
load(smlm_engine_t *engine, const void *bytes, size_t size)
{
	const smlm_image_t image = { .bytes = bytes, .size = size };

	return (smlm_load(engine, &image, NULL, NULL));
}

static bool
load_program(smlm_engine_t *engine, const smlm_app_program_t *program)
{
	smlm_err err = load(engine, program->image, program->bytes);

	return (err == SMLM_OK ||
	    smlm_port_test_fail(program->name, "load", err));
}

static smlm_err
start(smlm_engine_t *engine)
{
#ifdef SMLM_APP_SEED_NO_START
	(void)engine;
	return (SMLM_OK);
#else
	return (smlm_start(engine));
#endif
}

/*
 * Starts the loaded apps and runs them, grant fuel at a time, until nothing is
 * left to run and no process waits for a time: until one comes, each run finds
 * nothing to do.
 */
static bool
run_apps(smlm_engine_t *engine, const char *name, uint32_t grant)
{
	smlm_err err = start(engine);
	smlm_result_t run;

	if (err != SMLM_OK)
		return (smlm_port_test_fail(name, "start", err));
	do {
		smlm_port_test_pass();
		run = smlm_run(engine, grant, SMLM_NEVER);
	} while (run.reason == SMLM_RUN_GRANT ||
	    (run.reason == SMLM_RUN_IDLE && run.wake != SMLM_NEVER));
	return (run.reason == SMLM_RUN_IDLE ||
	    smlm_port_test_fail(name, "run stopped", run.reason));
}

/* Whether process of the app in slot returned what it did on the host. */
static bool
process_returned(const smlm_engine_t *engine, uint32_t slot, uint32_t process,
    const smlm_app_program_t *program)
{
	const uint32_t *stack;
	smlm_call_t end;

	if (!smlm_engine_ended(engine, slot, process, &end, &stack))
		return (smlm_port_test_fail(program->name, "not ended", slot));
	if (end.result != SMLM_ISA_RESULT_RETURNED)
		return (smlm_port_test_fail(program->name, "ended by",
		    (uint32_t)end.result));
	if (end.words != program->words)
		return (smlm_port_test_fail(program->name, "words",
		    end.words));
	return (program->words == 0 || stack[0] == EXPECTED(program) ||
	    smlm_port_test_fail(program->name, "returned", stack[0]));
}

/* Whether every process of the app in slot returned so. */
static bool
returned(const smlm_engine_t *engine, uint32_t slot,
    const smlm_app_program_t *program)
{
	const uint32_t count = smlm_engine_processes(engine, slot);

	if (count == 0)
		return (smlm_port_test_fail(program->name, "processes", 0));
	for (uint32_t p = 0; p < count; p++)
		if (!process_returned(engine, slot, p, program))
			return (false);
	return (true);
}

/* The program alone; what its load took is said once it has returned. */
static bool
test_program(const smlm_app_program_t *program)
{
	smlm_config_t config = { 0 };
	smlm_container_t container;
	smlm_engine_t *engine;
	uint64_t began, loaded, ended;

	if (!add_app(&config, program, &container))
		return (false);
	engine = smlm_port_test_engine(&config);
	if (engine == NULL)
		return (false);
	began = smlm_port_test_now();
	if (!load_program(engine, program))
		return (false);
	loaded = smlm_port_test_now();
	if (!run_apps(engine, program->name,
	    program->words == 0 ? MESSAGES_GRANT : GRANT))
		return (false);
	ended = smlm_port_test_now();
	if (!returned(engine, 0, program))
		return (false);
	smlm_port_test_value(program->name, "image bytes",
	    (uint32_t)program->bytes);
	smlm_port_test_value(program->name, "fast bytes", config.fast_bytes);
	smlm_port_test_value(program->name, "normal bytes",
	    config.normal_bytes);
	smlm_port_test_value(program->name, "load ticks",
	    (uint32_t)(loaded - began));
	smlm_port_test_value(program->name, "run ticks",
	    (uint32_t)(ended - loaded));
	smlm_port_test_quiesce();
	return (true);
}

static uint32_t
crc_of(const void *bytes, size_t size)
{
	return (smlm_run_crc_end(smlm_run_crc_add(smlm_run_crc_begin(), bytes,
	    size)));
}

/* Writes the image's CRC-32 anew, over its bytes with the field zero. */
static void
reseal(uint8_t image[], size_t size)
{
	uint8_t *field = image + SMLM_IMAGE_HEADER_CRC32_OFFSET;
	uint32_t crc;

	__builtin_memset(field, 0, SMLM_IMAGE_HEADER_CRC32_SIZE);
	crc = crc_of(image, size);
	for (size_t i = 0; i < SMLM_IMAGE_HEADER_CRC32_SIZE; i++)
		field[i] = (uint8_t)(crc >> (8 * i));
}

/*
 * Whether a load of the size bytes at image, which the container's reader
 * answers with rule, is refused and leaves the engine as it was.  The
 * engine's tables, at its base, hold the marks and rooms of its arenas and
 * its app slots, so a reservation kept in either arena changes them.
 */
static bool
refused(smlm_engine_t *engine, size_t table_bytes, const uint8_t image[],
    size_t size, smlm_container_rule_t rule)
{
	static const char name[] = "refused_images";
	smlm_container_t container;
	smlm_container_rule_t read = smlm_container_read(image, size,
	    &container);
	uint32_t before = crc_of(engine, table_bytes);
	smlm_err err;

	if (read != rule)
		return (smlm_port_test_fail(name, "container", (uint32_t)read));
	err = load(engine, image, size);
	if (err != SMLM_ERR_IMAGE)
		return (smlm_port_test_fail(name, "load", err));
	return (crc_of(engine, table_bytes) == before ||
	    smlm_port_test_fail(name, "engine changed by rule",
	    (uint32_t)rule));
}

/*
 * An image whose first opcode is no opcode: refused by its checksum, before
 * anything is reserved, and, with the checksum made right, by the code's
 * verifier, which works in what the load reserved.  The engine has room for
 * one app, and then runs the good image in it.
 */
static bool
test_refused_images(void)
{
	static alignas(8) uint8_t copy[COPY_BYTES];
	const smlm_app_program_t *good = &smlm_app_programs[0];
	smlm_config_t config = { 0 };
	smlm_container_t container;
	smlm_engine_t *engine;
	smlm_layout_t layout;
	size_t code_at;
	bool ok;

	if (good->bytes > sizeof(copy))
		return (smlm_port_test_fail(good->name, "image too large",
		    (uint32_t)good->bytes));
	if (!add_app(&config, good, &container))
		return (false);
	code_at = (size_t)(smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_CODE).bytes - good->image);
	engine = smlm_port_test_engine(&config);
	if (engine == NULL)
		return (false);
	if (!smlm_engine_layout(&config, SIZE_MAX, &layout))
		return (smlm_port_test_fail(good->name, "layout", 0));

	__builtin_memcpy(copy, good->image, good->bytes);
	copy[code_at] = NO_OPCODE;
	ok = refused(engine, layout.tables_end, copy, good->bytes,
	    SMLM_CONTAINER_CRC_MISMATCH);
	reseal(copy, good->bytes);
	ok = ok && refused(engine, layout.tables_end, copy, good->bytes,
	    SMLM_CONTAINER_ACCEPTED);
	if (!ok || !load_program(engine, good) ||
	    !run_apps(engine, good->name, GRANT) || !returned(engine, 0, good))
		return (false);
	smlm_port_test_quiesce();
	return (true);
}

/* A process that fills its heap, in the first slot, beside one that ends. */
static bool
test_fault_beside_return(void)
{
	static const char name[] = "heap_limit_beside_return";
	const smlm_app_program_t *full = FULL;
	const smlm_app_program_t *good = &smlm_app_programs[0];
	smlm_config_t config = { 0 };
	smlm_container_t container;
	const uint32_t *stack;
	smlm_engine_t *engine;
	smlm_call_t end;

	if (!add_app(&config, full, &container) ||
	    !add_app(&config, good, &container))
		return (false);
	engine = smlm_port_test_engine(&config);
	if (engine == NULL || !load_program(engine, full) ||
	    !load_program(engine, good) || !run_apps(engine, name, GRANT))
		return (false);
	if (!smlm_engine_ended(engine, 0, 0, &end, &stack))
		return (smlm_port_test_fail(name, "not ended", 0));
	if (end.result != SMLM_ISA_RESULT_FAULTED)
		return (smlm_port_test_fail(name, "ended by",
		    (uint32_t)end.result));
	if (end.fault != SMLM_ISA_FAULT_HEAP_LIMIT)
		return (smlm_port_test_fail(name, "fault",
		    (uint32_t)end.fault));
	if (!returned(engine, 1, good))
		return (false);
	smlm_port_test_quiesce();
	return (true);
}

/* Nothing here turns the device on; the port's vector table names it. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}

/* A failed case leaves its engine to the port, so the rest do not run. */
bool
smlm_port_test_run(void)
{
	for (size_t i = 0; i < smlm_app_program_count; i++)
		if (!smlm_port_test_report(smlm_app_programs[i].name,
		    test_program(&smlm_app_programs[i])))
			return (false);
		else if (FIRST_ALONE)
			return (true);
	return (smlm_port_test_report("refused_images",
	    test_refused_images()) &&
	    smlm_port_test_report("heap_limit_beside_return",
	    test_fault_beside_return()));
}
