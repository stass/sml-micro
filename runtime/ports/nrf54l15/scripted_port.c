/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15 port's side of the scripted logical-time mode (scripted.h):
 * its console's run format, where a trace record is a body line of hex
 * digits and the mode's text is an out line, both inside the open block;
 * the arenas its link places, NORMAL and DMA; and its engine and
 * quiescence.
 *
 * Every record the engine writes has a line: the longest is either a
 * record of fields alone or an event record with its event, and both are
 * checked here against the most bytes a line carries, so a build whose
 * engine could write a longer one does not compile.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "scripted.h"
#include "smlm_run.h"
#include "smlm_trace.h"
#include "smlmicro.h"

#include "nrf54l15.h"

static_assert(SMLM_TRACE_FIXED_RECORD_BYTES <= SMLM_RUN_RECORD_BYTES,
    "every record of fields alone has a line");
static_assert(SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_RECORD_SIZE +
    sizeof(smlm_event_t) <= SMLM_RUN_RECORD_BYTES,
    "an event record has a line");

bool
smlm_scripted_record(const uint8_t *record, size_t count)
{
	return (smlm_nrf54l15_write_trace(record, count));
}

void
smlm_scripted_say(const char *line)
{
	(void)smlm_nrf54l15_write_out(line);
}

smlm_arena_t
smlm_scripted_arena(smlm_memory_class memory_class)
{
	const smlm_nrf54l15_arenas_t place = smlm_nrf54l15_arenas();

	switch (memory_class) {
	case SMLM_MEMORY_NORMAL:
		return ((smlm_arena_t){ .base = place.normal,
		    .bytes = place.normal_bytes, .memory_class = memory_class });
	case SMLM_MEMORY_DMA:
		return ((smlm_arena_t){ .base = place.dma,
		    .bytes = place.dma_bytes, .memory_class = memory_class });
	default:
		return ((smlm_arena_t){ .memory_class = memory_class });
	}
}

smlm_err
smlm_scripted_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	return (smlm_nrf54l15_init_scripted(out, arenas, count, cfg, port));
}

void
smlm_scripted_quiesce(void)
{
	smlm_nrf54l15_quiesce();
}
