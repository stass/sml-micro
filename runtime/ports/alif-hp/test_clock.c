/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The clock's and the alarm's firmware: the engine's alarm on the board,
 * with the clock moved to just below a wrap of its counter before each
 * case.  Each deadline is armed once and waited for on the counter alone,
 * so only the compare's interrupt can take it; the handler of this
 * firmware's own table keeps when its last settling ended.  The block gives
 * the span of a settling and the latest stop.
 *
 *   near      deadlines 0 to twice the delta ahead;
 *   ahead     a deadline on each side of the wrap;
 *   passed    a passed time, which stops with no wait;
 *   replaced  a deadline moved away, before and after its event;
 *   far       a deadline more than a period ahead;
 *   readings  across two wraps, never decreasing while the alarm fires.
 *
 * The seed writes a compare however near and leaves on the write alone, and
 * so misses a near deadline.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "test_support.h"
#include "utimer.h"
#include "vectors.h"

/* Twice the delta the port keeps its compare ahead of the counter. */
#define	NEAR_TICKS	(2u * SMLM_ALIF_HP_TEST_DELTA)
#define	MS		(SMLM_ALIF_HP_TICK_HZ / 1000u)

/* What this firmware's handler keeps of the settlings it made. */
static volatile uint32_t settled_at;
static volatile uint32_t settlings;

static void
timer_irq(void)
{
	smlm_alif_hp_timer_irq();
	settled_at = smlm_alif_hp_counter();
	settlings++;
}

/* This firmware's table, which the linker places ahead of the port's. */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_alif_hp_vector
    test_vectors[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER) + 1] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)smlm_alif_hp_stack_top,
	[1] = smlm_alif_hp_reset,
	SMLM_ALIF_HP_EXCEPTION_VECTORS,
	[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER)] = timer_irq,
};

static smlm_alif_hp_run_t run;
static smlm_engine_t *engine;
static uint32_t latest;

/*
 * Waits until the bound past a deadline armed at from, and checks that the
 * last settling before then took it, no earlier than its time.  armed is
 * the counter once the arming had settled.
 */
static void
expect_stop(const char *what, uint64_t from, uint64_t at, uint32_t armed)
{
	uint32_t came, late;

	smlm_alif_hp_test_wait(at - from + SMLM_ALIF_HP_TEST_LATE);
	came = settlings != 0 ? settled_at : armed;
	if (!smlm_alif_hp_test_stopped(engine))
		smlm_alif_hp_test_fail(&run, what, (uint32_t)(at - from));
	late = came - (uint32_t)at;
	if (late > SMLM_ALIF_HP_TEST_LATE)
		smlm_alif_hp_test_fail(&run, what, late);
	if (late > latest)
		latest = late;
}

static void
stops_at(const char *what, uint64_t distance)
{
	uint64_t from = smlm_alif_hp_now();

	settlings = 0;
	smlm_alif_hp_alarm(from + distance);
	expect_stop(what, from, from + distance, smlm_alif_hp_counter());
}

static void
test_near(void)
{
	for (uint32_t distance = 0; distance <= NEAR_TICKS; distance++) {
		smlm_alif_hp_test_near_wrap(NEAR_TICKS);
		stops_at("near", distance);
		/* The settling lowers the line, so its handler runs once. */
		if (settlings > 1)
			smlm_alif_hp_test_fail(&run, "near, settlings",
			    settlings);
	}
	smlm_alif_hp_test_word(&run, "latest near", latest);
}

/*
 * The span the delta must exceed: from a settling's reading before its
 * write, which the compare it leaves names when no deadline is near, to a
 * reading issued after the settling has ended.
 */
static void
test_span(void)
{
	uint32_t before, after;

	smlm_alif_hp_test_near_wrap(MS);
	smlm_alif_hp_alarm(SMLM_NEVER);
	after = smlm_alif_hp_counter();
	before = UTIMER_CH0->compare_a - (1u << 31);
	smlm_alif_hp_test_word(&run, "span", after - before);
	if (after - before >= SMLM_ALIF_HP_TEST_DELTA)
		smlm_alif_hp_test_fail(&run, "the span", after - before);
}

static void
test_ahead(void)
{
	smlm_alif_hp_test_near_wrap(MS);
	stops_at("before the wrap", MS / 2);
	smlm_alif_hp_test_near_wrap(MS);
	stops_at("after the wrap", 2 * MS);
}

static void
test_passed(void)
{
	smlm_alif_hp_test_near_wrap(MS);
	smlm_alif_hp_alarm(smlm_alif_hp_now() - 1);
	if (!smlm_alif_hp_test_stopped(engine))
		smlm_alif_hp_test_fail(&run, "a passed time", 0);
}

/*
 * The first deadline's event raised, or not yet, when the second replaces
 * it: no stop comes until the second, which is then armed again to be
 * waited for.
 */
static void
replaced(const char *what, bool raised)
{
	uint64_t from, at;

	smlm_alif_hp_test_near_wrap(2 * MS);
	__disable_irq();
	from = smlm_alif_hp_now();
	smlm_alif_hp_alarm(from + MS);
	if (raised)
		smlm_alif_hp_test_wait(MS + MS / 2);
	at = from + 4 * MS;
	smlm_alif_hp_alarm(at);
	__enable_irq();
	__ISB();
	smlm_alif_hp_test_wait(raised ? MS : 2 * MS);
	if (smlm_alif_hp_test_stopped(engine))
		smlm_alif_hp_test_fail(&run, what, 0);
	stops_at(what, at - smlm_alif_hp_now());
}

static void
test_far(void)
{
	smlm_alif_hp_test_near_wrap(MS);
	stops_at("more than a period ahead", ((uint64_t)1 << 32) + 300 * MS);
}

static void
test_readings(void)
{
	uint64_t last, end, at;
	uint32_t stops = 0;

	smlm_alif_hp_test_near_wrap(MS);
	last = smlm_alif_hp_now();
	end = last + ((uint64_t)1 << 32) + 2 * MS;
	at = last + MS;
	while (last < end) {
		uint64_t time;

		smlm_alif_hp_alarm(at);
		if (smlm_alif_hp_test_stopped(engine)) {
			stops++;
			at = smlm_alif_hp_now() + MS;
		}
		time = smlm_alif_hp_now();
		if (time < last)
			smlm_alif_hp_test_fail(&run, "a reading went back by",
			    (uint32_t)(last - time));
		last = time;
	}
	smlm_alif_hp_test_word(&run, "stops across two wraps", stops);
	if (stops < 10000)
		smlm_alif_hp_test_fail(&run, "too few stops", stops);
}

void
smlm_alif_hp_firmware(void)
{
	smlm_alif_hp_clock_start(0);
	run = smlm_alif_hp_run_begin(SMLM_ALIF_HP_BUILD);
	__enable_irq();
	engine = smlm_alif_hp_test_engine(&run);
	test_near();
	test_span();
	test_ahead();
	test_passed();
	replaced("replaced before its event", false);
	replaced("replaced after its event", true);
	test_far();
	smlm_alif_hp_test_word(&run, "latest", latest);
	test_readings();
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}
