/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The timer on the host, over a model of the counter and its
 * compare.  The model's compare raises its event only when the counter
 * equals it, its write takes effect a set number of ticks after it is
 * issued, every access takes time, and it counts the accesses.  The cases
 * form the time across the counter's wrap and settle deadlines at every
 * distance from it, near, far, passed, moved and overtaken, with the
 * settling stalled or not.  Each requires the reading that takes a deadline
 * to be no earlier than its time and at most the delta and the model's own
 * latency later, a compare still ahead after every settling, and no more register accesses
 * than a settling needs.  The builds with a seeded fault must each fail.
 */

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "timer.h"

#define	PERIOD		(UINT64_C(1) << 32)
#define	HALF		(PERIOD / 2)
#define	NEVER		UINT64_MAX
/* The port's own figures, which a seeded build does not change here. */
#define	DELTA		256u
/* Ticks an access takes, and a read's own time after the write before it. */
#define	WRITE_TICKS	2u
#define	READ_TICKS	34u
/*
 * From a write's issue to its effect: exactly as long after the reading
 * behind it as the port's POST figure allows, or the late build's.
 */
#ifdef SMLM_ALIF_HP_TEST_LATE_POST
#define	EFFECT_TICKS	(WRITE_TICKS + READ_TICKS + 64u)
#else
#define	EFFECT_TICKS	(WRITE_TICKS + READ_TICKS)
#endif
/* From the counter's match to the handler's first access. */
#define	ENTRY_TICKS	40u
/* No settling here writes the compare more often; more is a loop. */
#define	WRITES_BOUND	8u

/* Where a settling is stalled once. */
enum { NO_STALL, BEFORE_WRITE, BEFORE_READING };

typedef struct {
	uint64_t	now;		/* what the counter counts, not cut */
	uint32_t	compare;	/* the value in effect */
	bool		writing;	/* a write not yet in effect: */
	uint32_t	written;
	uint64_t	effect_at;
	bool		event;
	uint64_t	sampled;	/* the last reading, not cut */
	uint64_t	took;		/* the one that took the deadline */
	uint32_t	stall;		/* ticks added once, before: */
	int		stall_at;
	uint32_t	reads, writes, clears;
} model_t;

static model_t model;
static smlm_alif_hp_timer_t timer;
static const char *name;
static int failures;

static void
fail(const char *what, uint64_t value)
{
	printf("test_timer: %s: %s %" PRIu64 "\n", name, what, value);
	failures++;
}

/* The ticks until the counter next equals the compare, from 1. */
static uint64_t
until_match(void)
{
	uint32_t distance = model.compare - (uint32_t)model.now;

	return (distance == 0 ? PERIOD : distance);
}

/* Counts to a time, with the event raised at each match on the way. */
static void
count_to(uint64_t until)
{
	while (model.now < until) {
		uint64_t stop = until;
		bool match;

		if (model.writing && model.effect_at < stop)
			stop = model.effect_at;
		match = until_match() <= stop - model.now;
		if (match)
			stop = model.now + until_match();
		model.now = stop;
		if (match)
			model.event = true;
		if (model.writing && model.now >= model.effect_at) {
			model.compare = model.written;
			model.writing = false;
		}
	}
}

static void
stall_once(int at)
{
	if (model.stall_at != at)
		return;
	model.stall_at = NO_STALL;
	count_to(model.now + model.stall);
}

uint32_t
smlm_alif_hp_counter(void)
{
	model.reads++;
	/* The reading after the write, not the one before it. */
	if (model.writes == 1)
		stall_once(BEFORE_READING);
	count_to(model.now + READ_TICKS);
	model.sampled = model.now;
	return ((uint32_t)model.now);
}

void
smlm_alif_hp_compare_set(uint32_t count)
{
	model.writes++;
	if (model.writes > WRITES_BOUND) {
		fail("compare writes in one settling, more than",
		    WRITES_BOUND);
		exit(1);
	}
	/* A deadline is taken between a reading and the write after it. */
	if (model.took == NEVER && timer.deadline == NEVER)
		model.took = model.sampled;
	stall_once(BEFORE_WRITE);
	/* A write waits for the one before it. */
	if (model.writing)
		count_to(model.effect_at);
	model.written = count;
	model.writing = true;
	model.effect_at = model.now + EFFECT_TICKS;
	count_to(model.now + WRITE_TICKS);
}

void
smlm_alif_hp_compare_event_clear(void)
{
	model.clears++;
	count_to(model.now + WRITE_TICKS);
	model.event = false;
}

/* The counter at a time, a compare a period away, and nothing due. */
static void
begin(const char *case_name, uint64_t time)
{
	name = case_name;
	model = (model_t){ .now = time, .compare = (uint32_t)time };
	timer = (smlm_alif_hp_timer_t){ .time = time, .deadline = NEVER };
}

/*
 * One settling, with what holds after each: the compare to come within half
 * a period, and the accesses it may make.
 */
static bool
settle(void)
{
	uint32_t stalls = model.stall_at != NO_STALL ? 1 : 0;
	bool taken;

	model.reads = model.writes = model.clears = 0;
	model.took = NEVER;
	taken = smlm_alif_hp_timer_settle(&timer);
	if (model.clears != 1 || model.writes > 1 + stalls ||
	    model.reads > 2 + stalls)
		fail("register accesses", (uint64_t)model.clears +
		    model.writes + model.reads);
	count_to(model.now + EFFECT_TICKS);
	if (!model.event && until_match() > HALF)
		fail("the compare left is ahead by", until_match());
	return (taken);
}

/*
 * Lets the compare's events settle until one takes the deadline or a time
 * comes; returns the reading that took it, or NEVER.
 */
static uint64_t
taken_by(uint64_t bound)
{
	while (model.now < bound) {
		uint64_t next = model.event ? model.now :
		    model.now + until_match();

		if (next > bound)
			next = bound;
		count_to(next);
		if (!model.event)
			continue;
		count_to(model.now + ENTRY_TICKS);
		if (settle())
			return (model.took);
	}
	return (NEVER);
}

/* From the deadline to the reading that takes it, at most. */
#define	LATE_TICKS	(DELTA + EFFECT_TICKS + ENTRY_TICKS + WRITE_TICKS + \
	READ_TICKS)

/* The deadline is taken at its time, and at no settling before. */
static void
expect_taken(uint64_t deadline, bool taken)
{
	uint64_t at = taken ? model.took : taken_by(deadline + 3 * PERIOD);

	if (at == NEVER)
		fail("never taken, a deadline at", deadline);
	else if (at < deadline)
		fail("taken early by", deadline - at);
	else if (at > deadline + LATE_TICKS + model.stall)
		fail("taken late by", at - deadline);
}

static void
test_form(void)
{
	static const struct {
		uint64_t	last, distance;
	} cases[] = {
		{ 5 * PERIOD + 100, 1000 },	/* in the same period */
		{ 5 * PERIOD - 100, 1000 },	/* past the wrap */
		{ 5 * PERIOD + 100, 0 },
		{ 5 * PERIOD + 100, PERIOD - 1 },
	};

	name = "form";
	for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
		uint64_t want = cases[i].last + cases[i].distance;
		uint64_t got = smlm_alif_hp_timer_form(cases[i].last,
		    (uint32_t)want);

		if (got != want)
			fail("a reading formed", got);
	}
}

/* A deadline passed, and one passed a period ago: both at once. */
static void
test_passed(void)
{
	begin("passed", 3 * PERIOD);
	timer.deadline = model.now - 1;
	if (!settle())
		fail("not taken at once", 0);
	timer.deadline = model.now - PERIOD - 1;
	if (!settle())
		fail("not taken at once", 1);
	if (settle())
		fail("taken twice", 0);
}

/* A deadline nearer than the delta: at the event, not at the settling. */
static void
test_near(void)
{
	begin("near", 7 * PERIOD + 1000);
	timer.deadline = model.now + DELTA / 2;
	if (settle())
		fail("taken by the settling that set it", 0);
	else
		expect_taken(7 * PERIOD + 1000 + DELTA / 2, false);
}

/* Within half a period on each side of a wrap, and past several. */
static void
test_ahead(void)
{
	static const uint64_t distances[] = {
		100000, 300000, HALF - 1, HALF, HALF + 1, PERIOD + 77,
		3 * PERIOD + HALF + 5,
	};

	for (size_t i = 0; i < sizeof distances / sizeof distances[0]; i++) {
		begin("ahead", 2 * PERIOD - 200000);
		timer.deadline = model.now + distances[i];
		expect_taken(timer.deadline, settle());
	}
}

/* With no deadline nothing is taken and the time loses no period. */
static void
test_never(void)
{
	begin("never", PERIOD - 50);
	if (settle() || taken_by(9 * PERIOD) != NEVER)
		fail("taken", 0);
	if (smlm_alif_hp_timer_now(&timer) != model.now)
		fail("the time is off by", timer.time - model.now);
}

/* A deadline moved to before the compare, and away from one. */
static void
test_moved(void)
{
	uint64_t at;

	begin("moved nearer", 4 * PERIOD);
	timer.deadline = model.now + 1000000;
	(void)settle();
	at = timer.deadline = model.now + 5000;
	expect_taken(at, settle());

	begin("moved away", 4 * PERIOD);
	timer.deadline = model.now + 1000;
	(void)settle();
	count_to(model.now + 2000);
	at = timer.deadline = model.now + 1000000;
	expect_taken(at, settle());
}

/*
 * A new deadline set at each phase of the old one's event: before the
 * settling, at each point in it, and after.
 */
static void
test_moved_at_event(void)
{
	static const uint32_t distances[] = { DELTA / 2, 5000 };

	for (size_t i = 0; i < sizeof distances / sizeof distances[0]; i++)
		for (uint32_t phase = 0; phase <= DELTA; phase++) {
			uint64_t old, at;

			begin("moved at its event", 4 * PERIOD);
			old = timer.deadline = model.now + 1000;
			(void)settle();
			count_to(old + 20 - phase);
			at = timer.deadline = model.now + distances[i];
			expect_taken(at, settle());
		}
}

/*
 * A deadline at each distance around the ones a settling overtakes, across
 * a wrap; the model then runs with no other call.
 */
static void
test_every_distance(void)
{
	for (uint32_t distance = 0; distance <= 3 * DELTA; distance++) {
		uint64_t at;

		begin("every distance", PERIOD - DELTA);
		at = timer.deadline = model.now + distance;
		expect_taken(at, settle());
		if (taken_by(model.now + 3 * PERIOD) != NEVER)
			fail("taken again, distance", distance);
		if (smlm_alif_hp_timer_now(&timer) != model.now)
			fail("the time is off, distance", distance);
	}
}

/*
 * A settling stalled for each time around the compare it writes: before
 * the write, so that the counter can pass the compare before the write
 * takes effect, and before the reading after it.
 */
static void
test_stalled(void)
{
	static const int places[] = { BEFORE_WRITE, BEFORE_READING };

	for (size_t i = 0; i < sizeof places / sizeof places[0]; i++)
		for (uint32_t stall = 0; stall <= 3 * DELTA; stall++) {
			uint64_t at;

			begin("stalled", PERIOD - DELTA);
			model.stall = stall;
			model.stall_at = places[i];
			at = timer.deadline = model.now + DELTA;
			expect_taken(at, settle());
		}
}

int
main(void)
{
	test_form();
	test_passed();
	test_near();
	test_ahead();
	test_never();
	test_moved();
	test_moved_at_event();
	test_every_distance();
	test_stalled();
	return (failures == 0 ? 0 : 1);
}
