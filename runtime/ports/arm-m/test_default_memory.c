/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What programs whose project files state no size reserve, by the loader's own
 * statement and with the core's own sizes of the runtime's structures: a program
 * of one process, and one of as many processes as share the default memory, each
 * fit beside the engine's tables in the smallest arena that a release's
 * firmware gives.  A board's figures are printed, the time of a load among them.
 */

#include <stddef.h>
#include <stdint.h>

#include "smlmicro.h"
#include "smlm_budget.h"

#include "container.h"
#include "engine.h"
#include "port_test.h"
#include "process_block.h"
#include "start.h"

/* The tables of a board's devices, on a port that has some. */
#ifdef SMLM_DEFAULT_MEMORY_BOARD
#include "pins.h"
#define	KINDS		smlm_kinds_table
#define	KIND_COUNT	SMLM_KINDS_COUNT
#define	BOARD		(&smlm_board)
#else
#define	KINDS		NULL
#define	KIND_COUNT	0
#define	BOARD		NULL
#endif

enum {
	SMALLEST_ARENA = 128 * 1024,
	/* A class of the default sizes at the least heap: its block. */
	LEAST_CLASS = 16032,
	/* A load clears what it takes, before the board's first process runs. */
	LOAD_MS = 50,
};

#ifdef SMLM_DEFAULT_MEMORY_SEED_RAISED
/* Seeded fault: a default memory 16 KiB larger, whose heaps have maps too. */
#define	RAISED	(16 * 1024 / 32 * 35)
#else
#define	RAISED	0
#endif

typedef struct program {
	const char	*name;
	const uint8_t	*image;
	size_t		bytes;
} program_t;

alignas(8) static const uint8_t one[] = {
#embed "numbers.img"
};
alignas(8) static const uint8_t several[] = {
#embed "nine.img"
};

static const program_t programs[] = {
	{ "one process", one, sizeof(one) },
	{ "nine processes", several, sizeof(several) },
};

static size_t
round_up(size_t bytes)
{
	return ((bytes + SMLM_ARENA_ALIGN - 1) &
	    ~(size_t)(SMLM_ARENA_ALIGN - 1));
}

static bool
fits(const program_t *program, const smlm_config_t *config)
{
	smlm_container_t container;
	smlm_sections_t sections;
	smlm_demand_t demand;
	size_t bytes;

	if (smlm_container_read(program->image, program->bytes, &container) !=
	    SMLM_CONTAINER_ACCEPTED)
		return (smlm_port_test_fail(program->name, "container", 0));
	sections = smlm_image_sections(&container);
	if (smlm_load_demand(&sections, &demand) != SMLM_OK)
		return (smlm_port_test_fail(program->name, "demand", 0));
	bytes = round_up(demand.fast) + round_up(demand.normal) +
	    round_up(demand.scratch) + RAISED;
	smlm_port_test_value(program->name, "takes", (uint32_t)bytes);
	return (bytes <= config->normal_bytes ||
	    smlm_port_test_fail(program->name, "room", config->normal_bytes));
}

/* The load of the program, whose every block is cleared. */
static bool
loads(const program_t *program, const smlm_config_t *config)
{
	const smlm_image_t image = { .bytes = program->image,
	    .size = program->bytes };
	smlm_engine_t *engine = smlm_port_test_engine(config);
	uint64_t from, took;
	smlm_err err;

	if (engine == NULL)
		return (false);
	from = smlm_port_test_now();
	err = smlm_load(engine, &image, NULL, NULL);
	took = smlm_port_test_now() - from;
	smlm_port_test_quiesce();
	if (err != SMLM_OK)
		return (smlm_port_test_fail(program->name, "load",
		    (uint32_t)err));
	if (!smlm_port_test_board_clock)
		return (true);
	smlm_port_test_value(program->name, "load, microseconds",
	    (uint32_t)(took * 1000 / smlm_port_test_ms));
	return (took <= (uint64_t)LOAD_MS * smlm_port_test_ms ||
	    smlm_port_test_fail(program->name, "slow load", LOAD_MS));
}

static bool
least_class(void)
{
	const smlm_class_t class = {
		.stack_bytes = SMLM_BUDGET_DEFAULT_STACK_BYTES,
		.heap_space_bytes = SMLM_BUDGET_LEAST_HEAP_SPACE_BYTES,
		.scratch_bytes = SMLM_BUDGET_DEFAULT_SCRATCH_BYTES,
		.mailbox = 1,
		.mailbox_bytes = SMLM_BUDGET_DEFAULT_MAILBOX_BYTES,
		.registrations = SMLM_BUDGET_DEFAULT_REGISTRATIONS,
	};
	smlm_process_block_t block;

	if (!smlm_process_block(&class, SMLM_BUDGET_DEFAULT_MAX_MESSAGE_BYTES,
	    &block))
		return (smlm_port_test_fail("least class", "layout", 0));
	return (block.bytes <= LEAST_CLASS ||
	    smlm_port_test_fail("least class", "takes",
	    (uint32_t)block.bytes));
}

/* Nothing here turns the device on; the port's vector table names it. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}

bool
smlm_port_test_run(void)
{
	smlm_config_t config;
	bool ok = smlm_port_test_report("least class", least_class());

	if (!smlm_ready_config(SMALLEST_ARENA, KINDS, KIND_COUNT, BOARD,
	    &config))
		return (smlm_port_test_fail("engine", "tables", 0));
	smlm_port_test_value("engine", "tables",
	    SMALLEST_ARENA - config.normal_bytes);
	for (size_t i = 0; i < sizeof(programs) / sizeof(programs[0]); i++)
		ok = smlm_port_test_report(programs[i].name,
		    fits(&programs[i], &config) &&
		    loads(&programs[i], &config)) && ok;
	return (ok);
}
