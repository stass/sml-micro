/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The processes of one app as they reach each other: images written by hand,
 * loaded and run by the engine's own entries, and what each process's frame
 * holds once it has ended.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "cleanup_fuel.h"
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

#define	IMAGE_MAX	4096
#define	GRANT		1000000
#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))

#define	FUNCTION	SMLM_EXCHANGE_FUNCTION

typedef smlm_exchange_t program_t;

typedef struct {
	smlm_engine_t	*e;
	uint8_t		*normal;
	uint8_t		*image;
	size_t		 image_bytes;
	bool		 stops;		/* a stop at each poll */
	uint32_t	 stopped;	/* runs that a stop ended */
	uint64_t	 clock;
} host_t;

/* ------------------------------------------------------------- images */

static uint64_t
now(void *ctx)
{
	return (((host_t *)ctx)->clock);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* A host's poll, which asks for a stop once the run has spent any fuel. */
static void
poll(void *ctx, uint32_t spent)
{
	host_t *h = ctx;

	if (h->stops && spent > 0)
		smlm_request_stop(h->e);
}

/* An engine that holds no app yet. */
static void
host_init(smlm_unit_t *unit, host_t *h, uint32_t options)
{
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1 << 17,
	    .options = options };
	const smlm_port_t port = { .ctx = h, .now = now, .alarm = alarm,
	    .tick_hz = 1000000, .poll = poll };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

	*h = (host_t){ .image = smlm_unit_alloc(IMAGE_MAX) };
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	h->normal = smlm_unit_alloc(arena.bytes);
	arena.base = h->normal;
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
}

/* An engine that holds one app of p, loaded and started. */
static void
host_open(smlm_unit_t *unit, host_t *h, const program_t *p, uint32_t limit,
    uint32_t options)
{
	smlm_image_t image;

	host_init(unit, h, options);
	h->image_bytes = smlm_exchange_image(p, limit, h->image,
	    IMAGE_MAX);
	image = (smlm_image_t){ .bytes = h->image, .size = h->image_bytes };
	SMLM_CHECK_EQ(unit, smlm_load(h->e, &image, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h->e), SMLM_OK);
}

static void
host_close(host_t *h)
{
	free(h->normal);
	free(h->image);
}

/* Whether process p has returned with the words of want in its frame. */
static bool
returned(const host_t *h, uint32_t p, const uint32_t *want, uint32_t words)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(h->e, 0, p, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_RETURNED &&
	    memcmp(stack, want, words * sizeof(want[0])) == 0);
}

/* ---------------------------------------------------------- addresses */

/* One descriptor, of a u32: its table, words of slots, and its figures. */
static const uint32_t word_schema[] = { 1, 4, 1, 4 | 4 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_U32 << 16 };

/*
 * The address of a process of each class, and each service: a class of two
 * processes and one whose processes a spawn starts have none, the slots of the
 * started classes come first, and a number past the last service, the largest
 * word included, finds nothing.  The processes run in the order of their slots,
 * each to its end, so the last finds that the service before it has ended, in
 * the registers that its number came from.
 */
static void
test_addresses(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	static const uint32_t functions[] = { FUNCTION(0, 17) };
	static const smlm_class_t classes[] = {
		{ .stack_bytes = 80, .heap_space_bytes = 64, SMLM_STARTS(2) },
		{ .stack_bytes = 80, .heap_space_bytes = 64, SMLM_STARTS(1) },
		{ .stack_bytes = 80, .heap_space_bytes = 64, .slots = 1,
		    .memory = SMLM_IMAGE_PROCESS_MEMORY_NORMAL },
		{ .stack_bytes = 80, .heap_space_bytes = 64, SMLM_STARTS(1),
		    .mailbox = 1, .mailbox_bytes = 64 },
	};
	program_t p;
	host_t h;

	smlm_op_self(&code, 0);
	smlm_op_li(&code, 11, 0);
	smlm_op_whereis(&code, 2, 11);
	smlm_op_li(&code, 11, 1);
	smlm_op_whereis(&code, 5, 11);
	smlm_op_li(&code, 11, 2);
	smlm_op_whereis(&code, 8, 11);
	smlm_op_li(&code, 11, 0xFFFF);
	smlm_op_whereis(&code, 11, 11);
	smlm_op_li(&code, 14, 0);
	smlm_op_whereis(&code, 14, 14);
	smlm_op_ret(&code, 0, 1);
	p = (program_t){ code.bytes, smlm_asm_finish(&code),
	    functions, 1, word_schema,
	    COUNT(word_schema), classes, 4, NULL, 0 };

	host_open(unit, &h, &p, 64, 0);
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).reason,
	    SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(h.e, 0), 4);
	for (uint32_t i = 0; i < 4; i++) {
		const uint32_t first_lives = i < 3;
		const uint32_t want[17] = { i, 0,
		    first_lives, first_lives ? 2 : 0, 0, 1, 3, 0,
		    [14] = first_lives, first_lives ? 2 : 0 };

		SMLM_CHECK(unit, returned(&h, i, want, 17));
	}
	host_close(&h);
}

/* A registration that delivers the word value; its token, 0 for none. */
static uint32_t
enroll(smlm_inbox_t *inbox, uint32_t value, uint64_t period)
{
	smlm_registrations_t *r = &inbox->registrations;
	uint8_t *to = smlm_registrations_offer(r, sizeof(value));

	if (to == NULL)
		return (0);
	for (uint32_t i = 0; i < sizeof(value); i++)
		to[i] = (uint8_t)(value >> 8 * i);
	return (r->slots[smlm_registrations_open(r, sizeof(value),
	    period)].token);
}

/*
 * The end of a process, seen from its slot: its address names nothing, and
 * still nothing once the slot has another process, whose own address does; no
 * service finds the slot empty; its ring holds nothing; and its registrations
 * have ended, so that no token names one and none fires.
 */
static void
test_end_of_a_slot(smlm_unit_t *unit)
{
	smlm_process_storage_t first, second;
	uint32_t ring[8], services[] = { 1 };
	alignas(uint64_t) uint8_t registrations[2 * (32 + 4)];
	smlm_inbox_t inbox;
	smlm_process_slot_t slots[2] = {
		[1] = { .process = (void *)&first, .inbox = &inbox },
	};
	const smlm_peers_t peers = { .slots = slots, .services = services,
	    .slot_count = 2, .service_count = 1 };
	const uint8_t record[4] = { 0 };

	smlm_mailbox_init(&inbox.mailbox, ring, COUNT(ring), 2);
	smlm_registrations_init(&inbox.registrations, registrations, 2, 4);
	(void)enroll(&inbox, 1, 1);
	SMLM_CHECK(unit, smlm_registrations_fire(&inbox.registrations,
	    &inbox.mailbox, 0, 1, 0));
	SMLM_CHECK(unit, smlm_mailbox_append(&inbox.mailbox, record,
	    sizeof(record), 0, 0));
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 0) == &slots[1]);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 1) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 0, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 2, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_of_service(&peers, 0) == &slots[1]);
	SMLM_CHECK(unit, smlm_peer_of_service(&peers, 1) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(NULL, 0, 0) == NULL &&
	    smlm_peer_of_service(NULL, 0) == NULL);

	smlm_process_slot_end(&slots[1],
	    (smlm_call_t){ .result = SMLM_ISA_RESULT_RETURNED });
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 1) == NULL);
	SMLM_CHECK(unit, smlm_peer_of_service(&peers, 0) == NULL);
	/* What it held stays for the cleanup: two slots, the ring, the memory. */
	SMLM_CHECK_EQ(unit, slots[1].cleanup, SMLM_CLEANUP_RING + 2);
	SMLM_CHECK(unit, !smlm_process_slot_can_begin(&slots[1]));
	slots[1].cleanup = 0;
	SMLM_CHECK(unit, smlm_process_slot_can_begin(&slots[1]));
	SMLM_CHECK_EQ(unit, slots[1].end.result, SMLM_ISA_RESULT_RETURNED);

	slots[1].process = (void *)&second;
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 1) == &slots[1]);

	/* A slot whose generations are spent begins no process again. */
	slots[1].generation = SMLM_LAST_GENERATION - 1;
	smlm_process_slot_end(&slots[1],
	    (smlm_call_t){ .result = SMLM_ISA_RESULT_RETURNED });
	slots[1].cleanup = 0;
	SMLM_CHECK(unit, !smlm_process_slot_can_begin(&slots[1]));
	slots[1].generation = 0;
	slots[1].serial = SMLM_LAST_SERIAL;
	SMLM_CHECK(unit, !smlm_process_slot_can_begin(&slots[1]));
}

/* ----------------------------------------------------------- messages */

#define	WORD		SMLM_EXCHANGE_WORD
#define	BYTES		SMLM_EXCHANGE_BYTES
#define	BYTES_WORDS	SMLM_EXCHANGE_BYTES_WORDS
#define	LIMIT		SMLM_EXCHANGE_LIMIT

/* The bytes of a ring that holds n messages of a u32. */
#define	RING(n)		((n) * 16)

/* A class of n processes entered at function f, with a mailbox. */
#define	CLASS(f, n, descriptor, ring, ...) {				\
	.entry = (f), .stack_bytes = 64, .heap_space_bytes = 512,	\
	.scratch_bytes = 128, SMLM_STARTS(n),				\
	.mailbox = (descriptor) + 1, .mailbox_bytes = (ring),		\
	__VA_ARGS__ }
#define	WITHOUT_MAILBOX(f, n) {						\
	.entry = (f), .stack_bytes = 64, .heap_space_bytes = 512,	\
	.scratch_bytes = 128, SMLM_STARTS(n) }

#define	PROGRAM(code, functions, classes)				\
	{ (code).bytes, smlm_asm_finish(&(code)), functions,		\
	    COUNT(functions), smlm_exchange_schemas,			\
	    SMLM_EXCHANGE_SCHEMA_WORDS, classes, COUNT(classes), NULL, 0 }

/* The prices of a send and of a receive of bytes bytes, and of a wait. */
#define	SEND_PRICE		12
#define	TAKE_PRICE	9	/* of each step that decodes */
#define	WAIT_PRICE		1

/*
 * Runs on grants of grant, or of the next step's cost where that is more, until
 * nothing is ready, and returns the fuel spent.
 */
static uint32_t
run_out(smlm_unit_t *unit, host_t *h, uint32_t grant)
{
	uint32_t next = grant, spent = 0;
	smlm_result_t r;

	do {
		r = smlm_run(h->e, next, SMLM_NEVER);
		spent += r.spent;
		next = r.needed > grant ? r.needed : grant;
		h->stopped += r.reason == SMLM_RUN_STOP;
	} while ((r.reason == SMLM_RUN_GRANT || r.reason == SMLM_RUN_STOP) &&
	    spent < GRANT);
	if (r.reason != SMLM_RUN_IDLE)
		smlm_unit_fail(unit, __FILE__, __LINE__, "the run is not idle");
	return (spent);
}

/* Whether the fault f ended process p. */
static bool
faulted(const host_t *h, uint32_t p, smlm_isa_fault_t f)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(h->e, 0, p, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_FAULTED && end.fault == f);
}

/* Whether process p waits: it has not ended, and the scheduler has it not. */
static bool
waits(const host_t *h, uint32_t p)
{
	const smlm_sched_rotation_t *slots =
	    &smlm_engine_scheduler(h->e)->apps[0].slots;
	const uint32_t *stack;
	smlm_call_t end;

	return (!smlm_engine_ended(h->e, 0, p, &end, &stack) &&
	    (slots->ready[p / 32] >> p % 32 & 1) == 0);
}

/*
 * The steps of the exchange below: ten rounds of seven steps on each side, the
 * first's two before them and its RET, and the receives that wait: each of the
 * first's ten, and each of the second's but the one that finds the number sent
 * before it began.
 */
#define	PING_PONG_STEPS	(10 * (7 + 7) + 2 + 1 + 10 + 10 +		\
    CLEANUP_FUEL(0) / SMLM_SCHED_CLEANUP_STEP)

/*
 * Two processes that send a number back and forth: the first sends it to the
 * service of the second, which adds 1 and sends it to the address it looks up.
 * Whatever the grants, so wherever the runs return, the steps and their fuel
 * are the same; the first returns, and the second waits, at which the engine
 * is idle and stays so for no fuel.  So too where the host's poll stops the run
 * at every poll that follows a step: in single-step mode, after each one.
 */
static void
test_ping_pong(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	static const smlm_class_t classes[] = { CLASS(0, 1, WORD, RING(1)),
	    CLASS(1, 1, WORD, RING(1)) };
	program_t p;
	uint32_t all = 0;
	host_t h;
	smlm_label_t again, pong;

	/* ping. */
	smlm_op_li(&code, 0, 0);
	smlm_op_li(&code, 6, 10);
	again = smlm_asm_here(&code);
	smlm_op_li(&code, 1, 1);
	smlm_op_sends(&code, 1, 0, WORD);
	smlm_op_recv(&code, 2, WORD);
	smlm_op_mov(&code, 0, 2);
	smlm_op_li(&code, 7, 1);
	smlm_op_sub(&code, 6, 7);
	smlm_op_jnz(&code, 6, again);
	smlm_op_ret(&code, 0, 1);
	/* pong. */
	pong = smlm_asm_here(&code);
	smlm_op_recv(&code, 0, WORD);
	smlm_op_li(&code, 4, 1);
	smlm_op_add(&code, 0, 4);
	smlm_op_li(&code, 4, 0);
	smlm_op_whereis(&code, 5, 4);
	smlm_op_send(&code, 6, 0, WORD);
	smlm_op_jmp(&code, pong);
	functions[0] = FUNCTION(0, 8);
	functions[1] = FUNCTION(smlm_asm_pc(&code, pong), 8);
	p = (program_t)PROGRAM(code, functions, classes);

	for (uint32_t run = 0; run < 2 + 60; run++) {
		/* First two that stop at polls, then grants of 60 down to 1. */
		const bool stops = run < 2;
		const uint32_t grant = stops ? GRANT : 62 - run;
		const uint32_t want[8] = { 10, 0, 10, 0, 0, 0, 0, 1 };
		uint32_t spent;

		host_open(unit, &h, &p, LIMIT, run % 2 == 0 ? 0 :
		    SMLM_OPTION_SINGLE_STEP);
		h.stops = stops;
		spent = run_out(unit, &h, grant);
		if (stops)
			SMLM_CHECK(unit, h.stopped > 0);
		if (stops && run % 2 != 0)
			SMLM_CHECK_EQ(unit, h.stopped, PING_PONG_STEPS);
		if (all == 0)
			all = spent;
		SMLM_CHECK_EQ(unit, spent, all);
		SMLM_CHECK(unit, returned(&h, 0, want, 8));
		SMLM_CHECK(unit, waits(&h, 1));
		SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).spent, 0);
		host_close(&h);
	}
}

/*
 * Two processes send two messages each to a third, which waits first: it
 * takes each once, and those of one sender in the order they were sent.
 */
static void
test_two_senders(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	static const smlm_class_t classes[] = { CLASS(0, 1, WORD, RING(4)),
	    WITHOUT_MAILBOX(1, 2) };
	program_t p;
	const uint32_t *stack;
	uint32_t next[3] = { 0, 16, 32 };
	smlm_call_t end;
	host_t h;
	smlm_label_t sends;

	/* Takes four. */
	smlm_op_recv(&code, 0, WORD);
	smlm_op_recv(&code, 4, WORD);
	smlm_op_recv(&code, 8, WORD);
	smlm_op_recv(&code, 12, WORD);
	smlm_op_ret(&code, 0, 1);
	/* Sends its slot, times 16, and that plus 1. */
	sends = smlm_asm_here(&code);
	smlm_op_self(&code, 0);
	smlm_op_add(&code, 0, 0);
	smlm_op_add(&code, 0, 0);
	smlm_op_add(&code, 0, 0);
	smlm_op_add(&code, 0, 0);
	smlm_op_li(&code, 2, 0);
	smlm_op_sends(&code, 2, 0, WORD);
	smlm_op_yield(&code);
	smlm_op_li(&code, 3, 1);
	smlm_op_add(&code, 0, 3);
	smlm_op_li(&code, 3, 0);
	smlm_op_sends(&code, 3, 0, WORD);
	smlm_op_ret(&code, 0, 4);
	functions[0] = FUNCTION(0, 16);
	functions[1] = FUNCTION(smlm_asm_pc(&code, sends), 4);
	p = (program_t)PROGRAM(code, functions, classes);

	host_open(unit, &h, &p, LIMIT, 0);
	(void)run_out(unit, &h, GRANT);
	SMLM_CHECK(unit, returned(&h, 1, (const uint32_t[]){ 17, 0, 0, 0 }, 4));
	SMLM_CHECK(unit, returned(&h, 2, (const uint32_t[]){ 33, 0, 0, 0 }, 4));
	SMLM_CHECK(unit, smlm_engine_ended(h.e, 0, 0, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_RETURNED);
	for (uint32_t i = 0; i < 16; i += 4) {
		SMLM_CHECK(unit, stack[i] / 16 >= 1 && stack[i] / 16 <= 2);
		SMLM_CHECK_EQ(unit, stack[i], next[stack[i] / 16]);
		next[stack[i] / 16]++;
	}
	SMLM_CHECK(unit, next[1] == 18 && next[2] == 34);
	host_close(&h);
}

/*
 * A ring of one message: the second send is refused as full and leaves the
 * first as it was, and once the receiver has taken that, a send has room.
 * So too in a ring of two, one of which is the room of four markers.
 */
static void
test_full_then_room(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	static const smlm_class_t alone[] = { WITHOUT_MAILBOX(0, 2),
	    CLASS(1, 1, WORD, RING(1)) };
	static const smlm_class_t marked[] = { WITHOUT_MAILBOX(0, 2),
	    CLASS(1, 1, WORD, RING(2), .registrations = 4) };
	/*
	 * The class of two has no service, and its second process, which runs
	 * right after the first each time, finds the ring full.
	 */
	program_t programs[2];
	host_t h;
	smlm_label_t takes;

	smlm_op_li(&code, 0, 7);
	smlm_op_li(&code, 1, 0);
	smlm_op_sends(&code, 1, 0, WORD);
	smlm_op_li(&code, 0, 8);
	smlm_op_li(&code, 2, 0);
	smlm_op_sends(&code, 2, 0, WORD);
	smlm_op_yield(&code);
	smlm_op_li(&code, 0, 9);
	smlm_op_li(&code, 3, 0);
	smlm_op_sends(&code, 3, 0, WORD);
	smlm_op_ret(&code, 0, 1);
	/* Takes two. */
	takes = smlm_asm_here(&code);
	smlm_op_recv(&code, 0, WORD);
	smlm_op_recv(&code, 4, WORD);
	smlm_op_ret(&code, 0, 1);
	functions[0] = FUNCTION(0, 4);
	functions[1] = FUNCTION(smlm_asm_pc(&code, takes), 8);
	programs[0] = (program_t)PROGRAM(code, functions, alone);
	programs[1] = (program_t)PROGRAM(code, functions, marked);

	for (size_t i = 0; i < COUNT(programs); i++) {
		host_open(unit, &h, &programs[i], LIMIT, 0);
		(void)run_out(unit, &h, GRANT);
		SMLM_CHECK(unit, returned(&h, 0, (const uint32_t[]){ 9,
		    SMLM_ISA_SEND_OUTCOME_SENT, SMLM_ISA_SEND_OUTCOME_FULL,
		    SMLM_ISA_SEND_OUTCOME_SENT }, 4));
		SMLM_CHECK(unit, returned(&h, 1, (const uint32_t[]){ 9,
		    SMLM_ISA_SEND_OUTCOME_FULL, SMLM_ISA_SEND_OUTCOME_FULL,
		    SMLM_ISA_SEND_OUTCOME_FULL }, 4));
		SMLM_CHECK(unit, returned(&h, 2, (const uint32_t[]){ 7, 0, 0, 0,
		    9, 0, 0, 0 }, 8));
		host_close(&h);
	}
}

/*
 * What fired is received in the order in which the registrations became
 * pending, each with the origin of a timer, its token and the firings beyond
 * the first, at the price of its message.  A receive under another descriptor
 * is refused as it is with a message at the head.
 */
static void
test_registrations_delivered(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	static const smlm_class_t takes[] = {
	    CLASS(0, 1, WORD, RING(2), .registrations = 2) };
	static const smlm_class_t refused[] = {
	    CLASS(1, 1, WORD, RING(2), .registrations = 2) };
	program_t programs[2];
	smlm_registrations_t *set;
	smlm_inbox_t *inbox;
	uint32_t once, again;
	host_t h;
	smlm_label_t other;

	smlm_op_recv(&code, 0, WORD);
	smlm_op_recv(&code, 4, WORD);
	smlm_op_ret(&code, 0, 1);
	/* A receive under another descriptor. */
	other = smlm_asm_here(&code);
	smlm_op_recv(&code, 0, BYTES);
	smlm_op_ret(&code, 0, 1);
	functions[0] = FUNCTION(0, 8);
	functions[1] = FUNCTION(smlm_asm_pc(&code, other), 8);
	programs[0] = (program_t)PROGRAM(code, functions, takes);
	programs[1] = (program_t)PROGRAM(code, functions, refused);

	for (size_t i = 0; i < COUNT(programs); i++) {
		host_open(unit, &h, &programs[i], LIMIT, 0);
		inbox = smlm_engine_peers(h.e, 0)->slots[0].inbox;
		set = &inbox->registrations;
		SMLM_CHECK_EQ(unit, set->count, 2);
		once = enroll(inbox, 0x01020304, 0);
		again = enroll(inbox, 0x05060708, 1);
		SMLM_CHECK(unit, once != 0 && again != 0);
		SMLM_CHECK(unit, smlm_registrations_fire(set, &inbox->mailbox,
		    1, 1, 0));
		SMLM_CHECK(unit, smlm_registrations_fire(set, &inbox->mailbox,
		    0, 1, 0));
		SMLM_CHECK(unit, smlm_registrations_fire(set, &inbox->mailbox,
		    1, 1000, 0));
		if (i == 1) {
			SMLM_CHECK_EQ(unit, run_out(unit, &h, GRANT),
			    WAIT_PRICE + CLEANUP_FUEL(2));
			SMLM_CHECK(unit, faulted(&h, 0,
			    SMLM_ISA_FAULT_BAD_MESSAGE));
			host_close(&h);
			continue;
		}
		/* The two receives, the RET of one word, and the cleanup. */
		SMLM_CHECK_EQ(unit, run_out(unit, &h, GRANT),
		    2 * TAKE_PRICE + 3 + 1 + CLEANUP_FUEL(2));
		SMLM_CHECK(unit, returned(&h, 0, (const uint32_t[]){
		    0x05060708, SMLM_ISA_ORIGIN_KIND_TIMER, 1000, again,
		    0x01020304, SMLM_ISA_ORIGIN_KIND_TIMER, 0, once }, 8));
		host_close(&h);
	}
}

/*
 * Every address and number that names no live process is closed: a process that
 * has ended, by its address and by its service; another generation of a live
 * one; and words past every slot and every service.  The process's own address
 * reaches itself, and only that message arrives.
 */
static void
test_closed(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	static const smlm_class_t classes[] = { CLASS(0, 1, WORD, RING(1)),
	    CLASS(1, 1, WORD, RING(4)) };
	program_t p;
	const uint32_t closed = SMLM_ISA_SEND_OUTCOME_CLOSED;
	host_t h;
	smlm_label_t sender;

	smlm_op_ret(&code, 0, 0);
	sender = smlm_asm_here(&code);
	smlm_op_li(&code, 0, 5);
	smlm_op_li(&code, 1, 0);
	smlm_op_sends(&code, 1, 0, WORD);
	smlm_op_li(&code, 2, 0);
	smlm_op_li(&code, 3, 0);
	smlm_op_send(&code, 2, 0, WORD);
	smlm_op_li(&code, 3, 1);
	smlm_op_li(&code, 4, 1);
	smlm_op_send(&code, 3, 0, WORD);
	smlm_op_li(&code, 4, 0xFFFF);
	smlm_op_li(&code, 5, 0);
	smlm_op_send(&code, 4, 0, WORD);
	smlm_op_li(&code, 5, 0xFFFF);
	smlm_op_sends(&code, 5, 0, WORD);
	smlm_op_li(&code, 6, 2);
	smlm_op_sends(&code, 6, 0, WORD);
	smlm_op_li(&code, 0, 6);
	smlm_op_self(&code, 7);
	smlm_op_send(&code, 7, 0, WORD);
	smlm_op_recv(&code, 9, WORD);
	smlm_op_ret(&code, 0, 1);
	functions[0] = FUNCTION(0, 1);
	functions[1] = FUNCTION(smlm_asm_pc(&code, sender), 13);
	p = (program_t)PROGRAM(code, functions, classes);

	host_open(unit, &h, &p, LIMIT, 0);
	(void)run_out(unit, &h, GRANT);
	SMLM_CHECK(unit, returned(&h, 1, (const uint32_t[]){ 6, closed, closed,
	    closed, closed, closed, closed, SMLM_ISA_SEND_OUTCOME_SENT, 0,
	    6, 0, 0, 0 }, 13));
	host_close(&h);
}

/* A string of the byte 'A' in the slots from 0. */
static void
a_string(smlm_asm_t *p)
{
	smlm_op_li(p, 0, 8);
	smlm_op_build(p, 0, 0);
	smlm_op_li(p, 3, 'A');
	smlm_op_put(p, 3, 7);
	smlm_op_seal(p, 0);
}

/* The fuel of a_string(), and of an LI and the send of a byte string. */
#define	STRING_FUEL	(1 + 3 + 1 + 2 + 3)
#define	SENT_FUEL	(1 + SEND_PRICE)

/* A receive under another descriptor, with an empty ring. */
static void
receive_other_descriptor(smlm_asm_t *p)
{
	smlm_op_recv(p, 0, WORD);
	smlm_op_ret(p, 0, 0);
}

/* A send under another descriptor. */
static void
send_other_descriptor(smlm_asm_t *p)
{
	smlm_op_li(p, 1, 0);
	smlm_op_sends(p, 1, 0, WORD);
	smlm_op_ret(p, 0, 0);
}

/* A send to a process without a mailbox. */
static void
send_without_mailbox(smlm_asm_t *p)
{
	smlm_op_li(p, 1, 1);
	smlm_op_sends(p, 1, 0, WORD);
	smlm_op_ret(p, 0, 0);
}

/* A send of words that name no byte string. */
static void
send_no_string(smlm_asm_t *p)
{
	smlm_op_li(p, 4, 0);
	smlm_op_sends(p, 4, 0, BYTES);
	smlm_op_ret(p, 0, 0);
}

/* A receive into a region where none is open. */
static void
receive_without_region(smlm_asm_t *p)
{
	a_string(p);
	smlm_op_li(p, 4, 0);
	smlm_op_sends(p, 4, 0, BYTES);
	smlm_op_recvr(p, 4, BYTES);
	smlm_op_ret(p, 0, 0);
}

/* A receive while a build is open. */
static void
receive_while_building(smlm_asm_t *p)
{
	a_string(p);
	smlm_op_li(p, 4, 0);
	smlm_op_sends(p, 4, 0, BYTES);
	smlm_op_li(p, 5, 8);
	smlm_op_build(p, 5, 0);
	smlm_op_recv(p, 4, BYTES);
	smlm_op_ret(p, 0, 0);
}

/* A heap below the largest message, whatever this one takes. */
static void
receive_in_small_heap(smlm_asm_t *p)
{
	a_string(p);
	smlm_op_li(p, 4, 0);
	smlm_op_sends(p, 4, 0, BYTES);
	smlm_op_recv(p, 4, BYTES);
	smlm_op_ret(p, 0, 0);
}

/*
 * The faults of the four instructions and the fuel that a step pays before it
 * finds out: one process with a mailbox of byte strings, function 0, and one
 * without a mailbox.
 */
static void
test_faults(smlm_unit_t *unit)
{
	/* What the other process pays, for its YIELD and its RET. */
#define	OTHER_FUEL	(4 + CLEANUP_FUEL(0) + CLEANUP_ALONE)
	static const struct {
		void		 (*write)(smlm_asm_t *p);
		smlm_isa_fault_t fault;
		uint32_t	 fuel;
		uint32_t	 heap;
	} rows[] = {
		{ receive_other_descriptor, SMLM_ISA_FAULT_BAD_MESSAGE,
		    WAIT_PRICE, 512 },
		{ send_other_descriptor, SMLM_ISA_FAULT_BAD_MESSAGE,
		    1 + SEND_PRICE, 512 },
		{ send_without_mailbox, SMLM_ISA_FAULT_BAD_MESSAGE,
		    1 + SEND_PRICE, 512 },
		{ send_no_string, SMLM_ISA_FAULT_BAD_MESSAGE, SENT_FUEL, 512 },
		{ receive_without_region, SMLM_ISA_FAULT_REGION_LIMIT,
		    STRING_FUEL + SENT_FUEL + TAKE_PRICE, 512 },
		{ receive_while_building, SMLM_ISA_FAULT_BOUNDS,
		    STRING_FUEL + SENT_FUEL + 4 + TAKE_PRICE, 512 },
		{ receive_in_small_heap, SMLM_ISA_FAULT_HEAP_LIMIT,
		    STRING_FUEL + SENT_FUEL + TAKE_PRICE, 64 },
	};

	for (uint32_t i = 0; i < COUNT(rows); i++) {
		smlm_class_t classes[] = { CLASS(0, 1, BYTES, 128),
		    WITHOUT_MAILBOX(1, 1) };
		smlm_asm_t code = { .size = 0 };
		smlm_label_t other;
		uint32_t functions[2];
		program_t p;
		uint32_t spent;
		host_t h;

		classes[0].heap_space_bytes = rows[i].heap;
		rows[i].write(&code);
		/* The other process lives on while the first runs. */
		other = smlm_asm_here(&code);
		smlm_op_yield(&code);
		smlm_op_ret(&code, 0, 0);
		functions[0] = FUNCTION(0, 10);
		functions[1] = FUNCTION(smlm_asm_pc(&code, other), 1);
		p = (program_t)PROGRAM(code, functions, classes);
		host_open(unit, &h, &p, LIMIT, 0);
		spent = run_out(unit, &h, GRANT);
		if (!faulted(&h, 0, rows[i].fault))
			smlm_unit_fail(unit, __FILE__, __LINE__, "fault");
#ifndef SMLM_STRESS_COLLECT
		SMLM_CHECK_EQ(unit, spent, rows[i].fuel + OTHER_FUEL);
#else
		SMLM_CHECK(unit, spent >= rows[i].fuel + OTHER_FUEL);
#endif
		host_close(&h);
	}
#undef OTHER_FUEL
}

/* A string of n zero bytes in the slots from 0. */
static void
zeros(smlm_asm_t *p, uint32_t n)
{
	smlm_op_li(p, 0, 8 * n);
	smlm_op_build(p, 0, 0);
	smlm_op_li(p, 3, 8 * n);
	smlm_op_putz(p, 3);
	smlm_op_seal(p, 0);
}

/*
 * The order of a send's outcomes, where two would hold: a message past the
 * limit by a byte, then one of exactly the limit, which leaves no room for its
 * like; a value that no walk passes, to no process and then to the full ring.
 */
static void
test_order_of_outcomes(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	const uint32_t functions[] = { FUNCTION(0, 9) };
	static const smlm_class_t classes[] = { CLASS(0, 1, BYTES, 96) };
	program_t p;
	const uint32_t *stack;
	smlm_call_t end;
	host_t h;

	zeros(&code, LIMIT - 4 + 1);
	smlm_op_li(&code, 4, 0);
	smlm_op_sends(&code, 4, 0, BYTES);
	zeros(&code, LIMIT - 4);
	smlm_op_li(&code, 5, 0);
	smlm_op_sends(&code, 5, 0, BYTES);
	smlm_op_li(&code, 6, 0);
	smlm_op_sends(&code, 6, 0, BYTES);
	smlm_op_li(&code, 0, 0);
	smlm_op_li(&code, 7, 0xFFFF);
	smlm_op_sends(&code, 7, 0, BYTES);
	smlm_op_li(&code, 8, 0);
	smlm_op_sends(&code, 8, 0, BYTES);
	smlm_op_ret(&code, 0, 0);
	p = (program_t)PROGRAM(code, functions, classes);

	host_open(unit, &h, &p, LIMIT, 0);
	(void)run_out(unit, &h, GRANT);
	SMLM_CHECK(unit, faulted(&h, 0, SMLM_ISA_FAULT_BAD_MESSAGE));
	SMLM_CHECK(unit, smlm_engine_ended(h.e, 0, 0, &end, &stack));
	SMLM_CHECK_EQ(unit, stack[4], SMLM_ISA_SEND_OUTCOME_TOO_LARGE);
	SMLM_CHECK_EQ(unit, stack[5], SMLM_ISA_SEND_OUTCOME_SENT);
	SMLM_CHECK_EQ(unit, stack[6], SMLM_ISA_SEND_OUTCOME_FULL);
	SMLM_CHECK_EQ(unit, stack[7], SMLM_ISA_SEND_OUTCOME_CLOSED);
	SMLM_CHECK_EQ(unit, stack[8], 0);
	host_close(&h);
}

/*
 * A receive whose message fits the frame and whose origin does not: the image
 * is refused, so no step writes past a frame.
 */
static void
test_origin_in_frame(smlm_unit_t *unit)
{
	smlm_asm_t code = { .size = 0 };
	const uint32_t fits[] = { FUNCTION(0, 5) };
	const uint32_t past[] = { FUNCTION(0, 4) };
	static const smlm_class_t classes[] = { CLASS(0, 1, WORD, RING(1)) };
	uint8_t image[IMAGE_MAX];
	smlm_image_t bytes = { .bytes = image };
	host_t h;
	program_t p;

	smlm_op_recv(&code, 1, WORD);
	smlm_op_ret(&code, 0, 0);
	p = (program_t)PROGRAM(code, fits, classes);

	host_open(unit, &h, &p, LIMIT, 0);
	host_close(&h);
	p.functions = past;
	bytes.size = smlm_exchange_image(&p, LIMIT, image, IMAGE_MAX);
	host_init(unit, &h, 0);
	SMLM_CHECK_EQ(unit, smlm_load(h.e, &bytes, NULL, NULL),
	    SMLM_ERR_IMAGE);
	host_close(&h);
}

/*
 * A receiver that keeps the first byte string it takes while it takes many
 * more into a heap of few: it collects between them with messages in its ring,
 * and each string has the byte that was sent, whatever moved.  The last goes
 * into a region.
 */
static void
test_collects_between(smlm_unit_t *unit)
{
	enum { ROUNDS = 40, BYTE_WIDTH = 8 };
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	uint32_t maps[2];
	static const smlm_class_t classes[] = { WITHOUT_MAILBOX(0, 1),
	    CLASS(1, 1, BYTES, 96) };
	program_t p;
	const uint32_t *stack;
	smlm_call_t end;
	host_t h;
	smlm_label_t next, send, takes, each;

	/* Sends ROUNDS + 1 strings, each of its count, from 1 on. */
	smlm_op_li(&code, 6, 1);
	next = smlm_asm_here(&code);
	smlm_op_li(&code, 0, 8);
	smlm_op_build(&code, 0, 0);
	smlm_op_put(&code, 6, 7);
	smlm_op_seal(&code, 0);
	send = smlm_asm_here(&code);
	smlm_op_li(&code, 3, 1);
	smlm_op_sends(&code, 3, 0, BYTES);
	smlm_op_yield(&code);
	smlm_op_jnz(&code, 3, send);
	smlm_op_li(&code, 4, 1);
	smlm_op_add(&code, 6, 4);
	smlm_op_li(&code, 5, ROUNDS + 2);
	smlm_op_sub(&code, 5, 6);
	smlm_op_jnz(&code, 5, next);
	smlm_op_ret(&code, 0, 0);
	/* Takes the first, then the others over each other. */
	takes = smlm_asm_here(&code);
	smlm_op_li(&code, 13, 0);
	smlm_op_li(&code, 12, ROUNDS - 1);
	smlm_op_reserve(&code, BYTES_WORDS);
	smlm_op_recv(&code, 0, BYTES);
	each = smlm_asm_here(&code);
	smlm_op_reserve(&code, BYTES_WORDS);
	smlm_op_recv(&code, 3, BYTES);
	smlm_op_ldw(&code, 9, 3, BYTE_WIDTH, 0);
	smlm_op_add(&code, 13, 9);
	smlm_op_li(&code, 9, 1);
	smlm_op_sub(&code, 12, 9);
	smlm_op_jnz(&code, 12, each);
	smlm_op_li(&code, 9, 128);
	smlm_op_enter(&code, 9);
	smlm_op_recvr(&code, 3, BYTES);
	smlm_op_ldw(&code, 9, 3, BYTE_WIDTH, 0);
	smlm_op_leave(&code);
	smlm_op_ldw(&code, 12, 0, BYTE_WIDTH, 0);
	smlm_op_ret(&code, 0, 1);
	functions[0] = FUNCTION(0, 7);
	functions[1] = FUNCTION(smlm_asm_pc(&code, takes), 14);
	/* The kept string, live at the RESERVE of the loop, and BUILD's none. */
	maps[0] = smlm_asm_pc(&code, each) << 3;
	maps[1] = 1;
	p = (program_t){ code.bytes, smlm_asm_finish(&code), functions, 2,
	    smlm_exchange_schemas, SMLM_EXCHANGE_SCHEMA_WORDS,
	    classes, 2, maps, 1 };

	for (uint32_t grant = 1; grant <= GRANT; grant *= 10) {
		host_open(unit, &h, &p, LIMIT, 0);
		(void)run_out(unit, &h, grant);
		SMLM_CHECK(unit, smlm_engine_ended(h.e, 0, 1, &end, &stack) &&
		    end.result == SMLM_ISA_RESULT_RETURNED);
		SMLM_CHECK_EQ(unit, stack[12], 1);
		SMLM_CHECK_EQ(unit, stack[9], ROUNDS + 1);
		SMLM_CHECK_EQ(unit, stack[13], ROUNDS * (ROUNDS + 1) / 2 - 1);
		host_close(&h);
	}
}

/*
 * The exchanges that seed the container's fuzz target: each is loaded, and its
 * process, which a missing message would leave waiting, returns with what a
 * message carried, on a clock that goes to each wake time.
 */
static void
test_exchange_seeds(smlm_unit_t *unit)
{
	smlm_exchanges_t exchanges;

	smlm_exchanges_write(&exchanges);
	for (uint32_t i = 0; i < SMLM_EXCHANGES; i++) {
		const smlm_named_exchange_t *seed = &exchanges.named[i];
		const uint32_t *stack;
		smlm_call_t end;
		host_t h;

		host_open(unit, &h, &seed->program, LIMIT, 0);
		for (uint64_t at = 0; at != SMLM_NEVER;) {
			h.clock = at;
			at = smlm_run(h.e, GRANT, SMLM_NEVER).wake;
		}
		if (!smlm_engine_ended(h.e, 0, 0, &end, &stack) ||
		    end.result != SMLM_ISA_RESULT_RETURNED ||
		    stack[seed->last] != seed->value)
			smlm_unit_fail(unit, __FILE__, __LINE__, seed->name);
		host_close(&h);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_addresses),
	SMLM_UNIT_CASE(test_end_of_a_slot),
	SMLM_UNIT_CASE(test_ping_pong),
	SMLM_UNIT_CASE(test_two_senders),
	SMLM_UNIT_CASE(test_full_then_room),
	SMLM_UNIT_CASE(test_registrations_delivered),
	SMLM_UNIT_CASE(test_closed),
	SMLM_UNIT_CASE(test_faults),
	SMLM_UNIT_CASE(test_order_of_outcomes),
	SMLM_UNIT_CASE(test_origin_in_frame),
	SMLM_UNIT_CASE(test_collects_between),
	SMLM_UNIT_CASE(test_exchange_seeds),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
