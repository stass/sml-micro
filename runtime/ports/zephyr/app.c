/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A firmware that holds one program and no console: the program runs from the
 * boot on, with every entry of the board's table to ask for, and a failure ends
 * in the flashes of app.h.
 */

#include "app.h"
#include "app_image.h"
#include "pins.h"
#include "smlm_kinds.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "start.h"

/* A test calls the firmware's code from a run, whose frame keeps the record. */
#ifndef SMLM_ZEPHYR_APP_ENTRY
#define	SMLM_ZEPHYR_APP_ENTRY	smlm_zephyr_main
#endif
[[noreturn]] void	SMLM_ZEPHYR_APP_ENTRY(void);

/* The fuel of a pass, after which the engine thread looks at the program. */
#define	GRANT	100000

/* Whether the one app has a process that lives or will be started again. */
static bool
runs(const smlm_engine_t *engine)
{
	smlm_app_health_t app;

	return (smlm_health_app(engine, (smlm_app_id_t){ 0 }, &app) &&
	    app.state == SMLM_APP_RUNNING);
}

void
SMLM_ZEPHYR_APP_ENTRY(void)
{
	const smlm_zephyr_range_t range = smlm_zephyr_arena();
	const smlm_image_t image = smlm_zephyr_app_image();
	const smlm_arena_t arena = { .base = range.base, .bytes = range.bytes,
	    .memory_class = SMLM_MEMORY_NORMAL };
	smlm_config_t config;
	smlm_engine_t *engine;
	uint64_t wake;

	if (!smlm_ready_config(range.bytes, smlm_kinds_table,
	    SMLM_KINDS_COUNT, &smlm_board, &config) ||
	    smlm_zephyr_init(&engine, &arena, 1, &config) != SMLM_OK)
		smlm_zephyr_app_failed(SMLM_ZEPHYR_APP_FIRMWARE);
	if (smlm_ready_load(engine, &image) != SMLM_OK)
		smlm_zephyr_app_failed(SMLM_ZEPHYR_APP_REFUSED);
	for (;;) {
		smlm_zephyr_doorbell_clear();
		wake = smlm_run(engine, GRANT, SMLM_NEVER).wake;
		if (wake == SMLM_NEVER && !runs(engine))
			smlm_zephyr_app_failed(SMLM_ZEPHYR_APP_ENDED);
		smlm_zephyr_idle_until(wake);
	}
}

#ifndef SMLM_ZEPHYR_NO_FAULT_RECORD
/* The firmware has no console to write the record to. */
void
smlm_zephyr_fault_record(const smlm_zephyr_fault_t *fault)
{
	(void)fault;
	smlm_zephyr_app_failed(SMLM_ZEPHYR_APP_FIRMWARE);
}
#endif
