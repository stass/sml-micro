/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What the port's test firmwares share. */

#include <stddef.h>
#include <stdint.h>

#include "test_support.h"

/* The line of a name and the last digits hexadecimal digits of a value. */
static void
out_hex(smlm_alif_hp_run_t *run, const char *name, uint64_t value,
    uint32_t digits)
{
	static const char digit[] = "0123456789abcdef";
	char text[64];
	size_t length = 0;

	while (name[length] != '\0' && length < sizeof text - 18) {
		text[length] = name[length];
		length++;
	}
	text[length++] = ' ';
	for (uint32_t shift = 4 * digits; shift > 0; shift -= 4)
		text[length++] = digit[(value >> (shift - 4)) & 0xf];
	text[length] = '\0';
	smlm_alif_hp_run_out(run, text);
}

void
smlm_alif_hp_test_word(smlm_alif_hp_run_t *run, const char *name,
    uint32_t word)
{
	out_hex(run, name, word, 8);
}

void
smlm_alif_hp_test_time(smlm_alif_hp_run_t *run, const char *name,
    uint64_t time)
{
	out_hex(run, name, time, 16);
}

void
smlm_alif_hp_test_fail(smlm_alif_hp_run_t *run, const char *what,
    uint32_t value)
{
	smlm_alif_hp_test_word(run, what, value);
	smlm_alif_hp_run_end(run, SMLM_RUN_RESULT_FAILED, 0);
}

smlm_err
smlm_alif_hp_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	/* DTCM the link gives to nothing else; room for two loaded programs. */
	alignas(SMLM_ARENA_ALIGN) static uint8_t normal[128 * 1024];
	const smlm_arena_t arenas[] = {
		{ normal, sizeof normal, SMLM_MEMORY_NORMAL },
	};

	return (smlm_alif_hp_init(out, arenas, 1, config));
}

smlm_engine_t *
smlm_alif_hp_test_engine(smlm_alif_hp_run_t *run)
{
	static smlm_engine_t *engine;
	smlm_err err;

	if (engine != NULL)
		return (engine);
	err = smlm_alif_hp_test_init(&engine,
	    &(const smlm_config_t){ .apps = 1 });
	if (err != SMLM_OK)
		smlm_alif_hp_test_fail(run, "engine refused", (uint32_t)err);
	return (engine);
}

bool
smlm_alif_hp_test_stopped(smlm_engine_t *engine)
{
	return (smlm_run(engine, 0, SMLM_NEVER).reason == SMLM_RUN_STOP);
}

void
smlm_alif_hp_test_near_wrap(uint32_t ahead)
{
	/* The wrap after the next, so that the clock never goes back. */
	uint64_t wrap = ((smlm_alif_hp_now() >> 32) + 2) << 32;

	smlm_alif_hp_clock_start(wrap - ahead);
}

void
smlm_alif_hp_test_wait(uint64_t ticks)
{
	uint32_t last = smlm_alif_hp_counter();
	uint64_t waited = 0;

	while (waited < ticks) {
		uint32_t count = smlm_alif_hp_counter();

		waited += (uint32_t)(count - last);
		last = count;
	}
}
