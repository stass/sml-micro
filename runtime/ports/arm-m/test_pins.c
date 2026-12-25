/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Every output pin of the board's table through its driver (port_test.h): with
 * all of them driven low, each entry's is driven high alone, and all of them are
 * read back.  A pin that another part drives, two that touch, or an entry that
 * drives another's pin fails it, so nothing may be wired to the board.  What the
 * firmware uses itself is left alone, and an entry whose pin the port cannot read
 * back is driven and reported, and nothing is claimed of it.
 *
 * SMLM_PINS_SEED_WRONG_PIN drives the second entry's pin for the first's.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "pins.h"
#include "port_test.h"

static const smlm_unit_t *
unit_of(uint32_t entry)
{
	return (&smlm_board.units[smlm_board.devices[entry].unit]);
}

/* An output pin that the firmware leaves to apps. */
static bool
is_free(uint32_t entry)
{
	return (smlm_board.devices[entry].kind ==
	    &smlm_kinds_table[SMLM_KINDS_KIND_Pin_output] &&
	    unit_of(entry)->firmware == 0);
}

static uint32_t
pin_of(uint32_t entry)
{
	return (unit_of(entry)->pins[0]);
}

/* Out of line, so that one function makes the call through the table. */
[[gnu::noinline]] static void
set_entry(uint32_t entry, bool high)
{
#ifdef SMLM_PINS_SEED_WRONG_PIN
	if (entry == 0)
		entry = 1;
#endif
	(void)smlm_pin_calls[SMLM_KINDS_OPERATION_Pin_output_set](
	    smlm_board.devices[entry].state, high, 0, 0);
}

/* Whether the pin of entry is high, if it is to be, and every other is low. */
static bool
alone(uint32_t entry, bool high)
{
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_free(i) && !smlm_port_test_pin_unreadable(pin_of(i)) &&
		    smlm_port_test_pin_high(pin_of(i)) !=
		    (high && pin_of(i) == pin_of(entry)))
			return (smlm_port_test_fail("board_pins",
			    high ? "with one high" : "with all low", i));
	return (true);
}

/* No device interrupts here. */
void
smlm_port_test_device_irq(void)
{
}

bool
smlm_port_test_run(void)
{
	uint32_t pins = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_free(i))
			continue;
		smlm_pin_configure(smlm_board.devices[i].state, NULL, NULL,
		    SMLM_KINDS_END_Pin_output_release);
		if (smlm_port_test_pin_driven(pin_of(i)))
			return (smlm_port_test_fail("board_pins", "driven", i));
		pins++;
		if (smlm_port_test_pin_unreadable(pin_of(i)))
			smlm_port_test_value("board_pins", "not read back", i);
	}
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_free(i))
			smlm_pin_drive(pin_of(i), false);
	smlm_port_test_value("board_pins", "entries", pins);
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (!is_free(i))
			continue;
		smlm_port_test_pass();
		set_entry(i, true);
		if (!alone(i, true))
			return (false);
		set_entry(i, false);
		if (!alone(i, false))
			return (false);
	}
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (is_free(i))
			smlm_pin_reset(smlm_board.devices[i].state);
	return (smlm_port_test_report("board_pins", true));
}
