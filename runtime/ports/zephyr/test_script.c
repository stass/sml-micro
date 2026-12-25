/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scripted mode's firmware on the Zephyr port: one replay of the schedule
 * that the build names (SMLM_ZEPHYR_SCHEDULE), whose trace the board's suite
 * compares with smlm's of the same schedule.  The run's status is the mode's.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "run_records.h"
#include "scripted.h"

#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "smlm_zephyr_run.h"
#include "test_radio.h"

static const uint8_t schedule[] = {
#embed SMLM_ZEPHYR_SCHEDULE
};

bool
smlm_scripted_record(const uint8_t *record, size_t count)
{
	return (smlm_zephyr_run_trace(record, count));
}

void
smlm_scripted_say(const char *line)
{
	smlm_zephyr_run_say(line);
}

/* The one range, for the class that every schedule asks for. */
smlm_arena_t
smlm_scripted_arena(smlm_memory_class memory_class)
{
	smlm_zephyr_range_t range = smlm_zephyr_arena();

	if (memory_class != SMLM_MEMORY_NORMAL)
		return ((smlm_arena_t){ .memory_class = memory_class });
	return ((smlm_arena_t){ .base = range.base, .bytes = range.bytes,
	    .memory_class = memory_class });
}

smlm_err
smlm_scripted_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	return (smlm_zephyr_init_scripted(out, arenas, count, cfg, port));
}

void
smlm_scripted_quiesce(void)
{
	smlm_zephyr_quiesce();
}

void
smlm_zephyr_main(void)
{
	int status = 0;
	bool passed;

	smlm_zephyr_run_begin(SMLM_ZEPHYR_BUILD);
	passed = smlm_zephyr_on_air();
	if (passed)
		status = smlm_scripted(schedule, sizeof(schedule));
	passed = passed && smlm_zephyr_stayed_on_air() &&
	    status == SMLM_SCRIPTED_FOLLOWED;
	smlm_zephyr_off_air();
	smlm_zephyr_run_end(passed ?
	    SMLM_RUN_RESULT_PASSED : SMLM_RUN_RESULT_FAILED, (uint32_t)status);
}
