/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A compiled program on the target: its image, linked into flash, is loaded
 * with smlm_load() into the arenas the linker script places, started, and
 * run by the engine in grants smaller than its work until its process ends.
 * The process must return the one word the build names.
 */

#include <stdint.h>

#include "engine.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "test_an547.h"

/* The shares of a program's load, and the fuel of one grant. */
#define	FAST_SHARE	(UINT32_C(128) << 10)
#define	NORMAL_SHARE	(UINT32_C(256) << 10)
#define	GRANT		UINT32_C(10000)

static const uint8_t image_bytes[] = {
#embed SMLM_AN547_IMAGE
};

int
smlm_an547_main(void)
{
	const smlm_config_t cfg = { .apps = 1, .fast_bytes = FAST_SHARE,
	    .normal_bytes = NORMAL_SHARE };
	const smlm_image_t image = { .bytes = image_bytes,
	    .size = sizeof(image_bytes) };
	const smlm_an547_arena_t place = smlm_an547_arenas();
	const smlm_arena_t arenas[] = {
		{ .base = place.fast, .bytes = place.fast_bytes,
		    .memory_class = SMLM_MEMORY_FAST },
		{ .base = place.normal, .bytes = place.normal_bytes,
		    .memory_class = SMLM_MEMORY_NORMAL },
	};
	const uint32_t *stack;
	smlm_engine_t *e;
	smlm_call_t end;
	smlm_err err;

	err = smlm_an547_init(&e, arenas, 2, &cfg);
	if (err == SMLM_OK)
		err = smlm_load(e, &image, NULL, NULL);
	if (err == SMLM_OK)
		err = smlm_start(e);
	if (err != SMLM_OK) {
		smlm_an547_puts("app: not loaded\n");
		return (SMLM_AN547_EXIT_FAIL);
	}
	while (!smlm_engine_ended(e, 0, &end, &stack))
		(void)smlm_run(e, GRANT, SMLM_NEVER);
	if (end.result != SMLM_ISA_RESULT_RETURNED || end.words != 1 ||
	    stack[0] != SMLM_AN547_RESULT) {
		smlm_an547_puts("app: a fault or another result\n");
		return (SMLM_AN547_EXIT_FAIL);
	}
	smlm_an547_puts("app: returned its result\n");
	return (SMLM_AN547_EXIT_PASS);
}
