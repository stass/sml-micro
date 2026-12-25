/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The input pins of a board with nothing wired to it: a pad is held by its own
 * pulls, or by the test (test_input.h) in a button's place.  Every input of the
 * board's table that the board leaves to its pad keeps the driver's word; and a
 * program follows one of them with another pin.  The core itself makes each
 * change, so nothing here shows that a pin alone ends a sleep.
 */

#include <stddef.h>
#include <stdint.h>

#include "input.h"
#include "port_test.h"
#include "smlm_kinds.h"
#include "start.h"
#include "test_input.h"

#define	CASE	"board_input"

/*
 * The most cycles that the driver's part of a read may take, a little above the
 * slowest port's: a driver that grows past it is to be looked at.
 */
enum { READ_CYCLES = 320, READS = 1000 };

/* The longest that a program may take behind the pin, and the changes of a run. */
enum { FOLLOWS_MS = 10, CHANGES = 200 };

/* The reads of an input that a pull has to bring to its level, a few us. */
enum { SETTLES = 1000 };

/* The changes of a pin between two reads. */
enum { UNREAD = 1000 };

/* What the engine takes of the arena of every port. */
enum { ARENA_BYTES = 96 * 1024 };

static const unsigned char program[] = {
#embed "button.img"
};

static bool
fail(const char *what, uint32_t value)
{
	return (smlm_port_test_fail(CASE, what, value));
}

static void
configure(uint32_t pin, uint32_t pull)
{
	const int64_t parameters[] = { pull };

	smlm_input_configure(&smlm_input_ready[pin], parameters, NULL,
	    SMLM_KINDS_END_Pin_input_release);
}

/* Out of line, so that one function makes the call through the table. */
[[gnu::noinline]] static bool
read_pin(uint32_t pin)
{
	return (smlm_input_calls[SMLM_KINDS_OPERATION_Pin_input_read](
	    &smlm_input_ready[pin], 0, 0, 0) != 0);
}

static bool
is_input(uint32_t entry)
{
	return (smlm_board.devices[entry].kind ==
	    &smlm_kinds_table[SMLM_KINDS_KIND_Pin_input]);
}

static uint32_t
pin_of(uint32_t entry)
{
	return (smlm_board.units[smlm_board.devices[entry].unit].pins[0]);
}

static bool
admits(uint32_t entry, int64_t pull)
{
	const smlm_range_t *range = &smlm_board.devices[entry]
	    .admits[SMLM_KINDS_PARAMETER_Pin_input_pull];

	return (range->least <= pull && pull <= range->greatest);
}

/* Whether the pull alone brings the pin to the level from the other one. */
static bool
pulls_to(uint32_t pin, uint32_t pull, bool high)
{
	configure(pin, SMLM_KINDS_WORD_Pin_input_pull_none);
	smlm_test_input_put(pin, !high);
	configure(pin, pull);
	for (uint32_t i = 0; i < SETTLES; i++)
		if (smlm_input_level(pin) == high)
			return (true);
	return (false);
}

/* Each pull that an entry admits holds its pad with nothing wired to it. */
static bool
pulls(void)
{
	uint32_t count = 0, held = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_input(i))
			continue;
		smlm_port_test_pass();
		count++;
		if (admits(i, SMLM_KINDS_WORD_Pin_input_pull_up) &&
		    !pulls_to(pin_of(i), SMLM_KINDS_WORD_Pin_input_pull_up,
		    true))
			return (fail("an entry, low under the pull up", i));
		if (admits(i, SMLM_KINDS_WORD_Pin_input_pull_down) &&
		    !pulls_to(pin_of(i), SMLM_KINDS_WORD_Pin_input_pull_down,
		    false))
			return (fail("an entry, high under the pull down", i));
		if (smlm_test_input_held(pin_of(i)))
			held++;
	}
	smlm_port_test_value(CASE, "entries", count);
	smlm_port_test_value(CASE, "held by the board, pulls alone", held);
	return (true);
}

/*
 * One read is followed by one report however often the pin changes, the last level
 * is always told, and nothing is asked for before a read or after the end.  A pin
 * whose entry names no flag is read as well and asked for nothing.
 */
static bool
reports(uint32_t entry)
{
	const uint32_t pin = pin_of(entry);
	const bool told = smlm_board.devices[entry].ready != NULL;

	configure(pin, SMLM_KINDS_WORD_Pin_input_pull_none);
	smlm_test_input_put(pin, false);
	smlm_test_input_put(pin, true);
	if (smlm_test_input_asked(pin))
		return (fail("asked before the first read", entry));
	for (uint32_t i = 0; i < 4; i++)
		if (!read_pin(pin) || smlm_test_input_asked(pin) != told)
			return (fail("high and still, told of a change", entry));
	smlm_test_input_put(pin, false);
	if (smlm_test_input_asked(pin))
		return (fail("a change is not told", entry));
	if (read_pin(pin) || smlm_test_input_asked(pin) != told)
		return (fail("low and still, told of a change", entry));
	smlm_test_input_put(pin, true);
	if (smlm_test_input_asked(pin) || !read_pin(pin))
		return (fail("the last level is not told", entry));
	smlm_input_reset(&smlm_input_ready[pin]);
	if (smlm_test_input_asked(pin))
		return (fail("asked after the end", entry));
	return (true);
}

/* With one pin high, that one alone reads high. */
static bool
alone(uint32_t pin)
{
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_input(i) && !smlm_test_input_held(pin_of(i)) &&
		    smlm_input_level(pin_of(i)) != (pin_of(i) == pin))
			return (fail("an entry, with another pin high", i));
	return (true);
}

static bool
every_entry(void)
{
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_input(i) && !smlm_test_input_held(pin_of(i)) &&
		    !reports(i))
			return (false);
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_input(i))
			smlm_test_input_put(pin_of(i), false);
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_input(i) || smlm_test_input_held(pin_of(i)))
			continue;
		smlm_port_test_pass();
		smlm_test_input_put(pin_of(i), true);
		if (!alone(pin_of(i)))
			return (false);
		smlm_test_input_put(pin_of(i), false);
	}
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_input(i))
			smlm_pin_release(pin_of(i));
	return (true);
}

static bool
unread(void)
{
	const uint32_t pin = smlm_test_input_button;

	configure(pin, SMLM_KINDS_WORD_Pin_input_pull_none);
	smlm_test_input_put(pin, true);
	(void)read_pin(pin);
	for (uint32_t i = 0; i < UNREAD; i++) {
		smlm_test_input_put(pin, i % 2 != 0);
		if (smlm_test_input_asked(pin))
			return (fail("asked again before a read", i));
	}
	smlm_input_reset(&smlm_input_ready[pin]);
	return (true);
}

/*
 * Two pins of one port, asked for opposite levels: a change of one leaves the other
 * asked, and two changes that one entry of the handler may find are both told.
 */
static bool
together(void)
{
	const uint32_t one = smlm_test_input_button, other = smlm_test_input_led;

	configure(one, SMLM_KINDS_WORD_Pin_input_pull_none);
	configure(other, SMLM_KINDS_WORD_Pin_input_pull_none);
	smlm_test_input_put(one, true);
	smlm_test_input_put(other, false);
	if (!read_pin(one) || read_pin(other))
		return (fail("one high and one low, read otherwise", 0));
	if (!smlm_test_input_asked(one) || !smlm_test_input_asked(other))
		return (fail("both still, told of a change", 0));
	smlm_test_input_put(one, false);
	if (smlm_test_input_asked(one) || !smlm_test_input_asked(other))
		return (fail("one changed, told of another", 0));
	(void)read_pin(one);
	if (!smlm_test_input_asked(one) || !smlm_test_input_asked(other))
		return (fail("one read, told of another", 0));
	__asm__ volatile ("cpsid i" : : : "memory");
	smlm_test_input_put(one, true);
	smlm_test_input_put(other, true);
	__asm__ volatile ("cpsie i\n\tisb" : : : "memory");
	if (smlm_test_input_asked(one) || smlm_test_input_asked(other))
		return (fail("both changed, one untold", 0));
	smlm_input_reset(&smlm_input_ready[one]);
	smlm_input_reset(&smlm_input_ready[other]);
	return (true);
}

static bool
costs(void)
{
	const uint32_t pin = smlm_test_input_button;
	uint32_t most = 0;

	configure(pin, SMLM_KINDS_WORD_Pin_input_pull_none);
	smlm_test_input_put(pin, true);
	smlm_test_input_cycles_start();
	for (uint32_t i = 0; i < READS; i++) {
		uint32_t taken;

		__asm__ volatile ("cpsid i" : : : "memory");
		taken = smlm_test_input_cycles();
		(void)read_pin(pin);
		taken = smlm_test_input_cycles() - taken;
		__asm__ volatile ("cpsie i" : : : "memory");
		if (taken > most)
			most = taken;
	}
	smlm_port_test_value(CASE, "a read, cycles", most);
	smlm_input_reset(&smlm_input_ready[pin]);
	return (most <= READ_CYCLES || fail("a read takes, cycles", most));
}

/* ---- under an engine ---- */

static uint32_t
us_since(uint64_t from)
{
	return ((uint32_t)((smlm_port_test_now() - from) * 1000 /
	    smlm_port_test_ms));
}

static void
turn(smlm_engine_t *engine)
{
	smlm_port_test_pass();
	smlm_port_test_doorbell_clear();
	(void)smlm_run(engine, 1000, SMLM_NEVER);
}

/* Whether the program's LED comes to be on, or off, in time. */
static bool
follows(smlm_engine_t *engine, bool on)
{
	const uint64_t from = smlm_port_test_now();

	while (!smlm_port_test_pin_driven(smlm_test_input_led) ||
	    smlm_port_test_pin_high(smlm_test_input_led) != on) {
		turn(engine);
		if (us_since(from) > FOLLOWS_MS * 1000)
			return (false);
	}
	return (true);
}

/* The next change of the button, which the device's interrupt makes. */
static volatile bool press_high;

void
smlm_port_test_device_irq(void)
{
	if (smlm_port_test_device_fired())
		smlm_test_input_put(smlm_test_input_button, press_high);
}

/*
 * A change that the device's handler makes while the loop sleeps is followed when
 * that handler returns, and one that comes just before leaves the doorbell rung,
 * so that the loop does not sleep.
 */
static bool
wakes(smlm_engine_t *engine, bool high, bool asleep, uint32_t *most)
{
	uint64_t pressed;

	/* Whatever the program still has to do. */
	for (uint32_t i = 0; i < 20; i++)
		turn(engine);
	press_high = high;
	smlm_port_test_doorbell_clear();
	pressed = smlm_port_test_now();
	if (asleep) {
		pressed += smlm_port_test_ms / 2;
		smlm_port_test_device_at(pressed);
	} else
		smlm_test_input_put(smlm_test_input_button, high);
	smlm_port_test_idle_until(pressed + smlm_port_test_ms * 500);
	/* The device's own interrupt may end the sleep first. */
	if (us_since(pressed) > FOLLOWS_MS * 1000)
		return (fail("woken late, us", us_since(pressed)));
	if (!follows(engine, !high))
		return (fail("asleep, not followed", high));
	if (us_since(pressed) > *most)
		*most = us_since(pressed);
	return (true);
}

static bool
under_an_engine(void)
{
	const smlm_image_t image = { .bytes = program, .size = sizeof(program) };
	smlm_engine_t *engine = NULL;
	smlm_config_t config;
	uint32_t most = 0;

	if (smlm_ready_config(ARENA_BYTES, smlm_kinds_table,
	    SMLM_KINDS_COUNT, &smlm_board, &config))
		engine = smlm_port_test_engine(&config);
	if (engine == NULL || smlm_ready_load(engine, &image) != SMLM_OK)
		return (fail("no engine", 0));
	/* Whatever the pin has, the first message says so. */
	smlm_test_input_put(smlm_test_input_button, true);
	if (!follows(engine, false))
		return (fail("the first level is not followed", 0));
	for (uint32_t i = 0; i < CHANGES; i++) {
		const bool high = i % 2 != 0;

		/* A contact that bounces on its way there, some turns between. */
		for (uint32_t bounce = 0; bounce < i % 7; bounce++) {
			smlm_test_input_put(smlm_test_input_button, !high);
			if (bounce % 3 == 0)
				turn(engine);
			smlm_test_input_put(smlm_test_input_button, high);
			if (bounce % 2 == 0)
				turn(engine);
		}
		smlm_test_input_put(smlm_test_input_button, high);
		if (!follows(engine, !high))
			return (fail("not followed", i));
	}
	for (uint32_t i = 0; i < CHANGES; i++)
		if (!wakes(engine, i % 2 != 0, i % 4 < 2, &most))
			return (false);
	smlm_port_test_value(CASE, "from the pin to the LED, us", most);
	smlm_reset_devices(engine);
	smlm_port_test_quiesce();
	return (!smlm_test_input_asked(smlm_test_input_button) ||
	    fail("asked after the engine's end", 0));
}

bool
smlm_port_test_run(void)
{
	bool ok;

	ok = smlm_port_test_report("pulls", pulls());
	ok &= smlm_port_test_report("every entry", every_entry());
	ok &= smlm_port_test_report("unread", unread());
	ok &= smlm_port_test_report("together", together());
	ok &= smlm_port_test_report("costs", costs());
	smlm_port_test_quiesce();
	ok &= smlm_port_test_report("follows", under_an_engine());
	return (ok);
}
