/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */


/*
 * The driver of input pins (input.h) over a port that this file scripts, whose pin
 * can change before and after each call that the driver makes of it.
 */

#include <stdint.h>

#include "input.h"
#include "unit.h"

#define	COUNT(a)	(sizeof(a) / sizeof((a)[0]))

enum { PIN = 7, POINTS = 12 };
typedef enum { NOTHING, LOW, HIGH } asked_t;

/*
 * The pin, what is asked of it and the reports made; and the points of the port's
 * calls at which it changes, a bit for each of the next ones.
 */
static struct {
	bool		high;
	asked_t		asked;
	uint32_t	reports, claims, pull;
	uint32_t	changes;
} pin;

static void
report(void)
{
	if (pin.asked != (pin.high ? HIGH : LOW))
		return;
	pin.asked = NOTHING;
	pin.reports++;
	smlm_input_changed(PIN);
}

static void
change(void)
{
	pin.high = !pin.high;
	report();
}

static void
pass(void)
{
	const bool changes = (pin.changes & 1) != 0;

	pin.changes >>= 1;
	if (changes)
		change();
}

void
smlm_input_claim(uint32_t number, uint32_t pull)
{
	pin.claims += number == PIN;
	pin.pull = pull;
	pin.asked = NOTHING;
}

bool
smlm_input_level(uint32_t number)
{
	bool high;

	pass();
	high = number == PIN && pin.high;
	pass();
	return (high);
}

void
smlm_input_ask(uint32_t number, bool high)
{
	pass();
	pin.asked = number != PIN ? NOTHING : high ? HIGH : LOW;
	report();
	pass();
}

void
smlm_input_forget(uint32_t number)
{
	if (number == PIN)
		pin.asked = NOTHING;
}

/* The pin configured with a pull, which is high, and has signaled nothing. */
static void
start(void)
{
	const int64_t pull[] = { SMLM_KINDS_WORD_Pin_input_pull_up };

	pin = (typeof(pin)){ .high = true };
	smlm_input_configure(&smlm_input_ready[PIN], pull, NULL,
	    SMLM_KINDS_END_Pin_input_release);
	smlm_input_ready[PIN].signaled = 0;
}

static bool
read_pin(void)
{
	return (smlm_input_calls[SMLM_KINDS_OPERATION_Pin_input_read](
	    &smlm_input_ready[PIN], 0, 0, 0) != 0);
}

/* What an engine does with a flag, which it clears before the program reads. */
static bool
signaled(void)
{
	const bool was = smlm_input_ready[PIN].signaled != 0;

	smlm_input_ready[PIN].signaled = 0;
	return (was);
}

static void
test_reads_the_pin(smlm_unit_t *unit)
{
	start();
	SMLM_CHECK_EQ(unit, pin.claims, 1);
	SMLM_CHECK_EQ(unit, pin.pull, SMLM_KINDS_WORD_Pin_input_pull_up);
	SMLM_CHECK(unit, read_pin());
	change();
	SMLM_CHECK(unit, !read_pin());
}

/* A change is told once, whatever follows it, until the next read. */
static void
test_told_once_for_a_read(smlm_unit_t *unit)
{
	start();
	change();
	SMLM_CHECK(unit, !signaled());
	SMLM_CHECK(unit, !read_pin());
	SMLM_CHECK(unit, !signaled());
	for (uint32_t i = 0; i < 101; i++)
		change();
	SMLM_CHECK_EQ(unit, pin.reports, 1);
	SMLM_CHECK(unit, signaled());
	SMLM_CHECK(unit, read_pin());
	SMLM_CHECK(unit, !signaled());
	change();
	SMLM_CHECK(unit, signaled());
}

/*
 * Whatever changes come at whatever points of the reads, a program that reads at
 * each signal ends with the pin's level.
 */
static void
test_last_level_arrives(smlm_unit_t *unit)
{
	for (uint32_t changes = 0; changes < 1u << POINTS; changes++) {
		bool known;

		start();
		known = read_pin();
		pin.changes = changes;
		change();
		while (signaled())
			known = read_pin();
		if (pin.changes == 0)
			SMLM_CHECK_EQ(unit, known, pin.high);
	}
}

/* The end of a holder: nothing is told of it later, and the pull stays. */
static void
test_reset_forgets(smlm_unit_t *unit)
{
	start();
	SMLM_CHECK(unit, read_pin());
	smlm_input_reset(&smlm_input_ready[PIN]);
	change();
	SMLM_CHECK(unit, !signaled());
	SMLM_CHECK_EQ(unit, pin.claims, 1);
	SMLM_CHECK(unit, !read_pin());
	change();
	SMLM_CHECK(unit, signaled());
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_reads_the_pin),
	SMLM_UNIT_CASE(test_told_once_for_a_read),
	SMLM_UNIT_CASE(test_last_level_arrives),
	SMLM_UNIT_CASE(test_reset_forgets),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
