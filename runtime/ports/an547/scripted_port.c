/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AN547 port's side of the scripted logical-time mode (scripted.h): its
 * UART as the console, the arenas its linker script places, FAST and
 * NORMAL, and its engine and quiescence.
 */

#include <stddef.h>

#include "an547.h"
#include "scripted.h"

void
smlm_scripted_write(const char *text, size_t length)
{
	smlm_an547_write(text, length);
}

smlm_arena_t
smlm_scripted_arena(smlm_memory_class memory_class)
{
	const smlm_an547_arena_t place = smlm_an547_arenas();

	switch (memory_class) {
	case SMLM_MEMORY_FAST:
		return ((smlm_arena_t){ .base = place.fast,
		    .bytes = place.fast_bytes, .memory_class = memory_class });
	case SMLM_MEMORY_NORMAL:
		return ((smlm_arena_t){ .base = place.normal,
		    .bytes = place.normal_bytes, .memory_class = memory_class });
	default:
		return ((smlm_arena_t){ .memory_class = memory_class });
	}
}

smlm_err
smlm_scripted_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	return (smlm_an547_init_scripted(out, arenas, count, cfg, port));
}

void
smlm_scripted_quiesce(void)
{
	smlm_an547_quiesce();
}
