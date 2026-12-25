/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Reply targets: EXPECT, REPLY, the receive with a deadline that names one, and
 * CANCEL of one, in images written by hand and run in logical time.  A process
 * may answer itself, so most programs are one process that keeps an address past
 * the use of its target.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "cleanup_fuel.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "peers.h"
#include "process_block.h"
#include "registrations.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "timed_programs.h"
#include "timers.h"
#include "unit.h"

#ifdef SMLM_TIMERS_COUNTED
smlm_timers_work_t smlm_timers_work;
#endif

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
#define	SENT		SMLM_ISA_SEND_OUTCOME_SENT
#define	CLOSED		SMLM_ISA_SEND_OUTCOME_CLOSED
#define	TOO_LARGE	SMLM_ISA_SEND_OUTCOME_TOO_LARGE
#define	REPLY_KIND	SMLM_ISA_ORIGIN_KIND_REPLY
/* The prices of the steps on a word: a constant takes two instructions. */
#define	EXPECT_PRICE	3u
#define	REPLY_PRICE	12u
/* The word of a slot that no step has written. */
#define	UNWRITTEN	77u

/* The messages of the programs of two processes. */
#define	ADDRESS		1u
#define	TEXT		2u
#define	TEXT_BYTES	(SMLM_IMAGE_GREATEST_MESSAGE_LIMIT - 4u)
/* The words of the largest text's object in an app of the limit. */
#define	TEXT_WORDS(limit)	((limit) / 4 + 2)
#define	LEAF(name)	(SMLM_IMAGE_RUN_KIND_LEAF | \
    SMLM_IMAGE_TABLE_LEAF_##name << 16)

/* A word, a reply address and a text: their figures, then their tables. */
#define	SCHEMAS(limit) { 3, \
    10, 1, 4 | 4 << 16, \
    11, 3, 12 | 12 << 16, \
    12, 3 | 1 << 8 | TEXT_WORDS(limit) << 16, 4 | 508 << 16, \
    LEAF(U32), LEAF(REPLY_TO), LEAF(STRING) }

static const uint32_t large_schemas[] =
    SCHEMAS(SMLM_IMAGE_GREATEST_MESSAGE_LIMIT);
static const uint32_t small_schemas[] = SCHEMAS(SMLM_EXCHANGE_LIMIT);

/* ----------------------------------------------------------- programs */

/* An empty program over these messages, of the greatest limit or the samples'. */
static program_t
program_of(bool large)
{
	return ((program_t){ .schemas = large ? large_schemas : small_schemas,
	    .schema_words = COUNT(small_schemas),
	    .limit = large ? SMLM_IMAGE_GREATEST_MESSAGE_LIMIT :
	    SMLM_EXCHANGE_LIMIT });
}

/* A function that enters a class with a mailbox of words and registrations. */
static void
client(program_t *p, uint32_t slots, uint32_t registrations)
{
	function(p, slots, WORD, 64);
	p->classes[p->class_count - 1].registrations = (uint16_t)registrations;
	p->classes[p->class_count - 1].stack_bytes = 256;
}

/*
 * The reply of value to the address in the three slots from address, by way of
 * the slots at 20 to 23: its outcome goes to slot outcome.
 */
static void
reply(program_t *p, uint32_t address, uint32_t value, uint32_t outcome)
{
	for (uint32_t i = 0; i < 3; i++)
		smlm_op_mov(&p->code, 20 + i, address + i);
	word_in(p, 23, value);
	smlm_op_reply(&p->code, 20, 23, WORD);
	smlm_op_mov(&p->code, outcome, 20);
}

/*
 * A receive in the five slots from a until the instant at, which closes the
 * target whose token is in slot token.
 */
static void
receive_until(program_t *p, uint32_t a, uint64_t at, uint32_t token)
{
	pair_in(p, a, at);
	smlm_op_mov(&p->code, a + 2, token);
	smlm_op_recvby(&p->code, a, WORD);
}

/* Ends the program, whose last receive nothing meets: so its frame stays. */
static void
finish(program_t *p)
{
	smlm_op_ret(&p->code, 0, 1);
}

static smlm_process_slot_t *
slot_at(const host_t *h, uint32_t process)
{
	return (&smlm_engine_peers(h->e, 0)->slots[process]);
}

/* Runs p to its end, or to a wait that nothing ends, and leaves h open. */
static uint32_t
run_program(smlm_unit_t *unit, host_t *h, program_t *p, uint32_t grant)
{
	host_open(unit, h, p, TICK_HZ, grant % 2 == 0 ? 0 :
	    SMLM_OPTION_SINGLE_STEP);
	return (run_through(unit, h, 0, 0, grant));
}

/* ------------------------------------------------------- one process */

/*
 * An answer, a second one before the delivery and a third after it: the first
 * alone is delivered, with the target's token.  The clock stands at the serial
 * of the target, which the arrival of the answer is then too.
 */
static void
test_once(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	host_t h;

	client(&p, 24, 2);
	smlm_op_expect(&p.code, 0);
	reply(&p, 0, 7, 4);
	reply(&p, 0, 8, 5);
	smlm_op_recv(&p.code, 8, WORD);
	reply(&p, 0, 9, 6);
	receive_until(&p, 12, 5, 3);
	finish(&p);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 1, GRANT, &spent) == 5);
	SMLM_CHECK(unit, run_out(unit, &h, 5, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&h, 0));
	SMLM_CHECK(unit, holds(&h, 0, (const uint32_t[]){ 0, 1, 0, 2, SENT,
	    CLOSED, CLOSED }, 7));
	SMLM_CHECK(unit, memcmp(&frame_of(&h, 0)[8], (const uint32_t[]){ 7,
	    REPLY_KIND, 2, 0, 0, 0, 0, 0, 0 }, 9 * sizeof(uint32_t)) == 0);
	host_close(&h);
}

/* What happens to the target before a late answer comes. */
typedef enum {
	CANCELED,
	TIMED_OUT,
	RETAKEN,		/* canceled, and the slot expects again */
	RETAKEN_BY_TIMER,	/* canceled, and a timer has the slot */
} closing_t;

/* A late answer is refused, and what has the slot by then goes on. */
static void
test_late(smlm_unit_t *unit)
{
	for (closing_t how = CANCELED; how <= RETAKEN_BY_TIMER; how++) {
		program_t p = { .code.size = 0 };
		const uint32_t *frame;
		host_t h;

		client(&p, 24, 1);
		smlm_op_expect(&p.code, 0);
		if (how == TIMED_OUT)
			receive_until(&p, 12, 5, 3);
		else
			smlm_op_cancel(&p.code, 3);
		if (how == RETAKEN)
			smlm_op_expect(&p.code, 4);
		if (how == RETAKEN_BY_TIMER) {
			pair_in(&p, 4, 50);
			word_in(&p, 6, 0);
			word_in(&p, 23, 6);
			smlm_op_timer(&p.code, 4, 23, WORD);
		}
		reply(&p, 0, 7, 8);
		if (how == RETAKEN)
			reply(&p, 4, 9, 9);
		word_in(&p, 18, 0);
		receive_until(&p, 12, 100, 18);
		finish(&p);
		(void)run_program(unit, &h, &p, GRANT);
		SMLM_CHECK(unit, returned(&h, 0));
		frame = frame_of(&h, 0);
		SMLM_CHECK_EQ(unit, frame[8], CLOSED);
		SMLM_CHECK_EQ(unit, frame[12], how >= RETAKEN);
		if (how == RETAKEN)
			SMLM_CHECK(unit, frame[9] == SENT && frame[13] == 9 &&
			    frame[5] == 2 && frame[14] == REPLY_KIND &&
			    frame[15] == frame[7]);
		if (how == RETAKEN_BY_TIMER)
			SMLM_CHECK(unit, frame[13] == 6 && frame[14] ==
			    SMLM_ISA_ORIGIN_KIND_TIMER && frame[16] == frame[4]);
		host_close(&h);
	}
}

/*
 * A timeout closes the target it names and no other, and no registration of
 * another kind: a timer whose token it names fires.
 */
static void
test_timeout_names(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	uint32_t spent = 0;
	bool open;
	host_t h;

	client(&p, 24, 3);
	smlm_op_expect(&p.code, 0);
	pair_in(&p, 4, 50);
	word_in(&p, 6, 0);
	word_in(&p, 23, 6);
	smlm_op_timer(&p.code, 4, 23, WORD);
	receive_until(&p, 12, 5, 4);
	receive_until(&p, 12, 100, 4);
	reply(&p, 0, 7, 8);
	receive_until(&p, 5, 100, 3);
	finish(&p);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 5);
	(void)run_out(unit, &h, 5, GRANT, &spent);
	open = slot_at(&h, 0)->inbox->registrations.slots[1].open;
	SMLM_CHECK(unit, open);
	if (!open) {
		host_close(&h);
		return;
	}
	(void)run_through(unit, &h, 5, 0, GRANT);
	SMLM_CHECK(unit, returned(&h, 0));
	SMLM_CHECK(unit, frame_of(&h, 0)[12] == 1 && frame_of(&h, 0)[13] == 6);
	SMLM_CHECK(unit, frame_of(&h, 0)[6] == 7);
	host_close(&h);
}

/* An answer is delivered from a ring whose messages leave no room for one. */
static void
test_full_ring(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	const uint32_t *frame;
	host_t h;

	client(&p, 24, 1);
	p.classes[0].mailbox_bytes = 20;
	send_word(&p, 0, 1);
	send_word(&p, 0, 2);
	smlm_op_mov(&p.code, 7, 6);
	smlm_op_expect(&p.code, 0);
	reply(&p, 0, 3, 8);
	smlm_op_recv(&p.code, 12, WORD);
	smlm_op_recv(&p.code, 16, WORD);
	finish(&p);
	(void)run_program(unit, &h, &p, GRANT);
	frame = frame_of(&h, 0);
	SMLM_CHECK(unit, returned(&h, 0));
	SMLM_CHECK(unit, frame[7] == SMLM_ISA_SEND_OUTCOME_FULL &&
	    frame[8] == SENT && frame[12] == 1 && frame[16] == 3);
	host_close(&h);
}

/*
 * What a word in place of an address does: it reaches a target of the app only
 * with the slot and the serial of one that waits, and faults only where it names
 * no process slot with a mailbox of the descriptor.
 */
static void
test_forged(smlm_unit_t *unit)
{
	static const struct {
		uint32_t		address[3];
		uint32_t		descriptor;
		smlm_isa_fault_t	fault;		/* or 0 */
		uint32_t		outcome;
	} rows[] = {
		{ { 0, 1, 0 }, WORD, 0, SENT },
		/* A free slot, one its class has not, a slot without a class. */
		{ { 1, 1, 0 }, WORD, 0, CLOSED },
		{ { 5, 1, 0 }, WORD, 0, CLOSED },
		{ { 6, 1, 0 }, WORD, SMLM_ISA_FAULT_BAD_MESSAGE, 0 },
		{ { UINT32_MAX, 1, 0 }, WORD, SMLM_ISA_FAULT_BAD_MESSAGE, 0 },
		{ { 0, 0, 0 }, WORD, 0, CLOSED },
		{ { 0, 2, 0 }, WORD, 0, CLOSED },
		{ { 0, 1, 1 }, WORD, 0, CLOSED },
		{ { 0, 1, 0 }, BYTES, SMLM_ISA_FAULT_BAD_MESSAGE, 0 },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		program_t p = { .code.size = 0 };
		host_t h;

		client(&p, 24, 3);
		smlm_op_expect(&p.code, 0);
		for (uint32_t w = 0; w < 3; w++)
			word_in(&p, 4 + w, rows[i].address[w]);
		word_in(&p, 8, 0);
		word_in(&p, 9, 0);
		word_in(&p, 10, 0);
		smlm_op_reply(&p.code, 4, 8, rows[i].descriptor);
		finish(&p);
		/* A class of no registration, whose slot has three numbers too. */
		client(&p, 24, 0);
		finish(&p);
		(void)run_program(unit, &h, &p, GRANT);
		if (rows[i].fault != 0)
			SMLM_CHECK(unit, faulted(&h, 0, rows[i].fault) &&
			    frame_of(&h, 0)[4] == rows[i].address[0]);
		else
			SMLM_CHECK(unit, returned(&h, 0) &&
			    frame_of(&h, 0)[4] == rows[i].outcome);
		host_close(&h);
	}
}

/*
 * Every slot taken, a class without one, and the last serial, which is issued:
 * the next target faults, and the slot never issues another.
 */
static void
test_quota(smlm_unit_t *unit)
{
	for (uint32_t slots = 0; slots < 3; slots++) {
		const bool spent = slots == 2;
		program_t p = { .code.size = 0 };
		host_t h;

		client(&p, 24, slots);
		word_in(&p, 4, UNWRITTEN);
		smlm_op_expect(&p.code, 0);
		smlm_op_expect(&p.code, 4);
		finish(&p);
		host_open(unit, &h, &p, TICK_HZ, 0);
		if (spent)
			slot_at(&h, 0)->serial = SMLM_LAST_SERIAL - 1;
		(void)run_through(unit, &h, 0, 0, GRANT);
		SMLM_CHECK(unit, faulted(&h, 0, SMLM_ISA_FAULT_QUOTA));
		SMLM_CHECK(unit, frame_of(&h, 0)[4] == UNWRITTEN);
		SMLM_CHECK(unit, slot_at(&h, 0)->serial == (spent ?
		    SMLM_LAST_SERIAL : slots));
		if (spent)
			SMLM_CHECK(unit, holds(&h, 0, (const uint32_t[]){ 0,
			    UINT32_MAX, UINT32_MAX, 2 }, 4));
		host_close(&h);
	}
}

/* A process that is alone has no target, and its reply names none. */
static void
test_alone(smlm_unit_t *unit)
{
	uint32_t words[4] = { 0 };

	SMLM_CHECK(unit, !smlm_peers_expect(NULL, 0, words));
	SMLM_CHECK(unit, smlm_peers_reply(NULL, NULL, 0, WORD, words, words) ==
	    SMLM_SENDING_BAD_MESSAGE);
}

/* ------------------------------------------------------ two processes */

/*
 * A client asks and waits until its deadline at 20, and then for anything until
 * 40; the server, whose requests are addresses, answers once it has waited delay
 * ticks, and then again.
 */
static void
request(program_t *p, uint32_t delay)
{
	*p = program_of(true);
	client(p, 24, 2);
	smlm_op_expect(&p->code, 0);
	word_in(p, 8, 1);
	smlm_op_sends(&p->code, 8, 0, ADDRESS);
	receive_until(p, 12, 20, 3);
	word_in(p, 11, 0);
	receive_until(p, 17, 40, 11);
	finish(p);
	client(p, 24, 0);
	p->classes[1].mailbox = ADDRESS + 1;
	smlm_op_recv(&p->code, 0, ADDRESS);
	word_in(p, 8, UNWRITTEN);
	word_in(p, 9, UNWRITTEN);
	if (delay != 0) {
		pair_in(p, 12, delay);
		word_in(p, 14, 0);
		smlm_op_recvby(&p->code, 12, ADDRESS);
	}
	reply(p, 0, 7, 8);
	reply(p, 0, 9, 9);
	finish(p);
}

/*
 * A request answered at once, before, at and after the deadline.  At the
 * deadline the client, whose entry is the first, times out before the server
 * runs.  Nothing comes after the answer or the timeout.
 */
static void
test_request(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	delay;
		bool		answered;
	} rows[] = { { 0, true }, { 19, true }, { 20, false }, { 30, false } };

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		uint32_t all = 0;
		program_t p;

		request(&p, rows[i].delay);
		for (uint32_t grant = 40; grant > 0; grant--) {
			const uint32_t want[] = { 1, 7, REPLY_KIND, 2, 0 };
			const uint32_t none[5] = { 0 };
			uint32_t spent;
			host_t h;

			spent = run_program(unit, &h, &p, grant == 40 ? GRANT :
			    grant);
			if (all == 0)
				all = spent;
			SMLM_CHECK_EQ(unit, spent, all);
			SMLM_CHECK(unit, returned(&h, 0) && returned(&h, 1));
			SMLM_CHECK(unit, memcmp(&frame_of(&h, 0)[12],
			    rows[i].answered ? want : none, sizeof(want)) == 0);
			SMLM_CHECK_EQ(unit, frame_of(&h, 0)[17], 0);
			SMLM_CHECK(unit, frame_of(&h, 1)[8] ==
			    (rows[i].answered ? SENT : CLOSED) &&
			    frame_of(&h, 1)[9] == CLOSED);
			host_close(&h);
		}
	}
}

/* An answer wakes a client that waits without a deadline. */
static void
test_wakes(smlm_unit_t *unit)
{
	program_t p = program_of(false);
	host_t h;

	client(&p, 24, 1);
	smlm_op_expect(&p.code, 0);
	word_in(&p, 8, 1);
	smlm_op_sends(&p.code, 8, 0, ADDRESS);
	smlm_op_recv(&p.code, 12, WORD);
	finish(&p);
	client(&p, 24, 0);
	p.classes[1].mailbox = ADDRESS + 1;
	smlm_op_recv(&p.code, 0, ADDRESS);
	pair_in(&p, 12, 9);
	word_in(&p, 14, 0);
	smlm_op_recvby(&p.code, 12, ADDRESS);
	reply(&p, 0, 7, 8);
	finish(&p);
	(void)run_program(unit, &h, &p, GRANT);
	SMLM_CHECK(unit, returned(&h, 0) && frame_of(&h, 0)[12] == 7);
	host_close(&h);
}

/*
 * The address of a target whose owner has ended names none of the next process
 * in its slot, though that has a target in the same registration slot.
 */
static void
test_restart(smlm_unit_t *unit)
{
	program_t p = program_of(false);
	smlm_process_block_t block;
	uint32_t spent = 0;
	host_t h;
	void *base;

	client(&p, 24, 1);
	smlm_op_expect(&p.code, 0);
	word_in(&p, 8, 1);
	smlm_op_sends(&p.code, 8, 0, ADDRESS);
	pair_in(&p, 9, 5);
	smlm_op_due(&p.code, 12, 9);
	smlm_op_mov(&p.code, 14, 3);
	smlm_op_recvby(&p.code, 12, WORD);
	finish(&p);
	client(&p, 24, 0);
	p.classes[1].mailbox = ADDRESS + 1;
	smlm_op_recv(&p.code, 0, ADDRESS);
	pair_in(&p, 12, 100);
	word_in(&p, 14, 0);
	/* The request of the second client comes before the deadline. */
	smlm_op_recvby(&p.code, 12, ADDRESS);
	reply(&p, 0, 7, 8);
	reply(&p, 13, 9, 9);
	finish(&p);
	host_open(unit, &h, &p, TICK_HZ, 0);
	base = slot_at(&h, 0)->process;
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 5);
	(void)run_out(unit, &h, 5, GRANT, &spent);
	SMLM_CHECK(unit, returned(&h, 0) && frame_of(&h, 0)[12] == 0);
	SMLM_CHECK(unit, smlm_process_block(&p.classes[0], p.limit, &block) &&
	    smlm_process_block_begin(&block, base, &p.classes[0],
	    smlm_engine_app(h.e, 0), smlm_engine_peers(h.e, 0), 0).started);
	(void)smlm_sched_wake(smlm_engine_peers(h.e, 0)->sched, 0, 0);
	(void)run_through(unit, &h, 6, 0, GRANT);
	SMLM_CHECK(unit, returned(&h, 0) && returned(&h, 1));
	/* The slot's second target and its second token. */
	SMLM_CHECK(unit, holds(&h, 0, (const uint32_t[]){ 0, 2, 0, 2 }, 4));
	SMLM_CHECK(unit, frame_of(&h, 1)[8] == CLOSED &&
	    frame_of(&h, 1)[9] == SENT);
	SMLM_CHECK(unit, frame_of(&h, 0)[12] == 1 && frame_of(&h, 0)[13] == 9);
	host_close(&h);
}

/* What each of the steps costs, and that a refused reply costs a sent one's. */
static void
test_prices(smlm_unit_t *unit)
{
	for (uint32_t canceled = 0; canceled < 2; canceled++) {
		program_t p = { .code.size = 0 };
		uint32_t spent;
		host_t h;

		client(&p, 24, 1);
		smlm_op_expect(&p.code, 0);
		if (canceled != 0)
			smlm_op_cancel(&p.code, 3);
		smlm_op_reply(&p.code, 0, 3, WORD);
		finish(&p);
		spent = run_program(unit, &h, &p, GRANT);
		SMLM_CHECK_EQ(unit, frame_of(&h, 0)[0], canceled != 0 ? CLOSED :
		    SENT);
		SMLM_CHECK_EQ(unit, spent, EXPECT_PRICE + 3 * canceled +
		    REPLY_PRICE + 4 + CLEANUP_FUEL(1));
		host_close(&h);
	}
}

/* ------------------------------------------------------ a long answer */

/*
 * A client that waits for a text until its deadline at 20, and a server that
 * makes one of TEXT_BYTES bytes, the last of them last, and answers with it, in
 * an app of the greatest limit where large.
 */
static void
long_request(program_t *p, bool large, uint32_t last)
{
	*p = program_of(large);
	client(p, 24, 1);
	p->classes[0].mailbox = TEXT + 1;
	p->classes[0].mailbox_bytes = 300;
	p->classes[0].heap_space_bytes = 1024;
	smlm_op_expect(&p->code, 0);
	word_in(p, 8, 1);
	smlm_op_sends(&p->code, 8, 0, ADDRESS);
	smlm_op_reserve(&p->code, TEXT_WORDS(p->limit));
	pair_in(p, 12, 20);
	smlm_op_mov(&p->code, 14, 3);
	smlm_op_recvby(&p->code, 12, TEXT);
	finish(p);
	client(p, 24, 0);
	p->classes[1].mailbox = ADDRESS + 1;
	p->classes[1].heap_space_bytes = 1024;
	smlm_op_recv(&p->code, 0, ADDRESS);
	/* The client's turns, in which it waits and may give up. */
	for (uint32_t i = 0; i < 4; i++)
		smlm_op_yield(&p->code);
	word_in(p, 8, 8 * TEXT_BYTES);
	smlm_op_build(&p->code, 8, 0);
	word_in(p, 11, 8 * (TEXT_BYTES - 1));
	smlm_op_putz(&p->code, 11);
	word_in(p, 11, last);
	smlm_op_put(&p->code, 11, 7);
	smlm_op_seal(&p->code, 8);
	word_in(p, 12, UNWRITTEN);
	smlm_op_reply(&p->code, 0, 8, TEXT);
	finish(p);
}

/* When the client gives up: not at all, before the reply, or within its walk. */
typedef enum { NOT_YET, BEFORE, WITHIN } expiry_t;

/*
 * An answer that takes several steps: until the last nothing of the client
 * changes, and a target closed meanwhile refuses it.  A text above the limit is
 * too large, and a bad one faults the replier, whether the target waits or not.
 */
static void
test_long_answer(smlm_unit_t *unit)
{
	static const struct {
		bool		large;
		uint32_t	last;
		expiry_t	expiry;
		uint32_t	outcome;	/* or, for a fault, UNWRITTEN */
	} rows[] = {
		{ true, 0x41, NOT_YET, SENT },
		{ true, 0x41, BEFORE, CLOSED },
		{ true, 0x41, WITHIN, CLOSED },
		{ true, 0x80, NOT_YET, UNWRITTEN },
		{ true, 0x80, BEFORE, UNWRITTEN },
		{ false, 0x41, NOT_YET, TOO_LARGE },
		{ false, 0x41, BEFORE, TOO_LARGE },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		const smlm_registrations_t *r;
		const smlm_process_slot_t *server;
		smlm_result_t result = { .needed = 1 };
		uint32_t steps = 0;
		program_t p;
		host_t h;

		long_request(&p, rows[i].large, rows[i].last);
		host_open(unit, &h, &p, TICK_HZ, 0);
		r = &slot_at(&h, 0)->inbox->registrations;
		server = slot_at(&h, 1);
		while (frame_of(&h, 1)[12] != UNWRITTEN) {
			result = smlm_run(h.e, result.needed > 0 ?
			    result.needed : 1, SMLM_NEVER);
			/* The server has the address, so the client waits. */
			if (rows[i].expiry == BEFORE &&
			    frame_of(&h, 1)[1] == 1)
				h.clock = 20;
		}
		SMLM_CHECK(unit, (slot_at(&h, 0)->process == NULL) ==
		    (rows[i].expiry == BEFORE));
		if (rows[i].expiry == WITHIN) {
			/* A step of the walk, once the client waits again. */
			do
				result = smlm_run(h.e, REPLY_PRICE, SMLM_NEVER);
			while (result.spent < REPLY_PRICE && ++steps < 64);
			SMLM_CHECK(unit, r->slots[0].open &&
			    r->slots[0].firings == 0);
			smlm_peers_cancel(smlm_engine_peers(h.e, 0), 0,
			    frame_of(&h, 0)[3]);
		}
		while (server->process != NULL && ++steps < 64)
			result = smlm_run(h.e, result.needed > REPLY_PRICE ?
			    result.needed : REPLY_PRICE, SMLM_NEVER);
		SMLM_CHECK(unit, steps > 2 && steps < 64);
		SMLM_CHECK_EQ(unit, slot_at(&h, 0)->inbox->mailbox.messages, 0);
		if (rows[i].outcome == UNWRITTEN)
			SMLM_CHECK(unit, faulted(&h, 1,
			    SMLM_ISA_FAULT_BAD_MESSAGE));
		else
			SMLM_CHECK(unit, returned(&h, 1));
		(void)run_through(unit, &h, h.clock, 0, GRANT);
		SMLM_CHECK(unit, returned(&h, 0));
		SMLM_CHECK_EQ(unit, frame_of(&h, 0)[12],
		    rows[i].outcome == SENT);
		host_close(&h);
	}
}

/*
 * The refusals after the owner has ended: a reply above the limit is too large
 * still, and any other is closed.
 */
static void
test_owner_ended(smlm_unit_t *unit)
{
	for (uint32_t large = 0; large < 2; large++) {
		program_t p = program_of(false);
		host_t h;

		client(&p, 24, 1);
		p.classes[0].mailbox = TEXT + 1;
		p.classes[0].mailbox_bytes = 128;
		smlm_op_expect(&p.code, 0);
		word_in(&p, 8, 1);
		smlm_op_sends(&p.code, 8, 0, ADDRESS);
		finish(&p);
		client(&p, 24, 0);
		p.classes[1].mailbox = ADDRESS + 1;
		smlm_op_recv(&p.code, 0, ADDRESS);
		/* The first process has returned when this wait is over. */
		pair_in(&p, 12, 9);
		word_in(&p, 14, 0);
		smlm_op_recvby(&p.code, 12, ADDRESS);
		word_in(&p, 8, large != 0 ? 800 : 8);
		smlm_op_build(&p.code, 8, 0);
		word_in(&p, 11, large != 0 ? 800 : 8);
		smlm_op_putz(&p.code, 11);
		smlm_op_seal(&p.code, 8);
		smlm_op_reply(&p.code, 0, 8, TEXT);
		finish(&p);
		(void)run_program(unit, &h, &p, GRANT);
		SMLM_CHECK(unit, returned(&h, 0) && returned(&h, 1));
		SMLM_CHECK_EQ(unit, frame_of(&h, 1)[0], large != 0 ? TOO_LARGE :
		    CLOSED);
		host_close(&h);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_once),
	SMLM_UNIT_CASE(test_late),
	SMLM_UNIT_CASE(test_timeout_names),
	SMLM_UNIT_CASE(test_full_ring),
	SMLM_UNIT_CASE(test_forged),
	SMLM_UNIT_CASE(test_quota),
	SMLM_UNIT_CASE(test_alone),
	SMLM_UNIT_CASE(test_request),
	SMLM_UNIT_CASE(test_wakes),
	SMLM_UNIT_CASE(test_restart),
	SMLM_UNIT_CASE(test_prices),
	SMLM_UNIT_CASE(test_long_answer),
	SMLM_UNIT_CASE(test_owner_ended),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
