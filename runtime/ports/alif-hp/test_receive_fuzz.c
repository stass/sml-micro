/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The receive's fuzz target (fuzz_receive.h) on the host, over inputs drawn
 * from fixed seeds: each sends a start line or a reset line as polls a
 * random distance apart, some with a byte changed, a fault raised, a long
 * pause, idle polls or stray bytes between, from a counter start anywhere,
 * so the target sees accepted lines, each refusal and runs across the wrap.
 * The target aborts on a broken promise, which fails the test.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "fuzz_receive.h"
#include "fuzz_run_line.h"

enum { LINE_BYTES = SMLM_RUN_RUNNER_LINE_BYTES, RUNS = 20000 };

/* Room for the counter's start and, per byte of the line, two polls. */
#define	INPUT_BYTES	(4 + 2 * 3 * LINE_BYTES)

static uint64_t
next(uint64_t *state)
{
	*state ^= *state << 13;
	*state ^= *state >> 7;
	*state ^= *state << 17;
	return (*state);
}

/* Draws an input from state into input; returns its length. */
static size_t
draw(uint64_t *state, uint8_t input[static INPUT_BYTES])
{
	uint8_t line[LINE_BYTES];
	smlm_run_line_kind_t kind = (next(state) & 1) != 0 ?
	    SMLM_RUN_LINE_KIND_START : SMLM_RUN_LINE_KIND_RESET;
	uint64_t value = next(state);
	size_t at = 4;
	unsigned rare = 1 + (unsigned)(next(state) % 64);

	if (!smlm_fuzz_run_line_encode(kind, value, line))
		return (0);
	for (int i = 0; i < 4; i++)
		input[i] = (uint8_t)next(state);
	for (size_t i = 0; i < LINE_BYTES && at + 6 <= INPUT_BYTES; i++) {
		uint64_t r = next(state);
		uint8_t what = SMLM_ALIF_HP_FUZZ_READY;
		uint8_t byte = line[i];

		if (r % rare == 1)
			byte ^= (uint8_t)(r >> 8);
		if (r % (8 * rare) == 2)
			what |= SMLM_ALIF_HP_FUZZ_FAULT;
		if (r % (8 * rare) == 3)
			what |= SMLM_ALIF_HP_FUZZ_LONG;
		if (r % rare == 4) {
			/* An idle poll, or a stray byte, first. */
			input[at++] = (r & 0x100) != 0 ?
			    SMLM_ALIF_HP_FUZZ_READY : 0;
			input[at++] = (uint8_t)(r >> 16);
			input[at++] = (uint8_t)(r >> 24);
		}
		input[at++] = what;
		/* 0 to 63 ticks: a line takes about the bound of 1000. */
		input[at++] = (uint8_t)((r >> 32) & 0x3fu);
		input[at++] = byte;
	}
	return (at);
}

int
main(void)
{
	uint64_t state = 0x9e3779b97f4a7c15u;
	uint8_t input[INPUT_BYTES];

	for (int run = 0; run < RUNS; run++) {
		size_t length = draw(&state, input);

		if (length == 0) {
			printf("test_receive_fuzz: no line was encoded\n");
			return (1);
		}
		smlm_alif_hp_fuzz_receive(input, length);
		/* The same bytes as raw polls too. */
		smlm_alif_hp_fuzz_receive(input + 4, length - 4);
	}
	return (0);
}
