/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A process that begins again after its end, from an image that asks for it:
 * when it does, what it finds, what that costs and whom, how often, and what
 * a halt makes of it.  A tick is a millisecond here, so the first wait is one.
 */

#include "smlm_sched.h"
#include "timed_programs.h"

#define	MS_HZ		1000u
#define	DAY_US		86400000000u
/* A stack of four units of clearing. */
#define	STACK_WORDS	(4 * SMLM_SCHED_CLEARING_WORDS)

#define	ON(fault, exit)	SMLM_IMAGE_FAULT_POLICY_##fault,	\
			SMLM_IMAGE_EXIT_POLICY_##exit

#ifdef SMLM_TIMERS_COUNTED
smlm_timers_work_t smlm_timers_work;
#endif

static smlm_process_slot_t *
slot_at(const host_t *h, uint32_t process)
{
	return (&smlm_engine_peers(h->e, 0)->slots[process]);
}

/* When the wait of the process in slot process is over, and when a restart's is. */
static uint64_t
wait_due(const host_t *h, uint32_t process)
{
	return (smlm_timers_due(smlm_engine_peers(h->e, 0)->timers, 0,
	    smlm_slot_wait_entry(slot_at(h, process))));
}

static uint64_t
restart_due(const host_t *h, uint32_t process)
{
	return (smlm_timers_due(smlm_engine_peers(h->e, 0)->timers, 0,
	    smlm_slot_restart_entry(slot_at(h, process))));
}

static uint32_t
app_state(const host_t *h)
{
	smlm_app_health_t health = { 0 };

	(void)smlm_health_app(h->e, (smlm_app_id_t){ .number = 1 }, &health);
	return (health.state);
}

/* Whether the process is in the state, begun again so often, after such an end. */
static bool
is(const host_t *h, uint32_t process, uint32_t state, uint32_t restarts,
    uint32_t end)
{
	smlm_process_health_t p;

	return (smlm_health_process(h->e, (smlm_app_id_t){ .number = 1 },
	    process, &p) && p.state == state && p.restarts == restarts &&
	    p.end == end && (p.fault != NULL) == (end == SMLM_END_FAULTED));
}

/* The first class restarts, at most limit times in a window. */
static void
restarts(program_t *p, uint32_t on_fault, uint32_t on_exit, uint32_t limit,
    uint32_t window_ms)
{
	p->restarts[p->restart_count++] = (smlm_restart_t){
	    .on_fault = on_fault, .on_exit = on_exit, .limit = limit,
	    .window_ms = window_ms };
}

/* A division by zero, which ends the process. */
static void
fault(program_t *p)
{
	word_in(p, 10, 77);
	word_in(p, 11, 0);
	smlm_op_divu(&p->code, 10, 11);
	smlm_op_ret(&p->code, 0, 1);
}

/* A process that waits for a message that nobody sends. */
static void
bystander(program_t *p)
{
	function(p, 12, WORD, 64);
	receive(p, 0);
	smlm_op_ret(&p->code, 0, 1);
}

/*
 * A process that faults at once returns after 1, 2 and 4 ticks beside one that
 * goes on, however late the host comes, and its fourth end stops the app.
 */
static void
test_comes_back(smlm_unit_t *unit)
{
	static const uint64_t late[] = { 0, 5000 };
	uint32_t spent = 0;
	uint64_t at, wake;

	for (size_t i = 0; i < sizeof(late) / sizeof(late[0]); i++) {
		program_t p = { 0 };
		host_t h;

		function(&p, 12, WORD, 64);
		fault(&p);
		bystander(&p);
		restarts(&p, ON(RESTART, STOP), 3, 1000);
		host_open(unit, &h, &p, MS_HZ, 0);
		at = 0;
		for (uint32_t n = 0; n < 3; n++) {
			wake = run_out(unit, &h, at, GRANT, &spent);
			SMLM_CHECK(unit, wake == at + (UINT64_C(1) << n));
			SMLM_CHECK(unit, is(&h, 0, SMLM_PROCESS_RESTARTING, n,
			    SMLM_END_FAULTED));
			SMLM_CHECK(unit, is(&h, 1, SMLM_PROCESS_LIVE, 0,
			    SMLM_END_NONE));
			SMLM_CHECK_EQ(unit, app_state(&h), SMLM_APP_RUNNING);
			at = wake + late[i];
		}
		wake = run_out(unit, &h, at, GRANT, &spent);
		SMLM_CHECK(unit, wake == SMLM_NEVER);
		SMLM_CHECK_EQ(unit, app_state(&h), SMLM_APP_ESCALATED);
		SMLM_CHECK(unit, is(&h, 0, SMLM_PROCESS_STOPPED, 3,
		    SMLM_END_FAULTED));
		SMLM_CHECK(unit, is(&h, 1, SMLM_PROCESS_STOPPED, 0,
		    SMLM_END_STOPPED));
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) ==
		    3 * SMLM_SCHED_TIMER_TRANCHE);
		SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 0) ==
		    2 * SMLM_SCHED_HALT_TRANCHE);
		host_close(&h);
	}
}

/*
 * A process that lives ten ticks: the restart before last leaves a window of ten
 * and is still in one of eleven.
 */
static void
test_window(smlm_unit_t *unit)
{
	uint32_t spent = 0;
	uint64_t wake;

	for (uint32_t window = 10; window <= 11; window++) {
		program_t p = { 0 };
		host_t h;

		registering(&p, 12, 1);
		timer(&p, 0, 4, 10000, false, 1);
		receive(&p, 0);
		fault(&p);
		restarts(&p, ON(RESTART, STOP), 1, window);
		host_open(unit, &h, &p, MS_HZ, 0);
		wake = run_out(unit, &h, 0, GRANT, &spent);
		for (uint32_t life = 0; life < 5; life++) {
			SMLM_CHECK(unit, wake == life * 11 + 10);
			wake = run_out(unit, &h, wake, GRANT, &spent);
			if (window == 11 && life == 1)
				break;
			SMLM_CHECK(unit, wake == life * 11 + 11);
			wake = run_out(unit, &h, wake, GRANT, &spent);
		}
		SMLM_CHECK_EQ(unit, app_state(&h), window == 10 ?
		    SMLM_APP_RUNNING : SMLM_APP_ESCALATED);
		SMLM_CHECK_EQ(unit, wake == SMLM_NEVER, window == 11);
		host_close(&h);
	}
}

/*
 * A process with a timer of a day and a word in its frame faults.  Nothing
 * reaches the slot while it waits; the next process has another address, is
 * found by the service from its start on, before its stack is clear, and begins
 * with a clear stack, no timer and a cost that is stated.
 */
static void
test_begins_clean(smlm_unit_t *unit)
{
	program_t p = { 0 };
	const smlm_process_slot_t *s;
	const smlm_peers_t *peers;
	uint32_t first = 0, second = 0, used = 0;
	uint32_t callers[SMLM_HEALTH_CALLERS];
	smlm_result_t r;
	host_t h;

	registering(&p, 12, 2);
	p.classes[0].stack_bytes = STACK_WORDS * 4;
	timer(&p, 0, 4, DAY_US, false, 1);
	fault(&p);
	restarts(&p, ON(RESTART, STOP), 16, 1000);
	host_open(unit, &h, &p, MS_HZ, 0);
	peers = smlm_engine_peers(h.e, 0);
	s = slot_at(&h, 0);
	SMLM_CHECK(unit, smlm_peer_of_service(peers, 0) == s);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &first) == 1);
	SMLM_CHECK(unit, smlm_peer_of_service(peers, 0) == NULL &&
	    smlm_peer_at(peers, 0, 0) == NULL &&
	    smlm_peer_at(peers, 0, 1) == NULL);
	SMLM_CHECK(unit, s->stack[10] == 77);

	/* The due time's tranche alone makes the process live. */
	h.clock = 1;
	r = smlm_run(h.e, SMLM_SCHED_TIMER_TRANCHE, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT &&
	    r.needed == SMLM_SCHED_CLEARING_STEP);
	SMLM_CHECK(unit, smlm_peer_of_service(peers, 0) == s &&
	    smlm_peer_at(peers, 0, 0) == NULL &&
	    smlm_peer_at(peers, 0, 1) == s);
	SMLM_CHECK(unit, is(&h, 0, SMLM_PROCESS_LIVE, 1, SMLM_END_FAULTED));
	SMLM_CHECK_EQ(unit, smlm_health_callers(h.e,
	    (smlm_app_id_t){ .number = 1 }, 0, callers), 0);
	for (uint32_t unit_of = 0; unit_of < 4; unit_of++) {
		SMLM_CHECK(unit, s->starting > SMLM_STARTING_CLEARED ||
		    s->stack[10] == 0);
		r = smlm_run(h.e, SMLM_SCHED_CLEARING_STEP, SMLM_NEVER);
		second += r.spent;
	}
	for (uint32_t i = 0; i < STACK_WORDS; i++)
		used += s->stack[i] != 0;
	SMLM_CHECK(unit, s->starting == SMLM_STARTING_CLEARED && used == 0);
	SMLM_CHECK_EQ(unit, second, 4 * SMLM_SCHED_CLEARING_STEP);
	SMLM_CHECK(unit, smlm_timers_due(peers->timers, 0, 0) ==
	    SMLM_DUE_NEVER);

	/* The second life costs what the first did. */
	second = 0;
	SMLM_CHECK(unit, run_out(unit, &h, 1, GRANT, &second) == 3);
	SMLM_CHECK_EQ(unit, second, first);
	host_close(&h);
}

/*
 * A stop of the app while a slot waits, while its cleanup is under way and while
 * the next process clears its stack: none begins after it, and the host is not
 * asked to come back.
 */
static void
test_halt_cancels(smlm_unit_t *unit)
{
	const smlm_app_id_t app = { .number = 1 };
	uint32_t spent = 0, next = 1;

	for (int when = 0; when < 3; when++) {
		program_t p = { 0 };
		host_t h;

		function(&p, 12, WORD, 64);
		p.classes[0].stack_bytes = STACK_WORDS * 4;
		fault(&p);
		bystander(&p);
		restarts(&p, ON(RESTART, STOP), 3, 1000);
		host_open(unit, &h, &p, MS_HZ, 0);
		if (when == 1) {
			while (slot_at(&h, 0)->process != NULL)
				next = smlm_run(h.e, next, SMLM_NEVER).needed;
			SMLM_CHECK(unit, slot_at(&h, 0)->cleanup != 0);
		} else {
			(void)run_out(unit, &h, 0, GRANT, &spent);
		}
		if (when == 2) {
			h.clock = 1;
			(void)smlm_run(h.e, SMLM_SCHED_TIMER_TRANCHE, SMLM_NEVER);
			SMLM_CHECK(unit, slot_at(&h, 0)->process != NULL);
		}
		SMLM_CHECK_EQ(unit, smlm_stop(h.e, app), SMLM_OK);
		SMLM_CHECK_EQ(unit, app_state(&h), SMLM_APP_STOPPED);
		SMLM_CHECK(unit, run_out(unit, &h, h.clock, GRANT, &spent) ==
		    SMLM_NEVER);
		SMLM_CHECK(unit, run_out(unit, &h, 100, GRANT, &spent) ==
		    SMLM_NEVER);
		SMLM_CHECK(unit, is(&h, 0, SMLM_PROCESS_STOPPED, when == 2,
		    when == 2 ? SMLM_END_STOPPED : SMLM_END_FAULTED));
		SMLM_CHECK_EQ(unit, slot_at(&h, 0)->restarts->state,
		    SMLM_RESTART_NONE);
		SMLM_CHECK(unit, slot_at(&h, 0)->restarts->alive == 0);
		host_close(&h);
	}
}

/* Each kind of end has its own policy. */
static void
test_policies(smlm_unit_t *unit)
{
	uint32_t spent = 0;

	for (int faults = 0; faults < 2; faults++) {
		program_t p = { 0 };
		host_t h;

		function(&p, 12, WORD, 64);
		if (faults)
			fault(&p);
		smlm_op_ret(&p.code, 0, 1);
		restarts(&p, ON(STOP, RESTART), 1, 1000);
		host_open(unit, &h, &p, MS_HZ, 0);
		SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) ==
		    (faults ? SMLM_NEVER : 1));
		SMLM_CHECK(unit, is(&h, 0, faults ? SMLM_PROCESS_STOPPED :
		    SMLM_PROCESS_RESTARTING, 0, faults ? SMLM_END_FAULTED :
		    SMLM_END_RETURNED));
		SMLM_CHECK(unit, run_out(unit, &h, 1, GRANT, &spent) ==
		    SMLM_NEVER);
		SMLM_CHECK_EQ(unit, app_state(&h), faults ? SMLM_APP_STOPPED :
		    SMLM_APP_ESCALATED);
		host_close(&h);
	}
}

/* An end that takes the last identity of the slot stops the app. */
static void
test_retired(smlm_unit_t *unit)
{
	uint32_t spent = 0;

	for (int serial = 0; serial < 2; serial++) {
		program_t p = { 0 };
		host_t h;

		function(&p, 12, WORD, 64);
		fault(&p);
		restarts(&p, ON(RESTART, STOP), 3, 1000);
		host_open(unit, &h, &p, MS_HZ, 0);
		if (serial)
			slot_at(&h, 0)->serial = SMLM_LAST_SERIAL;
		else
			slot_at(&h, 0)->generation = SMLM_LAST_GENERATION - 1;
		SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) ==
		    SMLM_NEVER);
		SMLM_CHECK_EQ(unit, app_state(&h), SMLM_APP_ESCALATED);
		host_close(&h);
	}
}

/*
 * A receive that times out in a slot that has the entry of a wait beside that of
 * its deadline; the instant has passed for the next process, which faults at once.
 */
static void
test_deadline(smlm_unit_t *unit)
{
	program_t p = { 0 };
	uint32_t spent = 0;
	host_t h;

	function(&p, 12, WORD, 64);
	pair_in(&p, 0, 5);
	word_in(&p, 2, 0);
	smlm_op_recvby(&p.code, 0, WORD);
	fault(&p);
	restarts(&p, ON(RESTART, STOP), 3, 1000);
	host_open(unit, &h, &p, MS_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 5);
	SMLM_CHECK(unit, restart_due(&h, 0) == SMLM_DUE_NEVER);
	SMLM_CHECK(unit, run_out(unit, &h, 5, GRANT, &spent) == 6);
	SMLM_CHECK(unit, run_out(unit, &h, 6, GRANT, &spent) == 8);
	host_close(&h);
}

/*
 * A process without a mailbox sleeps past two ticks and faults, in each of its
 * lives, beside one that sleeps past thirty: one entry holds its sleep and the
 * other the wait before its restart, never both, and the neighbor's sleep is as
 * long as it was asked to be.
 */
static void
test_sleeps_and_restarts(smlm_unit_t *unit)
{
	program_t p = { 0 };
	uint64_t at = 0, wake;
	uint32_t spent = 0;
	host_t h;

	without_mailbox(&p, 12);
	sleep_past(&p, 2000);
	fault(&p);
	without_mailbox(&p, 12);
	sleep_past(&p, 30000);
	smlm_op_ret(&p.code, 0, 1);
	restarts(&p, ON(RESTART, STOP), 3, 1000);
	host_open(unit, &h, &p, MS_HZ, 0);
	SMLM_CHECK(unit, slot_at(&h, 0)->inbox == NULL);
	for (uint32_t life = 0; life < 4; life++) {
		wake = run_out(unit, &h, at, GRANT, &spent);
		SMLM_CHECK(unit, wait_due(&h, 0) == at + 3 &&
		    restart_due(&h, 0) == SMLM_DUE_NEVER);
		SMLM_CHECK(unit, wait_due(&h, 1) == 31 && wake == at + 3);
		SMLM_CHECK(unit, is(&h, 0, SMLM_PROCESS_LIVE, life, life == 0 ?
		    SMLM_END_NONE : SMLM_END_FAULTED));
		at = wake;
		wake = run_out(unit, &h, at, GRANT, &spent);
		if (life == 3)
			break;
		SMLM_CHECK(unit, restart_due(&h, 0) == at +
		    (UINT64_C(1) << life) && wait_due(&h, 0) == SMLM_DUE_NEVER);
		SMLM_CHECK(unit, wake == restart_due(&h, 0));
		SMLM_CHECK(unit, is(&h, 0, SMLM_PROCESS_RESTARTING, life,
		    SMLM_END_FAULTED));
		at = wake;
	}
	SMLM_CHECK(unit, wake == SMLM_NEVER &&
	    app_state(&h) == SMLM_APP_ESCALATED);
	SMLM_CHECK(unit, wait_due(&h, 1) == SMLM_DUE_NEVER);
	host_close(&h);
}

/*
 * A timer fires at 1 into the ring of a process that sleeps past 2 and faults,
 * in each of two lives: the timer, the sleep and the restart are each served at
 * their own time.
 */
static void
test_timer_beside_sleep(smlm_unit_t *unit)
{
	program_t p = { 0 };
	uint32_t spent = 0;
	uint64_t at = 0;
	host_t h;

	registering(&p, 12, 1);
	timer(&p, 0, 4, 1000, false, 1);
	sleep_past(&p, 2000);
	fault(&p);
	restarts(&p, ON(RESTART, STOP), 3, 1000);
	host_open(unit, &h, &p, MS_HZ, 0);
	for (uint32_t life = 0; life < 2; life++) {
		SMLM_CHECK(unit, run_out(unit, &h, at, GRANT, &spent) ==
		    at + 1);
		SMLM_CHECK(unit, wait_due(&h, 0) == at + 3 &&
		    restart_due(&h, 0) == SMLM_DUE_NEVER);
		SMLM_CHECK(unit, run_out(unit, &h, at + 1, GRANT, &spent) ==
		    at + 3);
		SMLM_CHECK_EQ(unit, smlm_mailbox_empty(
		    &slot_at(&h, 0)->inbox->mailbox), false);
		SMLM_CHECK(unit, run_out(unit, &h, at + 3, GRANT, &spent) ==
		    at + 4 + life);
		at += 4 + life;
	}
	host_close(&h);
}

/*
 * A restart and a neighbor's sleep are over at the same instant, whichever slot
 * is first: each has its own.
 */
static void
test_due_together(smlm_unit_t *unit)
{
	uint32_t spent = 0;

	for (uint32_t faulty = 0; faulty < 2; faulty++) {
		const uint32_t sleeper = 1 - faulty;
		program_t p = { 0 };
		host_t h;

		for (uint32_t i = 0; i < 2; i++) {
			without_mailbox(&p, 12);
			if (i == faulty) {
				fault(&p);
			} else {
				sleep_past(&p, 0);
				smlm_op_ret(&p.code, 0, 1);
			}
		}
		restarts(&p, ON(RESTART, STOP), 3, 1000);
		p.restarts[0].class_index = (uint16_t)faulty;
		host_open(unit, &h, &p, MS_HZ, 0);
		SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 1);
		SMLM_CHECK(unit, restart_due(&h, faulty) == 1 &&
		    wait_due(&h, sleeper) == 1);
		SMLM_CHECK(unit, run_out(unit, &h, 1, GRANT, &spent) == 3);
		SMLM_CHECK(unit, is(&h, faulty, SMLM_PROCESS_RESTARTING, 1,
		    SMLM_END_FAULTED));
		SMLM_CHECK(unit, is(&h, sleeper, SMLM_PROCESS_STOPPED, 0,
		    SMLM_END_RETURNED));
		host_close(&h);
	}
}

/*
 * A stop of the app ends two that sleep, one of them of a class that restarts:
 * neither begins again, and no entry of either is left.
 */
static void
test_stop_of_sleepers(smlm_unit_t *unit)
{
	program_t p = { 0 };
	uint32_t spent = 0;
	host_t h;

	for (uint32_t i = 0; i < 2; i++) {
		without_mailbox(&p, 12);
		sleep_past(&p, 5000);
		smlm_op_ret(&p.code, 0, 1);
	}
	restarts(&p, ON(RESTART, RESTART), 3, 1000);
	host_open(unit, &h, &p, MS_HZ, 0);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == 6);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, (smlm_app_id_t){ .number = 1 }),
	    SMLM_OK);
	SMLM_CHECK(unit, run_out(unit, &h, 0, GRANT, &spent) == SMLM_NEVER);
	SMLM_CHECK(unit, wait_due(&h, 0) == SMLM_DUE_NEVER &&
	    restart_due(&h, 0) == SMLM_DUE_NEVER &&
	    wait_due(&h, 1) == SMLM_DUE_NEVER);
	for (uint32_t i = 0; i < 2; i++)
		SMLM_CHECK(unit, is(&h, i, SMLM_PROCESS_STOPPED, 0,
		    SMLM_END_STOPPED));
	SMLM_CHECK(unit, run_out(unit, &h, 6, GRANT, &spent) == SMLM_NEVER);
	host_close(&h);
}

/* A stop is found between two windows of the clearing of a long stack. */
static void
test_stop_while_clearing(smlm_unit_t *unit)
{
	enum { UNITS = 3 * SMLM_ISA_POLL / SMLM_SCHED_CLEARING_STEP };
	program_t p = { 0 };
	uint32_t spent = 0;
	smlm_result_t r;
	host_t h;

	function(&p, 12, WORD, 64);
	p.classes[0].stack_bytes = UNITS * SMLM_SCHED_CLEARING_WORDS * 4;
	fault(&p);
	restarts(&p, ON(RESTART, STOP), 3, 1000);
	host_open(unit, &h, &p, MS_HZ, 0);
	h.clock = run_out(unit, &h, 0, GRANT, &spent);
	h.stop_at = SMLM_SCHED_TIMER_TRANCHE + 1;
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_STOP && r.wake == 0);
	SMLM_CHECK_EQ(unit, r.spent, SMLM_SCHED_TIMER_TRANCHE + SMLM_ISA_POLL);
	SMLM_CHECK_EQ(unit, slot_at(&h, 0)->starting, SMLM_STARTING_CLEARED +
	    UNITS - SMLM_ISA_POLL / SMLM_SCHED_CLEARING_STEP);
	host_close(&h);
}

/* A process that spends its restarts stops its own app and pays for them alone. */
static void
test_other_app(smlm_unit_t *unit)
{
	program_t p[2] = { 0 };
	smlm_app_health_t other;
	uint32_t spent = 0;
	uint64_t wake;
	bool loaded;
	host_t h;

	function(&p[0], 12, WORD, 64);
	fault(&p[0]);
	restarts(&p[0], ON(RESTART, STOP), 3, 1000);
	bystander(&p[1]);
	hosts_load(unit, &h, p, 2, MS_HZ, (smlm_config_t){ 0 }, &loaded);
	SMLM_CHECK(unit, loaded);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	wake = 0;
	for (uint32_t n = 0; n < 4 && wake != SMLM_NEVER; n++)
		wake = run_out(unit, &h, wake, GRANT, &spent);
	SMLM_CHECK_EQ(unit, app_state(&h), SMLM_APP_ESCALATED);
	SMLM_CHECK(unit, smlm_health_app(h.e, (smlm_app_id_t){ .number = 2 },
	    &other) && other.state == SMLM_APP_RUNNING);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 1) == 0 &&
	    smlm_engine_mandatory(h.e, 1) == 0);
	host_close(&h);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_comes_back),
	SMLM_UNIT_CASE(test_window),
	SMLM_UNIT_CASE(test_begins_clean),
	SMLM_UNIT_CASE(test_halt_cancels),
	SMLM_UNIT_CASE(test_policies),
	SMLM_UNIT_CASE(test_retired),
	SMLM_UNIT_CASE(test_deadline),
	SMLM_UNIT_CASE(test_sleeps_and_restarts),
	SMLM_UNIT_CASE(test_timer_beside_sleep),
	SMLM_UNIT_CASE(test_due_together),
	SMLM_UNIT_CASE(test_stop_of_sleepers),
	SMLM_UNIT_CASE(test_stop_while_clearing),
	SMLM_UNIT_CASE(test_other_app),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
