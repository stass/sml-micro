/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A receive with a deadline and a sleep, in logical time: images written by
 * hand, whose processes make an instant and wait for it, run by the
 * engine's own entries on a clock that the test moves to the wake time each run
 * returns, and what each process's frame holds while it waits and at its end.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "cleanup_fuel.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "peers.h"
#include "period.h"
#include "process_block.h"
#include "scheduler.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_sched.h"
#include "smlm_timer_vectors.h"
#include "smlmicro.h"
#include "timed_programs.h"
#include "timers.h"
#include "unit.h"

#ifdef SMLM_TIMERS_COUNTED
smlm_timers_work_t smlm_timers_work;
#endif

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
/* The prices of a step that waits or times out, and of one that takes a word. */
#define	EMPTY_PRICE	1u
#define	TAKE_PRICE	3u
#define	TRANCHE		SMLM_SCHED_TIMER_TRANCHE

/* A token, which names no target: any word does. */
#define	TOKEN		0xDEADBEEFu
#define	CANARY		0x5A5Au

/* ------------------------------------------------- the specified tables */

/* DUE at every clock value, duration and tick rate of the table. */
static void
test_instants(smlm_unit_t *unit)
{
	uint32_t ran = 0;

	for (uint32_t i = 0; i < COUNT(smlm_timer_instant); i++) {
		const smlm_timer_instant_t *row = &smlm_timer_instant[i];
		const uint32_t want[] = { (uint32_t)row->at,
		    (uint32_t)(row->at >> 32), (uint32_t)row->us,
		    (uint32_t)(row->us >> 32), (uint32_t)row->at,
		    (uint32_t)(row->at >> 32) };
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		host_t h;

		/* An engine at the end of its time runs nothing. */
		if (row->clock == SMLM_CLOCK_END)
			continue;
		ran++;
		function(&p, 6, WORD, 32);
		pair_in(&p, 0, row->us);
		pair_in(&p, 2, row->us);
		smlm_op_due(&p.code, 4, 0);
		smlm_op_due(&p.code, 0, 0);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, row->hz, 0);
		(void)run_out(unit, &h, row->clock, GRANT, &spent);
		SMLM_CHECK(unit, returned(&h, 0) && holds(&h, 0, want, 6));
		host_close(&h);
	}
	SMLM_CHECK(unit, ran > 0);
}

/*
 * What the receive does by the head of its ring, the clock and the deadline, as
 * the table says; one that waits leaves its frame as it was and the wake time
 * at its deadline, and one that does not leaves no wake time.
 */
static void
test_receive_table(smlm_unit_t *unit)
{
	for (uint32_t i = 0; i < COUNT(smlm_timer_receive); i++) {
		const smlm_timer_receive_t *row = &smlm_timer_receive[i];
		const uint32_t waits[] = { (uint32_t)row->deadline,
		    (uint32_t)(row->deadline >> 32), TOKEN, 0, 0, CANARY };
		static const uint32_t takes[] = { 1, 7, 0, 0, 0, CANARY };
		static const uint32_t times_out[] = { 0, 0, 0, 0, 0, CANARY };
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		uint64_t wake;
		host_t h;

		function(&p, 7, WORD, 32);
		if (row->head != 0)
			send_word(&p, 0, 7);
		pair_in(&p, 0, row->deadline);
		word_in(&p, 2, TOKEN);
		word_in(&p, 5, CANARY);
		smlm_op_recvby(&p.code, 0, WORD);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		wake = run_out(unit, &h, row->clock, GRANT, &spent);
		switch (row->does) {
		case SMLM_TIMER_WAITS:
			SMLM_CHECK(unit, !returned(&h, 0) &&
			    holds(&h, 0, waits, 6));
			SMLM_CHECK(unit, wake == (row->deadline <
			    SMLM_CLOCK_END ? row->deadline : SMLM_CLOCK_END));
			break;
		case SMLM_TIMER_TAKES:
			SMLM_CHECK(unit, returned(&h, 0) &&
			    holds(&h, 0, takes, 6));
			SMLM_CHECK(unit, wake == SMLM_NEVER);
			break;
		case SMLM_TIMER_TIMES_OUT:
			SMLM_CHECK(unit, returned(&h, 0) &&
			    holds(&h, 0, times_out, 6));
			SMLM_CHECK(unit, wake == SMLM_NEVER);
			break;
		}
		host_close(&h);
	}
}

/* ------------------------------------------------- a message and a deadline */

#define	RECEIVER_SLOTS	7u
#define	SENDER_SLOTS	7u

/* Waits for a word until deadline ticks from now, in slots 0 to 4. */
static void
wait_for(program_t *p, uint64_t deadline)
{
	pair_in(p, 0, deadline);
	smlm_op_due(&p->code, 0, 0);
	word_in(p, 2, TOKEN);
	smlm_op_recvby(&p->code, 0, WORD);
}

static void
receiver(program_t *p, uint64_t deadline)
{
	function(p, RECEIVER_SLOTS, WORD, 32);
	word_in(p, 5, CANARY);
	wait_for(p, deadline);
	smlm_op_ret(&p->code, 0, 1);
}

/* Sends 7 to service once at ticks have passed. */
static void
sender(program_t *p, uint64_t at, uint32_t service)
{
	function(p, SENDER_SLOTS, WORD, 32);
	wait_for(p, at);
	send_word(p, service, 7);
	smlm_op_ret(&p->code, 0, 1);
}

/*
 * A message sent before, at and after the deadline, with the sender's slot
 * first and last, where the host comes at each wake time, and where it comes
 * once, after both.  When one observation makes both due, both processes are
 * ready before either runs: a receiver whose turn is first finds nothing, and
 * one whose turn follows the sender's takes a message that was sent after its
 * deadline was delivered.  The fuel and the outcome are the same on every grant
 * and in single step.
 */
static void
test_race(smlm_unit_t *unit)
{
	enum { DEADLINE = 5 };
	static const uint32_t taken[] = { 1, 7, 0, 0, 0, CANARY };
	static const uint32_t none[] = { 0, 0, 0, 0, 0, CANARY };

	for (uint32_t at = 4; at <= 6; at++)
		for (uint32_t first = 0; first < 2; first++)
			for (uint32_t late = 0; late <= 100; late += 100) {
				const bool takes = late != 0 ||
				    at == DEADLINE ? first != 0 : at < DEADLINE;
				program_t p = { .code.size = 0 };
				uint32_t all = 0;

				if (first != 0)
					sender(&p, at, 1);
				receiver(&p, DEADLINE);
				if (first == 0)
					sender(&p, at, 0);
				for (uint32_t grant = 60; grant > 0; grant--) {
					uint32_t spent;
					host_t h;

					host_open(unit, &h, &p, TICK_HZ,
					    grant % 2 == 0 ? 0 :
					    SMLM_OPTION_SINGLE_STEP);
					spent = run_through(unit, &h, 0, late,
					    grant == 60 ? GRANT : grant);
					if (all == 0)
						all = spent;
					SMLM_CHECK_EQ(unit, spent, all);
					SMLM_CHECK(unit, returned(&h, 0) &&
					    returned(&h, 1));
					SMLM_CHECK(unit, holds(&h, first,
					    takes ? taken : none,
					    COUNT(taken)));
					host_close(&h);
				}
			}
}

/* ------------------------------------------------------- after the wait */

/* Waits until 100, a word comes at 5, and then waits with no deadline. */
static void
open_after_taking(smlm_unit_t *unit, host_t *h, uint64_t *wake)
{
	static const uint32_t took[] = { 1, 7, 0, 0, 0, CANARY };
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;

	function(&p, RECEIVER_SLOTS, WORD, 32);
	word_in(&p, 5, CANARY);
	wait_for(&p, 100);
	smlm_op_recv(&p.code, 0, WORD);
	smlm_op_ret(&p.code, 0, 1);
	sender(&p, 5, 0);
	host_open(unit, h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, h, 0, GRANT, &spent) == 5);
	*wake = run_out(unit, h, 5, GRANT, &spent);
	SMLM_CHECK(unit, holds(h, 0, took, COUNT(took)) && !returned(h, 0));
}

/* The step that takes a message takes its deadline out: no wake time stays. */
static void
test_taken_disarms(smlm_unit_t *unit)
{
	uint64_t wake;
	host_t h;

	open_after_taking(unit, &h, &wake);
	SMLM_CHECK(unit, wake == SMLM_NEVER);
	host_close(&h);
}

/* The deadline of a wait that is over does not wake the next one. */
static void
test_next_wait(smlm_unit_t *unit)
{
	uint32_t spent = 0;
	uint64_t wake;
	host_t h;

	open_after_taking(unit, &h, &wake);
	(void)run_out(unit, &h, 100, GRANT, &spent);
	SMLM_CHECK_EQ(unit, spent, 0);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == TRANCHE);
	host_close(&h);
}

/* A wait after a timeout, and a third after a message, have their own times. */
static void
test_waits_in_a_row(smlm_unit_t *unit)
{
	static const uint32_t none[] = { 0, 0, 0, 0, 0, CANARY };
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	function(&p, RECEIVER_SLOTS, WORD, 32);
	word_in(&p, 5, CANARY);
	wait_for(&p, 3);
	wait_for(&p, 10);
	wait_for(&p, 20);
	smlm_op_ret(&p.code, 0, 1);
	sender(&p, 9, 0);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 3);
	/* The next deadline counts from the clock value that ended the first. */
	SMLM_CHECK(unit, run_out(unit, &h, 3, GRANT, &spent) == 9);
	SMLM_CHECK(unit, frame_of(&h, 0)[0] == 13);
	/* The message comes at 9; the third wait is until 29, past 13. */
	SMLM_CHECK(unit, run_out(unit, &h, 9, GRANT, &spent) == 29);
	SMLM_CHECK(unit, frame_of(&h, 0)[0] == 29 && frame_of(&h, 0)[3] == 0);
	SMLM_CHECK(unit, run_out(unit, &h, 29, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0) && holds(&h, 0, none, COUNT(none)));
	host_close(&h);
}

/*
 * The end of the engine's time: the instant after the longest duration is that
 * end, which never comes for a wait, and a message still does.
 */
static void
test_end_of_time(smlm_unit_t *unit)
{
	static const uint32_t took[] = { 1, 7, 0, 0, 0, CANARY };
	program_t p = { .code.size = 0 };
	uint32_t spent = 0, before;
	smlm_result_t r;
	host_t h;

	receiver(&p, UINT64_MAX);
	sender(&p, 1u << 20, 0);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 1u << 20);
	SMLM_CHECK(unit, frame_of(&h, 0)[0] == UINT32_MAX &&
	    frame_of(&h, 0)[1] == (uint32_t)(SMLM_CLOCK_END >> 32));
	SMLM_CHECK(unit, run_out(unit, &h, 1u << 20, GRANT, &spent) ==
	    SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0) && holds(&h, 0, took, COUNT(took)));
	host_close(&h);

	p = (program_t){ .code.size = 0 };
	receiver(&p, UINT64_MAX);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == SMLM_CLOCK_END);
	before = spent;
	SMLM_CHECK(unit, run_out(unit, &h, SMLM_CLOCK_END - 1, GRANT,
	    &spent) == SMLM_CLOCK_END);
	SMLM_CHECK_EQ(unit, spent, before);
	h.clock = UINT64_MAX;
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_ENDED && r.spent == 0);
	SMLM_CHECK(unit, !returned(&h, 0));
	host_close(&h);
}

/* ------------------------------------------------------------ the costs */

/* Makes the process of slot 0 ready with nothing in its ring. */
static void
wake_for_nothing(const host_t *h)
{
	const smlm_peers_t *peers = smlm_engine_peers(h->e, 0);

	(void)smlm_sched_wake(peers->sched, peers->app, 0);
}

/*
 * A wait costs the least of a step, and nothing while it lasts; taken up again
 * with the same instant, that and one comparison: no match is played, and the
 * first due time is read by the run alone.  A timeout costs its tranche, which
 * takes the entry out, and the least of a step.
 */
static void
test_costs(smlm_unit_t *unit)
{
	static const uint32_t before[] = { 5, 0, TOKEN, 0, 0, CANARY };
	/* Four constants of two instructions each, and the DUE. */
	const uint32_t made = 2 * 4 + 4;
	const uint32_t ret = 4 + CLEANUP_FUEL(0);
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	receiver(&p, 5);
	host_open(unit, &h, &p, TICK_HZ, 0);
#ifdef SMLM_TIMERS_COUNTED
	smlm_timers_work = (smlm_timers_work_t){ 0 };
#endif
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 5);
	SMLM_CHECK_EQ(unit, spent, made + EMPTY_PRICE);
#ifdef SMLM_TIMERS_COUNTED
	/* One entry in one app slot: no other to play against. */
	SMLM_CHECK_EQ(unit, smlm_timers_work.matches, 0);
	/*
	 * The arming reads the first due time, to settle the source; the run,
	 * at an observation before and after the turn and for its wake time.
	 */
	SMLM_CHECK_EQ(unit, smlm_timers_work.reads, 1 + 3);
#endif
	for (uint32_t i = 0; i < 3; i++) {
		SMLM_CHECK(unit, holds(&h, 0, before, COUNT(before)));
		wake_for_nothing(&h);
		spent = 0;
#ifdef SMLM_TIMERS_COUNTED
		smlm_timers_work = (smlm_timers_work_t){ 0 };
#endif
		SMLM_CHECK(unit, run_out(unit, &h, 1 + i, GRANT, &spent) == 5);
		SMLM_CHECK_EQ(unit, spent, EMPTY_PRICE);
#ifdef SMLM_TIMERS_COUNTED
		SMLM_CHECK_EQ(unit, smlm_timers_work.matches, 0);
		SMLM_CHECK_EQ(unit, smlm_timers_work.reads, 3);
#endif
	}
	spent = 0;
	SMLM_CHECK(unit, run_out(unit, &h, 5, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, spent, TRANCHE + EMPTY_PRICE + ret);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == TRANCHE);
	host_close(&h);

	/* A deadline that has come on entry: no entry, no tranche, no wait. */
	p = (program_t){ .code.size = 0 };
	receiver(&p, 0);
	host_open(unit, &h, &p, TICK_HZ, 0);
	spent = 0;
	SMLM_CHECK(unit, run_out(unit, &h, 9, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, spent, made + EMPTY_PRICE + ret);
	SMLM_CHECK(unit, returned(&h, 0));
	host_close(&h);
}

/* ------------------------------------------------------------ a sleep */

#define	SLEEP_PRICE	3u
#define	SLEEPER_SLOTS	8u

/* Waits until the clock has gone past us ticks from now, in slots 0 and 1. */
static void
sleep_past(program_t *p, uint64_t us)
{
	pair_in(p, 0, us);
	smlm_op_due(&p->code, 0, 0);
	smlm_op_sleep(&p->code, 0);
}

/* A pause of us microseconds, as the Basis makes one. */
static void
pause_for(program_t *p, uint64_t us)
{
	sleep_past(p, 0);
	sleep_past(p, us);
}

/* A function whose class has no mailbox. */
static void
without_mailbox(program_t *p, uint32_t slots)
{
	function(p, slots, WORD, 32);
	p->classes[p->class_count - 1].mailbox = 0;
	p->classes[p->class_count - 1].mailbox_bytes = 0;
}

/*
 * A sleep ends only at a clock later than its instant, and one that waits has
 * its wake time at the first such, with its instant and its slots as they were,
 * and costs its price each time that it is tried.
 */
static void
test_sleep_table(smlm_unit_t *unit)
{
	static const struct {
		uint64_t	clock, instant, wake;
	} rows[] = {
		{ 5, 0, SMLM_NEVER }, { 5, 4, SMLM_NEVER }, { 5, 5, 6 },
		{ 5, 6, 7 }, { 0, 0, 1 }, { 0, 1ull << 32, (1ull << 32) + 1 },
		{ 5, SMLM_CLOCK_END - 2, SMLM_CLOCK_END - 1 },
		{ 5, SMLM_CLOCK_END - 1, SMLM_CLOCK_END },
		{ 5, SMLM_CLOCK_END, SMLM_CLOCK_END },
		{ SMLM_CLOCK_END - 1, UINT64_MAX, SMLM_CLOCK_END },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		const uint32_t want[] = { (uint32_t)rows[i].instant,
		    (uint32_t)(rows[i].instant >> 32), CANARY };
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		host_t h;

		without_mailbox(&p, SLEEPER_SLOTS);
		pair_in(&p, 0, rows[i].instant);
		word_in(&p, 2, CANARY);
		smlm_op_sleep(&p.code, 0);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		SMLM_CHECK(unit, run_out(unit, &h, rows[i].clock, GRANT,
		    &spent) == rows[i].wake);
		SMLM_CHECK(unit, holds(&h, 0, want, COUNT(want)));
		SMLM_CHECK(unit, returned(&h, 0) ==
		    (rows[i].wake == SMLM_NEVER));
		if (rows[i].wake != SMLM_NEVER) {
			SMLM_CHECK_EQ(unit, spent, 6 + SLEEP_PRICE);
			spent = 0;
			wake_for_nothing(&h);
			SMLM_CHECK(unit, run_out(unit, &h, rows[i].clock,
			    GRANT, &spent) == rows[i].wake);
			SMLM_CHECK_EQ(unit, spent, SLEEP_PRICE);
		}
		host_close(&h);
	}
}

/*
 * A pause is counted from a reading made after it began: the clock stood at 0
 * when the turn started and is read next at 4, so a pause of 3 is over at 8.
 */
static void
test_pause_not_early(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	without_mailbox(&p, SLEEPER_SLOTS);
	pause_for(&p, 3);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 1);
	SMLM_CHECK(unit, run_out(unit, &h, 4, GRANT, &spent) == 8);
	SMLM_CHECK(unit, run_out(unit, &h, 7, GRANT, &spent) == 8);
	SMLM_CHECK(unit, !returned(&h, 0));
	SMLM_CHECK(unit, run_out(unit, &h, 8, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0));
	host_close(&h);
}

/*
 * Three messages come at 2 to a process that sleeps past 9: they wait in its
 * ring in their order, a fourth finds the ring full, and none ends the sleep.
 */
static void
test_messages_during_sleep(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	const smlm_mailbox_t *ring;
	uint32_t spent = 0;
	host_t h;

	function(&p, 20, WORD, 48);
	sleep_past(&p, 9);
	for (uint32_t i = 0; i < 3; i++)
		smlm_op_recv(&p.code, 4 + 4 * i, WORD);
	smlm_op_ret(&p.code, 0, 1);
	function(&p, 12, WORD, 32);
	wait_for(&p, 2);
	for (uint32_t i = 0; i < 4; i++) {
		send_word(&p, 0, 7 + i);
		smlm_op_mov(&p.code, 8 + i, 6);
	}
	smlm_op_ret(&p.code, 0, 1);
	p.classes[0].stack_bytes = p.classes[1].stack_bytes = 160;
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 2);
	SMLM_CHECK(unit, run_out(unit, &h, 2, GRANT, &spent) == 10);
	ring = &smlm_engine_peers(h.e, 0)->slots[0].inbox->mailbox;
	SMLM_CHECK_EQ(unit, ring->messages, 3 * 4);
	SMLM_CHECK(unit, returned(&h, 1) && !returned(&h, 0));
	SMLM_CHECK_EQ(unit, frame_of(&h, 1)[10], SMLM_ISA_SEND_OUTCOME_SENT);
	SMLM_CHECK_EQ(unit, frame_of(&h, 1)[11], SMLM_ISA_SEND_OUTCOME_FULL);
	SMLM_CHECK(unit, run_out(unit, &h, 10, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0));
	for (uint32_t i = 0; i < 3; i++)
		SMLM_CHECK_EQ(unit, frame_of(&h, 0)[4 + 4 * i], 7 + i);
	host_close(&h);
}

/*
 * One process sleeps past 5 and one counts without an end: the count goes on
 * while the other sleeps, and the sleeper has ended once the clock has gone
 * past, however the fuel is divided.
 */
static void
test_sleeper_beside_busy(smlm_unit_t *unit)
{
	for (uint32_t grant = 40; grant <= 4000; grant *= 10) {
		program_t p = { .code.size = 0 };
		smlm_label_t again;
		uint32_t counted = 0;
		smlm_result_t r;
		host_t h;

		without_mailbox(&p, SLEEPER_SLOTS);
		sleep_past(&p, 5);
		smlm_op_ret(&p.code, 0, 1);
		without_mailbox(&p, 4);
		word_in(&p, 0, 0);
		word_in(&p, 1, 1);
		again = smlm_asm_here(&p.code);
		smlm_op_add(&p.code, 0, 1);
		smlm_op_jmp(&p.code, again);
		host_open(unit, &h, &p, TICK_HZ, 0);
		for (h.clock = 0; h.clock <= 5; h.clock++) {
			for (uint32_t i = 0; i < 4000 / grant; i++) {
				r = smlm_run(h.e, grant, SMLM_NEVER);
				SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT);
			}
			SMLM_CHECK(unit, !returned(&h, 0));
			SMLM_CHECK(unit, frame_of(&h, 1)[0] > counted);
			counted = frame_of(&h, 1)[0];
		}
		for (uint32_t i = 0; i < 4000 / grant; i++)
			(void)smlm_run(h.e, grant, SMLM_NEVER);
		SMLM_CHECK(unit, returned(&h, 0) && !returned(&h, 1));
		host_close(&h);
	}
}

/*
 * A process that starts in the slot of one that ended asleep, whose due time
 * still stands: it sleeps its own time, and the wake that is left over ends
 * nothing.
 */
static void
test_sleep_after_restart(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	smlm_process_block_t block;
	const smlm_peers_t *peers;
	uint32_t spent = 0;
	host_t h;
	void *base;

	without_mailbox(&p, SLEEPER_SLOTS);
	sleep_past(&p, 5);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	peers = smlm_engine_peers(h.e, 0);
	base = peers->slots[0].process;
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 6);
	/* As a stop from outside leaves it, asleep, its cleanup done. */
	smlm_process_slot_end(&peers->slots[0],
	    (smlm_call_t){ .result = SMLM_ISA_RESULT_RETURNED });
	SMLM_CHECK(unit, !smlm_peers_clean(peers, 0,
	    smlm_engine_app(h.e, 0)));
	SMLM_CHECK(unit, smlm_process_block(&p.classes[0], SMLM_EXCHANGE_LIMIT,
	    &block) && smlm_process_block_begin(&block, base, &p.classes[0],
	    smlm_engine_app(h.e, 0), peers, 0).started);
	(void)smlm_sched_wake(peers->sched, 0, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 3, GRANT, &spent) == 9);
	SMLM_CHECK(unit, run_out(unit, &h, 6, GRANT, &spent) == 9);
	SMLM_CHECK(unit, peers->slots[0].process != NULL);
	SMLM_CHECK(unit, run_out(unit, &h, 9, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0));
	host_close(&h);
}

/* ------------------------------------------------- faults and admission */

/* A string of one byte, whatever slot 3 holds, in slots 0 to 2. */
static void
string_in(program_t *p)
{
	word_in(p, 0, 8);
	smlm_op_build(&p->code, 0, 0);
	smlm_op_put(&p->code, 3, 7);
	smlm_op_seal(&p->code, 0);
}

/*
 * The order of a receive's tests: the descriptor before the ring, so before a
 * deadline that has passed; an empty ring before a build that is open; and a
 * message that finds one, or no room, faults, also past the deadline.  A process
 * that faults after a wait leaves no wake time.
 */
static void
test_faults(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	 named;		/* the descriptor */
		bool		 build;		/* one is open */
		uint32_t	 heap;
		uint64_t	 deadline;
		uint32_t	 sent;		/* when a string comes, or 0 */
		smlm_isa_fault_t fault;		/* or 0: it returns */
	} rows[] = {
		{ WORD, false, 512, 0, 0, SMLM_ISA_FAULT_BAD_MESSAGE },
		{ WORD, false, 512, 9, 0, SMLM_ISA_FAULT_BAD_MESSAGE },
		{ BYTES, true, 512, 0, 0, 0 },
		{ BYTES, true, 512, 9, 0, 0 },
		{ BYTES, true, 512, 9, 5, SMLM_ISA_FAULT_BOUNDS },
		{ BYTES, true, 512, 9, 9, SMLM_ISA_FAULT_BOUNDS },
		{ BYTES, false, 64, 9, 0, 0 },
		{ BYTES, false, 64, 9, 5, SMLM_ISA_FAULT_HEAP_LIMIT },
		{ BYTES, false, 64, 9, 9, SMLM_ISA_FAULT_HEAP_LIMIT },
		{ BYTES, false, 512, 9, 5, 0 },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		/* Its slot is after the sender's, which so runs first. */
		const uint32_t receives = rows[i].sent != 0;
		program_t p = { .code.size = 0 };
		host_t h;

		if (rows[i].sent != 0) {
			function(&p, 7, WORD, 32);
			wait_for(&p, rows[i].sent);
			string_in(&p);
			word_in(&p, 4, receives);
			smlm_op_sends(&p.code, 4, 0, BYTES);
			smlm_op_ret(&p.code, 0, 1);
		}
		function(&p, 7, BYTES, 128);
		p.classes[receives].heap_space_bytes = rows[i].heap;
		if (rows[i].build) {
			word_in(&p, 0, 8);
			smlm_op_build(&p.code, 0, 0);
		} else if (rows[i].heap == 512) {
			smlm_op_reserve(&p.code, BYTES_WORDS);
		}
		pair_in(&p, 0, rows[i].deadline);
		smlm_op_due(&p.code, 0, 0);
		smlm_op_recvby(&p.code, 0, rows[i].named);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		(void)run_through(unit, &h, 0, 0, GRANT);
		if (rows[i].fault != 0 ? !faulted(&h, receives,
		    rows[i].fault) : !returned(&h, receives) ||
		    frame_of(&h, receives)[0] != receives)
			smlm_unit_fail(unit, __FILE__, __LINE__, "fault");
		SMLM_CHECK(unit, h.clock == (rows[i].sent != 0 ?
		    rows[i].sent : rows[i].fault == 0 ? rows[i].deadline :
		    0));
		host_close(&h);
	}
}

/*
 * A receive whose message and origin fit the frame and whose outcome does not:
 * the image is refused, so no step writes past a frame.
 */
static void
test_outcome_in_frame(smlm_unit_t *unit)
{
	for (uint32_t slots = 5; slots <= 6; slots++) {
		program_t p = { .code.size = 0 };
		bool loaded = false;
		host_t h;

		function(&p, slots, WORD, 32);
		smlm_op_recvby(&p.code, 1, WORD);
		smlm_op_ret(&p.code, 0, 0);
		host_load(unit, &h, &p, TICK_HZ, 0, &loaded);
		SMLM_CHECK_EQ(unit, loaded, slots == 6);
		host_close(&h);
	}
}

/* ------------------------------------------------ the specified mailbox */

/*
 * The steps that spec/mailbox gives a receive whose deadline has passed and
 * whose token names no target that waits, on each ring of messages of one unit
 * and of two: what it takes, or that it times out, and the ring it leaves.
 */
static void
test_mailbox_steps(smlm_unit_t *unit)
{
	for (uint32_t i = 0; i < COUNT(smlm_timer_step); i++) {
		const smlm_timer_step_t *row = &smlm_timer_step[i];
		const smlm_mailbox_t *ring;
		program_t p = { .code.size = 0 };
		smlm_label_t stays;
		uint32_t left = 0;
		smlm_mailbox_head_t head;
		host_t h;

		function(&p, 8, BYTES, 128);
		word_in(&p, 3, 0);
		for (const char *m = row->ring; *m != '\0'; m++) {
			/* A string of no byte fills a unit, one of 16 two. */
			word_in(&p, 0, *m == '1' ? 0 : 128);
			smlm_op_build(&p.code, 0, 0);
			word_in(&p, 3, *m == '1' ? 0 : 128);
			smlm_op_putz(&p.code, 3);
			smlm_op_seal(&p.code, 0);
			word_in(&p, 4, 0);
			smlm_op_sends(&p.code, 4, 0, BYTES);
		}
		smlm_op_reserve(&p.code, BYTES_WORDS);
		pair_in(&p, 0, 0);
		word_in(&p, 2, TOKEN);
		smlm_op_recvby(&p.code, 0, BYTES);
		/* Stays, so that its ring does. */
		stays = smlm_asm_here(&p.code);
		smlm_op_yield(&p.code);
		smlm_op_jmp(&p.code, stays);
		host_open(unit, &h, &p, TICK_HZ, 0);
		h.clock = 9;
		(void)smlm_run(h.e, 4000, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, frame_of(&h, 0)[0], row->taken != 0);
		if (row->taken != 0)
			SMLM_CHECK_EQ(unit, frame_of(&h, 0)[3],
			    row->taken == 1 ? 0 : 128);
		ring = &smlm_engine_peers(h.e, 0)->slots[0].inbox->mailbox;
		for (const char *m = row->left; *m != '\0'; m++)
			left += *m == '1' ? 4 : 8;
		SMLM_CHECK_EQ(unit, ring->messages, left);
		if (left != 0)
			SMLM_CHECK(unit, smlm_mailbox_head(ring, &head) ==
			    SMLM_MAILBOX_MESSAGE && head.record.bytes ==
			    (row->left[0] == '1' ? 4u : 20u));
		host_close(&h);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_instants),
	SMLM_UNIT_CASE(test_receive_table),
	SMLM_UNIT_CASE(test_race),
	SMLM_UNIT_CASE(test_taken_disarms),
	SMLM_UNIT_CASE(test_next_wait),
	SMLM_UNIT_CASE(test_waits_in_a_row),
	SMLM_UNIT_CASE(test_end_of_time),
	SMLM_UNIT_CASE(test_costs),
	SMLM_UNIT_CASE(test_sleep_table),
	SMLM_UNIT_CASE(test_pause_not_early),
	SMLM_UNIT_CASE(test_messages_during_sleep),
	SMLM_UNIT_CASE(test_sleeper_beside_busy),
	SMLM_UNIT_CASE(test_sleep_after_restart),
	SMLM_UNIT_CASE(test_faults),
	SMLM_UNIT_CASE(test_outcome_in_frame),
	SMLM_UNIT_CASE(test_mailbox_steps),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
