/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A firmware that replays the schedule the build links in, the file
 * SMLM_ALIF_HP_SCHEDULE names, in the scripted logical-time mode
 * (scripted.h), after the runner's start line; and the HP core's side of the
 * mode.  The block carries the trace the engine writes, a record a line, and
 * the mode's own lines, and ends passed when the mode followed the schedule,
 * else failed with the mode's status; the board suite compares the block's
 * trace with smlm's of the same schedule.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "alif_hp_port.h"
#include "run_records.h"
#include "scripted.h"

static const uint8_t schedule[] = {
#embed SMLM_ALIF_HP_SCHEDULE
};

static smlm_alif_hp_run_t run;

bool
smlm_scripted_record(const uint8_t *record, size_t count)
{
	return (smlm_alif_hp_run_trace(&run, record, count));
}

void
smlm_scripted_say(const char *line)
{
	smlm_alif_hp_run_out(&run, line);
}

/* DTCM is one memory, so the engine's state is all in one class. */
smlm_arena_t
smlm_scripted_arena(smlm_memory_class memory_class)
{
	alignas(SMLM_ARENA_ALIGN) static uint8_t normal[256 * 1024];

	if (memory_class != SMLM_MEMORY_NORMAL)
		return ((smlm_arena_t){ .memory_class = memory_class });
	return ((smlm_arena_t){ .base = normal, .bytes = sizeof(normal),
	    .memory_class = memory_class });
}

smlm_err
smlm_scripted_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	return (smlm_alif_hp_init_scripted(out, arenas, count, cfg, port));
}

void
smlm_scripted_quiesce(void)
{
	smlm_alif_hp_quiesce();
}

void
smlm_alif_hp_firmware(void)
{
	int status;

	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	__asm__ volatile ("cpsie i\n\tisb" : : : "memory");
	status = smlm_scripted(schedule, sizeof(schedule));
	smlm_alif_hp_run_end(&run, status == SMLM_SCRIPTED_FOLLOWED ?
	    SMLM_RUN_RESULT_PASSED : SMLM_RUN_RESULT_FAILED, (uint32_t)status);
}
