/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Sends whose walk goes on over several steps, stopped after each of them, with
 * what other processes do in between: two senders of the longest text, by
 * address and by service, to one process, which the test runs a step at a time.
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
#include "unit.h"
#include "unstopped.h"

#define	FUNCTION	SMLM_EXCHANGE_FUNCTION
#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))

enum {
	IMAGE_MAX = 4096,
	LIMIT = SMLM_IMAGE_GREATEST_MESSAGE_LIMIT,
	TEXT_BYTES = LIMIT - 4,
	RECORD_WORDS = (SMLM_IMAGE_RECORD_FRAMING_BYTES + LIMIT) / 4,
	SEND_PRICE = 12,
	RECEIVER = 0,
	BY_ADDRESS = 1,
	BY_SERVICE = 2,
	OUTCOME = 4,		/* the slot */
	MOST_STEPS = 32,
};

/* One descriptor, of a text: its table and its figures. */
static const uint32_t text_schema[] = { 1, 4,
    3 | 1 << 8 | (TEXT_BYTES / 4 + 3) << 16, 4 | 508 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_STRING << 16 };

/* A text of zero bytes in the slots from 0, then the end of a call. */
static void
write_text(smlm_asm_t *p)
{
	smlm_op_li(p, 0, 8 * TEXT_BYTES);
	smlm_op_build(p, 0, 0);
	smlm_op_li(p, 3, 8 * TEXT_BYTES);
	smlm_op_putz(p, 3);
	smlm_op_seal(p, 0);
	smlm_op_yield(p);
}

#define	SENDER_CLASS(function)						\
	{ .entry = (function), .stack_bytes = 80, .heap_space_bytes = 1024, \
	    .scratch_bytes = 64, SMLM_STARTS(1) }

typedef struct {
	smlm_engine_t		*e;
	uint8_t			*normal, *image;
	const smlm_peers_t	*peers;
	smlm_mailbox_t		*ring;
	uint32_t		 words[4 * RECORD_WORDS];
} fixture_t;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (7);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* Runs one step of the process of slot, whose price goes to *price. */
static void
step(const fixture_t *f, uint32_t slot, uint32_t *price)
{
	smlm_process_t *process = f->peers->slots[slot].process;
	smlm_call_t c = smlm_interpret(process, smlm_fuel(1), &smlm_unstopped);

	*price = 1;
	if (c.result == SMLM_ISA_RESULT_OUT_OF_FUEL && c.left.raw == 1) {
		*price = c.needed.raw;
		(void)smlm_interpret(process, c.needed, &smlm_unstopped);
	}
}

/* The app loaded, with room for rooms records, and both texts built. */
static void
fixture_open(smlm_unit_t *unit, fixture_t *f, uint32_t rooms)
{
	smlm_asm_t code = { .size = 0 };
	smlm_label_t by_address, by_service;
	uint32_t functions[3];
	const smlm_class_t classes[] = {
		{ .entry = 0, .stack_bytes = 80, .heap_space_bytes = 1024,
		    .scratch_bytes = 64, SMLM_STARTS(1), .mailbox = 1,
		    .mailbox_bytes = rooms * RECORD_WORDS * 4 },
		SENDER_CLASS(1), SENDER_CLASS(2),
	};
	smlm_exchange_t p;
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1 << 17 };
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_image_t image;

	smlm_op_reserve(&code, TEXT_BYTES / 4 + 3);
	smlm_op_recv(&code, 0, 0);
	smlm_op_ret(&code, 0, 0);
	/* The first process of slot 0. */
	by_address = smlm_asm_here(&code);
	write_text(&code);
	smlm_op_li(&code, 4, RECEIVER);
	smlm_op_li(&code, 5, 0);
	smlm_op_send(&code, 4, 0, 0);
	smlm_op_ret(&code, 0, 0);
	by_service = smlm_asm_here(&code);
	write_text(&code);
	smlm_op_li(&code, 4, 0);
	smlm_op_sends(&code, 4, 0, 0);
	smlm_op_ret(&code, 0, 0);
	functions[0] = FUNCTION(0, 7);
	functions[1] = FUNCTION(smlm_asm_pc(&code, by_address), 7);
	functions[2] = FUNCTION(smlm_asm_pc(&code, by_service), 7);
	p = (smlm_exchange_t){ code.bytes, smlm_asm_finish(&code), functions,
	    COUNT(functions), text_schema, COUNT(text_schema), classes,
	    COUNT(classes), NULL, 0 };

	*f = (fixture_t){ .image = smlm_unit_alloc(IMAGE_MAX) };
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	f->normal = smlm_unit_alloc(arena.bytes);
	arena.base = f->normal;
	SMLM_CHECK_EQ(unit, smlm_init(&f->e, &arena, 1, &cfg, &port), SMLM_OK);
	image = (smlm_image_t){ .bytes = f->image,
	    .size = smlm_exchange_image(&p, LIMIT, f->image, IMAGE_MAX) };
	SMLM_CHECK_EQ(unit, smlm_load(f->e, &image, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f->e), SMLM_OK);
	f->peers = smlm_engine_peers(f->e, 0);
	f->ring = &f->peers->slots[RECEIVER].inbox->mailbox;
	for (uint32_t s = BY_ADDRESS; s <= BY_SERVICE; s++)
		SMLM_CHECK_EQ(unit, smlm_interpret(f->peers->slots[s].process,
		    smlm_fuel(100000), &smlm_unstopped).result,
		    SMLM_ISA_RESULT_YIELDED);
}

static void
fixture_close(fixture_t *f)
{
	free(f->normal);
	free(f->image);
}

static uint32_t
outcome(const fixture_t *f, uint32_t slot)
{
	return (f->peers->slots[slot].stack[OUTCOME]);
}

/* The steps of the sender of slot up to its send. */
static void
to_send(const fixture_t *f, uint32_t slot)
{
	uint32_t price;

	for (uint32_t i = slot == BY_ADDRESS ? 2 : 1; i > 0; i--)
		step(f, slot, &price);
}

/*
 * Runs count steps of the send of slot, which is at it, or those it has left,
 * and returns how many ran, or more than MOST_STEPS where one had another price
 * than that of a step of a walk.
 */
static uint32_t
send_steps(const fixture_t *f, uint32_t slot, uint32_t count)
{
	uint32_t price, n = 0;

	while (n < count && f->peers->slots[slot].process != NULL) {
		const uint32_t at = smlm_process_pc(
		    f->peers->slots[slot].process).raw;

		step(f, slot, &price);
		if (price != SEND_PRICE)
			return (UINT32_MAX);
		n++;
		if (smlm_process_pc(f->peers->slots[slot].process).raw != at)
			break;
	}
	return (n);
}

static void
end_process(const fixture_t *f, uint32_t slot)
{
	smlm_process_slot_end(&f->peers->slots[slot], (smlm_call_t){
	    .result = SMLM_ISA_RESULT_FAULTED });
}

/* The words of the ring in use. */
static uint32_t
used(const fixture_t *f)
{
	return (f->ring->messages + f->ring->markers);
}

/* Whether the ring holds the record of the text at the word at. */
static bool
text_at(const fixture_t *f, uint32_t at)
{
	uint8_t want[LIMIT] = { TEXT_BYTES };

	return (memcmp(&f->ring->ring[at +
	    SMLM_IMAGE_RECORD_FRAMING_BYTES / 4], want, sizeof(want)) == 0);
}

/* *steps becomes the steps that the send of a text takes undisturbed. */
static void
count_steps(smlm_unit_t *unit, uint32_t *steps)
{
	fixture_t f;

	fixture_open(unit, &f, 1);
	to_send(&f, BY_SERVICE);
	*steps = send_steps(&f, BY_SERVICE, MOST_STEPS);
	SMLM_CHECK(unit, *steps > 3 && *steps < MOST_STEPS);
	SMLM_CHECK_EQ(unit, outcome(&f, BY_SERVICE), SMLM_ISA_SEND_OUTCOME_SENT);
	SMLM_CHECK(unit, text_at(&f, 0) && used(&f) == RECORD_WORDS);
	fixture_close(&f);
}

/*
 * After each step the ring is as it was, whatever the walk has packed, up to
 * the one that ends the send.
 */
static void
test_nothing_before_the_end(smlm_unit_t *unit)
{
	uint32_t steps = 0;
	fixture_t f;

	count_steps(unit, &steps);
	fixture_open(unit, &f, 1);
	memcpy(f.words, f.ring->ring, RECORD_WORDS * 4);
	to_send(&f, BY_ADDRESS);
	for (uint32_t i = 1; i < steps; i++) {
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS, 1), 1);
		SMLM_CHECK_EQ(unit, used(&f), 0);
		SMLM_CHECK_EQ(unit, f.ring->area, RECORD_WORDS);
		SMLM_CHECK_EQ(unit, outcome(&f, BY_ADDRESS), RECEIVER);
		SMLM_CHECK(unit, memcmp(f.words, f.ring->ring,
		    RECORD_WORDS * 4) == 0);
	}
	SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS, 1), 1);
	SMLM_CHECK_EQ(unit, outcome(&f, BY_ADDRESS), SMLM_ISA_SEND_OUTCOME_SENT);
	SMLM_CHECK(unit, text_at(&f, 0));
	fixture_close(&f);
}

/*
 * The receiver ends after each step: the next one answers Closed.  A process
 * that then takes the slot is reached by the service alone, and by the send
 * that is under way.
 */
static void
test_receiver_ends(smlm_unit_t *unit)
{
	uint32_t steps = 0;
	smlm_process_t *process;
	fixture_t f;

	count_steps(unit, &steps);
	for (uint32_t after = 0; after < steps; after++) {
		fixture_open(unit, &f, 2);
		process = f.peers->slots[RECEIVER].process;
		to_send(&f, BY_ADDRESS);
		to_send(&f, BY_SERVICE);
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS, after),
		    after);
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_SERVICE, after),
		    after);
		end_process(&f, RECEIVER);
		f.peers->slots[RECEIVER].process = process;
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS,
		    MOST_STEPS), 1);
		SMLM_CHECK_EQ(unit, outcome(&f, BY_ADDRESS),
		    SMLM_ISA_SEND_OUTCOME_CLOSED);
		SMLM_CHECK_EQ(unit, used(&f), 0);
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_SERVICE,
		    MOST_STEPS), steps - after);
		SMLM_CHECK_EQ(unit, outcome(&f, BY_SERVICE),
		    SMLM_ISA_SEND_OUTCOME_SENT);
		fixture_close(&f);

		fixture_open(unit, &f, 1);
		to_send(&f, BY_SERVICE);
		(void)send_steps(&f, BY_SERVICE, after);
		end_process(&f, RECEIVER);
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_SERVICE,
		    MOST_STEPS), 1);
		SMLM_CHECK_EQ(unit, outcome(&f, BY_SERVICE),
		    SMLM_ISA_SEND_OUTCOME_CLOSED);
		fixture_close(&f);
	}
}

/*
 * One sender stops after each step for good, as an ended one does, or until the
 * other has sent: the other finds the ring as if there were no first, and the
 * first then a full one, or its record goes behind the other's.
 */
static void
test_second_sender(smlm_unit_t *unit)
{
	uint32_t steps = 0;
	fixture_t f;

	count_steps(unit, &steps);
	for (uint32_t rooms = 1; rooms <= 2; rooms++)
		for (uint32_t after = 0; after < steps; after++) {
			fixture_open(unit, &f, rooms);
			to_send(&f, BY_ADDRESS);
			to_send(&f, BY_SERVICE);
			SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS,
			    after), after);
			SMLM_CHECK_EQ(unit, send_steps(&f, BY_SERVICE,
			    MOST_STEPS), steps);
			SMLM_CHECK_EQ(unit, outcome(&f, BY_SERVICE),
			    SMLM_ISA_SEND_OUTCOME_SENT);
			SMLM_CHECK(unit, text_at(&f, 0) &&
			    used(&f) == RECORD_WORDS);
			SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS,
			    MOST_STEPS), steps - after);
			SMLM_CHECK_EQ(unit, outcome(&f, BY_ADDRESS),
			    rooms == 1 ? SMLM_ISA_SEND_OUTCOME_FULL :
			    SMLM_ISA_SEND_OUTCOME_SENT);
			SMLM_CHECK_EQ(unit, used(&f), rooms * RECORD_WORDS);
			SMLM_CHECK(unit, rooms == 1 ||
			    text_at(&f, RECORD_WORDS));
			fixture_close(&f);
		}
}

/*
 * A ring that is full after each step, and has room again before the last, is
 * no refusal; and a marker between two steps stands ahead of the record.
 */
static void
test_ring_changes(smlm_unit_t *unit)
{
	uint32_t steps = 0;
	fixture_t f;

	count_steps(unit, &steps);
	for (uint32_t after = 0; after < steps; after++) {
		fixture_open(unit, &f, 1);
		to_send(&f, BY_ADDRESS);
		to_send(&f, BY_SERVICE);
		(void)send_steps(&f, BY_SERVICE, MOST_STEPS);
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS, after),
		    after);
		SMLM_CHECK_EQ(unit, used(&f), RECORD_WORDS);
		smlm_mailbox_remove(f.ring);
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS,
		    MOST_STEPS), steps - after);
		SMLM_CHECK_EQ(unit, outcome(&f, BY_ADDRESS),
		    SMLM_ISA_SEND_OUTCOME_SENT);
		fixture_close(&f);

		fixture_open(unit, &f, 2);
		/* The last word of the area is set aside for the marker. */
		f.ring->area--;
		to_send(&f, BY_ADDRESS);
		(void)send_steps(&f, BY_ADDRESS, after);
		SMLM_CHECK(unit, smlm_mailbox_mark(f.ring, 0));
		SMLM_CHECK_EQ(unit, send_steps(&f, BY_ADDRESS,
		    MOST_STEPS), steps - after);
		SMLM_CHECK_EQ(unit, outcome(&f, BY_ADDRESS),
		    SMLM_ISA_SEND_OUTCOME_SENT);
		SMLM_CHECK(unit, text_at(&f, 1) &&
		    f.ring->markers == 1);
		fixture_close(&f);
	}
}

/* A process that is alone, with no object memory, reaches nobody. */
static void
test_alone(smlm_unit_t *unit)
{
	const uint32_t message[3] = { 0 };
	uint32_t sent = UINT32_MAX;

	SMLM_CHECK_EQ(unit, smlm_peers_send(NULL, NULL, NULL, 0, 0, message,
	    &sent), SMLM_SENDING_DONE);
	SMLM_CHECK_EQ(unit, sent, SMLM_ISA_SEND_OUTCOME_CLOSED);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_alone),
	SMLM_UNIT_CASE(test_nothing_before_the_end),
	SMLM_UNIT_CASE(test_receiver_ends),
	SMLM_UNIT_CASE(test_second_sender),
	SMLM_UNIT_CASE(test_ring_changes),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
