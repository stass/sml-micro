/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The kinds of a pad beside the output pin, over the table of a board of the
 * RP2040: what each driver asks of its port, which this file scripts, and which
 * two entries an app may have at once.  FIRST and SECOND are two pads of one
 * counter, and OTHER a pad of another.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "board.h"
#include "container_samples.h"
#include "defs.h"
#include "load_two.h"
#include "refusal_text.h"
#include "unit.h"

#define	COUNT(a)	(sizeof(a) / sizeof((a)[0]))

/* ---- the port ---- */

typedef enum { NOTHING, RELEASED, LEVEL, WAVE, CLAIMED, CONVERTED } asked_t;

/* The last thing asked, how often anything was, and what is answered. */
static struct {
	asked_t		what;
	uint32_t	pad, first, second, times;
	uint32_t	count;
	bool		makes;
} port;

static void
ask(asked_t what, uint32_t pad, uint32_t first, uint32_t second)
{
	port.what = what;
	port.pad = pad;
	port.first = first;
	port.second = second;
	port.times++;
}

void
smlm_pin_release(uint32_t pin SMLM_UNUSED)
{
}

void
smlm_pin_drive(uint32_t pin SMLM_UNUSED, bool high SMLM_UNUSED)
{
}

void
smlm_pwm_release(uint32_t pad)
{
	ask(RELEASED, pad, 0, 0);
}

void
smlm_pwm_level(uint32_t pad, bool high)
{
	ask(LEVEL, pad, high, 0);
}

bool
smlm_pwm_wave(uint32_t pad, uint32_t period, uint32_t high)
{
	ask(WAVE, pad, period, high);
	return (port.makes);
}

void
smlm_input_claim(uint32_t pin SMLM_UNUSED, uint32_t pull SMLM_UNUSED)
{
}

bool
smlm_input_level(uint32_t pin SMLM_UNUSED)
{
	return (false);
}

void
smlm_input_ask(uint32_t pin SMLM_UNUSED, bool high SMLM_UNUSED)
{
}

void
smlm_input_forget(uint32_t pin SMLM_UNUSED)
{
}

const uint32_t smlm_analog_greatest = 4095;

void
smlm_analog_claim(uint32_t input)
{
	ask(CLAIMED, input, 0, 0);
}

uint32_t
smlm_analog_count(uint32_t input)
{
	ask(CONVERTED, input, 0, 0);
	return (port.count);
}

/* ---- the table ---- */

/* The entry of a kind and a printed name; the count of entries for none. */
static uint32_t
entry_of(uint32_t kind, const char *name)
{
	uint32_t i = 0;

	while (i < smlm_board.device_count &&
	    (smlm_board.devices[i].kind != &smlm_kinds_table[kind] ||
	    strcmp(smlm_board.devices[i].name, name) != 0))
		i++;
	return (i);
}

static const smlm_unit_t *
unit_of(uint32_t entry)
{
	return (&smlm_board.units[smlm_board.devices[entry].unit]);
}

/*
 * An output pin at the board's edge is an input too, on a unit of its own, which
 * signals and takes every pull.  The KB2040's button is an input alone, pulled up.
 */
static void
test_input_entries(smlm_unit_t *unit)
{
	const int64_t up = SMLM_KINDS_WORD_Pin_input_pull_up;
	uint32_t inputs = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		const smlm_device_t *input = &smlm_board.devices[i];
		uint32_t output, pin;

		if (input->kind != &smlm_kinds_table[SMLM_KINDS_KIND_Pin_input])
			continue;
		inputs++;
		pin = unit_of(i)->pins[0];
		SMLM_CHECK_EQ(unit, unit_of(i)->pin_count, 1);
		SMLM_CHECK(unit, input->state == &smlm_input_ready[pin]);
		SMLM_CHECK(unit, input->ready == &smlm_input_ready[pin]);
		SMLM_CHECK_EQ(unit, input->admits[0].greatest, up);
		output = entry_of(SMLM_KINDS_KIND_Pin_output, input->name);
		if (pin == BUTTON_PIN) {
			SMLM_CHECK_EQ(unit, output, smlm_board.device_count);
			SMLM_CHECK_EQ(unit, input->admits[0].least, up);
			continue;
		}
		SMLM_CHECK_EQ(unit, unit_of(output)->pins[0], pin);
		SMLM_CHECK(unit, unit_of(output) != unit_of(i));
		SMLM_CHECK_EQ(unit, input->admits[0].least, 0);
	}
	SMLM_CHECK_EQ(unit, inputs, INPUTS);
}

/* The slice of each GPIO, as the datasheet's table has them. */
static const uint8_t slice_of[30] = { 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6 };

/* Each output pin is a PWM output too, whose unit has its pad and its slice. */
static void
test_pwm_entries(smlm_unit_t *unit)
{
	uint32_t outputs = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		const smlm_device_t *pin = &smlm_board.devices[i];
		uint32_t entry, pad;

		if (pin->kind != &smlm_kinds_table[SMLM_KINDS_KIND_Pin_output])
			continue;
		outputs++;
		entry = entry_of(SMLM_KINDS_KIND_Pwm_output, pin->name);
		SMLM_CHECK(unit, entry < smlm_board.device_count);
		pad = unit_of(i)->pins[0];
		SMLM_CHECK_EQ(unit, unit_of(entry)->pin_count, 2);
		SMLM_CHECK_EQ(unit, unit_of(entry)->pins[0], pad);
		SMLM_CHECK_EQ(unit, unit_of(entry)->pins[1],
		    SMLM_RP2040_FIRST_SLICE + slice_of[pad]);
		SMLM_CHECK(unit, smlm_board.devices[entry].state ==
		    &smlm_pwm_ends[pad]);
	}
	SMLM_CHECK(unit, outputs > 0);
}

/* ---- the driver of PWM outputs ---- */

static uint32_t
set(const smlm_device_t *output, int32_t period, int32_t high)
{
	return ((uint32_t)output->calls[SMLM_KINDS_OPERATION_Pwm_output_set](
	    output->state, (uint32_t)period, (uint32_t)high, 0));
}

/* A high time outside its period reaches no port, whatever the two are. */
static void
test_pwm_set(smlm_unit_t *unit)
{
	static const int32_t values[] = { INT32_MIN, INT32_MIN + 1, -20000000,
	    -1, 0, 1, 999, 1000, 20000000, INT32_MAX - 1, INT32_MAX };
	const smlm_device_t *output = &smlm_board.devices[
	    entry_of(SMLM_KINDS_KIND_Pwm_output, FIRST)];
	const uint32_t pad = (uint32_t)((uint8_t *)output->state - smlm_pwm_ends);

	for (size_t i = 0; i < COUNT(values); i++)
		for (size_t j = 0; j < COUNT(values) * 2; j++) {
			const int32_t period = values[i],
			    high = values[j / 2];
			const bool inside = high >= 0 && high <= period;
			const uint32_t before = port.times;

			port.makes = j % 2 == 0;
			SMLM_CHECK_EQ(unit, set(output, period, high),
			    inside && port.makes ? 0 :
			    SMLM_KINDS_ERROR_Pwm_output_set_Range);
			SMLM_CHECK_EQ(unit, port.times - before, inside ? 1 : 0);
			SMLM_CHECK(unit, !inside || (port.what == WAVE &&
			    port.pad == pad && port.first == (uint32_t)period &&
			    port.second == (uint32_t)high));
		}
}

/* A configuration releases the pad; an end does what its policy says. */
static void
test_pwm_ends(smlm_unit_t *unit)
{
	static const struct { uint32_t end; asked_t what; uint32_t level; } ends[] = {
		{ SMLM_KINDS_END_Pwm_output_release, RELEASED, 0 },
		{ SMLM_KINDS_END_Pwm_output_low, LEVEL, 0 },
		{ SMLM_KINDS_END_Pwm_output_high, LEVEL, 1 },
		{ SMLM_KINDS_END_Pwm_output_hold, NOTHING, 0 } };
	const smlm_device_t *output = &smlm_board.devices[
	    entry_of(SMLM_KINDS_KIND_Pwm_output, OTHER)];

	for (size_t i = 0; i < COUNT(ends); i++) {
		output->configure(output->state, NULL, NULL, ends[i].end);
		SMLM_CHECK_EQ(unit, port.what, RELEASED);
		port.what = NOTHING;
		output->reset(output->state);
		SMLM_CHECK_EQ(unit, port.what, ends[i].what);
		SMLM_CHECK(unit, port.what != LEVEL ||
		    port.first == ends[i].level);
	}
}

/* ---- the driver of analog inputs ---- */

static uint32_t
convert(const smlm_device_t *input, uint32_t operation)
{
	return ((uint32_t)input->calls[operation](input->state, 0, 0, 0));
}

static uint64_t
distance(uint64_t a, uint64_t b)
{
	return (a > b ? a - b : b - a);
}

/*
 * Each count of a converter of 12 bits, on both scales, is the nearest number to
 * its part of the whole, by one conversion of the entry's own input: A2 is GPIO 28.
 */
static void
test_analog_scales(smlm_unit_t *unit)
{
	const uint32_t entry = entry_of(SMLM_KINDS_KIND_Analog_input, "A2");
	const smlm_device_t *input;

	SMLM_CHECK(unit, entry < smlm_board.device_count);
	input = &smlm_board.devices[entry];
	SMLM_CHECK_EQ(unit, unit_of(entry)->pins[0], 28);
	input->configure(input->state, NULL, NULL,
	    SMLM_KINDS_END_Analog_input_release);
	SMLM_CHECK(unit, port.what == CLAIMED && port.pad == 2);
	for (port.count = 0; port.count <= 4095; port.count++) {
		const uint32_t before = port.times;
		const uint64_t part = convert(input,
		    SMLM_KINDS_OPERATION_Analog_input_read);
		const uint64_t volts = convert(input,
		    SMLM_KINDS_OPERATION_Analog_input_microvolts);

		SMLM_CHECK_EQ(unit, port.times - before, 2);
		SMLM_CHECK(unit, port.what == CONVERTED && port.pad == 2);
		SMLM_CHECK(unit, 2 * distance(part * 4095,
		    port.count * UINT64_C(65535)) <= 4095);
		SMLM_CHECK(unit, 2 * distance(volts * 4095,
		    port.count * UINT64_C(3300000)) <= 4095);
	}
}

/* The arithmetic of both scales at the widest converter and the greatest whole. */
static void
test_analog_scaled_widest(smlm_unit_t *unit)
{
	SMLM_CHECK_EQ(unit, smlm_analog_scaled(65535, 65535, INT32_MAX),
	    INT32_MAX);
	SMLM_CHECK_EQ(unit, smlm_analog_scaled(65534, 65535, INT32_MAX),
	    2147450879);
	SMLM_CHECK_EQ(unit, smlm_analog_scaled(65535, 65535, 65535), 65535);
	/* The most that the division leaves over. */
	SMLM_CHECK_EQ(unit, smlm_analog_scaled(65535, 65535, 2147450879),
	    2147450879);
	SMLM_CHECK_EQ(unit, smlm_analog_scaled(1, 1, INT32_MAX), INT32_MAX);
}

/* ---- two entries at once ---- */

/* The second pad of a counter is refused with the name of the first. */
static void
test_two_at_once(smlm_unit_t *unit)
{
	const uint32_t pwm = SMLM_KINDS_KIND_Pwm_output;
	const uint32_t pin = SMLM_KINDS_KIND_Pin_output;
	const uint32_t analog = SMLM_KINDS_KIND_Analog_input;
	const uint32_t input = SMLM_KINDS_KIND_Pin_input;
	char line[256];

	SMLM_CHECK_EQ(unit, smlm_load_two(unit, pwm, FIRST, pwm, SECOND, line,
	    sizeof(line)), SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, strcmp(line, "lamp: blue = \"" SECOND "\": " SECOND
	    " shares a part of the chip with " FIRST ", which this app itself "
	    "uses (red)") == 0);
	SMLM_CHECK_EQ(unit, smlm_load_two(unit, pwm, FIRST, pin, FIRST, line,
	    sizeof(line)), SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, strcmp(line, "lamp: blue = \"" FIRST "\": " FIRST
	    " shares a pin with " FIRST ", which this app itself uses (red)") ==
	    0);
	SMLM_CHECK_EQ(unit, smlm_load_two(unit, pwm, FIRST, pwm, OTHER, line,
	    sizeof(line)), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_load_two(unit, pwm, FIRST, pin, SECOND, line,
	    sizeof(line)), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_load_two(unit, input, FIRST, pin, FIRST, line,
	    sizeof(line)), SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, strcmp(line, "lamp: blue = \"" FIRST "\": " FIRST
	    " is the same pin as " FIRST ", which this app itself uses (red)") ==
	    0);
	SMLM_CHECK_EQ(unit, smlm_load_two(unit, input, FIRST, input, SECOND, line,
	    sizeof(line)), SMLM_OK);
	/* A pad is an input or an output; two inputs share no more than a call. */
	SMLM_CHECK_EQ(unit, smlm_load_two(unit, analog, "A0", pin, "A0", line,
	    sizeof(line)), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, smlm_load_two(unit, analog, "A0", analog, "A1", line,
	    sizeof(line)), SMLM_OK);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_input_entries),
	SMLM_UNIT_CASE(test_pwm_entries),
	SMLM_UNIT_CASE(test_pwm_set),
	SMLM_UNIT_CASE(test_pwm_ends),
	SMLM_UNIT_CASE(test_analog_scales),
	SMLM_UNIT_CASE(test_analog_scaled_widest),
	SMLM_UNIT_CASE(test_two_at_once),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
