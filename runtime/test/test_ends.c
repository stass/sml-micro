/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The end of a process and its cleanup, and the halt of an app: what the next
 * process in its slot finds, what each unit does and costs, who pays for it,
 * and what the others learn.  The next process begins in the slot as the cleanup
 * left it, so whatever the cleanup forgets is there.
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
		SMLM_CHECK(unit, smlm_health_process(h.e,
		    (smlm_app_id_t){ .number = 1 }, 0, &health) &&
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

/* ------------------------------------------------------- the halt of an app */

#define	HALT		SMLM_SCHED_HALT_TRANCHE

static smlm_app_id_t
numbered(uint32_t number)
{
	return ((smlm_app_id_t){ .number = number });
}

/* A process that never waits. */
static void
spinning(program_t *p)
{
	smlm_label_t again = smlm_asm_label(&p->code);

	function(p, 1, WORD, 64);
	smlm_asm_place(&p->code, again);
	smlm_op_jmp(&p->code, again);
}

/*
 * An app of three processes: one that never waits, one that waits with a
 * deadline, a timer that repeats and a message in its ring, and one that has
 * returned.  The first two serve as services 0 and 1.
 */
static void
of_three(program_t *p)
{
	*p = (program_t){ .code.size = 0 };
	spinning(p);
	registering(p, 12, 2);
	timer(p, 0, 3, 50, true, 7);
	pair_in(p, 4, 900);
	word_in(p, 6, 0);
	smlm_op_recvby(&p->code, 4, WORD);
	smlm_op_ret(&p->code, 0, 1);
	function(p, 8, WORD, 0);
	p->classes[2].mailbox = 0;
	smlm_op_ret(&p->code, 0, 1);
}

/* Two apps, the first spinning() and the second of_three(), started. */
static void
two_open(smlm_unit_t *unit, host_t *h, uint32_t options)
{
	program_t p[2] = { { .code.size = 0 } };
	bool loaded = false;

	spinning(&p[0]);
	of_three(&p[1]);
	hosts_load(unit, h, p, 2, TICK_HZ,
	    (smlm_config_t){ .options = options }, &loaded);
	SMLM_CHECK(unit, loaded);
	SMLM_CHECK_EQ(unit, smlm_start(h->e), SMLM_OK);
}

static smlm_app_health_t
app_health(const host_t *h, uint32_t app)
{
	smlm_app_health_t health = { .state = 0 };

	(void)smlm_health_app(h->e, numbered(app + 1), &health);
	return (health);
}

static smlm_process_health_t
process_health(const host_t *h, uint32_t app, uint32_t process)
{
	smlm_process_health_t health = { .state = 0 };

	(void)smlm_health_process(h->e, numbered(app + 1), process,
	    &health);
	return (health);
}

/*
 * A stop between two runs: from the return on nothing reaches a process of the
 * app.  The next run pays for a visit of each slot before anything else, from
 * the grant alone and in the app's account, busy or not, and gives up what does
 * not fit; the other app has its turns, the halted one runs only the cleanups,
 * nothing of it comes due, and a second stop adds nothing.
 */
static void
test_halt(smlm_unit_t *unit)
{
	const smlm_peers_t *peers;
	const smlm_process_slot_t *s;
	const uint32_t message = 9;
	uint32_t address[3];
	uint64_t served;
	smlm_result_t r;
	host_t h;

	two_open(unit, &h, 0);
	r = smlm_run(h.e, 2000, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT);
	peers = smlm_engine_peers(h.e, 1);
	s = peers->slots;
	SMLM_CHECK(unit, s[0].process != NULL && s[1].process != NULL &&
	    s[2].process == NULL && smlm_peer_at(peers, 1, 0) == &s[1]);
	SMLM_CHECK(unit, app_health(&h, 1).state == SMLM_APP_RUNNING &&
	    app_health(&h, 1).quiet == 1);
	SMLM_CHECK(unit, smlm_timers_earliest(peers->timers) != SMLM_DUE_NEVER);

	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(0)), SMLM_ERR_NO_APP);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(3)), SMLM_ERR_NO_APP);
	SMLM_CHECK_EQ(unit, app_health(&h, 1).state, SMLM_APP_RUNNING);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(2)), SMLM_OK);
	SMLM_CHECK(unit, app_health(&h, 1).state == SMLM_APP_STOPPED &&
	    app_health(&h, 1).quiet == 0 &&
	    app_health(&h, 0).state == SMLM_APP_RUNNING);
	SMLM_CHECK(unit, process_health(&h, 1, 1).state ==
	    SMLM_PROCESS_STOPPED && process_health(&h, 1, 1).end ==
	    SMLM_END_NONE);
	/* No path into a process that the halt has not visited yet. */
	SMLM_CHECK(unit, s[1].process != NULL);
	SMLM_CHECK(unit, smlm_peer_at(peers, 1, 0) == NULL &&
	    smlm_peer_at(peers, 0, 0) == NULL);
	address[0] = peers->registrations;
	address[1] = 1;
	address[2] = 0;
	SMLM_CHECK_EQ(unit, smlm_peers_reply(peers, s[2].objects, 0, WORD,
	    &message, address), SMLM_SENDING_DONE);
	SMLM_CHECK_EQ(unit, address[0], SMLM_ISA_SEND_OUTCOME_CLOSED);

	/* A grant below a visit ends nothing, and the engine is runnable. */
	r = smlm_run(h.e, HALT - 1, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT && r.spent == 0 &&
	    r.needed == HALT && r.wake == 0);
	for (uint32_t i = 0; i < 3; i++) {
		SMLM_CHECK(unit, app_health(&h, 1).quiet == 0 &&
		    (i == 2 || s[i].process != NULL));
		r = smlm_run(h.e, HALT, SMLM_NEVER);
		SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT &&
		    r.spent == HALT && s[i].process == NULL);
		SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(2)), SMLM_OK);
	}
	SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 1) == 3 * HALT &&
	    smlm_engine_mandatory(h.e, 0) == 0);
	SMLM_CHECK(unit, process_health(&h, 1, 0).end == SMLM_END_STOPPED &&
	    process_health(&h, 1, 1).end == SMLM_END_STOPPED &&
	    process_health(&h, 1, 2).end == SMLM_END_RETURNED);

	/* Past the timer and the deadline: a cleanup and the other app. */
	h.clock = 1000;
	served = smlm_engine_served(h.e, 1);
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT);
	SMLM_CHECK(unit, app_health(&h, 1).quiet == 1 && is_clean(&s[1]));
	SMLM_CHECK(unit, smlm_engine_served(h.e, 1) - served <=
	    SMLM_SCHED_TIMER_TRANCHE &&
	    smlm_timers_earliest(peers->timers) == SMLM_DUE_NEVER);
	SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 1) == 3 * HALT &&
	    app_health(&h, 0).state == SMLM_APP_RUNNING &&
	    smlm_engine_scheduler(h.e)->apps[1].slots.ready_count == 0);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(2)), SMLM_OK);
	SMLM_CHECK_EQ(unit, app_health(&h, 1).quiet, 1);
	host_close(&h);
}

/*
 * An app whose process waits has no fuel of its own, and is halted all the
 * same; the engine goes idle.  Then an app that has ended by itself is stopped:
 * the visit finds nothing, and what its end left for the host is as it was.
 */
static void
test_halt_without_fuel(smlm_unit_t *unit)
{
	program_t p[2] = { { .code.size = 0 }, { .code.size = 0 } };
	bool loaded = false;
	smlm_result_t r;
	host_t h;

	registering(&p[0], 1, 0);
	smlm_op_ret(&p[0].code, 0, 1);
	registering(&p[1], 8, 0);
	receive(&p[1], 0);
	smlm_op_ret(&p[1].code, 0, 1);
	hosts_load(unit, &h, p, 2, TICK_HZ, (smlm_config_t){ 0 }, &loaded);
	SMLM_CHECK(unit, loaded);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).reason,
	    SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, smlm_engine_scheduler(h.e)->apps[1].deficit, 0);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(2)), SMLM_OK);
	r = smlm_run(h.e, HALT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT && r.spent == HALT &&
	    r.needed == STEP);
	SMLM_CHECK_EQ(unit, process_health(&h, 1, 0).end, SMLM_END_STOPPED);
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.spent == 2 * STEP &&
	    r.wake == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, app_health(&h, 1).quiet, 1);

	SMLM_CHECK_EQ(unit, app_health(&h, 0).state, SMLM_APP_STOPPED);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(1)), SMLM_OK);
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.spent == HALT);
	SMLM_CHECK(unit, process_health(&h, 0, 0).end == SMLM_END_RETURNED &&
	    app_health(&h, 0).quiet == 1);
	host_close(&h);
}

/*
 * An app of two processes asleep, the first without a mailbox, and one that
 * faults beside them.  The fault reaches neither: each sleeps its own time.  A
 * stop ends both and takes their due times with them: the visits and the
 * cleanups are all that is owed, the app is quiet, no wake is left, and past
 * the instants nothing is served.
 */
static void
test_sleepers_ended(smlm_unit_t *unit)
{
	for (uint32_t stops = 0; stops < 2; stops++) {
		program_t p = { .code.size = 0 };
		const smlm_peers_t *peers;
		uint32_t spent = 0;
		smlm_result_t r;
		host_t h;

		without_mailbox(&p, SLEEPER_SLOTS);
		sleep_past(&p, 50);
		smlm_op_ret(&p.code, 0, 1);
		function(&p, SLEEPER_SLOTS, WORD, 32);
		sleep_past(&p, 60);
		smlm_op_ret(&p.code, 0, 1);
		registering(&p, SLEEPER_SLOTS, 0);
		timer(&p, 0, 3, 5, false, 7);
		smlm_op_ret(&p.code, 0, 1);
		host_open(unit, &h, &p, TICK_HZ, 0);
		peers = smlm_engine_peers(h.e, 0);
		SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 51);
		SMLM_CHECK(unit, faulted(&h, 2, SMLM_ISA_FAULT_QUOTA));
		SMLM_CHECK(unit, peers->slots[0].inbox == NULL &&
		    peers->slots[1].inbox != NULL);
		SMLM_CHECK(unit, peers->slots[0].process != NULL &&
		    peers->slots[1].process != NULL);
		if (stops == 0) {
			SMLM_CHECK(unit, run_out(unit, &h, 51, GRANT,
			    &spent) == 61);
			SMLM_CHECK(unit, returned(&h, 0) && !returned(&h, 1));
			SMLM_CHECK(unit, run_out(unit, &h, 61, GRANT,
			    &spent) == SMLM_NEVER);
			SMLM_CHECK(unit, returned(&h, 1));
			host_close(&h);
			continue;
		}
		SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(1)), SMLM_OK);
		r = smlm_run(h.e, GRANT, SMLM_NEVER);
		SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE &&
		    r.wake == SMLM_NEVER);
		SMLM_CHECK(unit, process_health(&h, 0, 0).end ==
		    SMLM_END_STOPPED && process_health(&h, 0, 1).end ==
		    SMLM_END_STOPPED);
		SMLM_CHECK_EQ(unit, app_health(&h, 0).quiet, 1);
		SMLM_CHECK(unit, smlm_timers_earliest(peers->timers) ==
		    SMLM_DUE_NEVER);
		h.clock = 1000;
		r = smlm_run(h.e, GRANT, SMLM_NEVER);
		SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.spent == 0 &&
		    r.wake == SMLM_NEVER);
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 0);
		host_close(&h);
	}
}

/*
 * A stop before the start leaves the app out of it, for good and for nothing:
 * the other app starts, and the engine has nothing to end.
 */
static void
test_stop_before_start(smlm_unit_t *unit)
{
	program_t p[2] = { { .code.size = 0 }, { .code.size = 0 } };
	bool loaded = false;
	smlm_result_t r;
	host_t h;

	spinning(&p[0]);
	registering(&p[1], 1, 0);
	smlm_op_ret(&p[1].code, 0, 1);
	hosts_load(unit, &h, p, 2, TICK_HZ, (smlm_config_t){ 0 }, &loaded);
	SMLM_CHECK(unit, loaded);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(1)), SMLM_OK);
	SMLM_CHECK(unit, app_health(&h, 0).state == SMLM_APP_STOPPED &&
	    app_health(&h, 0).quiet == 1 &&
	    app_health(&h, 1).state == SMLM_APP_ADMITTED);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(1)), SMLM_OK);
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 0) == 0 &&
	    app_health(&h, 0).quiet == 1 &&
	    process_health(&h, 0, 0).state == SMLM_PROCESS_STOPPED &&
	    process_health(&h, 0, 0).end == SMLM_END_NONE &&
	    process_health(&h, 1, 0).end == SMLM_END_RETURNED);
	host_close(&h);
}

/*
 * A stop request is found between two windows of the visits, the rest is done
 * by the next run, and in all there is one for each of the app's processes,
 * whatever they are at.
 */
static void
test_stop_between_visits(smlm_unit_t *unit)
{
	enum { PROCESSES = 20 };
	program_t p = { .code.size = 0 };
	smlm_result_t r;
	host_t h;

	spinning(&p);
	p.classes[0].start = PROCESSES;
	p.classes[0].slots = PROCESSES;
	host_open(unit, &h, &p, TICK_HZ, 0);
	SMLM_CHECK_EQ(unit, smlm_run(h.e, 1000, SMLM_NEVER).reason,
	    SMLM_RUN_GRANT);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(1)), SMLM_OK);
	h.stop_at = 1;
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_STOP && r.wake == 0 &&
	    r.spent == SMLM_ISA_POLL);
	SMLM_CHECK(unit, slot_at(&h, 0, SMLM_ISA_POLL / HALT - 1)->process ==
	    NULL && slot_at(&h, 0, SMLM_ISA_POLL / HALT)->process != NULL);
	h.stop_at = 0;
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE &&
	    app_health(&h, 0).quiet == 1);
	SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 0) == PROCESSES * HALT);
	host_close(&h);
}

/* Whether the process of the slot stands inside an instruction. */
static bool
inside(const smlm_process_slot_t *s)
{
	const smlm_owner_t nobody = { .kind = SMLM_PENDING_MESSAGE,
	    .pc = UINT32_MAX };
	const smlm_message_place_t *place;

	return (smlm_objects_packing_room(s->objects, nobody, &place) == NULL);
}

/*
 * Halted after any count of steps, two processes that make, send and receive
 * the longest texts leave clean slots, also where one stood inside a send, a
 * receive or a collection.
 */
static void
test_halt_inside(smlm_unit_t *unit)
{
	enum { LIMIT = SMLM_IMAGE_GREATEST_MESSAGE_LIMIT, TEXT = LIMIT - 4 };
	/* One descriptor, of a text: its table and its figures. */
	static const uint32_t text[] = { 1, 4,
	    3 | 1 << 8 | (TEXT / 4 + 3) << 16, 4 | 508 << 16,
	    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_STRING << 16 };
	uint32_t within[2] = { 0, 0 };

	for (uint32_t before = 16; before < 4000; before += 13) {
		program_t p = { .code.size = 0, .schemas = text,
		    .schema_words = sizeof(text) / sizeof(text[0]),
		    .limit = LIMIT };
		uint32_t spent = 0;
		host_t h;

		for (uint32_t i = 0; i < 2; i++) {
			smlm_label_t again = smlm_asm_label(&p.code);

			function(&p, 12, 0, 4 * LIMIT);
			p.classes[i].heap_space_bytes = 2048;
			p.classes[i].stack_bytes = 128;
			smlm_asm_place(&p.code, again);
			if (i == 0) {
				zeros_in(&p, TEXT);
				word_in(&p, 4, 1);
				smlm_op_sends(&p.code, 4, 0, 0);
				smlm_op_yield(&p.code);
			} else {
				smlm_op_reserve(&p.code, TEXT / 4 + 3);
				smlm_op_recv(&p.code, 0, 0);
			}
			smlm_op_jmp(&p.code, again);
		}
		host_open(unit, &h, &p, TICK_HZ, 0);
		SMLM_CHECK_EQ(unit, smlm_run(h.e, before, SMLM_NEVER).reason,
		    SMLM_RUN_GRANT);
		for (uint32_t i = 0; i < 2; i++) {
			SMLM_CHECK(unit, slot_at(&h, 0, i)->process != NULL);
			within[i] += inside(slot_at(&h, 0, i));
		}
		SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(1)), SMLM_OK);
		SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) ==
		    SMLM_NEVER);
		for (uint32_t i = 0; i < 2; i++)
			SMLM_CHECK(unit, is_clean(slot_at(&h, 0, i)) &&
			    !inside(slot_at(&h, 0, i)));
		host_close(&h);
	}
	SMLM_CHECK(unit, within[0] > 0 && within[1] > 0);
}

/*
 * What an app halted at one moment leaves does not depend on the grants that
 * follow, nor on single step: the same fuel in all, and the engine is quiet.
 * Then a new engine takes the arenas and loads and runs the apps again.
 */
static void
test_halt_in_grants(smlm_unit_t *unit)
{
	static const uint32_t grants[] = { GRANT, 1, 7, 64 };
	uint32_t whole = 0;

	for (uint32_t i = 0; i < 2 * sizeof(grants) / sizeof(grants[0]); i++) {
		const smlm_config_t cfg = { .apps = 2,
		    .normal_bytes = 1 << 17 };
		smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
		smlm_port_t port = { .now = now, .alarm = alarm,
		    .tick_hz = TICK_HZ };
		smlm_app_id_t id = { .number = 0 };
		uint32_t spent = 0;
		host_t h;

		two_open(unit, &h, i % 2 != 0 ? SMLM_OPTION_SINGLE_STEP : 0);
		SMLM_CHECK_EQ(unit, smlm_run(h.e, 1999, SMLM_NEVER).reason,
		    SMLM_RUN_GRANT);
		SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(2)), SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_stop(h.e, numbered(1)), SMLM_OK);
		SMLM_CHECK(unit, run_out(unit, &h, 0, grants[i / 2], &spent) ==
		    SMLM_NEVER);
		if (i == 0)
			whole = spent;
		SMLM_CHECK_EQ(unit, spent, whole);
		SMLM_CHECK(unit, app_health(&h, 0).quiet == 1 &&
		    app_health(&h, 1).quiet == 1);

		port.ctx = &h;
		SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
		arena.base = h.normal;
		SMLM_CHECK_EQ(unit, smlm_init(&h.e, &arena, 1, &cfg, &port),
		    SMLM_OK);
		for (uint32_t a = 0; a < 2; a++) {
			program_t p = { .code.size = 0 };
			smlm_image_t image = {
			    .bytes = h.image + IMAGE_MAX * a };

			if (a == 0)
				spinning(&p);
			else
				of_three(&p);
			image.size = image_of(&p, h.image + IMAGE_MAX * a);
			SMLM_CHECK_EQ(unit, smlm_load(h.e, &image, NULL, &id),
			    SMLM_OK);
			SMLM_CHECK_EQ(unit, id.number, a + 1);
		}
		SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_run(h.e, 2000, SMLM_NEVER).reason,
		    SMLM_RUN_GRANT);
		SMLM_CHECK(unit, app_health(&h, 1).state == SMLM_APP_RUNNING &&
		    slot_at(&h, 1, 2)->process == NULL);
		host_close(&h);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_next_begins_clean),
	SMLM_UNIT_CASE(test_units),
	SMLM_UNIT_CASE(test_nothing_reaches),
	SMLM_UNIT_CASE(test_counts),
	SMLM_UNIT_CASE(test_stop_between_units),
	SMLM_UNIT_CASE(test_halt),
	SMLM_UNIT_CASE(test_halt_without_fuel),
	SMLM_UNIT_CASE(test_sleepers_ended),
	SMLM_UNIT_CASE(test_stop_before_start),
	SMLM_UNIT_CASE(test_stop_between_visits),
	SMLM_UNIT_CASE(test_halt_inside),
	SMLM_UNIT_CASE(test_halt_in_grants),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
