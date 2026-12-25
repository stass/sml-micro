/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */


/*
 * The input pins on the board, with nothing wired to it: a pad is held by its own
 * pulls, or is driven by the test through its own output, as a button would.  A
 * program follows such a pad with another one, awake and out of the idle's sleep.
 * The BOOT button is let go, so its pin is high.
 */

#include <stddef.h>
#include <stdint.h>

#include "hardware/structs/io_bank0.h"
#include "hardware/structs/systick.h"
#include "hardware/sync.h"

#include "board.h"
#include "input.h"
#include "pin_level.h"
#include "port_test.h"
#include "start.h"
#include "rp2040.h"

#define	CASE	"board_input"

/* The pads of the program's project file, and the BOOT button's. */
enum { BUTTON = 7, LED = 5, BOOT = 11 };

/* The most cycles of a read, what the declared price of a call leaves it. */
enum { READ_CYCLES = 200 };

/* The longest that a program may take behind the pin, and the changes of a run. */
enum { FOLLOWS_US = 10000, CHANGES = 200 };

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
	/* A pad with nothing but its pull has its level then. */
	(void)smlm_rp2040_pin_levels();
	(void)smlm_rp2040_pin_levels();
}

/* Out of line, so that one function makes the call through the table. */
[[gnu::noinline]] static bool
read_pin(uint32_t pin)
{
	return (smlm_input_calls[SMLM_KINDS_OPERATION_Pin_input_read](
	    &smlm_input_ready[pin], 0, 0, 0) != 0);
}

/* The pad driven, whose change is at the input behind the call. */
static void
drive(bool high)
{
	smlm_pin_drive(BUTTON, high);
	(void)smlm_rp2040_pin_levels();
}

/*
 * Whether a level of any pin is asked for.  A report takes its asking back, so a
 * pin that was read and is asked for nothing has been reported.
 */
static bool
asked(void)
{
	uint32_t any = 0;

	for (uint32_t i = 0; i < SMLM_RP2040_INPUT_REGISTERS; i++)
		any |= io_bank0_hw->proc0_irq_ctrl.inte[i];
	return (any != 0);
}

/* The pulls hold a pad with nothing wired to it. */
static bool
pulls(void)
{
	configure(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_up);
	if (!read_pin(BUTTON))
		return (fail("low under the pull up", BUTTON));
	configure(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_down);
	if (read_pin(BUTTON))
		return (fail("high under the pull down", BUTTON));
	configure(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_none);
	for (uint32_t i = 0; i < 4; i++) {
		drive(i % 2 == 0);
		if (read_pin(BUTTON) != (i % 2 == 0))
			return (fail("driven, reads another level", i));
	}
	configure(BOOT, SMLM_KINDS_WORD_Pin_input_pull_up);
	if (!read_pin(BOOT))
		return (fail("the BOOT button is down", BOOT));
	smlm_input_reset(&smlm_input_ready[BOOT]);
	smlm_input_reset(&smlm_input_ready[BUTTON]);
	return (true);
}

static uint32_t
pin_of(uint32_t entry)
{
	return (smlm_board.units[smlm_board.devices[entry].unit].pins[0]);
}

static bool
is_kind(uint32_t entry, uint32_t kind)
{
	return (smlm_board.devices[entry].kind == &smlm_kinds_table[kind]);
}

/* Whether each input of the table reads high on the pin alone, or low on each. */
static bool
high_alone(uint32_t pin, bool high)
{
	(void)smlm_rp2040_pin_levels();
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_kind(i, SMLM_KINDS_KIND_Pin_input) && pin_of(i) != BOOT &&
		    read_pin(pin_of(i)) != (high && pin_of(i) == pin))
			return (fail(high ? "an entry, with one pin high" :
			    "an entry, with every pin low", i));
	return (true);
}

/* Every input of the board's table, whose pads are driven high one by one. */
static bool
every_entry(void)
{
	uint32_t count = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_kind(i, SMLM_KINDS_KIND_Pin_input) || pin_of(i) == BOOT)
			continue;
		configure(pin_of(i), SMLM_KINDS_WORD_Pin_input_pull_none);
		smlm_pin_drive(pin_of(i), false);
		count++;
	}
	smlm_port_test_value(CASE, "entries", count);
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_kind(i, SMLM_KINDS_KIND_Pin_output))
			continue;
		smlm_port_test_pass();
		smlm_pin_drive(pin_of(i), true);
		if (!high_alone(pin_of(i), true))
			return (false);
		smlm_pin_drive(pin_of(i), false);
		if (!high_alone(pin_of(i), false))
			return (false);
	}
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_kind(i, SMLM_KINDS_KIND_Pin_input)) {
			smlm_input_forget(pin_of(i));
			smlm_pin_release(pin_of(i));
		}
	return (true);
}

/* However often the pin changes, a read is followed by one report. */
static bool
signals(void)
{
	configure(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_up);
	drive(true);
	drive(false);
	if (asked())
		return (fail("asked before the first read", 0));
	drive(true);
	if (!read_pin(BUTTON) || !asked())
		return (fail("told of no change", 0));
	drive(false);
	if (asked())
		return (fail("a change is not told", 0));
	for (uint32_t i = 0; i < 1000; i++) {
		drive(i % 2 == 0);
		if (asked())
			return (fail("asked again before a read", i));
	}
	if (read_pin(BUTTON) || !asked())
		return (fail("reads another level", 0));
	drive(true);
	if (asked() || !read_pin(BUTTON))
		return (fail("the last level is not told", 0));
	smlm_input_reset(&smlm_input_ready[BUTTON]);
	if (asked())
		return (fail("asked after the end", 0));
	return (true);
}

static bool
costs(void)
{
	uint32_t most = 0;

	configure(BUTTON, SMLM_KINDS_WORD_Pin_input_pull_up);
	systick_hw->rvr = 0xffffff;
	systick_hw->csr = 5;
	for (uint32_t i = 0; i < 1000; i++) {
		const uint32_t mask = save_and_disable_interrupts();
		const uint32_t from = systick_hw->cvr;
		uint32_t taken;

		(void)read_pin(BUTTON);
		taken = (from - systick_hw->cvr) & 0xffffff;
		restore_interrupts(mask);
		if (taken > most)
			most = taken;
	}
	systick_hw->csr = 0;
	smlm_port_test_value(CASE, "a read, cycles", most);
	smlm_input_reset(&smlm_input_ready[BUTTON]);
	return (most <= READ_CYCLES || fail("a read takes, cycles", most));
}

/* ---- under an engine ---- */

static void
turn(smlm_engine_t *engine)
{
	smlm_port_test_pass();
	smlm_rp2040_doorbell_clear();
	(void)smlm_run(engine, 1000, SMLM_NEVER);
}

/* Whether the program's LED comes to be on, or off, in time. */
static bool
follows(smlm_engine_t *engine, bool on)
{
	const uint64_t from = smlm_rp2040_now_us();

	while (smlm_port_test_pin_high(LED) != on ||
	    !smlm_port_test_pin_driven(LED)) {
		turn(engine);
		if (smlm_rp2040_now_us() - from > FOLLOWS_US)
			return (false);
	}
	return (true);
}

/* The next change of the button, which the device's alarm makes. */
static volatile bool press_high;

void
smlm_port_test_device_irq(void)
{
	if (smlm_port_test_device_fired())
		smlm_pin_drive(BUTTON, press_high);
}

/*
 * A change that comes while the loop sleeps wakes it, and one that comes just
 * before leaves its doorbell rung, so that it does not sleep.
 */
static bool
wakes(smlm_engine_t *engine, bool high, bool asleep, uint32_t *most)
{
	uint64_t pressed, woken;

	/* Whatever the program still has to do. */
	for (uint32_t i = 0; i < 20; i++)
		turn(engine);
	press_high = high;
	smlm_rp2040_doorbell_clear();
	pressed = smlm_rp2040_now_us() + (asleep ? 500 : 0);
	if (asleep)
		smlm_port_test_device_at(pressed);
	else
		drive(high);
	smlm_rp2040_idle_until(pressed + 500000);
	woken = smlm_rp2040_now_us();
	if (!follows(engine, !high))
		return (fail("asleep, not followed", high));
	if (woken - pressed > FOLLOWS_US)
		return (fail("woken late, us", (uint32_t)(woken - pressed)));
	woken = smlm_rp2040_now_us();
	if (woken - pressed > *most)
		*most = (uint32_t)(woken - pressed);
	return (true);
}

static bool
under_an_engine(void)
{
	const smlm_image_t image = { .bytes = program, .size = sizeof(program) };
	smlm_engine_t *engine = NULL;
	smlm_config_t config;
	uint32_t most = 0;

	if (smlm_ready_config(smlm_rp2040_arena().bytes, smlm_kinds_table,
	    SMLM_KINDS_COUNT, &smlm_board, &config))
		engine = smlm_port_test_engine(&config);
	if (engine == NULL || smlm_ready_load(engine, &image) != SMLM_OK)
		return (fail("no engine", 0));
	/* Let go, the pin is high by its pull, and the first message says so. */
	if (!follows(engine, false))
		return (fail("the first level is not followed", 0));
	for (uint32_t i = 0; i < CHANGES; i++) {
		const bool high = i % 2 != 0;

		/* A contact that bounces on its way there, some turns between. */
		for (uint32_t bounce = 0; bounce < i % 7; bounce++) {
			smlm_pin_drive(BUTTON, !high);
			if (bounce % 3 == 0)
				turn(engine);
			smlm_pin_drive(BUTTON, high);
			if (bounce % 2 == 0)
				turn(engine);
		}
		smlm_pin_drive(BUTTON, high);
		if (!follows(engine, !high))
			return (fail("not followed", i));
	}
	for (uint32_t i = 0; i < CHANGES; i++)
		if (!wakes(engine, i % 2 != 0, i % 4 < 2, &most))
			return (false);
	smlm_port_test_value(CASE, "from the pin to the LED, us", most);
	smlm_reset_devices(engine);
	smlm_port_test_quiesce();
	return (!asked() || fail("asked after the engine's end", 0));
}

bool
smlm_port_test_run(void)
{
	bool ok;

	ok = smlm_port_test_report("pulls", pulls());
	ok &= smlm_port_test_report("every entry", every_entry());
	ok &= smlm_port_test_report("signals", signals());
	ok &= smlm_port_test_report("costs", costs());
	smlm_port_test_quiesce();
	ok &= smlm_port_test_report("follows", under_an_engine());
	return (ok);
}
