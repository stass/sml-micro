/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Runs one image as a host program does, loaded with smlm_load(), started
 * and run by the engine, and prints what each process returned, which no
 * interface tells a host:
 *
 *	engine_runner IMAGE FUEL OPTIONS
 *
 * FUEL is the grant of each run and OPTIONS the configuration's option bits,
 * both decimal.  Prints "returned" and each word in hexadecimal, or
 * "faulted" and the fault's number, as the private bench runner does, so a
 * test compares the two; exits 0 when the process ended, 2 when the image was
 * not loaded, with the error's number, and 4 for any other failure, among
 * them a run that spends nothing before the process has ended, since the next
 * would spend nothing either: an image built with no manifest holds no process
 * class, so it loads as an app without a process and has nothing to run.
 */

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "container.h"
#include "engine.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "section_file.h"

#define	TOOL	"engine_runner"

#define	STATUS_REFUSED	2
#define	STATUS_FAILED	4

static uint64_t
now_zero(void *ctx)
{
	(void)ctx;
	return (0);
}

static void
alarm_none(void *ctx, uint64_t at)
{
	(void)ctx;
	(void)at;
}

/* Loads the image into arenas of its own demand and runs it to its end. */
static int
run(const section_file_t *file, uint32_t fuel, uint32_t options)
{
	const smlm_image_t image = { .bytes = file->bytes,
	    .size = file->size };
	const smlm_port_t port = { .now = now_zero, .alarm = alarm_none,
	    .tick_hz = 1000000 };
	const uint32_t *stack;
	smlm_config_t cfg = { .apps = 1, .options = options };
	smlm_container_t container;
	smlm_sections_t sections;
	smlm_demand_t demand;
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_engine_t *e;
	smlm_result_t r;
	smlm_call_t end;
	uint32_t count;
	smlm_err err;

	if (smlm_container_read(file->bytes, file->size, &container) !=
	    SMLM_CONTAINER_ACCEPTED) {
		printf("not loaded: error %d\n", (int)SMLM_ERR_IMAGE);
		return (STATUS_REFUSED);
	}
	sections = smlm_image_sections(&container);
	err = smlm_load_demand(&sections, &demand);
	if (err != SMLM_OK) {
		printf("not loaded: error %d\n", (int)err);
		return (STATUS_REFUSED);
	}
	/* Each block is rounded up to the alignment on its own. */
	if (demand.normal > UINT32_MAX / 2 || demand.fast > UINT32_MAX / 2)
		return (STATUS_FAILED);
	cfg.fast_bytes = (uint32_t)demand.fast + SMLM_ARENA_ALIGN;
	cfg.normal_bytes = (uint32_t)(demand.normal + demand.scratch) +
	    2 * SMLM_ARENA_ALIGN;
	if (smlm_size_arenas(&arena, 1, &cfg) != SMLM_OK)
		return (STATUS_FAILED);
	arena.base = aligned_alloc(SMLM_ARENA_ALIGN, arena.bytes);
	if (arena.base == NULL ||
	    smlm_init(&e, &arena, 1, &cfg, &port) != SMLM_OK)
		return (STATUS_FAILED);
	err = smlm_load(e, &image, NULL, NULL);
	if (err != SMLM_OK) {
		printf("not loaded: error %d\n", (int)err);
		free(arena.base);
		return (STATUS_REFUSED);
	}
	if (smlm_start(e) != SMLM_OK)
		return (STATUS_FAILED);
	do
		r = smlm_run(e, fuel, SMLM_NEVER);
	while (r.spent != 0);
	count = smlm_engine_processes(e, 0);
	if (count == 0 || r.reason == SMLM_RUN_GRANT) {
		printf("not run to its end: a run spent nothing: %s\n",
		    r.reason == SMLM_RUN_GRANT ? "a step costs more than FUEL" :
		    "the image has no process to start; build it with a "
		    "manifest that starts one");
		free(arena.base);
		return (STATUS_FAILED);
	}
	for (uint32_t p = 0; p < count; p++) {
		if (!smlm_engine_ended(e, 0, p, &end, &stack)) {
			printf("not ended: process %" PRIu32 "\n", p);
			free(arena.base);
			return (STATUS_FAILED);
		}
		if (end.result == SMLM_ISA_RESULT_RETURNED) {
			fputs("returned", stdout);
			for (uint32_t i = 0; i < end.words; i++)
				printf(" %08" PRIx32, stack[i]);
			fputc('\n', stdout);
		} else
			printf("faulted %d\n", (int)end.fault);
	}
	free(arena.base);
	return (0);
}

int
main(int argc, char *argv[])
{
	section_file_t file = { .bytes = NULL };
	unsigned long fuel, options;
	size_t cap;
	int status;

	fuel = argc == 4 ? strtoul(argv[2], NULL, 10) : 0;
	options = argc == 4 ? strtoul(argv[3], NULL, 10) : 0;
	if (fuel == 0 || fuel > UINT32_MAX || options > UINT32_MAX) {
		fputs("usage: " TOOL " IMAGE FUEL OPTIONS\n", stderr);
		return (STATUS_FAILED);
	}
	if (!image_cap(TOOL, &cap) || !section_read(TOOL,
	    (untrusted_text_t){ argv[1] }, cap, &file))
		return (STATUS_FAILED);
	status = run(&file, (uint32_t)fuel, (uint32_t)options);
	free(file.bytes);
	return (status);
}
