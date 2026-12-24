/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040 port's side of the scripted logical-time mode (scripted.h), and
 * the firmware that replays the schedule the build links in, the file
 * SMLM_RP2040_SCHEDULE names (CMakeLists.txt), after the runner's start
 * line.  The run's block carries the trace the engine writes, a record a
 * line, and the mode's text, and ends passed when the mode followed the
 * schedule, else failed with the mode's status.  A record waits for room on
 * the console, so a trace arrives whole or the run has no result.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "run_records.h"
#include "scripted.h"
#include "smlmicro.h"

#include "rp2040.h"

const uint32_t smlm_rp2040_run_deadline_us = SMLM_RP2040_RUN_DEADLINE_US;

[[gnu::section(".images")]] static const uint8_t schedule[] = {
#embed SMLM_RP2040_SCHEDULE
};

bool
smlm_scripted_record(const uint8_t *record, size_t count)
{
	smlm_rp2040_run_trace(record, count);
	return (true);
}

void
smlm_scripted_say(const char *line)
{
	smlm_rp2040_run_out(line);
}

smlm_arena_t
smlm_scripted_arena(smlm_memory_class memory_class)
{
	if (memory_class == SMLM_MEMORY_NORMAL)
		return (smlm_rp2040_arena());
	return ((smlm_arena_t){ .memory_class = memory_class });
}

smlm_err
smlm_scripted_init(smlm_engine_t **out,
    const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
    const smlm_port_t *port)
{
	return (smlm_rp2040_init_scripted(out, arenas, count, cfg, port));
}

void
smlm_scripted_quiesce(void)
{
	smlm_rp2040_quiesce();
}

void
smlm_rp2040_main(void)
{
	int status;

	smlm_rp2040_console_init();
	smlm_rp2040_run_begin(SMLM_RP2040_BUILD);
	status = smlm_scripted(schedule, sizeof(schedule));
	smlm_rp2040_run_end(status == SMLM_SCRIPTED_FOLLOWED ?
	    SMLM_RUN_RESULT_PASSED : SMLM_RUN_RESULT_FAILED, (uint32_t)status);
}
