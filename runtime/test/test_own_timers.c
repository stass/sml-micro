/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The timers that a process registers with itself: images written by hand,
 * whose processes register, cancel and receive, in logical time; the table of
 * the specified mailbox on a timer served late; and random operations against a
 * plain list.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "mailbox.h"
#include "peers.h"
#include "period.h"
#include "process_block.h"
#include "registrations.h"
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
#define	TRANCHE		SMLM_SCHED_TIMER_TRANCHE
#define	TIMER_KIND	SMLM_ISA_ORIGIN_KIND_TIMER
/* The prices of the steps on a word: a constant takes two instructions. */
#define	CONSTANT	2u
#define	TIMER_PRICE	12u
#define	TAKE_PRICE	9
#define	LEAST_PRICE	1u
#define	CANCEL_PRICE	3u
#define	RET_PRICE	4u

/* ----------------------------------------------------------- programs */

/* A function that enters a class with a mailbox of words and registrations. */
static void
registering(program_t *p, uint32_t slots, uint32_t registrations)
{
	function(p, slots, WORD, 64);
	p->classes[p->class_count - 1].registrations = registrations;
}

/*
 * A timer of us microseconds with the word value, by way of slot via: its
 * request is made in the three slots from a, the first of which becomes the
 * token.
 */
static void
timer(program_t *p, uint32_t a, uint32_t via, uint64_t us, bool repeats,
    uint32_t value)
{
	pair_in(p, a, us);
	word_in(p, a + 2, repeats);
	word_in(p, via, value);
	smlm_op_timer(&p->code, a, via, WORD);
}

/* The next message and its origin, in the four slots from a. */
static void
receive(program_t *p, uint32_t a)
{
	smlm_op_recv(&p->code, a, WORD);
}

/* The same with a deadline at the instant at, in the five slots from a. */
static void
receive_until(program_t *p, uint32_t a, uint64_t at)
{
	pair_in(p, a, at);
	word_in(p, a + 2, 0);
	smlm_op_recvby(&p->code, a, WORD);
}

/* A byte string of bytes zeros in slots 0 to 2, by way of slot 3. */
static void
zeros_in(program_t *p, uint32_t bytes)
{
	word_in(p, 0, bytes * 8);
	smlm_op_build(&p->code, 0, 0);
	word_in(p, 3, bytes * 8);
	smlm_op_putz(&p->code, 3);
	smlm_op_seal(&p->code, 0);
}

static void
yields(program_t *p, uint32_t count)
{
	while (count-- > 0)
		smlm_op_yield(&p->code);
}

/* Yields for ever. */
static void
spin(program_t *p)
{
	const smlm_label_t again = smlm_asm_here(&p->code);

	smlm_op_yield(&p->code);
	smlm_op_jmp(&p->code, again);
}

/* The first token of slot in a class of slots registration slots. */
static uint32_t
first_token(uint32_t slots, uint32_t slot)
{
	uint32_t stride = 1;

	while (stride < slots)
		stride *= 2;
	return (stride + slot);
}

static smlm_inbox_t *
inbox_at(const host_t *h, uint32_t process)
{
	return (smlm_engine_peers(h->e, 0)->slots[process].inbox);
}

/* ------------------------------------------------------------- firing */

/* One that fires once does so at its due time, a tick at least from now. */
static void
test_once(smlm_unit_t *unit)
{
	static const uint64_t durations[] = { 0, 1, 5 };

	for (uint32_t i = 0; i < COUNT(durations); i++) {
		const uint64_t due = durations[i] == 0 ? 1 : durations[i];
		const uint32_t token = first_token(2, 0);
		const uint32_t want[] = { 7, TIMER_KIND, 0, token };
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		host_t h;

		registering(&p, 8, 2);
		timer(&p, 0, 3, durations[i], false, 7);
		receive(&p, 4);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == due);
		SMLM_CHECK_EQ(unit, spent, 4 * CONSTANT + TIMER_PRICE +
		    LEAST_PRICE);
		spent = 0;
		SMLM_CHECK(unit, run_out(unit, &h, due, GRANT, &spent) ==
		    SMLM_NEVER);
		SMLM_CHECK_EQ(unit, spent, TRANCHE + TAKE_PRICE + RET_PRICE);
		SMLM_CHECK(unit, returned(&h, 0));
		SMLM_CHECK(unit, frame_of(&h, 0)[0] == token &&
		    memcmp(&frame_of(&h, 0)[4], want, sizeof(want)) == 0);
		host_close(&h);
	}
}

/*
 * What the table says of a repeating timer served late, by the engine: one
 * tranche and one delivery, with the count of its due times that have come less
 * one, and its next due time as the wake time.
 */
static void
test_late(smlm_unit_t *unit)
{
	uint32_t ran = 0;

	for (uint32_t i = 0; i < COUNT(smlm_timer_late); i++) {
		const smlm_timer_late_t *row = &smlm_timer_late[i];
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		host_t h;

		if (row->due < row->period || row->clock >= SMLM_CLOCK_END)
			continue;
		ran++;
		registering(&p, 12, 1);
		timer(&p, 0, 3, row->period, true, 7);
		receive(&p, 4);
		receive(&p, 8);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		SMLM_CHECK(unit, run_out(unit, &h, row->due - row->period,
		    GRANT, &spent) == row->due);
		spent = 0;
#ifdef SMLM_TIMERS_COUNTED
		smlm_timers_work = (smlm_timers_work_t){ 0 };
#endif
		SMLM_CHECK(unit, run_out(unit, &h, row->clock, GRANT,
		    &spent) == row->next);
#ifdef SMLM_TIMERS_COUNTED
		/* The two entries of the process, armed again once. */
		SMLM_CHECK_EQ(unit, smlm_timers_work.matches, 1);
#endif
		SMLM_CHECK_EQ(unit, spent, TRANCHE + TAKE_PRICE + LEAST_PRICE);
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == TRANCHE);
		SMLM_CHECK(unit, frame_of(&h, 0)[5] == TIMER_KIND &&
		    frame_of(&h, 0)[6] == (row->count > INT32_MAX ? INT32_MAX :
		    row->count - 1));
		host_close(&h);
	}
	SMLM_CHECK(unit, ran > 9);
}

/*
 * A process served three ticks, which cancels the timer and waits past the next
 * due time: no fourth comes, whether the host is on time or late, and the fuel
 * and the frame are the same on every grant and in single step.
 */
static void
test_every_grant(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	late;
		uint32_t	missed[3];
	} rows[] = {
		{ 0, { 0, 0, 0 } },
		{ 3, { 0, 0, 0 } },
		/* Served at 35, 65 and 95, due from 40 and from 70 on. */
		{ 25, { 2, 2, 2 } },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		program_t p = { .code.size = 0 };
		uint32_t all = 0;

		registering(&p, 16, 1);
		timer(&p, 0, 3, 10, true, 7);
		/* The first with a deadline that its tick comes before. */
		receive_until(&p, 4, 1000);
		smlm_op_mov(&p.code, 1, 7);
		receive(&p, 4);
		smlm_op_mov(&p.code, 2, 6);
		receive(&p, 4);
		smlm_op_cancel(&p.code, 0);
		receive_until(&p, 8, 2000);
		smlm_op_ret(&p.code, 0, 1);
		for (uint32_t grant = 60; grant > 0; grant--) {
			const uint32_t *frame;
			uint32_t spent;
			host_t h;

			host_open(unit, &h, &p, TICK_HZ, grant % 2 == 0 ? 0 :
			    SMLM_OPTION_SINGLE_STEP);
			spent = run_through(unit, &h, 0, rows[i].late,
			    grant == 60 ? GRANT : grant);
			if (all == 0)
				all = spent;
			SMLM_CHECK_EQ(unit, spent, all);
			SMLM_CHECK(unit, returned(&h, 0));
			frame = frame_of(&h, 0);
			SMLM_CHECK(unit, frame[1] == rows[i].missed[0] &&
			    frame[2] == rows[i].missed[1] &&
			    frame[6] == rows[i].missed[2]);
			SMLM_CHECK(unit, frame[4] == 7 && frame[8] == 0);
			/* Three ticks and the last deadline. */
			SMLM_CHECK(unit, smlm_engine_served(h.e, 0) ==
			    4 * TRANCHE);
			host_close(&h);
		}
	}
}

/*
 * Ticks that come while one waits in the ring merge into its one marker, whose
 * age counts from the first of them.
 */
static void
test_merged(smlm_unit_t *unit)
{
	static const struct {
		uint64_t	clock;
		uint32_t	missed;
	} rows[] = { { 10, 0 }, { 19, 0 }, { 20, 1 }, { 35, 2 }, { 1000, 99 } };
	program_t p = { .code.size = 0 };
	smlm_inbox_t *inbox;
	smlm_firing_t firing;
	uint64_t age;
	host_t h;

	registering(&p, 4, 1);
	timer(&p, 0, 3, 10, true, 7);
	spin(&p);
	host_open(unit, &h, &p, TICK_HZ, 0);
	(void)smlm_run(h.e, 500, SMLM_NEVER);
	inbox = inbox_at(&h, 0);
	SMLM_CHECK(unit, !smlm_registrations_firing(&inbox->registrations, 0,
	    &firing));
	SMLM_CHECK(unit, !smlm_engine_oldest_item(h.e, 0, 0, &age));
	for (uint32_t i = 0; i < COUNT(rows); i++) {
		h.clock = rows[i].clock;
		(void)smlm_run(h.e, 500, SMLM_NEVER);
		SMLM_CHECK(unit, smlm_registrations_firing(
		    &inbox->registrations, 0, &firing) &&
		    firing.missed == rows[i].missed);
		SMLM_CHECK_EQ(unit, inbox->mailbox.markers, 1);
		SMLM_CHECK(unit, smlm_engine_oldest_item(h.e, 0, 0, &age) &&
		    age == rows[i].clock - 10);
	}
	SMLM_CHECK(unit, !smlm_engine_oldest_item(h.e, 0, 1, &age));
	SMLM_CHECK(unit, !smlm_engine_oldest_item(h.e, 1, 0, &age));
	/* 19 found nothing due. */
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 4 * TRANCHE);
	host_close(&h);
}

/* ------------------------------------------------------ a long message */

#define	TEXT_BYTES	(SMLM_IMAGE_GREATEST_MESSAGE_LIMIT - 4u)

/* One descriptor, of a text: its table and its figures. */
static const uint32_t text_schema[] = { 1, 4,
    3 | 1 << 8 | (TEXT_BYTES / 4 + 3) << 16, 4 | 508 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_STRING << 16 };

/*
 * A process that makes a text, whose last byte is no ASCII where bad, registers
 * it, and then uses what a walk may leave pending: it registers and sends the
 * text again, reserves room and receives it.  Slot 7 changes in the last step
 * before the first registration.
 */
static void
long_message(program_t *p, uint32_t registrations, bool bad)
{
	*p = (program_t){ .schemas = text_schema,
	    .schema_words = COUNT(text_schema),
	    .limit = SMLM_IMAGE_GREATEST_MESSAGE_LIMIT };
	function(p, 14, 0, 300);
	p->classes[0].heap_space_bytes = 1024;
	p->classes[0].registrations = registrations;
	word_in(p, 0, 8 * TEXT_BYTES);
	smlm_op_build(&p->code, 0, 0);
	word_in(p, 3, 8 * (TEXT_BYTES - 1));
	smlm_op_putz(&p->code, 3);
	word_in(p, 3, bad ? 0x80 : 0x41);
	smlm_op_put(&p->code, 3, 7);
	smlm_op_seal(&p->code, 0);
	pair_in(p, 4, 100);
	word_in(p, 6, 0);
	word_in(p, 3, TEXT_BYTES);
	smlm_op_mov(&p->code, 7, 3);
	smlm_op_timer(&p->code, 4, 0, 0);
	pair_in(p, 4, 200);
	smlm_op_timer(&p->code, 4, 0, 0);
	word_in(p, 7, 0);
	smlm_op_sends(&p->code, 7, 0, 0);
	smlm_op_reserve(&p->code, TEXT_BYTES / 4 + 3);
	smlm_op_recv(&p->code, 8, 0);
	smlm_op_ret(&p->code, 0, 1);
}

/*
 * The registration of a message that takes several steps, with the host coming a
 * tick later for each: until the last no slot is taken and nothing is due, and
 * the duration counts from that one.  A walk that finds a bad character past its
 * first step, or no slot at its end, faults there.
 */
static void
test_long_message(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	 registrations;
		bool		 bad;
		smlm_isa_fault_t fault;		/* or 0: it registers */
	} rows[] = {
		{ 2, false, 0 },
		{ 0, false, SMLM_ISA_FAULT_QUOTA },
		{ 2, true, SMLM_ISA_FAULT_BAD_MESSAGE },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		const smlm_process_slot_t *s;
		const smlm_registrations_t *r;
		uint32_t steps = 0, spent = 0;
		smlm_result_t result = { .needed = 1 };
		program_t p;
		host_t h;

		long_message(&p, rows[i].registrations, rows[i].bad);
		host_open(unit, &h, &p, TICK_HZ, 0);
		while (frame_of(&h, 0)[7] != TEXT_BYTES)
			result = smlm_run(h.e, result.needed > 0 ?
			    result.needed : 1, SMLM_NEVER);
		s = &smlm_engine_peers(h.e, 0)->slots[0];
		r = &s->inbox->registrations;
		do {
			SMLM_CHECK(unit, r->count == 0 || !r->slots[0].open);
			SMLM_CHECK(unit, frame_of(&h, 0)[4] == 100);
			h.clock++;
			result = smlm_run(h.e, TIMER_PRICE, SMLM_NEVER);
			SMLM_CHECK_EQ(unit, result.spent, TIMER_PRICE);
		} while (++steps < 32 && s->process != NULL &&
		    frame_of(&h, 0)[4] == 100);
		SMLM_CHECK(unit, steps > 2 && steps < 32);
		if (rows[i].fault != 0) {
			SMLM_CHECK(unit, faulted(&h, 0, rows[i].fault));
		} else {
			SMLM_CHECK(unit, r->slots[0].open &&
			    r->slots[0].bytes == TEXT_BYTES + 4);
			SMLM_CHECK_EQ(unit, frame_of(&h, 0)[4],
			    first_token(2, 0));
			SMLM_CHECK(unit, run_out(unit, &h, h.clock, GRANT,
			    &spent) == steps + 100);
			SMLM_CHECK(unit, returned(&h, 0));
			SMLM_CHECK_EQ(unit, frame_of(&h, 0)[11],
			    SMLM_ISA_ORIGIN_KIND_PEER);
		}
		host_close(&h);
	}
}

/* The fuel of the same program is one figure, on every grant. */
static void
test_long_on_every_grant(smlm_unit_t *unit)
{
	uint32_t all = 0;
	program_t p;

	long_message(&p, 2, false);
	for (uint32_t grant = 40; grant > 0; grant--) {
		uint32_t spent;
		host_t h;

		host_open(unit, &h, &p, TICK_HZ, grant % 2 == 0 ? 0 :
		    SMLM_OPTION_SINGLE_STEP);
		spent = run_through(unit, &h, 0, 0, grant == 40 ? GRANT :
		    grant);
		if (all == 0)
			all = spent;
		SMLM_CHECK_EQ(unit, spent, all);
		SMLM_CHECK(unit, returned(&h, 0));
		host_close(&h);
	}
}

/* ------------------------------------------------- whose timer, and when */

/* Two processes of one app: each has the timers of its own slots alone. */
static void
test_two_processes(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	registering(&p, 8, 2);
	timer(&p, 0, 3, 50, false, 5);
	receive(&p, 4);
	smlm_op_ret(&p.code, 0, 1);
	registering(&p, 8, 3);
	timer(&p, 0, 3, 10, false, 6);
	timer(&p, 0, 3, 20, true, 9);
	smlm_op_cancel(&p.code, 0);
	receive(&p, 4);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 10);
	SMLM_CHECK(unit, run_out(unit, &h, 10, GRANT, &spent) == 50);
	SMLM_CHECK(unit, returned(&h, 1) && frame_of(&h, 1)[4] == 6);
	SMLM_CHECK(unit, !returned(&h, 0));
	SMLM_CHECK(unit, run_out(unit, &h, 50, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0) && frame_of(&h, 0)[4] == 5);
	host_close(&h);
}

/* A duration is microseconds, and its ticks are rounded up, once. */
static void
test_tick_rate(smlm_unit_t *unit)
{
	for (uint32_t repeats = 0; repeats < 2; repeats++) {
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		host_t h;

		registering(&p, 8, 1);
		/* 3.2768 ticks. */
		timer(&p, 0, 3, 100, repeats != 0, 7);
		receive(&p, 4);
		receive(&p, 4);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, 32768, 0);
		SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 4);
		SMLM_CHECK(unit, run_out(unit, &h, 4, GRANT, &spent) ==
		    (repeats != 0 ? 8 : SMLM_NEVER));
		host_close(&h);
	}
}

/* A firing is delivered by a receive into a region as by one into the heap. */
static void
test_into_region(smlm_unit_t *unit)
{
	const uint32_t want[] = { 7, TIMER_KIND, 0, first_token(1, 0) };
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	registering(&p, 12, 1);
	timer(&p, 0, 3, 5, false, 7);
	word_in(&p, 8, 128);
	smlm_op_enter(&p.code, 8);
	smlm_op_recvr(&p.code, 4, WORD);
	/* Waits, so that the frame stays. */
	smlm_op_recvr(&p.code, 8, WORD);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 5);
	SMLM_CHECK(unit, run_out(unit, &h, 5, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, memcmp(&frame_of(&h, 0)[4], want, sizeof(want)) == 0);
	host_close(&h);
}

/* ---------------------------------------------------------- canceling */

/* A process that cancels a timer, before it fires or after, among messages. */
typedef struct {
	bool	before, after;	/* a message on that side of its marker */
	bool	by;		/* it receives with deadlines */
} canceled_t;

/*
 * Runs it, on a clock that each observation moves by a tick; the fuel goes to
 * *spent.  The process keeps what it receives in slots 0 to 2; the last receive
 * finds the ring empty, and waits: for the 7 that another process sends much
 * later, or until its deadline.
 */
static void
run_canceled(smlm_unit_t *unit, const canceled_t *c, bool fires,
    uint32_t grant, uint32_t *spent)
{
	const uint32_t messages = (uint32_t)c->before + c->after;
	program_t p = { .code.size = 0 };
	uint32_t want[3] = { 0 }, n = 0;
	uint64_t wake;
	host_t h;

	if (c->before)
		want[n++] = 1;
	if (c->after)
		want[n++] = 2;
	want[n] = c->by ? 0 : 7;
	registering(&p, 12, 1);
	if (c->before)
		send_word(&p, 0, 1);
	timer(&p, 0, 3, 1, false, 99);
	if (!fires)
		smlm_op_cancel(&p.code, 0);
	yields(&p, 4);
	if (c->after)
		send_word(&p, 0, 2);
	if (fires)
		smlm_op_cancel(&p.code, 0);
	for (uint32_t i = 0; i <= messages; i++) {
		if (c->by)
			receive_until(&p, 7, 100000);
		else
			receive(&p, 8);
		smlm_op_mov(&p.code, i, 8);
	}
	smlm_op_ret(&p.code, 0, 3);
	/* The sender's own wait ends past every deadline of the first. */
	function(&p, 7, WORD, 32);
	receive_until(&p, 0, 200000);
	send_word(&p, 0, 7);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	h.step = 1;
	*spent = 0;
	wake = run_out(unit, &h, 0, grant, spent);
	SMLM_CHECK(unit, wake == (c->by ? 100000 : 200000));
	SMLM_CHECK(unit, !returned(&h, 0));
	SMLM_CHECK_EQ(unit, inbox_at(&h, 0)->mailbox.markers, 0);
	SMLM_CHECK_EQ(unit, inbox_at(&h, 0)->mailbox.messages, 0);
	if (c->by)
		(void)run_out(unit, &h, 100000, grant, spent);
	SMLM_CHECK(unit, run_out(unit, &h, 200000, grant, spent) ==
	    SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0) && holds(&h, 0, want, n + 1));
	host_close(&h);
}

/*
 * A canceled marker alone in the ring, at its head, at its end and between two
 * messages: the messages come in order and nothing of the timer does, and the
 * marker costs the least of a step, beside the tranche of the firing.
 */
static void
test_canceled_marker(smlm_unit_t *unit)
{
	for (uint32_t i = 0; i < 8; i++) {
		const canceled_t c = { .before = i % 2 != 0,
		    .after = i / 2 % 2 != 0, .by = i / 4 != 0 };
		uint32_t clean, spent;

		run_canceled(unit, &c, false, GRANT, &clean);
		for (uint32_t grant = 40; grant > 0; grant--) {
			run_canceled(unit, &c, true, grant == 40 ? GRANT :
			    grant, &spent);
			SMLM_CHECK_EQ(unit, spent, clean + TRANCHE +
			    LEAST_PRICE);
		}
	}
}

/*
 * A canceled marker at the head comes after the test of the descriptor and
 * before that of the room, here a region that is not open.
 */
static void
test_marker_before_room(smlm_unit_t *unit)
{
	for (uint32_t wrong = 0; wrong < 2; wrong++) {
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		host_t h;

		registering(&p, 10, 1);
		timer(&p, 0, 3, 1, false, 99);
		yields(&p, 4);
		smlm_op_cancel(&p.code, 0);
		smlm_op_recvr(&p.code, 4, wrong != 0 ? BYTES : WORD);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		h.step = 1;
		(void)run_out(unit, &h, 0, GRANT, &spent);
		if (wrong != 0)
			SMLM_CHECK(unit, faulted(&h, 0,
			    SMLM_ISA_FAULT_BAD_MESSAGE));
		else
			SMLM_CHECK(unit, smlm_engine_peers(h.e, 0)->
			    slots[0].process != NULL);
		SMLM_CHECK_EQ(unit, spent, 4 * CONSTANT + TIMER_PRICE + 4 +
		    TRANCHE + CANCEL_PRICE + LEAST_PRICE * (2 - wrong));
		host_close(&h);
	}
}

/* And it comes before the test for an open build, which a wait passes. */
static void
test_marker_before_build(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	function(&p, 10, BYTES, 128);
	p.classes[0].registrations = 1;
	zeros_in(&p, 0);
	pair_in(&p, 4, 1);
	word_in(&p, 6, 0);
	smlm_op_timer(&p.code, 4, 0, BYTES);
	yields(&p, 4);
	smlm_op_cancel(&p.code, 4);
	word_in(&p, 0, 8);
	smlm_op_build(&p.code, 0, 0);
	smlm_op_recv(&p.code, 4, BYTES);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	h.step = 1;
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == TRANCHE);
	SMLM_CHECK(unit, smlm_engine_peers(h.e, 0)->slots[0].process != NULL);
	SMLM_CHECK_EQ(unit, inbox_at(&h, 0)->mailbox.markers, 0);
	host_close(&h);
}

/*
 * A slot taken again while its canceled marker stands: the next timer's firing
 * is delivered at that place, ahead of a message sent before it, the token of
 * the first changes nothing, and neither does any other word.
 */
static void
test_slot_again(smlm_unit_t *unit)
{
	const uint32_t token = first_token(1, 0) + 1;
	const uint32_t want[] = { token, 5, TIMER_KIND, token, 2,
	    SMLM_ISA_ORIGIN_KIND_PEER };
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	registering(&p, 13, 1);
	timer(&p, 0, 3, 1, true, 99);
	yields(&p, 4);
	smlm_op_cancel(&p.code, 0);
	smlm_op_mov(&p.code, 4, 0);
	send_word(&p, 0, 2);
	timer(&p, 0, 3, 1, false, 5);
	smlm_op_cancel(&p.code, 4);
	word_in(&p, 4, 0);
	smlm_op_cancel(&p.code, 4);
	word_in(&p, 4, UINT32_MAX);
	smlm_op_cancel(&p.code, 4);
	yields(&p, 4);
	receive(&p, 9);
	smlm_op_mov(&p.code, 1, 9);
	smlm_op_mov(&p.code, 2, 10);
	smlm_op_mov(&p.code, 3, 12);
	receive(&p, 9);
	smlm_op_mov(&p.code, 4, 9);
	smlm_op_mov(&p.code, 5, 10);
	/* A timer that has been delivered: its slot is free, its token over. */
	smlm_op_cancel(&p.code, 0);
	smlm_op_ret(&p.code, 0, 6);
	host_open(unit, &h, &p, TICK_HZ, 0);
	h.step = 1;
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0) && holds(&h, 0, want, COUNT(want)));
	host_close(&h);
}

/* ---------------------------------------------------- refusals and ends */

/*
 * The order of a registration's tests: the descriptor, the value, the message
 * limit, a free slot.
 */
static void
test_refusals(smlm_unit_t *unit)
{
	/* The bytes of a string's length, before its own. */
	enum { FITS = SMLM_EXCHANGE_LIMIT - 4 };
	static const struct {
		uint32_t	 mailbox;	/* its descriptor and one, or 0 */
		uint32_t	 registrations;
		uint32_t	 bytes;		/* UINT32_MAX: no string at all */
		uint32_t	 timers;
		smlm_isa_fault_t fault;		/* or 0: it returns */
	} rows[] = {
		{ BYTES + 1, 1, 0, 1, 0 },
		{ BYTES + 1, 1, FITS, 1, 0 },
		{ BYTES + 1, 2, FITS, 2, 0 },
		{ 0, 0, 0, 1, SMLM_ISA_FAULT_BAD_MESSAGE },
		{ WORD + 1, 1, 0, 1, SMLM_ISA_FAULT_BAD_MESSAGE },
		{ WORD + 1, 0, FITS + 1, 1, SMLM_ISA_FAULT_BAD_MESSAGE },
		{ BYTES + 1, 0, UINT32_MAX, 1, SMLM_ISA_FAULT_BAD_MESSAGE },
		{ BYTES + 1, 1, FITS + 1, 1, SMLM_ISA_FAULT_QUOTA },
		{ BYTES + 1, 0, 0, 1, SMLM_ISA_FAULT_QUOTA },
		{ BYTES + 1, 2, 1, 3, SMLM_ISA_FAULT_QUOTA },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		program_t p = { .code.size = 0 };
		uint32_t spent = 0;
		host_t h;

		function(&p, 8, BYTES, 128);
		p.classes[0].mailbox = rows[i].mailbox;
		p.classes[0].registrations = rows[i].registrations;
		if (rows[i].mailbox == 0)
			p.classes[0].mailbox_bytes = 0;
		if (rows[i].bytes != UINT32_MAX)
			zeros_in(&p, rows[i].bytes);
		else
			for (uint32_t s = 0; s < 3; s++)
				word_in(&p, s, UINT32_MAX);
		for (uint32_t t = 0; t < rows[i].timers; t++) {
			pair_in(&p, 4, 5);
			word_in(&p, 6, 0);
			smlm_op_timer(&p.code, 4, 0, BYTES);
		}
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		(void)run_out(unit, &h, 0, GRANT, &spent);
		SMLM_CHECK(unit, rows[i].fault == 0 ? returned(&h, 0) :
		    faulted(&h, 0, rows[i].fault));
		host_close(&h);
	}
}

/*
 * The due times of a process that has ended: each costs its app one tranche,
 * whenever it comes, wakes nothing and does not come again, and none leaves an
 * item in the mailbox.
 */
static void
test_ended(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	uint64_t age;
	host_t h;

	registering(&p, 4, 3);
	timer(&p, 0, 3, 5, true, 7);
	timer(&p, 0, 3, 5, false, 7);
	timer(&p, 0, 3, 9, true, 7);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 5);
	SMLM_CHECK(unit, returned(&h, 0));
	spent = 0;
	SMLM_CHECK(unit, run_out(unit, &h, 5, GRANT, &spent) == 9);
	SMLM_CHECK(unit, !smlm_engine_oldest_item(h.e, 0, 0, &age));
	SMLM_CHECK_EQ(unit, spent, 2 * TRANCHE);
	SMLM_CHECK(unit, run_out(unit, &h, 1000, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, spent, 3 * TRANCHE);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 3 * TRANCHE);
	host_close(&h);
}

/* A process that is alone has no timers: it registers none and cancels none. */
static void
test_alone(smlm_unit_t *unit)
{
	const uint32_t message = 7;
	uint32_t at[3] = { 5, 0, 0 };

	SMLM_CHECK_EQ(unit, smlm_peers_timer(NULL, 0, NULL, 0, WORD, &message,
	    at), SMLM_ENROLLING_BAD_MESSAGE);
	SMLM_CHECK_EQ(unit, at[0], 5);
	smlm_peers_cancel(NULL, 0, 1);
}

/* A duration past the end of the engine's time is that end: it never comes. */
static void
test_end_of_time(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	registering(&p, 8, 1);
	timer(&p, 0, 3, UINT64_MAX, true, 7);
	receive(&p, 4);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 9, GRANT, &spent) ==
	    SMLM_CLOCK_END);
	SMLM_CHECK(unit, run_out(unit, &h, SMLM_CLOCK_END - 1, GRANT,
	    &spent) == SMLM_CLOCK_END);
	SMLM_CHECK(unit, !returned(&h, 0));
	host_close(&h);
}

/* ------------------------------------------------- what others pay */

/*
 * An app that floods the source, three timers of one tick each beside a process
 * that spins, and one with a timer of 100 ticks: each pays for its own firings,
 * and the second takes each of its ticks in the run in which it comes.
 */
static void
test_accounts(smlm_unit_t *unit)
{
	enum { TICKS = 1000 };
	program_t p[2] = { { .code.size = 0 }, { .code.size = 0 } };
	const smlm_process_slot_t *victim;
	smlm_label_t again;
	bool loaded = false;
	host_t h;

	registering(&p[0], 4, 3);
	for (uint32_t i = 0; i < 3; i++)
		timer(&p[0], 0, 3, 1, true, 7);
	spin(&p[0]);
	registering(&p[1], 8, 1);
	timer(&p[1], 0, 3, 100, true, 7);
	again = smlm_asm_here(&p[1].code);
	receive(&p[1], 4);
	smlm_op_jmp(&p[1].code, again);
	hosts_load(unit, &h, p, 2, TICK_HZ, (smlm_config_t){ 0 }, &loaded);
	SMLM_CHECK(unit, loaded);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	(void)smlm_run(h.e, 1000, SMLM_NEVER);
	victim = &smlm_engine_peers(h.e, 1)->slots[0];
	for (uint32_t t = 1; t <= TICKS; t++) {
		h.clock = t;
		(void)smlm_run(h.e, 1000, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, victim->inbox->mailbox.markers, 0);
		if (t >= 100)
			SMLM_CHECK(unit, victim->stack[4] == 7 &&
			    victim->stack[6] == 0);
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) ==
		    (uint64_t)3 * t * TRANCHE);
		SMLM_CHECK(unit, smlm_engine_served(h.e, 1) ==
		    (uint64_t)(t / 100) * TRANCHE);
	}
	host_close(&h);
}

/* A message of a process names the app that sent it, here the second. */
static void
test_sender(smlm_unit_t *unit)
{
	const uint32_t want[] = { 9, SMLM_ISA_ORIGIN_KIND_PEER, 1, 0 };
	program_t p[2] = { { .code.size = 0 }, { .code.size = 0 } };
	bool loaded = false;
	host_t h;

	registering(&p[0], 1, 0);
	smlm_op_ret(&p[0].code, 0, 0);
	registering(&p[1], 8, 0);
	word_in(&p[1], 0, 9);
	word_in(&p[1], 1, 0);
	smlm_op_sends(&p[1].code, 1, 0, WORD);
	receive(&p[1], 4);
	/* Waits, so that the frame stays. */
	receive(&p[1], 0);
	smlm_op_ret(&p[1].code, 0, 1);
	hosts_load(unit, &h, p, 2, TICK_HZ, (smlm_config_t){ 0 }, &loaded);
	SMLM_CHECK(unit, loaded);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	(void)smlm_run(h.e, 1000, SMLM_NEVER);
	SMLM_CHECK(unit, memcmp(&smlm_engine_peers(h.e, 1)->slots[0].stack[4],
	    want, sizeof(want)) == 0);
	host_close(&h);
}

/* ------------------------------------------------------------ the costs */

#ifdef SMLM_TIMERS_COUNTED
/*
 * Among the five due times of a process, and one app, a registration and a
 * cancellation each play the matches above their own entry, three at most; so
 * does a tranche, whatever it merges; a token that names nothing plays none.
 */
static void
test_costs(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	registering(&p, 8, 4);
	timer(&p, 0, 3, 5, false, 7);
	receive(&p, 4);
	timer(&p, 0, 3, 5, true, 7);
	smlm_op_cancel(&p.code, 0);
	smlm_op_cancel(&p.code, 0);
	receive(&p, 4);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	smlm_timers_work = (smlm_timers_work_t){ 0 };
	(void)run_out(unit, &h, 0, GRANT, &spent);
	SMLM_CHECK(unit, smlm_timers_work.matches > 0 &&
	    smlm_timers_work.matches <= 3);
	smlm_timers_work = (smlm_timers_work_t){ 0 };
	(void)run_out(unit, &h, 5, GRANT, &spent);
	SMLM_CHECK(unit, smlm_timers_work.matches > 0 &&
	    smlm_timers_work.matches <= 3 * 3);
	SMLM_CHECK_EQ(unit, spent, 2 * (4 * CONSTANT + TIMER_PRICE +
	    LEAST_PRICE) + TRANCHE + TAKE_PRICE + 2 * CANCEL_PRICE);
	host_close(&h);
}
#endif

/* ------------------------------------------------------------- a list */

#define	SLOTS		5u
#define	QUEUE_MAX	64u

/* What the list knows of a slot; and of the ring, slots and words sent. */
typedef struct {
	uint64_t	due, period;
	uint32_t	token, value, fired;
	bool		open, marked;
} model_slot_t;

typedef struct {
	model_slot_t	slots[SLOTS];
	uint32_t	queue[QUEUE_MAX];	/* below SLOTS: a marker */
	uint32_t	length;
	uint32_t	tranches;
	uint64_t	clock;
} model_t;

static uint32_t
draw(uint32_t *seed, uint32_t below)
{
	*seed = *seed * 1664525u + 1013904223u;
	return ((*seed >> 8) % below);
}

/* Moves the clock: due times in their order, at one instant by slot. */
static void
model_serve(model_t *m, uint64_t clock)
{
	m->clock = clock;
	for (;;) {
		model_slot_t *first = NULL;

		for (uint32_t i = 0; i < SLOTS; i++)
			if (m->slots[i].due <= clock && (first == NULL ||
			    m->slots[i].due < first->due))
				first = &m->slots[i];
		if (first == NULL)
			return;
		m->tranches++;
		if (!first->marked)
			m->queue[m->length++] = (uint32_t)(first - m->slots);
		first->marked = true;
		if (first->period == 0) {
			first->fired = 1;
			first->due = SMLM_DUE_NEVER;
		}
		while (first->due <= clock) {
			first->fired++;
			first->due += first->period;
		}
	}
}

/* Takes the head of the queue: what the receive answers, and its words. */
static smlm_receipt_t
model_receive(model_t *m, uint32_t to[4])
{
	model_slot_t *s;
	uint32_t head;

	if (m->length == 0)
		return (SMLM_RECEIPT_WAITING);
	head = m->queue[0];
	m->length--;
	memmove(m->queue, m->queue + 1, m->length * sizeof(m->queue[0]));
	if (head >= SLOTS) {
		const uint32_t sent[] = { head, SMLM_ISA_ORIGIN_KIND_PEER, 0, 0 };

		memcpy(to, sent, sizeof(sent));
		return (SMLM_RECEIPT_TAKEN);
	}
	s = &m->slots[head];
	s->marked = false;
	if (s->fired == 0)
		return (SMLM_RECEIPT_REMOVED);
	to[0] = s->value;
	to[1] = TIMER_KIND;
	to[2] = s->fired - 1;
	to[3] = s->token;
	s->fired = 0;
	if (s->period == 0)
		s->open = false;
	return (SMLM_RECEIPT_TAKEN);
}

/* The slot that the list gives a timer, or NULL with every one taken. */
static model_slot_t *
model_timer(model_t *m, uint64_t ticks, bool repeats, uint32_t value)
{
	for (uint32_t i = 0; i < SLOTS; i++) {
		model_slot_t *s = &m->slots[i];

		if (s->open)
			continue;
		s->open = true;
		s->token += 8;
		s->value = value;
		s->period = repeats ? ticks : 0;
		s->due = m->clock + ticks;
		return (s);
	}
	return (NULL);
}

static void
model_cancel(model_t *m, uint32_t token)
{
	for (uint32_t i = 0; i < SLOTS; i++)
		if (m->slots[i].open && m->slots[i].token == token) {
			m->slots[i].open = false;
			m->slots[i].fired = 0;
			m->slots[i].due = SMLM_DUE_NEVER;
		}
}

static uint64_t
model_wake(const model_t *m)
{
	uint64_t at = SMLM_DUE_NEVER;

	for (uint32_t i = 0; i < SLOTS; i++)
		if (m->slots[i].due < at)
			at = m->slots[i].due;
	return (at);
}

/*
 * Timers, cancellations by tokens old and new, sends, receives and a clock that
 * creeps and jumps, in a random order, on a process that spins, against the
 * list: every token, delivery, due time and tranche.
 */
static void
test_random(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	model_t m = { .length = 0 };
	uint32_t seed = 20011, took = 0, removed = 0, full = 0;
	const smlm_peers_t *peers;
	smlm_objects_t *objects;
	host_t h;

	registering(&p, 4, SLOTS);
	p.classes[0].mailbox_bytes = 256;
	spin(&p);
	host_open(unit, &h, &p, TICK_HZ, 0);
	(void)smlm_run(h.e, 100, SMLM_NEVER);
	peers = smlm_engine_peers(h.e, 0);
	/* The process stands at the start of its block, its objects behind it. */
	objects = (void *)((uint8_t *)peers->slots[0].process +
	    sizeof(smlm_process_storage_t));
	for (uint32_t i = 0; i < SLOTS; i++)
		m.slots[i] = (model_slot_t){ .token = i, .due = SMLM_DUE_NEVER };
	for (uint32_t i = 0; i < 20000; i++) {
		uint32_t value = 1000 + i, got[4] = { 0 }, want[4] = { 0 };
		uint32_t outcome = 0;

		switch (draw(&seed, 6)) {
		case 0:
		case 1: {
			const uint32_t us = draw(&seed, 2) != 0 ?
			    draw(&seed, 4) : draw(&seed, 300);
			const bool repeats = draw(&seed, 2) != 0;
			uint32_t at[3] = { us, 0, repeats };
			const model_slot_t *s = model_timer(&m,
			    us == 0 ? 1 : us, repeats, value);

			full += s == NULL;
			SMLM_CHECK_EQ(unit, smlm_peers_timer(peers, 0, objects,
			    0, WORD, &value, at), s == NULL ?
			    SMLM_ENROLLING_QUOTA : SMLM_ENROLLED);
			SMLM_CHECK_EQ(unit, at[0], s == NULL ? us : s->token);
			break;
		}
		case 2: {
			/* The last token of a slot, or the one before. */
			const uint32_t token =
			    m.slots[draw(&seed, SLOTS)].token -
			    8 * (draw(&seed, 4) == 0);

			model_cancel(&m, token);
			smlm_peers_cancel(peers, 0, token);
			break;
		}
		case 3:
			h.clock += draw(&seed, 8) != 0 ? draw(&seed, 5) :
			    draw(&seed, 5000);
			model_serve(&m, h.clock);
			(void)smlm_run(h.e, 400, SMLM_NEVER);
			break;
		case 4:
			if (m.length >= 10)
				break;
			SMLM_CHECK_EQ(unit, smlm_peers_send(peers,
			    &peers->slots[0], objects, 0, WORD, &value,
			    &outcome), SMLM_SENDING_DONE);
			SMLM_CHECK_EQ(unit, outcome,
			    SMLM_ISA_SEND_OUTCOME_SENT);
			m.queue[m.length++] = value;
			break;
		default:
			for (uint32_t n = draw(&seed, 4); n > 0; n--) {
				const smlm_receipt_t r = model_receive(&m, want);

				took += r == SMLM_RECEIPT_TAKEN;
				removed += r == SMLM_RECEIPT_REMOVED;
				SMLM_CHECK_EQ(unit, smlm_peers_receive(peers, 0,
				    objects, 0, SMLM_RECEIVE_HEAP, WORD, got),
				    r);
				SMLM_CHECK(unit, memcmp(got, want,
				    sizeof(got)) == 0);
			}
			break;
		}
		SMLM_CHECK(unit, smlm_timers_earliest(peers->timers) ==
		    model_wake(&m));
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) ==
		    (uint64_t)m.tranches * TRANCHE);
	}
	SMLM_CHECK(unit, took > 1000 && removed > 100 && full > 100);
	host_close(&h);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_once),
	SMLM_UNIT_CASE(test_late),
	SMLM_UNIT_CASE(test_every_grant),
	SMLM_UNIT_CASE(test_merged),
	SMLM_UNIT_CASE(test_long_message),
	SMLM_UNIT_CASE(test_long_on_every_grant),
	SMLM_UNIT_CASE(test_two_processes),
	SMLM_UNIT_CASE(test_tick_rate),
	SMLM_UNIT_CASE(test_into_region),
	SMLM_UNIT_CASE(test_canceled_marker),
	SMLM_UNIT_CASE(test_marker_before_room),
	SMLM_UNIT_CASE(test_marker_before_build),
	SMLM_UNIT_CASE(test_slot_again),
	SMLM_UNIT_CASE(test_refusals),
	SMLM_UNIT_CASE(test_ended),
	SMLM_UNIT_CASE(test_alone),
	SMLM_UNIT_CASE(test_end_of_time),
	SMLM_UNIT_CASE(test_accounts),
	SMLM_UNIT_CASE(test_sender),
#ifdef SMLM_TIMERS_COUNTED
	SMLM_UNIT_CASE(test_costs),
#endif
	SMLM_UNIT_CASE(test_random),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
