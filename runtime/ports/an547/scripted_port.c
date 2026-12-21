/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AN547 port's side of the scripted logical-time mode (scripted.h): its
 * UART as the console, where a trace record is a line "trace " followed by
 * the record's bytes in lower-case hex and the mode's text is a line of its
 * own; the arenas its linker script places, FAST and NORMAL; and its engine
 * and quiescence.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "an547.h"
#include "scripted.h"

/* Every record has a line: the UART's lines have no bound. */
bool
smlm_scripted_record(const uint8_t *record, size_t count)
{
	static const char hex[] = "0123456789abcdef";

	smlm_an547_write("trace ", 6);
	for (size_t i = 0; i < count; i++) {
		smlm_an547_write(&hex[record[i] >> 4], 1);
		smlm_an547_write(&hex[record[i] & 0xf], 1);
	}
	smlm_an547_write("\n", 1);
	return true;
}

/* Counted here: a freestanding port's C library need not give strlen. */
void
smlm_scripted_say(const char *line)
{
	size_t length = 0;

	while (line[length] != '\0')
		length++;
	smlm_an547_write(line, length);
	smlm_an547_write("\n", 1);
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
