/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * An output pin that a program blinks (port_test.h): the process of an image
 * written by hand (blink_images.h) sets the pin at each tick of its timer and
 * then faults, and the pin is read back throughout.  It must change at each
 * tick, one period apart, and come to the level of its end policy when its
 * holder has ended: on the board's own device, and on the same pin under each
 * policy, from the level that the policy changes and, for the one that keeps a
 * level, from both.  Before them, a reset must make the pin an output at the
 * policy's level whatever other code left in its registers.
 *
 * Seeds: SMLM_BLINK_SEED_HELD gives the board's device a policy that leaves the
 * pin as it is, and SMLM_BLINK_SEED_UNNAMED a driver of this file's, whose
 * functions the targets of the stack bound do not name.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "blink_images.h"
#include "engine.h"
#include "pin_output.h"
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
};

typedef struct {
	const char			*name;
	const smlm_blink_image_t	*image;
	const smlm_device_t		*pin;
	bool				 ends_high;
} case_t;

/* What the pin did: its level at first, and when it changed. */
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

static smlm_device_call_t *const unnamed_calls[SMLM_PIN_OPERATIONS] = {
	unnamed_call };
#endif

/* An engine with this pin as its one device, at the pin's end policy. */
static smlm_engine_t *
engine_of(const smlm_device_t *pin)
{
	smlm_config_t config = { .apps = 1, .normal_bytes = APP_BYTES,
	    .kinds = smlm_board_kinds, .kind_count = SMLM_BOARD_KINDS,
	    .devices = pin, .device_count = 1 };

#ifdef SMLM_BLINK_SEED_UNNAMED
	static smlm_device_t unnamed;

	unnamed = *pin;
	unnamed.calls = unnamed_calls;
	config.devices = &unnamed;
#endif
	smlm_port_test_pin_start(pin);
	return (smlm_port_test_engine(&config));
}

/* Looks at the pin, and keeps when it changed. */
static bool
look(const case_t *c, seen_t *seen)
{
	const bool high = smlm_port_test_pin_high();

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
	static const smlm_binding_t binding = { .field = BLINK_FIELD };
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

/* Whether a reset under the policy end drives the pin, once spoiled, to high. */
static bool
resets_spoiled(smlm_pin_end end, bool written, bool high)
{
	smlm_port_test_pin_spoil(written);
	smlm_port_test_pin_start(&smlm_port_test_pins[end]);
	return (smlm_port_test_pin_high() == high ||
	    smlm_port_test_fail("reset_of_spoiled_pin", "end policy", end));
}

static bool
test_reset_of_spoiled_pin(void)
{
	return (smlm_port_test_report("reset_of_spoiled_pin",
	    resets_spoiled(SMLM_PIN_END_ON, false, true) &&
	    resets_spoiled(SMLM_PIN_END_OFF, true, false) &&
	    resets_spoiled(SMLM_PIN_END_HOLD, true, true) &&
	    resets_spoiled(SMLM_PIN_END_HOLD, false, false)));
}

static bool
test_pin(const case_t *c)
{
	/* The image's first set is of the high level, its last of this. */
	const bool last = c->image->sets % 2 != 0;
	smlm_engine_t *engine = engine_of(c->pin);
	seen_t seen = { .high = smlm_port_test_pin_high() };
	uint32_t expected;

	if (engine == NULL)
		return (false);
	expected = c->image->sets - (seen.high ? 1 : 0) +
	    (last != c->ends_high ? 1 : 0);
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
	const smlm_device_t *pins = smlm_port_test_pins;
	const case_t cases[] = {
#ifndef SMLM_BLINK_SEED_HELD
		{ "board_led", &smlm_blink_ends_high, smlm_port_test_led,
		    false },
#else
		{ "board_led", &smlm_blink_ends_high,
		    &pins[SMLM_PIN_END_HOLD], false },
#endif
		{ "ends_on", &smlm_blink_ends_low, &pins[SMLM_PIN_END_ON],
		    true },
		{ "holds_high", &smlm_blink_ends_high,
		    &pins[SMLM_PIN_END_HOLD], true },
		{ "holds_low", &smlm_blink_ends_low, &pins[SMLM_PIN_END_HOLD],
		    false },
		/* The last, so that the pin is left low. */
		{ "ends_off", &smlm_blink_ends_high, &pins[SMLM_PIN_END_OFF],
		    false },
	};

	if (!test_reset_of_spoiled_pin())
		return (false);
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
		if (!test_pin(&cases[i]))
			return (false);
	return (true);
}
