/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The bus that several clients share: bus.h.
 *
 * A function that changes an operation runs whole under the bus's lock and
 * leaves the turn given, so clients wait only while another has it.  A reset
 * is no state of its own: what it leaves at the hardware is what a timeout
 * leaves that has been taken, so a second one finds nothing to do.  No report
 * says which start it is of, and none needs to: nothing starts before it has
 * come.
 */

#include "bus.h"

/* Whether the hardware can act for the client, which then has the turn. */
static bool
at_hardware(const smlm_bus_client_t *c)
{
	return (c->state == SMLM_BUS_RUNNING ||
	    c->state == SMLM_BUS_TIMED_OUT || c->state == SMLM_BUS_LEAVING);
}

static bool
unanswered(const smlm_bus_client_t *c)
{
	return (c->state == SMLM_BUS_WAITING || c->state == SMLM_BUS_RUNNING);
}

static uint32_t
lock(smlm_bus_t *bus)
{
	return (bus->driver->lock(bus));
}

static void
unlock(smlm_bus_t *bus, uint32_t before)
{
	bus->driver->unlock(bus, before);
}

/*
 * A turn that is free goes to the next client that waits, in one cyclic
 * order.  Its time at the hardware begins now, and ends no later than its
 * deadline.
 */
static void
give_turn(smlm_bus_t *bus, uint64_t now)
{
	uint64_t end = now + bus->turn_bound;
	uint32_t at = bus->last;

#ifdef SMLM_BUS_SEED_TURN_UNBOUNDED
	/* Seeded fault: a turn ends with the bound on the answer alone. */
	end = SMLM_NEVER;
#endif
	if (at_hardware(&bus->clients[at]))
		return;
	for (uint32_t i = 0; i < bus->client_count; i++) {
		smlm_bus_client_t *c;

		at = at + 1 == bus->client_count ? 0 : at + 1;
#ifdef SMLM_BUS_SEED_FIXED_ORDER
		/* Seeded fault: the client of the lowest place goes first. */
		at = i;
#endif
		c = &bus->clients[at];
		if (c->state == SMLM_BUS_WAITING) {
			bus->last = at;
			c->state = SMLM_BUS_RUNNING;
			if (end < c->deadline)
				c->deadline = end;
			bus->driver->start(bus, c);
			return;
		}
	}
}

/* Sets the timer to the first deadline of an operation without an answer. */
static void
set_alarm(smlm_bus_t *bus)
{
	uint64_t at = SMLM_NEVER;

	for (uint32_t i = 0; i < bus->client_count; i++) {
		const smlm_bus_client_t *c = &bus->clients[i];

		if (unanswered(c) && c->deadline < at)
			at = c->deadline;
	}
	bus->driver->alarm(bus, at);
}

/* What is left of the client's operation once its outcome is taken. */
static void
let_go(smlm_bus_client_t *c)
{
	c->state = c->state == SMLM_BUS_TIMED_OUT ? SMLM_BUS_LEAVING :
	    SMLM_BUS_IDLE;
}

/*
 * Hands the client an answer: a device is signaled, whose program takes it
 * later, and native code takes it in the call.
 */
static void
deliver(smlm_bus_client_t *c, uint32_t answer)
{
	if (c->told == NULL) {
		smlm_device_ready(c->ready);
		return;
	}
	if (answer != SMLM_BUS_QUIET)
		let_go(c);
	c->told(c, answer);
}

uint32_t
smlm_bus_lend_room(smlm_bus_client_t *client, uint32_t wanted,
    smlm_lent_t *lent)
{
	const uint32_t before = lock(client->bus);
	uint32_t answer = SMLM_BUS_LENT;
	bool free = client->state == SMLM_BUS_IDLE && !client->lent;

#ifdef SMLM_BUS_SEED_QUIET_UNTESTED
	/* Seeded fault: room beside an old operation that can still act. */
	free = free || client->state == SMLM_BUS_LEAVING;
#endif
	if (!free) {
		answer = SMLM_BUS_BUSY;
	} else if (wanted > client->size) {
		answer = SMLM_BUS_TOO_LONG;
	} else {
		client->lent = true;
		client->wanted = wanted;
		*lent = (smlm_lent_t){ .room = client->bytes,
		    .length = client->size };
	}
	unlock(client->bus, before);
	return (answer);
}

void
smlm_bus_accept(smlm_bus_client_t *client, uint32_t count, uint64_t now)
{
	smlm_bus_t *bus = client->bus;
	const uint32_t before = lock(bus);

	client->lent = false;
	client->count = count;
	client->deadline = now + bus->answer_bound;
	client->state = SMLM_BUS_WAITING;
	give_turn(bus, now);
	set_alarm(bus);
	unlock(bus, before);
}

void
smlm_bus_discard(void *state)
{
	smlm_bus_client_t *c = state;

	/* No other context looks at what a client is lent: no lock. */
	c->lent = false;
}

uint32_t
smlm_bus_lend_reply(smlm_bus_client_t *client, smlm_lent_t *lent)
{
	const uint32_t before = lock(client->bus);
	uint32_t answer = SMLM_BUS_EMPTY;

	if (client->lent) {
		answer = SMLM_BUS_BUSY;
	} else if (client->state == SMLM_BUS_REPLIED) {
		client->lent = true;
		*lent = (smlm_lent_t){ .bytes = client->bytes,
		    .length = client->count };
		answer = SMLM_BUS_LENT;
	} else if (client->state == SMLM_BUS_FAILED ||
	    client->state == SMLM_BUS_TIMED_OUT) {
		answer = client->error;
		let_go(client);
	}
	unlock(client->bus, before);
	return (answer);
}

/* The hardware is quiet behind a reply that was lent. */
void
smlm_bus_taken(void *state, uint32_t count)
{
	smlm_bus_client_t *c = state;
	const uint32_t before = lock(c->bus);

	(void)count;
	c->lent = false;
	let_go(c);
	unlock(c->bus, before);
}

void
smlm_bus_reset(void *state)
{
	smlm_bus_client_t *c = state;
	const uint32_t before = lock(c->bus);
	const bool running = c->state == SMLM_BUS_RUNNING;

#ifndef SMLM_BUS_SEED_SPAN_OVER_RESET
	/* Left out by a seeded fault: what a holder is lent when it ends. */
	c->lent = false;
#endif
	c->state = at_hardware(c) ? SMLM_BUS_LEAVING : SMLM_BUS_IDLE;
	if (running)
		c->bus->driver->abort(c->bus);
	set_alarm(c->bus);
	unlock(c->bus, before);
}

/* Answers every operation whose time has passed. */
static void
expire(smlm_bus_t *bus, uint64_t now)
{
	for (uint32_t i = 0; i < bus->client_count; i++) {
		smlm_bus_client_t *c = &bus->clients[i];
		const bool running = c->state == SMLM_BUS_RUNNING;
		bool due = now >= c->deadline;

#ifdef SMLM_BUS_SEED_EXPIRY_TRUSTED
		/* Seeded fault: an expiry of an earlier operation counts. */
		due = true;
#endif
		if (!unanswered(c) || !due)
			continue;
		c->error = SMLM_BUS_TIMEOUT;
		c->state = running ? SMLM_BUS_TIMED_OUT : SMLM_BUS_FAILED;
		if (running)
			bus->driver->abort(bus);
		deliver(c, SMLM_BUS_TIMEOUT);
	}
}

void
smlm_bus_expired(smlm_bus_t *bus, uint64_t now)
{
	const uint32_t before = lock(bus);

	expire(bus, now);
	set_alarm(bus);
	unlock(bus, before);
}

void
smlm_bus_report(smlm_bus_t *bus, uint32_t error, uint32_t count,
    uint64_t now)
{
	const uint32_t before = lock(bus);
	smlm_bus_client_t *c = &bus->clients[bus->last];

	if (c->state == SMLM_BUS_RUNNING) {
		c->count = count;
		c->error = error;
		c->state = error == 0 ? SMLM_BUS_REPLIED : SMLM_BUS_FAILED;
		deliver(c, error);
	} else if (at_hardware(c)) {
		/* It was answered or discarded before: a reply is late. */
		c->state = c->state == SMLM_BUS_TIMED_OUT ? SMLM_BUS_FAILED :
		    SMLM_BUS_IDLE;
		deliver(c, SMLM_BUS_QUIET);
	}

	/* What is out of time does not start, though no timer ran yet. */
	expire(bus, now);
	give_turn(bus, now);
	set_alarm(bus);
	unlock(bus, before);
}

bool
smlm_bus_quiet(smlm_bus_t *bus)
{
	const uint32_t before = lock(bus);
	const bool quiet = !at_hardware(&bus->clients[bus->last]);

	unlock(bus, before);
	return (quiet);
}
