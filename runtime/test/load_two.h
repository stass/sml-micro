/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* An app that asks a board's table for two entries at once, for its tests. */

#ifndef SMLM_LOAD_TWO_H
#define	SMLM_LOAD_TWO_H

#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "container_samples.h"
#include "defs.h"
#include "input.h"
#include "pins.h"
#include "refusal_text.h"
#include "unit.h"

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm_at(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/*
 * Loads an app that asks for two entries, on an engine of its own, and says what it
 * answers; line has the refusal, if there is one.
 */
static smlm_err
smlm_load_two(smlm_unit_t *unit, uint32_t kind, const char *first, uint32_t other,
    const char *second, char line[], size_t size)
{
	/* One function at 0, of the last slot 15. */
	static const uint8_t table[] = { 0, 0, 0, 15 };
	static const smlm_port_t times = { .now = now, .alarm = alarm_at,
	    .tick_hz = 1000000 };
	static const smlm_policy_t any = { .entry_count = SMLM_EVERY_ENTRY };
	const smlm_config_t with = { .apps = 1, .normal_bytes = 1u << 15,
	    .kinds = smlm_kinds_table, .kind_count = SMLM_KINDS_COUNT,
	    .board = &smlm_board };
	const smlm_class_t class = { .stack_bytes = 64, .heap_space_bytes = 64,
	    SMLM_STARTS(1), .needs = 2 };
	const smlm_refusal_words_t words = { .kinds = smlm_kinds_table,
	    .board = &smlm_board, .app = "lamp" };
	/* release, the last end of every kind of these in the order of names. */
	smlm_sample_need_t needs[] = {
		{ .field = "red",
		    .asked = first,
		    .end = (uint8_t)smlm_kinds_table[kind].end_count },
		{ .field = "blue", .asked = second,
		    .end = (uint8_t)smlm_kinds_table[other].end_count } };
	/* The parameter of an input, the one kind of these that has any. */
	static const int64_t pull = SMLM_KINDS_WORD_Pin_input_pull_up;
	uint8_t image[SMLM_SAMPLE_MAX];
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_asm_t code = { .size = 0 };
	smlm_health_report_t report;
	smlm_engine_t *engine;
	size_t bytes;
	smlm_err err;

	line[0] = 0;
	for (uint32_t i = 0; i < sizeof(needs) / sizeof(needs[0]); i++) {
		needs[i].values = &pull;
		needs[i].value_count = smlm_kinds_table[i == 0 ? kind :
		    other].parameter_count;
	}
	memcpy(needs[0].kind, smlm_kinds_table[kind].identification,
	    sizeof(needs[0].kind));
	memcpy(needs[1].kind, smlm_kinds_table[other].identification,
	    sizeof(needs[1].kind));
	smlm_op_ret(&code, 0, 0);
	bytes = smlm_sample_devices_app(code.bytes, smlm_asm_finish(&code), table,
	    sizeof(table), &class, 1, needs, image);
	if (bytes == 0 || smlm_size_arenas(&arena, 1, &with) != SMLM_OK) {
		smlm_unit_fail(unit, __FILE__, __LINE__, "an engine's size");
		return (SMLM_ERR_APPS);
	}
	arena.base = smlm_unit_alloc(arena.bytes);
	err = smlm_init(&engine, &arena, 1, &with, &times);
	if (err == SMLM_OK)
		err = smlm_load(engine, &(smlm_image_t){ .bytes = image,
		    .size = bytes }, &any, NULL);
	if (err != SMLM_OK) {
		smlm_health(engine, &report);
		smlm_refusal_put(&report.refusal, &words, line, size);
	}
	free(arena.base);
	return (err);
}

#endif /* !SMLM_LOAD_TWO_H */
