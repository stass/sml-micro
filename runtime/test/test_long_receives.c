/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Receives whose message is decoded over several steps, stopped after each of
 * them, with what other processes and the clock do in between: into the heap,
 * into a region, and with a deadline, of a peer's record and of a
 * registration's.  The message is an object that holds a text and a vector and
 * is open while both are made.  Each receiver sends what it took, after a
 * collection point where it is in the heap, to a process whose ring the test
 * reads.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "interp.h"
#include "peers.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "timers.h"
#include "unit.h"
#include "unstopped.h"

#define	FUNCTION	SMLM_EXCHANGE_FUNCTION
#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))

enum {
	IMAGE_MAX = 4096,
	LIMIT = 128,
	WORDS = 124,		/* of the objects of the largest message */
	BOOLS = 100,
	RECORD = 1 + 4 + 8 + 4 + BOOLS + 4 + 1,		/* bytes */
	RECORD_WORDS = (SMLM_IMAGE_RECORD_FRAMING_BYTES + LIMIT) / 4,
	TAKE_PRICE = 9,
	START = 7,		/* the clock at first, and a deadline past it */
	DEADLINE = 100,
	INTO_HEAP = 0,
	INTO_REGION = 1,
	BY_DEADLINE = 2,
	RECEIVERS = 3,
	SINK = 3,
	MOST_STEPS = 32,
};

/*
 * One descriptor, of an object that holds a text, a vector of bools a slot
 * each, and a u32, or of null; and an i8.
 */
static const uint32_t schema[] = { 0x00000001, 0x00000004, 0x007C0302,
    0x01EA0002, 0x00100034, 0x00020002, 0x00000024, 0x00000001, 0x00040003,
    0x00100001, 0x000E0002, 0x00060003, 0x000D0014, 0x00010002, 0x00000000,
    0x00000003, 0x00000003, 0x000600C5, 0x00060001, 0x00000085, 0x00020001 };
static const uint32_t shapes[] = { 0x00000003, 0x00000000, 0x00000005,
    0x00000023, 0x00000001, 0x00000004, 0x00050000, 0x00000009, 0x00000000 };

/* What a function does once it has the message in the slots from at. */
static void
forward(smlm_asm_t *p, uint8_t at, uint8_t address)
{
	smlm_op_li(p, address, SINK);
	smlm_op_li(p, address + 1, 0);
	smlm_op_send(p, address, at, 0);
	smlm_op_yield(p);
}

typedef struct {
	smlm_engine_t		*e;
	uint8_t			*normal, *image;
	const smlm_peers_t	*peers;
} fixture_t;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (START);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static smlm_mailbox_t *
ring_of(const fixture_t *f, uint32_t slot)
{
	return (&f->peers->slots[slot].inbox->mailbox);
}

/* The words of the ring of slot in use. */
static uint32_t
used(const fixture_t *f, uint32_t slot)
{
	return (ring_of(f, slot)->messages + ring_of(f, slot)->markers);
}

/* The first slot of the message that the receiver of slot takes. */
static uint32_t
message_at(uint32_t slot)
{
	return (slot == BY_DEADLINE ? 1 : 0);
}

static const uint32_t *
origin_of(const fixture_t *f, uint32_t slot)
{
	return (f->peers->slots[slot].stack + message_at(slot) + 2);
}

/* A record of the message, which mark tells from another. */
static void
write_record(uint8_t record[RECORD], uint8_t mark)
{
	uint8_t *to = record;

	*to++ = 0;
	*to++ = 8;
	memset(to, 0, 3);
	to += 3;
	memset(to, 'a' + mark, 8);
	to += 8;
	*to++ = BOOLS;
	memset(to, 0, 3);
	to += 3;
	for (uint32_t i = 0; i < BOOLS; i++)
		*to++ = i % (3 + mark) == 0;
	memset(to, 0x40 + mark, 4);
	to[4] = 0xF0 + mark;
}

static void
arrive(smlm_unit_t *unit, const fixture_t *f, uint32_t slot, uint8_t mark)
{
	uint8_t record[RECORD];

	write_record(record, mark);
	SMLM_CHECK(unit, smlm_mailbox_append(ring_of(f, slot), record, RECORD,
	    0, START));
}

/* Whether the ring of slot has at its head the record of mark. */
static bool
holds(const fixture_t *f, uint32_t slot, uint8_t mark)
{
	uint8_t want[RECORD], got[RECORD];
	smlm_mailbox_head_t head;
	uint32_t first;

	if (smlm_mailbox_head(ring_of(f, slot), &head) !=
	    SMLM_MAILBOX_MESSAGE || head.record.bytes != RECORD)
		return (false);
	first = head.record.first_bytes < RECORD ? head.record.first_bytes :
	    RECORD;
	memcpy(got, head.record.first, first);
	memcpy(got + first, head.record.second, RECORD - first);
	write_record(want, mark);
	return (memcmp(got, want, RECORD) == 0);
}

/* A registration of the process of slot, which has fired count times. */
static void
fire(smlm_unit_t *unit, const fixture_t *f, uint32_t slot, uint32_t count)
{
	smlm_inbox_t *inbox = f->peers->slots[slot].inbox;
	uint8_t record[RECORD];
	uint8_t *to = smlm_registrations_offer(&inbox->registrations, RECORD);

	SMLM_CHECK(unit, to != NULL);
	if (to == NULL)
		return;
	write_record(record, 0);
	memcpy(to, record, RECORD);
	SMLM_CHECK_EQ(unit, smlm_registrations_open(&inbox->registrations,
	    RECORD, 1000), 0);
	SMLM_CHECK(unit, smlm_registrations_fire(&inbox->registrations,
	    &inbox->mailbox, 0, count, START));
}

/* Runs one step of the process of slot, whose price goes to *price. */
static smlm_call_t
step(const fixture_t *f, uint32_t slot, uint32_t *price)
{
	smlm_process_t *process = f->peers->slots[slot].process;
	smlm_call_t c = smlm_interpret(process, smlm_fuel(1), &smlm_unstopped);

	*price = 1;
	if (c.result == SMLM_ISA_RESULT_OUT_OF_FUEL && c.left.raw == 1) {
		*price = c.needed.raw;
		c = smlm_interpret(process, c.needed, &smlm_unstopped);
	}
	return (c);
}

/*
 * Runs count steps of the receive of slot, which is at it, or those it has
 * left, and returns how many ran, or more than MOST_STEPS where one had another
 * price than that of a step that decodes.
 */
static uint32_t
receive_steps(const fixture_t *f, uint32_t slot, uint32_t count)
{
	const smlm_process_t *process = f->peers->slots[slot].process;
	const uint32_t at = smlm_process_pc(process).raw;
	uint32_t price, n = 0;

	while (n < count && smlm_process_pc(process).raw == at) {
		(void)step(f, slot, &price);
		if (price != TAKE_PRICE)
			return (UINT32_MAX);
		n++;
	}
	return (n);
}

/* The app loaded, with room for rooms records, and each receiver waiting. */
static void
fixture_open(smlm_unit_t *unit, fixture_t *f, uint32_t rooms)
{
	smlm_asm_t code = { .size = 0 };
	smlm_label_t entries[4], collects[2];
	uint32_t functions[4], maps[4];
	smlm_class_t classes[4];
	smlm_exchange_t p;
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1 << 17 };
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_image_t image;

	entries[INTO_HEAP] = smlm_asm_here(&code);
	smlm_op_reserve(&code, WORDS);
	smlm_op_recv(&code, 0, 0);
	collects[0] = smlm_asm_here(&code);
	smlm_op_reserve(&code, WORDS);
	forward(&code, 0, 5);
	smlm_op_ret(&code, 0, 0);
	entries[INTO_REGION] = smlm_asm_here(&code);
	smlm_op_li(&code, 0, WORDS * 4);
	smlm_op_enter(&code, 0);
	smlm_op_recvr(&code, 0, 0);
	forward(&code, 0, 5);
	smlm_op_leave(&code);
	smlm_op_ret(&code, 0, 0);
	entries[BY_DEADLINE] = smlm_asm_here(&code);
	smlm_op_reserve(&code, WORDS);
	smlm_op_li(&code, 0, DEADLINE);
	smlm_op_li(&code, 1, 0);
	smlm_op_li(&code, 2, 0);
	smlm_op_recvby(&code, 0, 0);
	collects[1] = smlm_asm_here(&code);
	smlm_op_reserve(&code, WORDS);
	forward(&code, 1, 6);
	smlm_op_ret(&code, 0, 0);
	entries[SINK] = smlm_asm_here(&code);
	smlm_op_yield(&code);
	smlm_op_ret(&code, 0, 0);
	for (uint32_t i = 0; i < 4; i++) {
		functions[i] = FUNCTION(smlm_asm_pc(&code, entries[i]), 8);
		classes[i] = (smlm_class_t){ .entry = i, .stack_bytes = 80,
		    .heap_space_bytes = 1024, .scratch_bytes = 512,
		    SMLM_STARTS(1), .mailbox = 1, .registrations = 1,
		    .mailbox_bytes = (rooms * RECORD_WORDS + 1) * 4 };
	}
	/* The message's reference is live at each collection point after it. */
	for (uint32_t i = 0; i < 2; i++) {
		maps[2 * i] = smlm_asm_pc(&code, collects[i]) << 3;
		maps[2 * i + 1] = UINT32_C(1) << (i == 0 ? 0 : 1);
	}
	p = (smlm_exchange_t){ code.bytes, smlm_asm_finish(&code), functions,
	    COUNT(functions), schema, COUNT(schema), classes, COUNT(classes),
	    maps, 2 };

	*f = (fixture_t){ .image = smlm_unit_alloc(IMAGE_MAX) };
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	f->normal = smlm_unit_alloc(arena.bytes);
	arena.base = f->normal;
	SMLM_CHECK_EQ(unit, smlm_init(&f->e, &arena, 1, &cfg, &port), SMLM_OK);
	image = (smlm_image_t){ .bytes = f->image,
	    .size = smlm_shaped_exchange_image(&p, shapes, COUNT(shapes),
	    LIMIT, f->image, IMAGE_MAX) };
	SMLM_CHECK_EQ(unit, smlm_load(f->e, &image, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f->e), SMLM_OK);
	f->peers = smlm_engine_peers(f->e, 0);
	for (uint32_t s = 0; s < RECEIVERS; s++)
		SMLM_CHECK_EQ(unit, smlm_interpret(f->peers->slots[s].process,
		    smlm_fuel(100000), &smlm_unstopped).result,
		    SMLM_ISA_RESULT_WAITING);
}

static void
fixture_close(fixture_t *f)
{
	free(f->normal);
	free(f->image);
}

/*
 * The receiver of slot goes on after its receive, and what it took is the
 * message of mark, from origin.
 */
static void
check_taken(smlm_unit_t *unit, const fixture_t *f, uint32_t slot, uint8_t mark,
    const uint32_t origin[3])
{
	SMLM_CHECK(unit, memcmp(origin_of(f, slot), origin,
	    3 * sizeof(origin[0])) == 0);
	SMLM_CHECK(unit, slot != BY_DEADLINE ||
	    f->peers->slots[slot].stack[0] == 1);
	SMLM_CHECK_EQ(unit, used(f, SINK), 0);
	SMLM_CHECK_EQ(unit, smlm_interpret(f->peers->slots[slot].process,
	    smlm_fuel(100000), &smlm_unstopped).result,
	    SMLM_ISA_RESULT_YIELDED);
	SMLM_CHECK(unit, holds(f, SINK, mark));
}

static const uint32_t from_peer[3] = { SMLM_ISA_ORIGIN_KIND_PEER, 0, 0 };

/* *steps becomes the steps that the receive of slot takes undisturbed. */
static void
count_steps(smlm_unit_t *unit, uint32_t slot, uint32_t *steps)
{
	fixture_t f;

	fixture_open(unit, &f, 1);
	arrive(unit, &f, slot, 0);
	*steps = receive_steps(&f, slot, MOST_STEPS);
	SMLM_CHECK(unit, *steps > 2 && *steps < MOST_STEPS);
	SMLM_CHECK_EQ(unit, used(&f, slot), 0);
	check_taken(unit, &f, slot, 0, from_peer);
	fixture_close(&f);
}

/*
 * After each step but the last the ring is as it was, whatever is decoded, and
 * the origin's slots are not written.
 */
static void
test_nothing_before_the_end(smlm_unit_t *unit)
{
	uint32_t steps = 0, before[3];
	fixture_t f;

	for (uint32_t slot = 0; slot < RECEIVERS; slot++) {
		count_steps(unit, slot, &steps);
		fixture_open(unit, &f, 1);
		arrive(unit, &f, slot, 0);
		memcpy(before, origin_of(&f, slot), sizeof(before));
		for (uint32_t i = 1; i < steps; i++) {
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, 1), 1);
			SMLM_CHECK(unit, holds(&f, slot, 0));
			SMLM_CHECK(unit, memcmp(origin_of(&f, slot), before,
			    sizeof(before)) == 0);
		}
		SMLM_CHECK_EQ(unit, receive_steps(&f, slot, MOST_STEPS), 1);
		SMLM_CHECK_EQ(unit, used(&f, slot), 0);
		check_taken(unit, &f, slot, 0, from_peer);
		fixture_close(&f);
	}
}

/*
 * A record or a marker that arrives after each step goes behind the one that is
 * decoded, wherever in the ring that lies, and is taken next.
 */
static void
test_arrivals(smlm_unit_t *unit)
{
	const uint32_t from_timer = SMLM_ISA_ORIGIN_KIND_TIMER;
	uint32_t steps = 0;
	fixture_t f;

	for (uint32_t slot = 0; slot < RECEIVERS; slot++) {
		count_steps(unit, slot, &steps);
		for (uint32_t after = 0; after < steps; after++) {
			fixture_open(unit, &f, 2);
			/* The ring's end cuts the record at some step. */
			ring_of(&f, slot)->head = ring_of(&f, slot)->words -
			    3 * (after + 1);
			arrive(unit, &f, slot, 0);
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, after),
			    after);
			arrive(unit, &f, slot, 1);
			SMLM_CHECK(unit, holds(&f, slot, 0));
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, MOST_STEPS),
			    steps - after);
			SMLM_CHECK(unit, holds(&f, slot, 1));
			check_taken(unit, &f, slot, 0, from_peer);
			fixture_close(&f);

			fixture_open(unit, &f, 1);
			arrive(unit, &f, slot, 0);
			(void)receive_steps(&f, slot, after);
			fire(unit, &f, slot, 1);
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, MOST_STEPS),
			    steps - after);
			SMLM_CHECK_EQ(unit, used(&f, slot), 1);
			SMLM_CHECK(unit, origin_of(&f, slot)[0] != from_timer);
			check_taken(unit, &f, slot, 0, from_peer);
			fixture_close(&f);
		}
	}
}

/*
 * The registration whose message is decoded fires again after each step: the
 * delivery counts it, and nothing is left to deliver.
 */
static void
test_fires_again(smlm_unit_t *unit)
{
	uint32_t steps = 0;
	smlm_registrations_t *r;
	fixture_t f;

	for (uint32_t slot = 0; slot < RECEIVERS; slot++) {
		count_steps(unit, slot, &steps);
		for (uint32_t after = 1; after < steps; after++) {
			fixture_open(unit, &f, 1);
			fire(unit, &f, slot, 1);
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, after),
			    after);
			SMLM_CHECK_EQ(unit, used(&f, slot), 1);
			r = &f.peers->slots[slot].inbox->registrations;
			SMLM_CHECK(unit, smlm_registrations_fire(r,
			    ring_of(&f, slot), 0, 2, START));
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, MOST_STEPS),
			    steps - after);
			SMLM_CHECK_EQ(unit, used(&f, slot), 0);
			check_taken(unit, &f, slot, 0, (const uint32_t[]){
			    SMLM_ISA_ORIGIN_KIND_TIMER,
			    2, smlm_registrations_token(r, 0) });
			fixture_close(&f);
		}
	}
}

static void
end_process(const fixture_t *f, uint32_t slot)
{
	smlm_process_slot_end(&f->peers->slots[slot], (smlm_call_t){
	    .result = SMLM_ISA_RESULT_FAULTED });
	while (smlm_peers_clean(f->peers, slot, smlm_engine_app(f->e, 0)))
		continue;
}

/*
 * Another process ends after each step and is cleaned up, and the receive goes
 * on; or the receiver does, whose ring is then empty for the next process of its
 * slot.
 */
static void
test_ends(smlm_unit_t *unit)
{
	uint32_t steps = 0;
	fixture_t f;

	for (uint32_t slot = 0; slot < RECEIVERS; slot++) {
		count_steps(unit, slot, &steps);
		for (uint32_t after = 0; after < steps; after++) {
			fixture_open(unit, &f, 1);
			arrive(unit, &f, slot, 0);
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, after),
			    after);
			end_process(&f, (slot + 1) % RECEIVERS);
			SMLM_CHECK_EQ(unit, receive_steps(&f, slot, MOST_STEPS),
			    steps - after);
			check_taken(unit, &f, slot, 0, from_peer);
			fixture_close(&f);

			fixture_open(unit, &f, 1);
			arrive(unit, &f, slot, 0);
			(void)receive_steps(&f, slot, after);
			end_process(&f, slot);
			SMLM_CHECK_EQ(unit, used(&f, slot), 0);
			arrive(unit, &f, slot, 1);
			SMLM_CHECK(unit, holds(&f, slot, 1));
			fixture_close(&f);
		}
	}
}

/*
 * The step that finds a record ends the wait: no deadline is armed after it,
 * and one that has passed by then takes nothing from the receive.
 */
static void
test_deadline_passes(smlm_unit_t *unit)
{
	uint32_t steps = 0;
	fixture_t f;

	count_steps(unit, BY_DEADLINE, &steps);
	for (uint32_t after = 0; after < steps; after++) {
		const smlm_process_slot_t *s;

		fixture_open(unit, &f, 1);
		s = &f.peers->slots[BY_DEADLINE];
		SMLM_CHECK(unit, smlm_timers_due(f.peers->timers, f.peers->app,
		    smlm_slot_wait_entry(s)) == DEADLINE);
		arrive(unit, &f, BY_DEADLINE, 0);
		SMLM_CHECK_EQ(unit, receive_steps(&f, BY_DEADLINE, after),
		    after);
		SMLM_CHECK(unit, smlm_timers_due(f.peers->timers, f.peers->app,
		    smlm_slot_wait_entry(s)) == (after == 0 ? DEADLINE :
		    SMLM_DUE_NEVER));
		/* The engine's clock, which the test moves on in its place. */
		*(uint64_t *)(uintptr_t)f.peers->clock = 2 * DEADLINE;
		SMLM_CHECK_EQ(unit, receive_steps(&f, BY_DEADLINE, MOST_STEPS),
		    steps - after);
		SMLM_CHECK(unit, smlm_timers_due(f.peers->timers, f.peers->app,
		    smlm_slot_wait_entry(s)) == SMLM_DUE_NEVER);
		check_taken(unit, &f, BY_DEADLINE, 0, from_peer);
		fixture_close(&f);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_nothing_before_the_end),
	SMLM_UNIT_CASE(test_arrivals),
	SMLM_UNIT_CASE(test_fires_again),
	SMLM_UNIT_CASE(test_ends),
	SMLM_UNIT_CASE(test_deadline_passes),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
