/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The end of a process and its cleanup: what the next process in its slot finds,
 * what each unit does and costs, who pays for it, and what the others learn.
 * The next process begins in the slot as the cleanup left it, so whatever the
 * cleanup forgets is there.
 */

#include "process_block.h"
#include "smlm_sched.h"
#include "timed_programs.h"

#define	STEP		SMLM_SCHED_CLEANUP_STEP
#define	RECORDS		SMLM_SCHED_CLEANUP_RECORDS

#ifdef SMLM_TIMERS_COUNTED
smlm_timers_work_t smlm_timers_work;
#endif

static smlm_process_slot_t *
slot_at(const host_t *h, uint32_t app, uint32_t process)
{
	return (&smlm_engine_peers(h->e, app)->slots[process]);
}

/* Whether a process can begin in the slot and finds nothing of another. */
static bool
is_clean(const smlm_process_slot_t *s)
{
	const smlm_registrations_t *r = &s->inbox->registrations;
	bool clean = smlm_process_slot_can_begin(s) &&
	    smlm_mailbox_empty(&s->inbox->mailbox);

	for (uint32_t i = 0; i < r->count; i++)
		clean = clean && !r->slots[i].open && !r->slots[i].marked &&
		    r->slots[i].firings == 0;
	return (clean && smlm_frontier(s->objects, SMLM_SPACE_HEAP) == 1);
}

/* Begins the next process of the only app's first class in the block at base. */
static void
begin(smlm_unit_t *unit, const host_t *h, const program_t *p, void *base)
{
	const smlm_peers_t *peers = smlm_engine_peers(h->e, 0);
	smlm_process_block_t block;

	SMLM_CHECK(unit, smlm_process_block(&p->classes[0], SMLM_EXCHANGE_LIMIT,
	    &block));
	SMLM_CHECK(unit, smlm_process_block_begin(&block, base, &p->classes[0],
	    smlm_engine_app(h->e, 0), peers, 0).started);
	(void)smlm_sched_wake(peers->sched, 0, 0);
}

/*
 * A process fills most of its heap, takes one of three messages, arms a timer of
 * an hour that repeats and one of 5 ticks, and faults for want of a slot.  The
 * host is not told to come back, two messages are counted, and the next process
 * finds a free heap, no message and no timer, and none comes.  The same on every
 * grant and in single step.
 */
static void
test_next_begins_clean(smlm_unit_t *unit)
{
	static const uint32_t grants[] = { GRANT, 1, 7, 64 };
	smlm_process_health_t health;
	uint32_t whole = 0;

	for (uint32_t i = 0; i < 2 * sizeof(grants) / sizeof(grants[0]); i++) {
		const uint32_t grant = grants[i / 2];
		program_t p = { .code.size = 0 };
		const smlm_process_slot_t *s;
		uint32_t spent = 0;
		void *base;
		host_t h;

		registering(&p, 8, 2);
		p.classes[0].mailbox_bytes = 64;
		zeros_in(&p, 300);
		receive(&p, 4);
		timer(&p, 0, 3, UINT64_C(3600000000), true, 7);
		timer(&p, 0, 3, 5, false, 8);
		timer(&p, 0, 3, 5, false, 9);
		smlm_op_ret(&p.code, 0, 1);
		function(&p, 8, WORD, 0);
		p.classes[1].mailbox = 0;
		for (uint32_t m = 1; m <= 3; m++)
			send_word(&p, 0, m);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ,
		    i % 2 != 0 ? SMLM_OPTION_SINGLE_STEP : 0);
		s = slot_at(&h, 0, 0);
		base = s->process;
		SMLM_CHECK(unit, run_out(unit, &h, 0, grant, &spent) ==
		    SMLM_NEVER);
		SMLM_CHECK(unit, faulted(&h, 0, SMLM_ISA_FAULT_QUOTA) &&
		    returned(&h, 1) && frame_of(&h, 0)[4] == 1);
		if (i == 0)
			whole = spent;
		SMLM_CHECK_EQ(unit, spent, whole);
		SMLM_CHECK(unit, is_clean(s) && s->discarded == 2);
		SMLM_CHECK(unit, smlm_health_process(h.e, 0, 0, &health) &&
		    health.discarded == 2);

		begin(unit, &h, &p, base);
		SMLM_CHECK(unit, smlm_peer_at(smlm_engine_peers(h.e, 0), 0,
		    0) == NULL && smlm_peer_at(smlm_engine_peers(h.e, 0), 0,
		    1) == s);
		SMLM_CHECK(unit, run_out(unit, &h, 5, grant, &spent) ==
		    SMLM_NEVER);
		SMLM_CHECK(unit, s->process != NULL && frame_of(&h, 0)[4] == 0);
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 0);
		host_close(&h);
	}
}

/*
 * What a cleanup costs: a unit for each registration slot, one for each
 * SMLM_SCHED_CLEANUP_RECORDS records or part of them, and one for the memory,
 * whatever the heap; no unit removes more, each is paid by itself, and the app
 * whose process ended pays for them all.
 */
static void
test_units(smlm_unit_t *unit)
{
	static const uint32_t messages[] = { 0, 1, RECORDS, RECORDS + 1, 100 };
	const uint8_t word[4] = { 0 };

	for (uint32_t i = 0; i < sizeof(messages) / sizeof(messages[0]); i++) {
		const uint32_t in_ring = messages[i] == 0 ? 1 :
		    (messages[i] + RECORDS - 1) / RECORDS;
		program_t p[2] = { { .code.size = 0 }, { .code.size = 0 } };
		uint32_t units = 0, before;
		const smlm_sched_t *sched;
		smlm_process_slot_t *s;
		bool loaded = false;
		smlm_result_t r;
		host_t h;

		registering(&p[0], 8, 0);
		receive(&p[0], 0);
		smlm_op_ret(&p[0].code, 0, 1);
		registering(&p[1], 8, 3);
		p[1].classes[0].mailbox_bytes = 1616;
		for (uint32_t t = 0; t < 4; t++)
			timer(&p[1], 0, 3, 50, true, 7);
		smlm_op_ret(&p[1].code, 0, 1);
		hosts_load(unit, &h, p, 2, TICK_HZ, (smlm_config_t){ 0 },
		    &loaded);
		SMLM_CHECK(unit, loaded);
		SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
		s = slot_at(&h, 1, 0);
		for (uint32_t m = 0; m < messages[i]; m++)
			SMLM_CHECK(unit, smlm_mailbox_append(&s->inbox->mailbox,
			    word, sizeof(word), 0, 0));
		sched = smlm_engine_scheduler(h.e);
		do
			r = smlm_run(h.e, 1, SMLM_NEVER);
		while (r.reason == SMLM_RUN_GRANT && (r.needed == 1 ||
		    smlm_run(h.e, r.needed, SMLM_NEVER).spent != 0) &&
		    s->process != NULL);
		SMLM_CHECK(unit, s->process == NULL && s->discarded == 0);
		do {
			before = s->inbox->mailbox.messages;
#ifdef SMLM_TIMERS_COUNTED
			smlm_timers_work = (smlm_timers_work_t){ 0 };
#endif
			r = smlm_run(h.e, STEP, SMLM_NEVER);
			SMLM_CHECK_EQ(unit, r.spent, STEP);
			units++;
			SMLM_CHECK(unit, before - s->inbox->mailbox.messages <=
			    RECORDS * 4);
			SMLM_CHECK_EQ(unit, sched->apps[0].deficit, 0);
#ifdef SMLM_TIMERS_COUNTED
			/* Four entries of the app, two apps: at most an arming. */
			SMLM_CHECK(unit, smlm_timers_work.matches <= 3 &&
			    (smlm_timers_work.matches != 0) == (units <= 3));
			SMLM_CHECK_EQ(unit, smlm_timers_work.probes, 0);
#endif
		} while (r.reason == SMLM_RUN_GRANT && units < 100);
		SMLM_CHECK_EQ(unit, units, 3 + in_ring + 1);
		SMLM_CHECK(unit, is_clean(s) && s->discarded == messages[i]);
		SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE &&
		    r.wake == SMLM_NEVER);
		for (uint32_t a = 0; a < 2; a++)
			SMLM_CHECK(unit, smlm_engine_mandatory(h.e, a) == 0 &&
			    smlm_engine_served(h.e, a) == 0);
		host_close(&h);
	}
}

/*
 * Between the end of a process and its cleanup nothing reaches it: a reply to
 * the target that it left open is refused, as after the cleanup, a due time
 * fires nothing, and the count is that of the end.
 */
static void
test_nothing_reaches(smlm_unit_t *unit)
{
	const uint32_t message = 9;
	program_t p = { .code.size = 0 };
	const smlm_peers_t *peers;
	smlm_process_slot_t *s;
	uint32_t at[3], spent = 0, units = 1;
	smlm_result_t r;
	host_t h;

	registering(&p, 12, 2);
	smlm_op_expect(&p.code, 0);
	timer(&p, 4, 7, 5, true, 7);
	receive(&p, 8);
	smlm_op_ret(&p.code, 0, 1);
	registering(&p, 8, 0);
	receive(&p, 0);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 5);
	peers = smlm_engine_peers(h.e, 0);
	s = slot_at(&h, 0, 0);
	smlm_process_slot_end(s,
	    (smlm_call_t){ .result = SMLM_ISA_RESULT_RETURNED });
	for (uint32_t cleaned = 0; cleaned < 2; cleaned++) {
		memcpy(at, frame_of(&h, 0), sizeof(at));
		SMLM_CHECK_EQ(unit, smlm_peers_reply(peers, slot_at(&h, 0,
		    1)->objects, 0, WORD, &message, at), SMLM_SENDING_DONE);
		SMLM_CHECK_EQ(unit, at[0], SMLM_ISA_SEND_OUTCOME_CLOSED);
		if (cleaned == 0) {
			h.clock = 5;
			r = smlm_run(h.e, SMLM_SCHED_TIMER_TRANCHE, SMLM_NEVER);
			SMLM_CHECK(unit, r.wake == SMLM_NEVER &&
			    smlm_mailbox_empty(&s->inbox->mailbox));
			while (smlm_peers_clean(peers, 0,
			    smlm_engine_app(h.e, 0)))
				units++;
		}
	}
	SMLM_CHECK_EQ(unit, units, 4);
	SMLM_CHECK(unit, is_clean(s) && s->discarded == 0);
	host_close(&h);
}

/*
 * Of the registrations that a process leaves, those that nobody will take count,
 * once each: a timer that has fired again and again and a target with an answer,
 * and neither a canceled one, whose marker is in the ring, nor one that waits.
 */
static void
test_counts(smlm_unit_t *unit)
{
	program_t p = { .code.size = 0 };
	const smlm_process_slot_t *s;
	uint32_t spent = 0;
	host_t h;

	registering(&p, 17, 4);
	p.classes[0].stack_bytes = 128;
	timer(&p, 0, 3, 1, true, 7);
	timer(&p, 4, 7, 1, false, 9);
	for (uint32_t i = 0; i < 8; i++)
		smlm_op_yield(&p.code);
	smlm_op_expect(&p.code, 8);
	word_in(&p, 12, 5);
	smlm_op_reply(&p.code, 8, 12, WORD);
	smlm_op_expect(&p.code, 13);
	/* Last, so that no other registration takes its slot and its marker. */
	smlm_op_cancel(&p.code, 4);
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	h.step = 1;
	(void)run_out(unit, &h, 0, GRANT, &spent);
	s = slot_at(&h, 0, 0);
	SMLM_CHECK(unit, returned(&h, 0) && is_clean(s));
	SMLM_CHECK_EQ(unit, frame_of(&h, 0)[8], SMLM_ISA_SEND_OUTCOME_SENT);
	SMLM_CHECK_EQ(unit, s->discarded, 2);
	host_close(&h);
}

/*
 * A stop is found after one window of units, and the next run goes on with the
 * rest.
 */
static void
test_stop_between_units(smlm_unit_t *unit)
{
	enum { SLOTS = 20, RETURN = 4 };
	program_t p = { .code.size = 0 };
	const smlm_process_slot_t *s;
	smlm_result_t r;
	host_t h;

	registering(&p, 1, SLOTS);
	p.classes[0].mailbox_bytes = 256;
	smlm_op_ret(&p.code, 0, 1);
	host_open(unit, &h, &p, TICK_HZ, 0);
	s = slot_at(&h, 0, 0);
	h.stop_at = RETURN + 1;
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_STOP && r.wake == 0);
	SMLM_CHECK_EQ(unit, r.spent, RETURN + SMLM_ISA_POLL);
	SMLM_CHECK_EQ(unit, s->cleanup, SLOTS + 2 - SMLM_ISA_POLL / STEP);
	h.stop_at = 0;
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && is_clean(s));
	SMLM_CHECK_EQ(unit, r.spent, (SLOTS + 2) * STEP - SMLM_ISA_POLL);
	host_close(&h);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_next_begins_clean),
	SMLM_UNIT_CASE(test_units),
	SMLM_UNIT_CASE(test_nothing_reaches),
	SMLM_UNIT_CASE(test_counts),
	SMLM_UNIT_CASE(test_stop_between_units),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
