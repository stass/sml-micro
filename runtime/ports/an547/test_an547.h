/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the AN547 port's test firmware shares: an engine with nothing loaded
 * in the arenas the linker script places, initialized through the port, and
 * the report of a failed check.
 */

#ifndef SMLM_TEST_AN547_H
#define SMLM_TEST_AN547_H

#include <stdbool.h>
#include <stdint.h>

#include "an547.h"
#include "smlmicro.h"

/* Reports test name's failed check what, with value, and returns false. */
static inline bool
test_fail(const char *name, const char *what, uint32_t value)
{
	smlm_an547_puts(name);
	smlm_an547_puts(": ");
	smlm_an547_puts(what);
	smlm_an547_puts(" ");
	smlm_an547_put_hex(value);
	smlm_an547_puts("\n");
	return false;
}

/* Reports test name as passed, or not, and returns ok. */
static inline bool
test_report(const char *name, bool ok)
{
	if (ok) {
		smlm_an547_puts(name);
		smlm_an547_puts(": ok\n");
	}
	return ok;
}

/* An engine of configuration config in the port's arenas. */
static inline smlm_err
test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	size_t fast = smlm_required(config, SMLM_MEMORY_FAST);
	size_t normal = smlm_required(config, SMLM_MEMORY_NORMAL);
	smlm_an547_arena_t place = smlm_an547_arenas();
	const smlm_arena_t arenas[] = {
		{ place.fast, fast, SMLM_MEMORY_FAST },
		{ place.normal, normal, SMLM_MEMORY_NORMAL },
	};

	if (fast > place.fast_bytes || normal > place.normal_bytes)
		return SMLM_ERR_ARENA_SIZE;
	return smlm_an547_init(out, arenas, 2, config);
}

/* The same engine; null, with a line, on failure. */
static inline smlm_engine_t *
test_engine(const smlm_config_t *config)
{
	smlm_engine_t *engine = NULL;
	smlm_err err = test_init(&engine, config);

	if (err != SMLM_OK) {
		test_fail("engine", "smlm_an547_init", (uint32_t)err);
		return NULL;
	}
	return engine;
}

#endif /* SMLM_TEST_AN547_H */
