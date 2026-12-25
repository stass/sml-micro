/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The plain pins of the board's table, on the board (port_test.h), with nothing
 * wired to it: a pad is held by its own pulls, or by a button or a part that its
 * own output plays (test_pads.h).  A program follows such a button with another
 * pin, awake and out of the idle.  The board's buttons are let go.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "board.h"
#include "input.h"
#include "port_test.h"
#include "smlm_zephyr.h"
#include "test_pads.h"
#include "test_source.h"

/* The pins of the program's project file. */
enum { BUTTON = 1 * 32 + 11, LED = 2 * 32 + 10 };

enum {
	/* What a pull and the interrupt behind it take at the most. */
	SETTLED_US = 20,
	STORM = 1000,
	CHANGES = 200,
	/* The longest that a program may take behind the pin. */
	FOLLOWS_US = 10000,
	/* The most cycles of a call: less than the longest step takes. */
	CALL_CYCLES = 1500,
	/*
	 * What a read, and the report behind it, are paid with: four units of fuel.
	 * The interpreter's own part of the step is not in what is held to it.
	 */
	PAID_CYCLES = 4 * 1745,
	CALLS = 1000,
	/* More cycles than one turn of the loop of reads takes. */
	READ_ROUND = 1201,
	GRANT = 1000,
};

alignas(8) static const uint8_t program[] = {
#embed "pdk_button.img"
};

static uint64_t
us_from(uint64_t tick)
{
	return ((smlm_port_test_now() - tick) * 1000 / smlm_port_test_ms);
}

static void
settle(void)
{
	const uint64_t from = smlm_port_test_now();

	while (us_from(from) <= SETTLED_US)
		;
}

static bool
is_kind(uint32_t entry, uint32_t kind)
{
	return (smlm_board.devices[entry].kind == &smlm_kinds_table[kind]);
}

static uint32_t
pin_of(uint32_t entry)
{
	return (smlm_board.units[smlm_board.devices[entry].unit].pins[0]);
}

/* An output of an app's that is no PWM channel's. */
static bool
is_output(uint32_t entry)
{
	return (is_kind(entry, SMLM_KINDS_KIND_Pin_output) &&
	    smlm_board.units[smlm_board.devices[entry].unit].firmware == 0 &&
	    !smlm_zephyr_has_channel(pin_of(entry)));
}

static bool
is_input(uint32_t entry)
{
	return (is_kind(entry, SMLM_KINDS_KIND_Pin_input));
}

/* ---- the outputs ---- */

/* Whether the pin alone is high among the outputs', or each is low. */
static bool
high_alone(uint32_t pin, bool high)
{
	settle();
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_output(i) && smlm_zephyr_pads_high(pin_of(i)) !=
		    (high && pin_of(i) == pin))
			return (smlm_port_test_fail("outputs", high ?
			    "an entry, with one pin high" :
			    "an entry, with every pin low", i));
	return (true);
}

static void
set(uint32_t entry, bool high)
{
	(void)smlm_pin_calls[SMLM_KINDS_OPERATION_Pin_output_set](
	    smlm_board.devices[entry].state, high, 0, 0);
}

/* Each entry drives its own pad and no other, and leaves it not driven. */
static bool
test_outputs(void)
{
	uint32_t count = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_output(i))
			continue;
		/* Something else had the pad driven. */
		smlm_zephyr_pads_wire(pin_of(i), true);
		smlm_pin_configure(smlm_board.devices[i].state, NULL, NULL,
		    SMLM_KINDS_END_Pin_output_release);
		if (smlm_zephyr_pads_driven(pin_of(i)))
			return (smlm_port_test_fail("outputs", "driven", i));
		count++;
	}
	smlm_port_test_value("outputs", "entries", count);
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_output(i))
			set(i, false);
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_output(i))
			continue;
		set(i, true);
		if (!high_alone(pin_of(i), true))
			return (false);
		set(i, false);
		if (!high_alone(pin_of(i), false))
			return (false);
	}
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_output(i))
			continue;
		smlm_pin_reset(smlm_board.devices[i].state);
		if (smlm_zephyr_pads_driven(pin_of(i)))
			return (smlm_port_test_fail("outputs", "driven at its end",
			    i));
	}
	return (true);
}

/* ---- the inputs ---- */

static void
claim(uint32_t pin, uint32_t pull)
{
	const int64_t parameters[] = { pull };

	smlm_input_configure(&smlm_input_ready[pin], parameters, NULL,
	    SMLM_KINDS_END_Pin_input_release);
	settle();
}

/* Out of line, so that one function makes the call through the table. */
[[gnu::noinline]] static bool
read_pin(uint32_t pin)
{
	return (smlm_input_calls[SMLM_KINDS_OPERATION_Pin_input_read](
	    &smlm_input_ready[pin], 0, 0, 0) != 0);
}

/* Whether the pin's watch was signaled since the last call. */
static bool
take_told(uint32_t pin)
{
	return (__atomic_exchange_n(&smlm_input_ready[pin].signaled, 0,
	    __ATOMIC_ACQUIRE) != 0);
}

static void
hold(uint32_t pin, bool high)
{
	smlm_zephyr_pads_hold(pin, high);
	settle();
}

static bool
admits(uint32_t entry, uint32_t pull)
{
	const smlm_range_t *range = &smlm_board.devices[entry].admits[
	    SMLM_KINDS_PARAMETER_Pin_input_pull];

	return (pull >= range->least && pull <= range->greatest);
}

/*
 * A pad with nothing at it has the level of each pull that its entry admits, and is
 * low under a pull up that its entry leaves out.
 */
static bool
test_pulls(void)
{
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_input(i))
			continue;
		claim(pin_of(i), SMLM_KINDS_WORD_Pin_input_pull_up);
		if (read_pin(pin_of(i)) !=
		    admits(i, SMLM_KINDS_WORD_Pin_input_pull_up))
			return (smlm_port_test_fail("pulls",
			    "under the pull up, not the level of its entry", i));
		if (!admits(i, SMLM_KINDS_WORD_Pin_input_pull_down))
			continue;
		claim(pin_of(i), SMLM_KINDS_WORD_Pin_input_pull_down);
		if (read_pin(pin_of(i)))
			return (smlm_port_test_fail("pulls",
			    "high under the pull down", i));
	}
	claim(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_none);
	smlm_zephyr_pads_wire(BUTTON, true);
	for (uint32_t i = 0; i < 4; i++) {
		hold(BUTTON, i % 2 == 0);
		if (read_pin(BUTTON) != (i % 2 == 0))
			return (smlm_port_test_fail("pulls",
			    "driven, reads another level", i));
	}
	smlm_zephyr_pads_unwire(BUTTON);
	smlm_input_reset(&smlm_input_ready[BUTTON]);
	return (true);
}

/* Whether each input reads low on the pin alone, and is asked for where it can. */
static bool
low_alone(uint32_t pin, bool low)
{
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_input(i))
			continue;
		if (read_pin(pin_of(i)) == (low && pin_of(i) == pin))
			return (smlm_port_test_fail("every_input", low ?
			    "an entry, with one pin low" :
			    "an entry, with every pin high", i));
		if (smlm_zephyr_pads_asked(pin_of(i)) !=
		    (smlm_board.devices[i].ready != NULL))
			return (smlm_port_test_fail("every_input",
			    "asked for, or not", i));
	}
	return (true);
}

/* Each input is told of a button at its own pad, if its port has an interrupt. */
static bool
test_every_input(void)
{
	uint32_t count = 0, told = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_input(i))
			continue;
		claim(pin_of(i), SMLM_KINDS_WORD_Pin_input_pull_up);
		/* A pad that its pull up does not raise needs a part that does. */
		smlm_zephyr_pads_wire(pin_of(i),
		    !admits(i, SMLM_KINDS_WORD_Pin_input_pull_up));
		count++;
	}
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_input(i))
			continue;
		settle();
		if (!low_alone(pin_of(i), false))
			return (false);
		(void)take_told(pin_of(i));
		hold(pin_of(i), false);
		if (smlm_zephyr_pads_asked(pin_of(i)) ||
		    take_told(pin_of(i)) != (smlm_board.devices[i].ready != NULL))
			return (smlm_port_test_fail("every_input",
			    "told of a change, against its entry", i));
		told += smlm_board.devices[i].ready != NULL;
		if (!low_alone(pin_of(i), true))
			return (false);
		hold(pin_of(i), true);
	}
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_input(i)) {
			smlm_zephyr_pads_unwire(pin_of(i));
			smlm_input_reset(&smlm_input_ready[pin_of(i)]);
			smlm_pin_release(pin_of(i));
		}
	smlm_port_test_value("every_input", "entries", count);
	smlm_port_test_value("every_input", "told of a change", told);
	return (true);
}

/* However often the pin changes, a read is followed by one report. */
static bool
test_signals(void)
{
	static const char name[] = "signals";

	claim(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_up);
	smlm_zephyr_pads_wire(BUTTON, false);
	hold(BUTTON, false);
	hold(BUTTON, true);
	if (smlm_zephyr_pads_asked(BUTTON))
		return (smlm_port_test_fail(name, "asked before a read", 0));
	if (!read_pin(BUTTON) || !smlm_zephyr_pads_asked(BUTTON))
		return (smlm_port_test_fail(name, "told of no change", 0));
	for (uint32_t i = 0; i < STORM; i++) {
		hold(BUTTON, i % 2 != 0);
		if (smlm_zephyr_pads_asked(BUTTON))
			return (smlm_port_test_fail(name, i == 0 ?
			    "a change is not told" : "asked again before a read",
			    i));
	}
	hold(BUTTON, false);
	if (read_pin(BUTTON) || !smlm_zephyr_pads_asked(BUTTON))
		return (smlm_port_test_fail(name, "reads another level", 0));
	hold(BUTTON, true);
	if (smlm_zephyr_pads_asked(BUTTON) || !read_pin(BUTTON))
		return (smlm_port_test_fail(name, "the last level is not told",
		    0));
	smlm_input_reset(&smlm_input_ready[BUTTON]);
	settle();
	if (smlm_zephyr_pads_asked(BUTTON))
		return (smlm_port_test_fail(name, "asked after the end", 0));
	smlm_zephyr_pads_unwire(BUTTON);
	return (true);
}

/* The next change of the button, which the device's handler makes. */
static volatile bool held_high;
static volatile bool held;

void
smlm_port_test_device_irq(void)
{
	if (smlm_port_test_device_fired()) {
		smlm_zephyr_pads_hold(BUTTON, held_high);
		held = true;
	}
}

static void
spin(uint32_t cycles)
{
	const uint32_t from = smlm_zephyr_cycles();

	while (smlm_zephyr_cycles() - from < cycles)
		;
}

/*
 * A change that comes at any place of a read, one read behind another until it has
 * come: the read answers the level that is there, or a report has come.
 */
static bool
test_change_in_a_read(void)
{
	static const char name[] = "change_in_a_read";
	uint32_t inside = 0;

	claim(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_up);
	smlm_zephyr_pads_wire(BUTTON, false);
	for (uint32_t i = 0; i < STORM; i++) {
		const bool high = i % 2 != 0;
		bool answered;

		held_high = high;
		held = false;
		smlm_port_test_device_at(smlm_port_test_now() +
		    smlm_zephyr_ticks_of(50));
		/* The reads begin at another cycle each time, all over one. */
		spin(i * 7 % READ_ROUND);
		/* Each as behind a report, with nothing asked for. */
		do {
			smlm_input_forget(BUTTON);
			(void)take_told(BUTTON);
			answered = read_pin(BUTTON);
		} while (!held);
		settle();
		if (answered == high)
			continue;
		if (!take_told(BUTTON))
			return (smlm_port_test_fail(name, "not told", i));
		inside++;
	}
	smlm_port_test_value(name, "told behind the level's look", inside);
	smlm_input_reset(&smlm_input_ready[BUTTON]);
	smlm_zephyr_pads_unwire(BUTTON);
	return (inside != 0 || smlm_port_test_fail(name, "none in a read", 0));
}

/* ---- the calls' cycles ---- */

static void
call_nothing(void)
{
}

static void
call_read(void)
{
	(void)read_pin(BUTTON);
}

static void
call_set(void)
{
	smlm_pin_drive(LED, true);
}

static void
call_end(void)
{
	smlm_pin_release(LED);
}

static void
call_forget(void)
{
	smlm_input_reset(&smlm_input_ready[BUTTON]);
}

/* The most cycles of a call, with every handler kept out but the one behind it. */
[[gnu::noinline]] static uint32_t
most_cycles(void (*call)(void))
{
	uint32_t most = 0;

	for (uint32_t i = 0; i < CALLS; i++) {
		const uint32_t key = smlm_zephyr_mask();
		const uint32_t from = smlm_zephyr_cycles();
		uint32_t taken;

		call();
		taken = smlm_zephyr_cycles() - from;
		smlm_zephyr_unmask(key);
		if (taken > most)
			most = taken;
	}
	return (most);
}

/*
 * The cycles that a report takes from the thread, behind a read that asked for it:
 * its handler from the interrupt to its end.  Beside a radio that one's handlers are
 * in the longest, so the mean is answered there, and else the longest.
 */
static uint32_t
report_cycles(const char *name)
{
	uint32_t most = 0, sum = 0;

	for (uint32_t i = 0; i < CALLS; i++) {
		uint32_t key = smlm_zephyr_mask(), from, taken;

		(void)read_pin(BUTTON);
		smlm_zephyr_pads_hold(BUTTON, false);
		settle();
		from = smlm_zephyr_cycles();
		smlm_zephyr_unmask(key);
		taken = smlm_zephyr_cycles() - from;
		key = smlm_zephyr_mask();
		smlm_zephyr_pads_hold(BUTTON, true);
		settle();
		smlm_zephyr_unmask(key);
		sum += taken;
		if (taken > most)
			most = taken;
	}
	smlm_port_test_value(name, "a report, cycles", sum / CALLS);
	smlm_port_test_value(name, "the longest report, cycles", most);
#ifdef SMLM_ZEPHYR_RADIO
	return (sum / CALLS);
#else
	return (most);
#endif
}

static bool
test_costs(void)
{
	static const char name[] = "costs";
	static const struct {
		const char	*what;
		void		(*call)(void);
	} calls[] = {
		{ "a read, cycles", call_read },
		{ "an input's end, cycles", call_forget },
		{ "a set, cycles", call_set },
		{ "an output's end, cycles", call_end },
	};
	uint32_t nothing, read = 0, report;

	claim(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_up);
	nothing = most_cycles(call_nothing);
	for (uint32_t i = 0; i < sizeof(calls) / sizeof(calls[0]); i++) {
		const uint32_t most = most_cycles(calls[i].call) - nothing;

		smlm_port_test_value(name, calls[i].what, most);
		if (most > CALL_CYCLES)
			return (smlm_port_test_fail(name, "too many, call", i));
		if (calls[i].call == call_read)
			read = most;
	}
	smlm_zephyr_pads_wire(BUTTON, false);
	report = report_cycles(name);
	smlm_input_reset(&smlm_input_ready[BUTTON]);
	smlm_zephyr_pads_unwire(BUTTON);
	return (read + report <= PAID_CYCLES || smlm_port_test_fail(name,
	    "a read and its report, cycles", read + report));
}

/* ---- under an engine ---- */

static void
turn(smlm_engine_t *engine)
{
	smlm_port_test_doorbell_clear();
	(void)smlm_run(engine, GRANT, SMLM_NEVER);
}

/* Whether the program's LED comes to be on, or off, in time. */
static bool
follows(smlm_engine_t *engine, bool on)
{
	const uint64_t from = smlm_port_test_now();

	while (!smlm_zephyr_pads_driven(LED) || smlm_zephyr_pads_high(LED) != on) {
		turn(engine);
		if (us_from(from) > FOLLOWS_US)
			return (false);
	}
	return (true);
}

/*
 * A change that comes while the loop sleeps wakes it, and one that comes just
 * before leaves its doorbell rung, so that it does not sleep.
 */
static bool
wakes(smlm_engine_t *engine, bool high, bool asleep, uint32_t *most)
{
	const uint64_t half_a_second = 500 * (uint64_t)smlm_port_test_ms;
	uint64_t changed;
	uint32_t taken;

	/* Whatever the program still has to do. */
	for (uint32_t i = 0; i < 20; i++)
		turn(engine);
	held_high = high;
	smlm_port_test_doorbell_clear();
	changed = smlm_port_test_now();
	if (asleep) {
		changed += smlm_zephyr_ticks_of(500);
		smlm_port_test_device_at(changed);
	} else
		hold(BUTTON, high);
	smlm_port_test_idle_until(changed + half_a_second);
	taken = (uint32_t)us_from(changed);
	if (taken > FOLLOWS_US)
		return (smlm_port_test_fail("follows", "woken late, us", taken));
	if (!follows(engine, !high))
		return (smlm_port_test_fail("follows", "asleep, not followed",
		    high));
	taken = (uint32_t)us_from(changed);
	if (taken > *most)
		*most = taken;
	return (true);
}

/* A contact that bounces on its way to a level, some turns of the loop between. */
static void
bounce(smlm_engine_t *engine, bool high, uint32_t times)
{
	for (uint32_t i = 0; i < times; i++) {
		smlm_zephyr_pads_hold(BUTTON, !high);
		if (i % 3 == 0)
			turn(engine);
		smlm_zephyr_pads_hold(BUTTON, high);
		if (i % 2 == 0)
			turn(engine);
	}
	smlm_zephyr_pads_hold(BUTTON, high);
}

static bool
test_follows(void)
{
	static const char name[] = "follows";
	const smlm_image_t image = { .bytes = program, .size = sizeof(program) };
	const smlm_config_t config = { .apps = 1, .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .board = &smlm_board,
	    .fast_bytes = 8192, .normal_bytes = 32768 };
	static const smlm_policy_t any = { .entry_count = SMLM_EVERY_ENTRY };
	smlm_engine_t *engine = smlm_port_test_engine(&config);
	uint32_t most = 0;
	smlm_err err;

	if (engine == NULL)
		return (false);
	err = smlm_load(engine, &image, &any, NULL);
	if (err == SMLM_OK)
		err = smlm_start(engine);
	if (err != SMLM_OK)
		return (smlm_port_test_fail(name, "start", err));
	smlm_zephyr_pads_wire(BUTTON, false);
	/* Let go, the pin is high by its pull, and the first message says so. */
	if (!follows(engine, false))
		return (smlm_port_test_fail(name, "the first level", 0));
	for (uint32_t i = 0; i < CHANGES; i++) {
		const bool high = i % 2 != 0;

		bounce(engine, high, i % 7);
		if (!follows(engine, !high))
			return (smlm_port_test_fail(name, "not followed", i));
	}
	for (uint32_t i = 0; i < CHANGES; i++)
		if (!wakes(engine, i % 2 != 0, i % 4 < 2, &most))
			return (false);
	smlm_port_test_value(name, "from the pin to the LED, us", most);
	smlm_reset_devices(engine);
	smlm_port_test_quiesce();
	settle();
	if (smlm_zephyr_pads_asked(BUTTON) || smlm_zephyr_pads_driven(LED))
		return (smlm_port_test_fail(name, "after the engine's end",
		    smlm_zephyr_pads_asked(BUTTON)));
	smlm_zephyr_pads_unwire(BUTTON);
	return (true);
}

bool
smlm_port_test_run(void)
{
	smlm_zephyr_cycles_start();
	return (smlm_port_test_report("outputs", test_outputs()) &&
	    smlm_port_test_report("pulls", test_pulls()) &&
	    smlm_port_test_report("every_input", test_every_input()) &&
	    smlm_port_test_report("signals", test_signals()) &&
	    smlm_port_test_report("change_in_a_read", test_change_in_a_read()) &&
	    smlm_port_test_report("costs", test_costs()) &&
	    smlm_port_test_report("follows", test_follows()));
}
