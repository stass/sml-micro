/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * This host's side of the tests of a board's table (port_test.h), whichever
 * board's it is: the pins are the host's, in memory, and the clock is one that
 * every reading moves on.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "defs.h"
#include "pin.h"
#include "pins.h"
#include "port_test.h"

enum {
	TICK_HZ = 1000000,
	/* How far a reading moves the clock. */
	STEP = 100,
};

const uint32_t smlm_port_test_ms = TICK_HZ / 1000;
const bool smlm_port_test_board_clock = true;

static uint64_t clock_ticks;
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

const char smlm_port_test_pin_name[] = SMLM_TEST_PIN;

/* No other part here can have a pin. */
void
smlm_port_test_pin_spoil(uint32_t pin, bool high)
{
	smlm_pin_drive(pin, high);
}

bool
smlm_port_test_pin_high(uint32_t pin)
{
	return (smlm_posix_pin_high(pin));
}

bool
smlm_port_test_pin_driven(uint32_t pin)
{
	return (smlm_posix_pin_driven(pin));
}

/* A pin is read here while it is driven. */
bool
smlm_port_test_pin_unreadable(uint32_t pin)
{
	(void)pin;
	return (false);
}

void
smlm_port_test_pass(void)
{
}

int
main(void)
{
	return (smlm_port_test_run() ? EXIT_SUCCESS : EXIT_FAILURE);
}
