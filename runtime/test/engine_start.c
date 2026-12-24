/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "container.h"
#include "engine.h"
#include "engine_start.h"
#include "runner_devices.h"
#include "smlmicro.h"
#include "section_file.h"

/* Ticks in a second of a runner's clock: as many as the evaluator counts. */
#define	RUNNER_TICK_HZ	1000

static uint64_t
clock_now(void *ctx)
{
	runner_clock_t *clock = ctx;

	clock->now += clock->pace;
	if (clock->read != NULL)
		clock->read(clock->now);
	return (clock->now);
}

static void
alarm_none(void *ctx, uint64_t at)
{
	(void)ctx;
	(void)at;
}

static int
not_loaded(smlm_err err)
{
	printf("not loaded: error %d\n", (int)err);
	return (RUNNER_REFUSED);
}

int
engine_start(const section_file_t *file, uint32_t options,
    runner_clock_t *clock, started_engine_t *out)
{
	const smlm_image_t image = { .bytes = file->bytes,
	    .size = file->size };
	const smlm_port_t port = { .ctx = clock, .now = clock_now,
	    .alarm = alarm_none, .tick_hz = RUNNER_TICK_HZ };
	/* One engine runs at a time, and the tables outlive it. */
	static runner_devices_t devices;
	smlm_config_t cfg = { .apps = 1, .options = options };
	smlm_container_t container;
	smlm_sections_t sections;
	smlm_demand_t demand;
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_engine_t *e;
	smlm_err err;

	if (smlm_container_read(file->bytes, file->size, &container) !=
	    SMLM_CONTAINER_ACCEPTED)
		return (not_loaded(SMLM_ERR_IMAGE));
	sections = smlm_image_sections(&container);
	devices.policy = (smlm_policy_t){ .bindings = NULL };
	if (!runner_devices_of(&sections, &devices, &cfg))
		return (not_loaded(SMLM_ERR_IMAGE));
	sections.kinds = cfg.kinds;
	sections.kind_count = cfg.kind_count;
	err = smlm_load_demand(&sections, &demand);
	if (err != SMLM_OK)
		return (not_loaded(err));
	/* Each block is rounded up to the alignment on its own. */
	if (demand.normal > UINT32_MAX / 2 || demand.fast > UINT32_MAX / 2)
		return (RUNNER_FAILED);
	cfg.fast_bytes = (uint32_t)demand.fast + SMLM_ARENA_ALIGN;
	cfg.normal_bytes = (uint32_t)(demand.normal + demand.scratch) +
	    2 * SMLM_ARENA_ALIGN;
	if (smlm_size_arenas(&arena, 1, &cfg) != SMLM_OK)
		return (RUNNER_FAILED);
	arena.base = aligned_alloc(SMLM_ARENA_ALIGN, arena.bytes);
	if (arena.base == NULL)
		return (RUNNER_FAILED);
	if (smlm_init(&e, &arena, 1, &cfg, &port) != SMLM_OK) {
		free(arena.base);
		return (RUNNER_FAILED);
	}
	err = smlm_load(e, &image, &devices.policy, NULL);
	if (err != SMLM_OK || smlm_start(e) != SMLM_OK) {
		free(arena.base);
		return (err != SMLM_OK ? not_loaded(err) : RUNNER_FAILED);
	}
	*out = (started_engine_t){ .engine = e, .memory = arena.base };
	return (0);
}

bool
engine_run_on(smlm_engine_t *engine, runner_clock_t *clock, uint32_t fuel,
    smlm_result_t *r)
{
	*r = smlm_run(engine, fuel, SMLM_NEVER);
	if (r->spent != 0)
		return (true);
	if (r->reason != SMLM_RUN_IDLE || r->wake == SMLM_NEVER ||
	    r->wake <= clock->now)
		return (false);
	/* The next reading moves the clock on by its pace too. */
	clock->now = r->wake - clock->pace;
	return (true);
}

int
engine_runner_main(const char *tool, int argc, char *argv[],
    int (*run)(const section_file_t *file, uint32_t fuel, uint32_t options,
    runner_clock_t *clock))
{
	runner_clock_t clock = { .now = 0 };
	section_file_t file = { .bytes = NULL };
	unsigned long fuel, options, pace;
	size_t cap;
	int status;

	fuel = argc == 4 || argc == 5 ? strtoul(argv[2], NULL, 10) : 0;
	options = fuel != 0 ? strtoul(argv[3], NULL, 10) : 0;
	pace = argc == 5 ? strtoul(argv[4], NULL, 10) : 0;
	if (fuel == 0 || fuel > UINT32_MAX || options > UINT32_MAX ||
	    pace > UINT32_MAX) {
		fprintf(stderr, "usage: %s IMAGE FUEL OPTIONS [PACE]\n", tool);
		return (RUNNER_FAILED);
	}
	if (!image_cap(tool, &cap) || !section_read(tool,
	    (untrusted_text_t){ argv[1] }, cap, &file))
		return (RUNNER_FAILED);
	clock.pace = (uint32_t)pace;
	status = run(&file, (uint32_t)fuel, (uint32_t)options, &clock);
	free(file.bytes);
	return (status);
}
