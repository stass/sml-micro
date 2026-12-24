/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * This host's side of the ports' blink test (port_test.h): the pin is a word in
 * memory, and the clock is one that every reading moves on.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "defs.h"
#include "pin_output.h"
#include "port_test.h"

enum {
	TICK_HZ = 1000000,
	/* How far a reading moves the clock. */
	STEP = 100,
};

const uint32_t smlm_port_test_ms = TICK_HZ / 1000;
const bool smlm_port_test_board_clock = true;

static uint64_t clock_ticks;
static uint32_t pin_level;
static void *arena_base;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (clock_ticks += STEP);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

uint64_t
smlm_port_test_now(void)
{
	return (now(NULL));
}

void
smlm_port_test_say(const char *line)
{
	(void)puts(line);
}

smlm_err
smlm_port_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	static const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = TICK_HZ };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_err err = smlm_size_arenas(&arena, 1, config);

	if (err != SMLM_OK)
		return (err);
	arena.base = arena_base = calloc(1, arena.bytes);
	if (arena.base == NULL)
		abort();
	return (smlm_init(out, &arena, 1, config, &port));
}

void
smlm_port_test_quiesce(void)
{
	free(arena_base);
	arena_base = NULL;
}

/* ---------------------------------------------------------------- the pin */

static uint64_t
set(void *state SMLM_UNUSED, uint32_t high, uint32_t second SMLM_UNUSED,
    uint32_t third SMLM_UNUSED)
{
	pin_level = high != 0;
	return (0);
}

static void
reset(void *state)
{
	const smlm_pin_end *end = state;

	if (*end != SMLM_PIN_END_HOLD)
		pin_level = *end == SMLM_PIN_END_ON;
}

static smlm_device_call_t *const calls[SMLM_PIN_OPERATIONS] = { set };
static smlm_pin_end ends[] = { SMLM_PIN_END_OFF, SMLM_PIN_END_ON,
	SMLM_PIN_END_HOLD };

#define	PIN(policy)							\
	{ .kind = &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT],	\
	    .calls = calls, .reset = reset, .state = &ends[(policy)] }

const smlm_device_t smlm_port_test_pins[] = {
	[SMLM_PIN_END_OFF] = PIN(SMLM_PIN_END_OFF),
	[SMLM_PIN_END_ON] = PIN(SMLM_PIN_END_ON),
	[SMLM_PIN_END_HOLD] = PIN(SMLM_PIN_END_HOLD),
};

const smlm_device_t *const smlm_port_test_led =
    &smlm_port_test_pins[SMLM_PIN_END_OFF];

void
smlm_port_test_pin_start(const smlm_device_t *pin)
{
	reset(pin->state);
}

/* The pin here is its level alone. */
void
smlm_port_test_pin_spoil(bool high)
{
	pin_level = high;
}

bool
smlm_port_test_pin_high(void)
{
	return (pin_level != 0);
}

int
main(void)
{
	return (smlm_port_test_run() ? EXIT_SUCCESS : EXIT_FAILURE);
}
