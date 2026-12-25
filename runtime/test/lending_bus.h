/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * An engine for the tests of scoped calls: two buses, whose drivers lend bytes
 * and room out of storage of the test's, a switch, and programs written by hand
 * whose callbacks the scoped calls enter.  The drivers overwrite what they lent
 * as soon as they have it back.
 */

#ifndef SMLM_LENDING_BUS_H
#define SMLM_LENDING_BUS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "peers.h"
/* The functions of the scoped operations, below. */
static smlm_scope_open_t	lend, lend_room;
static smlm_scope_close_t	take_back, send;
static smlm_scope_discard_t	discard;
#define	SAMPLE_SCOPES	{ .open = lend, .close = take_back }
#define	SAMPLE_FILL	{ lend_room, send, discard }

#include "sample_devices.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))

/* ------------------------------------------------------------- drivers */

/* The devices, which are the needs too, and the words that name them. */
enum { FIRST, SECOND, SWITCH, DEVICES };

enum { STORAGE = 256 };

/* What a byte becomes that is lent no longer. */
#define	TAKEN_BACK	0xEE

/* What stands in room before a program writes there, and beside it. */
#define	UNSENT		0x5E

/* How a bus answers the opening of a fill. */
typedef enum {
	LENDS_ONCE,
	LENDS_AGAIN,	/* also while it has lent already, then other room */
	LENDS_NOWHERE,	/* room at no address */
	DECLINES,
} manner_t;

/*
 * A bus lends length bytes at bytes, which lie in its storage or nowhere.  The
 * storage is written at each opening.  For a fill it lends room_bytes of its
 * room from the second byte on, and keeps what it sends.
 */
typedef struct {
	uint8_t		storage[STORAGE];
	const uint8_t	*bytes;
	uint32_t	length;
	uint8_t		room[STORAGE];
	uint32_t	room_bytes;
	manner_t	manner;
	bool		lent;
	uint32_t	opened;
	uint32_t	closed;
	uint32_t	taken;
	uint8_t		sent[STORAGE];
	uint32_t	sent_bytes;	/* UINT32_MAX until it sends */
	uint32_t	discarded;
	uint32_t	resets;
} driver_t;

static driver_t drivers[DEVICES];

/* The engine's one arena, and how often lent bytes were found in it. */
static uint8_t *arena_bytes;
static size_t arena_size;
static uint32_t copies_found;

/* Byte i of the storage of the device while it is lent. */
static uint8_t
stored(uint32_t device, uint32_t i)
{
	return ((uint8_t)((device == FIRST ? 0x11 : 0xA4) + 37 * i));
}

static uint64_t
lend(void *state, uint32_t first SMLM_UNUSED, uint32_t second SMLM_UNUSED,
    uint32_t third SMLM_UNUSED, smlm_lent_t *lent)
{
	driver_t *d = state;

	if (d->lent && d->manner != LENDS_AGAIN)
		abort();
	for (uint32_t i = 0; i < STORAGE; i++)
		d->storage[i] = stored((uint32_t)(d - drivers), i);
	d->lent = true;
	d->opened++;
	*lent = (smlm_lent_t){ .bytes = d->bytes, .length = d->length };
	return (0);
}

static void
take_back(void *state, uint32_t taken)
{
	driver_t *d = state;

	if (!d->lent && d->manner != LENDS_AGAIN)
		abort();
	memset(d->storage, TAKEN_BACK, sizeof(d->storage));
	d->lent = false;
	d->closed++;
	d->taken = taken;
}

static uint64_t
lend_room(void *state, uint32_t first SMLM_UNUSED, uint32_t second SMLM_UNUSED,
    uint32_t third SMLM_UNUSED, smlm_lent_t *lent)
{
	driver_t *d = state;

	if (d->manner == DECLINES)
		return (1);
	d->opened++;
	if (d->lent) {
		if (d->manner != LENDS_AGAIN)
			abort();
		*lent = (smlm_lent_t){ .room = d->room + STORAGE / 2,
		    .length = 2 };
		return (0);
	}
	memset(d->room, UNSENT, sizeof(d->room));
	d->lent = true;
	*lent = (smlm_lent_t){
	    .room = d->manner == LENDS_NOWHERE ? NULL : d->room + 1,
	    .length = d->room_bytes };
	return (0);
}

/* Keeps the count it is told, right or wrong, for the test to judge. */
static void
send(void *state, uint32_t count)
{
	driver_t *d = state;

	memcpy(d->sent, d->room + 1,
	    count < sizeof(d->sent) ? count : sizeof(d->sent) - 1);
	d->sent_bytes = count;
	d->lent = false;
	d->closed++;
}

static void
discard(void *state)
{
	driver_t *d = state;

	d->lent = false;
	d->discarded++;
}

static void
reset(void *state)
{
	driver_t *d = state;

	memset(d->storage, TAKEN_BACK, sizeof(d->storage));
	d->lent = false;
	d->resets++;
}

static void
configure(void *state SMLM_UNUSED, const int64_t *parameters SMLM_UNUSED,
    const uint8_t *strings SMLM_UNUSED, uint32_t end SMLM_UNUSED)
{
}

/* A bus's call: how often it was reset. */
static uint64_t
resets_of(void *state, uint32_t first SMLM_UNUSED,
    uint32_t second SMLM_UNUSED, uint32_t third SMLM_UNUSED)
{
	return (((const driver_t *)state)->resets);
}

/*
 * The switch's call: looks for the first eight of the bytes that the first bus
 * has lent in the engine's arena, wherever they stand, and then adds one to
 * each byte.
 */
static uint64_t
change_lent(void *state SMLM_UNUSED, uint32_t first SMLM_UNUSED,
    uint32_t second SMLM_UNUSED, uint32_t third SMLM_UNUSED)
{
	driver_t *d = &drivers[FIRST];

	for (size_t i = 0; i + 8 <= arena_size; i++)
		copies_found += memcmp(arena_bytes + i, d->bytes, 8) == 0;
	for (uint32_t i = 0; i < STORAGE; i++)
		d->storage[i]++;
	return (0);
}

static smlm_device_call_t *const bus_calls[BUS_OPERATIONS] = { resets_of,
    resets_of, resets_of };
static smlm_device_call_t *const switch_calls[] = { change_lent };

#define	DEVICE(at, row, printed, calls)					\
	SAMPLE_DEVICE(row, printed, calls, configure, reset, &drivers[at], \
	    1), .places = 1, .unit = (at)

static const smlm_device_t devices[DEVICES] = {
	[FIRST] = { DEVICE(FIRST, BUS, "D0", bus_calls),
	    .admits = bus_admits },
	[SECOND] = { DEVICE(SECOND, BUS, "D1", bus_calls),
	    .admits = bus_admits },
	[SWITCH] = { DEVICE(SWITCH, PIN, "D2", switch_calls) } };
static const uint16_t pins[DEVICES] = { 0, 1, 2 };
static const smlm_unit_t units[DEVICES] = {
	{ .pins = &pins[FIRST], .pin_count = 1 },
	{ .pins = &pins[SECOND], .pin_count = 1 },
	{ .pins = &pins[SWITCH], .pin_count = 1 } };
static const smlm_board_t board = { .devices = devices, .units = units,
    .device_count = DEVICES, .unit_count = DEVICES, .pin_count = DEVICES };
static const smlm_sample_need_t needs[DEVICES] = {
	{ .kind = BUS_BYTES, .field = "first" },
	{ .kind = BUS_BYTES, .field = "second" },
	{ .kind = PIN_BYTES, .field = "switch" } };
static const smlm_binding_t bindings[DEVICES] = {
	BIND_BUS("first", 0, FIRST), BIND_BUS("second", 0, SECOND),
	BIND("switch", 0, SWITCH) };

/* ------------------------------------------------------------ programs */

/* The functions of a program; the callbacks are entered by scoped calls. */
enum { MAIN, OUTER, INNER, FUNCTIONS };

/* A callback's frame: its closure and the view of the lent bytes. */
enum { CLOSURE, OWNER, OFFSET, BITS, FREE };

enum { SLOTS = 16, RESULTS = 6 };

/* The scratch of a scope: its record and no word more. */
#define	SCOPE_BYTES	8u
#define	FILL_BYTES	16u

typedef void part_t(smlm_asm_t *code);

typedef struct {
	part_t		*functions[FUNCTIONS];	/* null for none */
	uint32_t	 scopes;		/* takes open at one time */
	uint32_t	 fills;			/* and fills */
	uint32_t	 restarts;
	bool		 step_by_step;		/* a run for each payment */
} program_t;

/* What became of a program; slots are the results of its last process. */
typedef struct {
	uint32_t	slots[RESULTS];
	smlm_call_t	end;
} ended_t;

static uint64_t the_clock;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (the_clock);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* The scoped call at slot at: a take from device by the callback function. */
static void
take(smlm_asm_t *code, uint32_t at, uint32_t device, uint32_t function)
{
	smlm_op_alloc(code, at + 1, 0,
	    SMLM_IMAGE_BUILTIN_SHAPES + function - OUTER);
	smlm_op_li(code, at + 4, device);
	smlm_op_open(code, at, at + 4, device, BUS_TAKE);
	smlm_op_callc(code, at);
	smlm_op_close(code, at, device, BUS_TAKE);
}

/* Puts a word that no immediate need hold into a slot. */
[[maybe_unused]] static void
put_word(smlm_asm_t *code, uint32_t slot, uint32_t word)
{
	smlm_op_li(code, slot, word & UINT16_MAX);
	smlm_op_lih(code, slot, word >> 16);
}

static void
put_le(uint8_t *to, uint32_t word)
{
	for (uint32_t i = 0; i < 4; i++)
		to[i] = (uint8_t)(word >> 8 * i);
}

/* Lays the program out as an image and returns its size, or 0. */
static size_t
image_of(const program_t *p, uint8_t image[SMLM_SAMPLE_MAX])
{
	/* A closure without a payload for each callback. */
	uint8_t shapes[SMLM_IMAGE_SHAPE_HEAD_SIZE + 8 * (FUNCTIONS - OUTER)] = {
	    FUNCTIONS - OUTER };
	const smlm_class_t class = { .stack_bytes = 512,
	    .heap_space_bytes = 1024, .scratch_bytes = SCOPE_BYTES * p->scopes +
	    FILL_BYTES * p->fills, SMLM_STARTS(1), .needs = DEVICES,
	    .mailbox = SMLM_EXCHANGE_BYTES + 1, .mailbox_bytes = 128 };
	smlm_image_word_field_info_t kind = { .shift = 0 };
	smlm_image_word_field_info_t link = { .shift = 0 };
	smlm_image_word_field_info_t last = { .shift = 0 };
	uint8_t table[4 * FUNCTIONS];
	smlm_asm_t code = { 0 };
	uint8_t *shape;

	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_LAST_SLOT,
	    &last);
	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_KIND, &kind);
	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_LINK, &link);
	for (uint32_t f = 0; f < FUNCTIONS; f++) {
		put_le(table + 4 * f, smlm_asm_next_pc(&code) |
		    (SLOTS - 1u) << last.shift);
		if (p->functions[f] != NULL)
			p->functions[f](&code);
		else
			smlm_op_ret(&code, 0, 0);
	}
	for (uint32_t f = OUTER; f < FUNCTIONS; f++) {
		shape = shapes + SMLM_IMAGE_SHAPE_HEAD_SIZE + 8 * (f - OUTER);
		put_le(shape, (uint32_t)SMLM_IMAGE_SHAPE_KIND_CLOSURE <<
		    kind.shift);
		put_le(shape + 4, f << link.shift);
	}
	return (smlm_sample_lending_app(code.bytes, smlm_asm_finish(&code),
	    table, sizeof(table), &class, 1, smlm_exchange_schemas,
	    SMLM_EXCHANGE_SCHEMA_WORDS, needs, p->restarts, shapes,
	    sizeof(shapes), image));
}

/* A bus lends length bytes of its storage, the first of them not a word's. */
[[maybe_unused]] static void
lends(uint32_t device, uint32_t length)
{
	drivers[device].bytes = drivers[device].storage + 1;
	drivers[device].length = length;
}

/* Byte i of what device lends while lends() holds. */
[[maybe_unused]] static uint8_t
lent_byte(uint32_t device, uint32_t i)
{
	return (stored(device, i + 1));
}

/*
 * Runs the program with the loans that the test set, every process of it to its
 * end, and forgets what the drivers counted before.
 */
static void
run(smlm_unit_t *unit, const program_t *p, ended_t *out)
{
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1u << 15,
	    .kinds = sample_kinds, .kind_count = SAMPLE_KINDS,
	    .board = &board };
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	uint8_t image[SMLM_SAMPLE_MAX];
	const size_t size = image_of(p, image);
	const smlm_process_slot_t *slot;
	uint32_t grant = 1000;
	smlm_engine_t *e;
	smlm_result_t r;

	SMLM_CHECK(unit, size != 0);
	for (uint32_t i = 0; i < DEVICES; i++)
		drivers[i] = (driver_t){ .bytes = drivers[i].bytes,
		    .length = drivers[i].length,
		    .room_bytes = drivers[i].room_bytes,
		    .manner = drivers[i].manner, .sent_bytes = UINT32_MAX };
	the_clock = 0;
	copies_found = 0;
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	arena_size = arena.bytes;
	arena.base = arena_bytes = smlm_unit_alloc(arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&e, &arena, 1, &cfg, &port), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_load(e, &(smlm_image_t){ .bytes = image,
	    .size = size }, &(smlm_policy_t){ .bindings = bindings,
	    .binding_count = DEVICES }, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(e), SMLM_OK);
	do {
		r = smlm_run(e, grant, SMLM_NEVER);
		if (r.reason == SMLM_RUN_IDLE && r.wake != SMLM_NEVER)
			the_clock = r.wake;
		if (p->step_by_step)
			grant = r.reason == SMLM_RUN_GRANT ? r.needed : 1;
	} while (r.reason == SMLM_RUN_GRANT ||
	    (r.reason == SMLM_RUN_IDLE && r.wake != SMLM_NEVER));
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	slot = &smlm_engine_peers(e, 0)->slots[0];
	SMLM_CHECK(unit, slot->process == NULL);
	*out = (ended_t){ .end = slot->end };
	memcpy(out->slots, slot->stack, sizeof(out->slots));
	free(arena_bytes);
}

/* The program ended with Bounds. */
static void
check_bounds(smlm_unit_t *unit, const ended_t *out)
{
	SMLM_CHECK_EQ(unit, out->end.result, SMLM_ISA_RESULT_FAULTED);
	SMLM_CHECK_EQ(unit, out->end.fault, SMLM_ISA_FAULT_BOUNDS);
}

/* The program returned, and closed each scope that it opened. */
static void
check_returned(smlm_unit_t *unit, const ended_t *out)
{
	SMLM_CHECK_EQ(unit, out->end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, drivers[FIRST].closed, drivers[FIRST].opened);
	SMLM_CHECK_EQ(unit, drivers[SECOND].closed, drivers[SECOND].opened);
}

#endif /* SMLM_LENDING_BUS_H */
