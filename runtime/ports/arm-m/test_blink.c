/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * An output pin that a program blinks (port_test.h): the process of an image
 * written by hand (blink_images.h) sets the pin at each tick of its timer and
 * then faults, and the pin is read back throughout.  The engine has the board's
 * own table, and the pin is bound by its printed name's entry.  Not driven
 * before the first set, it must change at each tick, one period apart, and come
 * to its end policy when its holder has ended, under each policy, from the level
 * that the policy changes and, for the one that keeps a level, from both.
 * Before them, a pin that other code left in any state must be configured to be
 * driven by nothing, and then follow the driver.
 *
 * Seeds: SMLM_BLINK_SEED_HELD binds the pin under a policy that leaves it as it
 * is, and SMLM_BLINK_SEED_UNNAMED gives it a driver of this file's, whose
 * functions the targets of the stack bound do not name.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "blink_images.h"
#include "engine.h"
#include "pins.h"
#include "port_test.h"
#include "smlm_isa.h"

enum {
	GRANT = 1000,
	/* Room for the app, its load's working memory included. */
	APP_BYTES = 1 << 14,
	/* How far a period may part from its length: a part in so many. */
	PERIOD_PARTS = 50,
	/* More changes than any image makes. */
	CHANGES = 8,
	/* How often the board's table is checked for its time. */
	CHECKS = 64,
};

typedef struct {
	const char			*name;
	const smlm_blink_image_t	*image;
	uint32_t			 end;
	bool				 ends_driven;
	bool				 ends_high;
} case_t;

/* What the pin did: its level, low while it is not driven, and its changes. */
typedef struct {
	bool		high;
	uint32_t	changes;
	uint64_t	at[CHANGES];
} seen_t;

#ifdef SMLM_BLINK_SEED_UNNAMED
static uint64_t
unnamed_call(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	(void)state;
	(void)second;
	(void)third;
	return (first);
}

static smlm_device_call_t *const unnamed_calls[SMLM_KINDS_OPERATIONS_Pin_output] = {
	unnamed_call };
#endif

/* The entry of the pin that blinks, by its place, and the pin. */
static uint32_t blinking;

static uint32_t
pin(void)
{
	return (smlm_board.units[smlm_board.devices[blinking].unit].pins[0]);
}

static bool
same(const char *a, const char *b)
{
	while (*a == *b && *a != '\0')
		a++, b++;
	return (*a == *b);
}

static bool
find_pin(void)
{
	while (blinking < smlm_board.device_count &&
	    !same(smlm_board.devices[blinking].name, smlm_port_test_pin_name))
		blinking++;
	return (blinking < smlm_board.device_count ||
	    smlm_port_test_fail("board", "no entry", 0));
}

/* An engine with the board's table. */
static smlm_engine_t *
engine_of(void)
{
	smlm_config_t config = { .apps = 1, .normal_bytes = APP_BYTES,
	    .kinds = smlm_kinds_table, .kind_count = SMLM_KINDS_COUNT,
	    .board = &smlm_board };

#ifdef SMLM_BLINK_SEED_UNNAMED
	static smlm_device_t unnamed;
	static smlm_board_t board;

	unnamed = smlm_board.devices[blinking];
	unnamed.calls = unnamed_calls;
	board = smlm_board;
	board.devices = &unnamed;
	board.device_count = 1;
	config.board = &board;
#endif
	return (smlm_port_test_engine(&config));
}

/* Looks at the pin, and keeps when it changed. */
static bool
look(const case_t *c, seen_t *seen)
{
	const bool high = smlm_port_test_pin_driven(pin()) &&
	    smlm_port_test_pin_high(pin());

	if (high == seen->high)
		return (true);
	if (seen->changes == CHANGES)
		return (smlm_port_test_fail(c->name, "changes", CHANGES));
	seen->high = high;
	seen->at[seen->changes++] = smlm_port_test_now();
	return (true);
}

static bool
blink(const case_t *c, smlm_engine_t *engine, seen_t *seen)
{
	const smlm_binding_t binding = { .field = BLINK_FIELD,
	    .end = c->end, .device = blinking };
	const smlm_policy_t policy = { .bindings = &binding,
	    .binding_count = 1 };
	const smlm_image_t image = { .bytes = c->image->image,
	    .size = c->image->bytes };
	smlm_err err = smlm_load(engine, &image, &policy, NULL);
	smlm_result_t run;

	if (err != SMLM_OK)
		return (smlm_port_test_fail(c->name, "load", err));
	err = smlm_start(engine);
	if (err != SMLM_OK)
		return (smlm_port_test_fail(c->name, "start", err));
	if (smlm_port_test_pin_driven(pin()))
		return (smlm_port_test_fail(c->name, "driven at the start", 0));
	do {
		run = smlm_run(engine, GRANT, SMLM_NEVER);
		if (!look(c, seen))
			return (false);
	} while (run.reason == SMLM_RUN_GRANT ||
	    (run.reason == SMLM_RUN_IDLE && run.wake != SMLM_NEVER));
	return (run.reason == SMLM_RUN_IDLE ||
	    smlm_port_test_fail(c->name, "run stopped", run.reason));
}

/* Whether the process ended by the fault that its image makes. */
static bool
faulted(const case_t *c, const smlm_engine_t *engine)
{
	const uint32_t *stack;
	smlm_call_t end;

	if (!smlm_engine_ended(engine, 0, 0, &end, &stack))
		return (smlm_port_test_fail(c->name, "not ended", 0));
	return ((end.result == SMLM_ISA_RESULT_FAULTED &&
	    end.fault == SMLM_ISA_FAULT_BOUNDS) ||
	    smlm_port_test_fail(c->name, "ended by", (uint32_t)end.result));
}

/* Whether the changes came one period apart, where the clock is the board's. */
static bool
in_time(const case_t *c, const seen_t *seen)
{
	const uint32_t period = BLINK_PERIOD_US / 1000 * smlm_port_test_ms;
	uint32_t took;

	for (uint32_t i = 1; smlm_port_test_board_clock && i < seen->changes;
	    i++) {
		took = (uint32_t)(seen->at[i] - seen->at[i - 1]);
		if (took < period - period / PERIOD_PARTS ||
		    took > period + period / PERIOD_PARTS)
			return (smlm_port_test_fail(c->name, "period", took));
	}
	return (true);
}

/*
 * The pin, once spoiled, is configured and is then driven by nothing; and it is
 * driven to the level of its end policy when it is reset.
 */
static bool
configures_spoiled(bool written)
{
	const smlm_device_t *device = &smlm_board.devices[blinking];

	smlm_port_test_pin_spoil(pin(), written);
	smlm_pin_configure(device->state, NULL, written ?
	    SMLM_KINDS_END_Pin_output_low : SMLM_KINDS_END_Pin_output_high);
	if (smlm_port_test_pin_driven(pin()))
		return (false);
	smlm_pin_reset(device->state);
	return (smlm_port_test_pin_driven(pin()) &&
	    smlm_port_test_pin_high(pin()) != written);
}

static bool
test_spoiled_pin(void)
{
	return (smlm_port_test_report("spoiled_pin",
	    configures_spoiled(false) && configures_spoiled(true)));
}

/* The time that the checks of the board's table take, in ticks for them all. */
static void
time_checks(void)
{
	const smlm_config_t with = { .apps = 1, .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .board = &smlm_board };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	const uint64_t from = smlm_port_test_now();

	for (uint32_t i = 0; i < CHECKS; i++)
		(void)smlm_size_arenas(&arena, 1, &with);
	smlm_port_test_value("board", "entries", smlm_board.device_count);
	smlm_port_test_value("board", "ticks of 64 checks",
	    (uint32_t)(smlm_port_test_now() - from));
	smlm_port_test_value("board", "ticks of a millisecond",
	    smlm_port_test_ms);
}

static bool
test_pin(const case_t *c)
{
	/* The image's first set is of the high level, its last of this. */
	const bool last = c->image->sets % 2 != 0;
	const uint32_t expected = c->image->sets +
	    (last != c->ends_high ? 1 : 0);
	smlm_engine_t *engine = engine_of();
	seen_t seen = { .high = false };

	if (engine == NULL)
		return (false);
	if (!blink(c, engine, &seen) || !faulted(c, engine))
		return (false);
	smlm_port_test_value(c->name, "changes of the pin", seen.changes);
	smlm_port_test_value(c->name, "pin after the fault", seen.high);
	if (seen.changes != expected)
		return (smlm_port_test_fail(c->name, "changes, not",
		    expected));
	if (seen.high != c->ends_high)
		return (smlm_port_test_fail(c->name, "the end policy's level",
		    c->ends_high));
	if (smlm_port_test_pin_driven(pin()) != c->ends_driven)
		return (smlm_port_test_fail(c->name, "driven, not",
		    c->ends_driven));
	smlm_port_test_quiesce();
	return (smlm_port_test_report(c->name, in_time(c, &seen)));
}

/* No device interrupts here. */
void
smlm_port_test_device_irq(void)
{
}

bool
smlm_port_test_run(void)
{
	static const case_t cases[] = {
		{ "board_led", &smlm_blink_ends_high,
#ifndef SMLM_BLINK_SEED_HELD
		    SMLM_KINDS_END_Pin_output_release,
#else
		    SMLM_KINDS_END_Pin_output_hold,
#endif
		    false, false },
		{ "ends_high", &smlm_blink_ends_low,
		    SMLM_KINDS_END_Pin_output_high, true, true },
		{ "holds_high", &smlm_blink_ends_high,
		    SMLM_KINDS_END_Pin_output_hold, true, true },
		{ "holds_low", &smlm_blink_ends_low,
		    SMLM_KINDS_END_Pin_output_hold, true, false },
		{ "ends_low", &smlm_blink_ends_high,
		    SMLM_KINDS_END_Pin_output_low, true, false },
	};

	if (!find_pin() || !test_spoiled_pin())
		return (false);
	time_checks();
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
		if (!test_pin(&cases[i]))
			return (false);
	/* Left as a reset of the board leaves it. */
	smlm_pin_release(pin());
	return (true);
}
