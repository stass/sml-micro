/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A compiled program of a board's test (test_program.h). */

#include "container.h"
#include "engine.h"
#include "port_test.h"
#include "smlm_image.h"
#include "test_program.h"

static uint32_t
round_up(size_t bytes)
{
	return ((uint32_t)((bytes + SMLM_ARENA_ALIGN - 1) &
	    ~(size_t)(SMLM_ARENA_ALIGN - 1)));
}

smlm_engine_t *
smlm_port_test_program(const char *name, const uint8_t *bytes, size_t size)
{
	const smlm_image_t image = { .bytes = bytes, .size = size };
	smlm_config_t config = { .apps = 1 };
	smlm_container_t container;
	smlm_sections_t sections;
	smlm_engine_t *engine;
	smlm_demand_t demand;
	smlm_err err;

	if (smlm_container_read(bytes, size, &container) !=
	    SMLM_CONTAINER_ACCEPTED) {
		(void)smlm_port_test_fail(name, "container", 0);
		return (NULL);
	}
	sections = smlm_image_sections(&container);
	err = smlm_load_demand(&sections, &demand);
	config.fast_bytes = round_up(demand.fast);
	config.normal_bytes = round_up(demand.normal) +
	    round_up(demand.scratch);
	if (err != SMLM_OK ||
	    (engine = smlm_port_test_engine(&config)) == NULL)
		return (NULL);
	err = smlm_load(engine, &image, NULL, NULL);
	if (err == SMLM_OK)
		err = smlm_start(engine);
	if (err != SMLM_OK) {
		(void)smlm_port_test_fail(name, "start", err);
		return (NULL);
	}
	return (engine);
}
