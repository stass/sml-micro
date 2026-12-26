/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The bus that several clients share, over a driver that the test scripts:
 * what each event does to a client in every state and what an opening answers
 * there, both as the specification has them; and what clients do to each
 * other, their turns, their deadlines and their bytes.
 */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "bus.h"
#include "smlm_bus_vectors.h"
#include "smlmicro.h"
#include "unit.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))

/* ------------------------------------------------------------ the driver */

/* The clients: two devices and a third, which a test may make native code. */
enum { FIRST, SECOND, THIRD, CLIENTS };

enum { BYTES = 8, REPLY = 5, BOUND = 100, NACK = SMLM_BUS_DRIVER_ERRORS };

static uint8_t bytes[CLIENTS][BYTES];
static smlm_ready_t flags[CLIENTS];
static smlm_bus_client_t clients[CLIENTS];
static smlm_bus_t bus;

/* What the bus asked of the driver and the port, and told native code. */
static struct {
	uint32_t	starts[CLIENTS];
	uint32_t	aborts;
	uint32_t	at_work;	/* the client of the last start */
	uint64_t	alarm;
	uint32_t	told;		/* times */
	uint32_t	answer;		/* the last one told */
	bool		locked;
	bool		broken;		/* a call that breaks the contract */
} seen;

static void
start(smlm_bus_t *b, const smlm_bus_client_t *client)
{
	seen.broken = seen.broken || !seen.locked || b != &bus;
	seen.at_work = (uint32_t)(client - clients);
	seen.starts[seen.at_work]++;
}

static void
stop(smlm_bus_t *b)
{
	seen.broken = seen.broken || !seen.locked || b != &bus;
	seen.aborts++;
}

static void
set_alarm(smlm_bus_t *b, uint64_t at)
{
	seen.broken = seen.broken || !seen.locked || b != &bus;
	seen.alarm = at;
}

/* The lock answers a word that unlocking must hand back. */
#define	BEFORE		0x51u

static uint32_t
lock(smlm_bus_t *b)
{
	seen.broken = seen.broken || seen.locked || b != &bus;
	seen.locked = true;
	return (BEFORE);
}

static void
unlock(smlm_bus_t *b, uint32_t before)
{
	seen.broken = seen.broken || !seen.locked || b != &bus ||
	    before != BEFORE;
	seen.locked = false;
}

static void
told(smlm_bus_client_t *client, uint32_t answer)
{
	seen.broken = seen.broken || !seen.locked || client != &clients[THIRD];
	seen.told++;
	seen.answer = answer;
}

static const smlm_bus_driver_t driver = { .start = start, .abort = stop,
	.alarm = set_alarm, .lock = lock, .unlock = unlock };

static void
bus_open(void)
{
	memset(&seen, 0, sizeof(seen));
	memset(flags, 0, sizeof(flags));
	for (uint32_t i = 0; i < CLIENTS; i++)
		clients[i] = (smlm_bus_client_t){ .bus = &bus,
		    .bytes = bytes[i], .ready = &flags[i], .size = BYTES,
		    .part = i };
	bus = (smlm_bus_t){ .driver = &driver, .clients = clients,
	    .client_count = CLIENTS, .turn_bound = BOUND,
	    .answer_bound = BOUND };
}

/* Starts an operation of the client at a time: what its opening answers. */
static uint32_t
submit(uint32_t client, uint64_t now)
{
	smlm_lent_t lent;
	const uint32_t answer = smlm_bus_lend_room(&clients[client], REPLY,
	    &lent);

	if (answer == SMLM_BUS_LENT)
		smlm_bus_accept(&clients[client], 1, now);
	return (answer);
}

static uint32_t
take(uint32_t client)
{
	smlm_lent_t lent;
	const uint32_t answer = smlm_bus_lend_reply(&clients[client], &lent);

	if (answer == SMLM_BUS_LENT)
		smlm_bus_taken(&clients[client], lent.length);
	return (answer);
}

/* ------------------------------------------------------- the specification */

/* The deadline of the client in question, before that of any other. */
#define	DUE		((uint64_t)BOUND)

/*
 * Brings the last client to a state.  Where the hardware is quiet for it, the
 * first is at work and the second waits, so that a report is not the last
 * client's; and where it is not, both wait.
 */
static void
lead(smlm_bus_state_t state)
{
	const bool first = state != SMLM_BUS_WAITING;

	bus_open();
	if (!first)
		(void)submit(FIRST, 1);
	if (state != SMLM_BUS_IDLE)
		(void)submit(THIRD, 0);
	if (state == SMLM_BUS_REPLIED)
		smlm_bus_report(&bus, 0, 1, 0);
	if (state == SMLM_BUS_FAILED)
		smlm_bus_report(&bus, NACK, 0, 0);
	if (state == SMLM_BUS_TIMED_OUT || state == SMLM_BUS_LEAVING)
		smlm_bus_expired(&bus, DUE);
	if (state == SMLM_BUS_LEAVING)
		(void)take(THIRD);
	if (first)
		(void)submit(FIRST, 1);
	(void)submit(SECOND, 1);
	flags[THIRD].signaled = 0;
	seen.starts[THIRD] = seen.aborts = 0;
}

/* Whether the last client has the turn. */
static bool
has_turn(smlm_bus_state_t state)
{
	return (state == SMLM_BUS_RUNNING || state == SMLM_BUS_TIMED_OUT ||
	    state == SMLM_BUS_LEAVING);
}

static void
happen(smlm_bus_event_t on, smlm_bus_state_t state)
{
	switch (on) {
	case SMLM_BUS_ON_ACCEPT:
		(void)submit(THIRD, 0);
		break;
	case SMLM_BUS_ON_TURN:
		/* The turn passes from the first to the second and on. */
		for (uint32_t i = 0; i < 2 && !has_turn(state); i++)
			smlm_bus_report(&bus, 0, 0, 0);
		break;
	case SMLM_BUS_ON_REPLY:
		smlm_bus_report(&bus, 0, 1, 0);
		break;
	case SMLM_BUS_ON_FAIL:
		smlm_bus_report(&bus, NACK, 0, 0);
		break;
	case SMLM_BUS_ON_EXPIRE:
		smlm_bus_expired(&bus, DUE);
		break;
	case SMLM_BUS_ON_TAKE:
		(void)take(THIRD);
		break;
	case SMLM_BUS_ON_RESET:
		smlm_bus_reset(&clients[THIRD]);
		break;
	default:
		seen.broken = true;
		break;
	}
}

static void
test_steps(smlm_unit_t *unit)
{
	SMLM_CHECK_EQ(unit, COUNT(smlm_bus_step),
	    SMLM_BUS_STATES * (SMLM_BUS_ON_TURN + 1));
	for (uint32_t i = 0; i < COUNT(smlm_bus_step); i++) {
		const smlm_bus_step_t *s = &smlm_bus_step[i];

		lead(s->state);
		SMLM_CHECK_EQ(unit, clients[THIRD].state, s->state);
		happen(s->on, s->state);
		SMLM_CHECK_EQ(unit, clients[THIRD].state, s->to);
		SMLM_CHECK_EQ(unit, seen.starts[THIRD],
		    s->asks == SMLM_BUS_ASKS_START);
		SMLM_CHECK_EQ(unit, seen.aborts, s->asks == SMLM_BUS_ASKS_ABORT);
		SMLM_CHECK_EQ(unit, flags[THIRD].signaled, s->signals);
		SMLM_CHECK(unit, !seen.broken);
	}
}

/* The answer of an opening, whose error is a timeout or NACK by the state. */
static uint32_t
answer_of(const smlm_bus_opening_t *o)
{
	switch (o->answer) {
	case SMLM_BUS_ANSWERS_LENDS:
		return (SMLM_BUS_LENT);
	case SMLM_BUS_ANSWERS_BUSY:
		return (SMLM_BUS_BUSY);
	case SMLM_BUS_ANSWERS_EMPTY:
		return (SMLM_BUS_EMPTY);
	case SMLM_BUS_ANSWERS_ERROR:
	default:
		return (o->state == SMLM_BUS_FAILED ? NACK : SMLM_BUS_TIMEOUT);
	}
}

static void
test_openings(smlm_unit_t *unit)
{
	for (uint32_t i = 0; i < COUNT(smlm_bus_opening); i++) {
		const smlm_bus_opening_t *o = &smlm_bus_opening[i];
		smlm_bus_client_t *c = &clients[THIRD];
		smlm_lent_t lent;

		lead(o->state);
		c->lent = o->lent;
		SMLM_CHECK_EQ(unit, o->form == SMLM_BUS_OPENS_FILL ?
		    smlm_bus_lend_room(c, 0, &lent) :
		    smlm_bus_lend_reply(c, &lent), answer_of(o));
		SMLM_CHECK_EQ(unit, c->lent,
		    o->lent || o->answer == SMLM_BUS_ANSWERS_LENDS);
		SMLM_CHECK(unit, !seen.broken);
	}
}

/* ------------------------------------------------- one client and another */

/* Clients that always have the next operation ready take turns. */
static void
test_turns(smlm_unit_t *unit)
{
	bus_open();
	for (uint32_t i = 0; i < CLIENTS; i++)
		SMLM_CHECK_EQ(unit, submit(i, 0), SMLM_BUS_LENT);
	for (uint32_t i = 0; i < 3 * CLIENTS; i++) {
		SMLM_CHECK_EQ(unit, seen.at_work, i % CLIENTS);
		smlm_bus_report(&bus, 0, 0, 0);
		SMLM_CHECK_EQ(unit, take(i % CLIENTS), SMLM_BUS_LENT);
		SMLM_CHECK_EQ(unit, submit(i % CLIENTS, 0), SMLM_BUS_LENT);
	}
	SMLM_CHECK(unit, !seen.broken);
}

/*
 * The time runs from acceptance: an operation that is not answered by then is
 * answered, one that still waits never starts, and the timer stands at the
 * first deadline that is to come.
 */
static void
test_deadlines(smlm_unit_t *unit)
{
	bus_open();
	SMLM_CHECK_EQ(unit, submit(FIRST, 0), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, submit(SECOND, 10), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, submit(THIRD, 20), SMLM_BUS_LENT);
	SMLM_CHECK(unit, seen.alarm == BOUND);

	/* A timer that runs early answers nothing and is set again. */
	seen.alarm = SMLM_NEVER;
	smlm_bus_expired(&bus, BOUND - 1);
	SMLM_CHECK(unit, seen.alarm == BOUND);
	SMLM_CHECK_EQ(unit, seen.aborts, 0);

	smlm_bus_expired(&bus, BOUND + 10);
	SMLM_CHECK_EQ(unit, seen.aborts, 1);
	SMLM_CHECK(unit, seen.alarm == BOUND + 20);
	SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_TIMEOUT);
	SMLM_CHECK_EQ(unit, take(SECOND), SMLM_BUS_TIMEOUT);
	SMLM_CHECK_EQ(unit, take(THIRD), SMLM_BUS_EMPTY);

	/* The hardware is not quiet for the first, and the second has left. */
	SMLM_CHECK_EQ(unit, submit(FIRST, 30), SMLM_BUS_BUSY);
	smlm_bus_report(&bus, 0, 0, 0);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 0);
	SMLM_CHECK_EQ(unit, seen.at_work, THIRD);
	SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_EMPTY);

	SMLM_CHECK_EQ(unit, submit(SECOND, 30), SMLM_BUS_LENT);
	smlm_bus_report(&bus, 0, 0, 0);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 1);
	smlm_bus_report(&bus, 0, 0, 0);
	SMLM_CHECK(unit, seen.alarm == SMLM_NEVER);

	/* The time of an operation that is over is not that of the next. */
	SMLM_CHECK_EQ(unit, take(SECOND), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, submit(SECOND, 60), SMLM_BUS_LENT);
	smlm_bus_expired(&bus, BOUND + 30);
	SMLM_CHECK_EQ(unit, clients[SECOND].state, SMLM_BUS_RUNNING);
	SMLM_CHECK(unit, !seen.broken);
}

/* A report behind a timeout that is not taken yet leaves it the answer. */
static void
test_late_reports(smlm_unit_t *unit)
{
	static const uint32_t reports[] = { 0, NACK };

	for (uint32_t i = 0; i < COUNT(reports); i++) {
		bus_open();
		SMLM_CHECK_EQ(unit, submit(FIRST, 0), SMLM_BUS_LENT);
		smlm_bus_expired(&bus, BOUND);
		smlm_bus_report(&bus, reports[i], 0, BOUND);
		SMLM_CHECK_EQ(unit, submit(FIRST, BOUND), SMLM_BUS_BUSY);
		SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_TIMEOUT);
		SMLM_CHECK_EQ(unit, submit(FIRST, BOUND), SMLM_BUS_LENT);
	}

	/* A turn that comes late ends with the time from acceptance. */
	bus.answer_bound = BOUND + 10;
	SMLM_CHECK_EQ(unit, submit(SECOND, BOUND), SMLM_BUS_LENT);
	smlm_bus_report(&bus, 0, 0, 2 * BOUND - 1);
	SMLM_CHECK_EQ(unit, seen.at_work, SECOND);
	SMLM_CHECK(unit, seen.alarm == 2 * BOUND + 10);
	smlm_bus_report(&bus, 0, 0, 2 * BOUND);
	SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, take(SECOND), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 1);
	bus.answer_bound = BOUND;
	SMLM_CHECK_EQ(unit, submit(FIRST, BOUND), SMLM_BUS_LENT);

	/* What waited beyond its time does not start behind a report. */
	SMLM_CHECK_EQ(unit, submit(SECOND, BOUND), SMLM_BUS_LENT);
	smlm_bus_report(&bus, 0, 0, 2 * BOUND);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 1);
	SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, take(SECOND), SMLM_BUS_TIMEOUT);
	SMLM_CHECK(unit, smlm_bus_quiet(&bus) && !seen.broken);
}

/*
 * A part that never answers takes its own client's time alone: another, whose
 * operations need nearly the whole of a turn, has each of them answered.
 */
static void
test_silent_part(smlm_unit_t *unit)
{
	enum { TURN = 40, WORK = TURN - 1, ABORT = 5 };
	uint64_t now = 0;

	bus_open();
	bus.client_count = 2;
	bus.turn_bound = TURN;
	bus.answer_bound = 2 * (TURN + ABORT);
	SMLM_CHECK_EQ(unit, submit(FIRST, now), SMLM_BUS_LENT);
	for (uint32_t i = 0; i < 100; i++) {
		SMLM_CHECK_EQ(unit, seen.at_work, FIRST);
		SMLM_CHECK_EQ(unit, submit(SECOND, now), SMLM_BUS_LENT);
		SMLM_CHECK(unit, seen.alarm == now + TURN);
		now += TURN;
		smlm_bus_expired(&bus, now);
		SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_TIMEOUT);
		now += ABORT;
		smlm_bus_report(&bus, NACK, 0, now);

		SMLM_CHECK_EQ(unit, seen.at_work, SECOND);
		SMLM_CHECK_EQ(unit, submit(FIRST, now), SMLM_BUS_LENT);
		SMLM_CHECK(unit, seen.alarm > now + WORK);
		now += WORK;
		smlm_bus_report(&bus, 0, 0, now);
		SMLM_CHECK_EQ(unit, take(SECOND), SMLM_BUS_LENT);
	}
	SMLM_CHECK(unit, !seen.broken);
}

/*
 * What a client writes is what the driver is handed, and what the driver
 * received is what the client reads; each has bytes of its own.
 */
static void
test_bytes(smlm_unit_t *unit)
{
	smlm_bus_client_t *c = &clients[SECOND];
	smlm_lent_t lent;

	bus_open();
	SMLM_CHECK_EQ(unit, smlm_bus_lend_room(c, BYTES + 1, &lent),
	    SMLM_BUS_TOO_LONG);
	SMLM_CHECK_EQ(unit, smlm_bus_lend_room(c, BYTES, &lent), SMLM_BUS_LENT);
	SMLM_CHECK(unit, lent.room == bytes[SECOND] && lent.length == BYTES);
	SMLM_CHECK(unit, smlm_bus_quiet(&bus));

	/* A client that is lent room delays no other. */
	SMLM_CHECK_EQ(unit, submit(FIRST, 0), SMLM_BUS_LENT);
	smlm_bus_accept(c, 3, 0);
	SMLM_CHECK(unit, c->count == 3 && c->wanted == BYTES);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 0);
	smlm_bus_report(&bus, 0, 0, 0);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 1);
	SMLM_CHECK(unit, !smlm_bus_quiet(&bus));
	smlm_bus_report(&bus, 0, 5, 0);
	SMLM_CHECK_EQ(unit, smlm_bus_lend_reply(c, &lent), SMLM_BUS_LENT);
	SMLM_CHECK(unit, lent.bytes == bytes[SECOND] && lent.length == 5);

	/* A reply that is not taken yet is quiet. */
	SMLM_CHECK(unit, smlm_bus_quiet(&bus));
	smlm_bus_taken(c, lent.length);
	SMLM_CHECK_EQ(unit, smlm_bus_lend_reply(c, &lent), SMLM_BUS_EMPTY);

	/* Room that is given back unused starts nothing. */
	SMLM_CHECK_EQ(unit, smlm_bus_lend_room(c, 0, &lent), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, smlm_bus_lend_room(c, 0, &lent), SMLM_BUS_BUSY);
	smlm_bus_discard(c);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 1);
	SMLM_CHECK_EQ(unit, submit(SECOND, 0), SMLM_BUS_LENT);
	SMLM_CHECK(unit, !seen.broken);
}

/*
 * A reset takes back what is lent, once and for all: the next holder begins
 * with nothing to take, waits for the old operation alone, and is reset as
 * well while it does, which aborts nothing again.
 */
static void
test_reset(smlm_unit_t *unit)
{
	smlm_bus_client_t *c = &clients[SECOND];
	smlm_lent_t lent;

	bus_open();
	SMLM_CHECK_EQ(unit, smlm_bus_lend_room(c, 0, &lent), SMLM_BUS_LENT);
	smlm_bus_reset(c);
	SMLM_CHECK_EQ(unit, submit(SECOND, 0), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, submit(FIRST, 0), SMLM_BUS_LENT);

	smlm_bus_reset(c);
	smlm_bus_reset(c);
	SMLM_CHECK_EQ(unit, seen.aborts, 1);
	SMLM_CHECK_EQ(unit, submit(SECOND, 0), SMLM_BUS_BUSY);
	SMLM_CHECK_EQ(unit, seen.starts[FIRST], 0);
	smlm_bus_report(&bus, 0, 1, 0);
	SMLM_CHECK_EQ(unit, seen.starts[FIRST], 1);
	SMLM_CHECK_EQ(unit, take(SECOND), SMLM_BUS_EMPTY);

	/* One that waits is gone with its deadline, and the other goes on. */
	SMLM_CHECK(unit, seen.alarm == BOUND);
	bus.answer_bound = BOUND / 2;
	SMLM_CHECK_EQ(unit, submit(SECOND, 0), SMLM_BUS_LENT);
	SMLM_CHECK(unit, seen.alarm == BOUND / 2);
	smlm_bus_reset(c);
	SMLM_CHECK(unit, seen.alarm == BOUND);
	smlm_bus_report(&bus, 0, 0, 0);
	SMLM_CHECK_EQ(unit, seen.starts[SECOND], 1);
	SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_LENT);

	SMLM_CHECK_EQ(unit, submit(SECOND, 0), SMLM_BUS_LENT);
	smlm_bus_report(&bus, 0, 1, 0);
	SMLM_CHECK_EQ(unit, smlm_bus_lend_reply(c, &lent), SMLM_BUS_LENT);
	smlm_bus_reset(c);
	SMLM_CHECK_EQ(unit, take(SECOND), SMLM_BUS_EMPTY);
	SMLM_CHECK_EQ(unit, seen.aborts, 1);
	SMLM_CHECK(unit, smlm_bus_quiet(&bus) && !seen.broken);
}

/*
 * Native code is told each answer in the call that makes it, and may then
 * start again; behind a timeout, once the hardware is quiet.
 */
static void
test_native(smlm_unit_t *unit)
{
	bus_open();
	clients[THIRD].told = told;
	clients[THIRD].ready = NULL;

	SMLM_CHECK_EQ(unit, submit(THIRD, 0), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, submit(THIRD, 0), SMLM_BUS_BUSY);
	SMLM_CHECK_EQ(unit, submit(FIRST, 0), SMLM_BUS_LENT);
	smlm_bus_report(&bus, 0, 4, 0);
	SMLM_CHECK(unit, seen.told == 1 && seen.answer == SMLM_BUS_LENT &&
	    clients[THIRD].count == 4);

	SMLM_CHECK_EQ(unit, submit(THIRD, 0), SMLM_BUS_LENT);
	smlm_bus_report(&bus, 0, 0, 0);
	smlm_bus_report(&bus, NACK, 0, 0);
	SMLM_CHECK(unit, seen.told == 2 && seen.answer == NACK);

	SMLM_CHECK_EQ(unit, submit(THIRD, 0), SMLM_BUS_LENT);
	smlm_bus_expired(&bus, BOUND);
	SMLM_CHECK(unit, seen.told == 3 && seen.answer == SMLM_BUS_TIMEOUT);
	SMLM_CHECK_EQ(unit, submit(THIRD, 0), SMLM_BUS_BUSY);
	SMLM_CHECK(unit, !smlm_bus_quiet(&bus));
	smlm_bus_report(&bus, NACK, 0, 0);
	SMLM_CHECK(unit, seen.told == 4 && seen.answer == SMLM_BUS_QUIET);
	SMLM_CHECK(unit, smlm_bus_quiet(&bus));

	/* One that timed out before its turn is out of the way at once. */
	SMLM_CHECK_EQ(unit, take(FIRST), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, submit(FIRST, 1), SMLM_BUS_LENT);
	SMLM_CHECK_EQ(unit, submit(THIRD, 0), SMLM_BUS_LENT);
	smlm_bus_expired(&bus, BOUND);
	SMLM_CHECK(unit, seen.told == 5 && seen.answer == SMLM_BUS_TIMEOUT);
	SMLM_CHECK_EQ(unit, submit(THIRD, 1), SMLM_BUS_LENT);
	SMLM_CHECK(unit, !seen.broken);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_steps),
	SMLM_UNIT_CASE(test_openings),
	SMLM_UNIT_CASE(test_turns),
	SMLM_UNIT_CASE(test_deadlines),
	SMLM_UNIT_CASE(test_late_reports),
	SMLM_UNIT_CASE(test_silent_part),
	SMLM_UNIT_CASE(test_bytes),
	SMLM_UNIT_CASE(test_reset),
	SMLM_UNIT_CASE(test_native),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
