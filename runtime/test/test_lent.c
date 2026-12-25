/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a process reads of the bytes that a driver lends it: images written by
 * hand, on an engine whose drivers keep the bytes in storage of the test's and
 * overwrite them as soon as they have them back.
 */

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
static smlm_scope_open_t	lend;
static smlm_scope_close_t	take_back;
#define	SAMPLE_SCOPES	{ lend, take_back }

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

/*
 * A bus lends length bytes at bytes, which lie in its storage or nowhere.  The
 * storage is written at each opening.
 */
typedef struct {
	uint8_t		storage[STORAGE];
	const uint8_t	*bytes;
	uint32_t	length;
	bool		lent;
	uint32_t	opened;
	uint32_t	closed;
	uint32_t	taken;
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

	if (d->lent)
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

	if (!d->lent)
		abort();
	memset(d->storage, TAKEN_BACK, sizeof(d->storage));
	d->lent = false;
	d->closed++;
	d->taken = taken;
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
    uint32_t end SMLM_UNUSED)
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

/* The scratch of a scope: its descriptor and no word more. */
#define	SCOPE_BYTES	8u

typedef void part_t(smlm_asm_t *code);

typedef struct {
	part_t		*functions[FUNCTIONS];	/* null for none */
	uint32_t	 scopes;		/* open at one time */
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
static void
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
	    .heap_space_bytes = 1024, .scratch_bytes = SCOPE_BYTES * p->scopes,
	    SMLM_STARTS(1), .needs = DEVICES,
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
static void
lends(uint32_t device, uint32_t length)
{
	drivers[device].bytes = drivers[device].storage + 1;
	drivers[device].length = length;
}

/* Byte i of what device lends while lends() holds. */
static uint8_t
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
		    .length = drivers[i].length };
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

/* A take from the first bus, whose callback's first words are returned. */
static void
take_and_return(smlm_asm_t *code)
{
	take(code, 4, FIRST, OUTER);
	smlm_op_ret(code, 5, RESULTS);
}

/* --------------------------------------------------------------- reads */

/* The read of the test at hand: width bits from bit first on, or a byte. */
static uint32_t read_first, read_width;

static void
read_window(smlm_asm_t *code)
{
	smlm_op_mov(code, 4, OWNER);
	put_word(code, 5, read_first);
	smlm_op_ldw(code, 6, 4, read_width, 0);
	smlm_op_ret(code, 6, 2);
}

static void
read_byte(smlm_asm_t *code)
{
	put_word(code, 5, read_first);
	smlm_op_ldby(code, 6, OWNER, 5, 0);
	smlm_op_ret(code, 6, 1);
}

/* The width bits from bit first of what the first bus lends. */
static uint64_t
lent_bits(uint32_t first, uint32_t width)
{
	uint64_t bits = 0;

	for (uint32_t i = first; i < first + width; i++)
		bits = bits << 1 |
		    (lent_byte(FIRST, i / 8) >> (7 - i % 8) & 1);
	return (bits);
}

/*
 * Every width reads the bits of the driver's own bytes, at whatever address and
 * from whatever bit, up to the last one that is lent; one bit further on, and
 * at an offset that no view has, it faults.
 */
static void
test_windows(smlm_unit_t *unit)
{
	enum { LENT = 11 };
	static const uint32_t widths[] = { 1, 5, 8, 16, 31, 32, 33, 64 };
	static const program_t p = { .functions = { take_and_return,
	    read_window }, .scopes = 1 };
	uint64_t bits;
	ended_t out;

	lends(FIRST, LENT);
	for (uint32_t w = 0; w < COUNT(widths); w++) {
		const uint32_t width = widths[w], end = 8 * LENT;
		const uint32_t firsts[] = { 0, 3, 8, end - width,
		    end - width + 1, end, 0xFFFFFFF8 };

		for (uint32_t f = 0; f < COUNT(firsts); f++) {
			read_first = firsts[f];
			read_width = width;
			run(unit, &p, &out);
			if (read_first > end - width) {
				check_bounds(unit, &out);
				continue;
			}
			bits = lent_bits(read_first, width);
			check_returned(unit, &out);
			SMLM_CHECK_EQ(unit, drivers[FIRST].taken, LENT);
			SMLM_CHECK_EQ(unit, out.slots[0], (uint32_t)bits);
			if (width > 32)
				SMLM_CHECK_EQ(unit, out.slots[1],
				    (uint32_t)(bits >> 32));
		}
	}
}

/* The load of a byte by its index, as the window's. */
static void
test_bytes(smlm_unit_t *unit)
{
	static const uint32_t past[] = { 5, UINT32_MAX, UINT32_C(1) << 29 };
	static const program_t p = { .functions = { take_and_return,
	    read_byte }, .scopes = 1 };
	ended_t out;

	lends(FIRST, 5);
	for (read_first = 0; read_first < 5; read_first++) {
		run(unit, &p, &out);
		check_returned(unit, &out);
		SMLM_CHECK_EQ(unit, out.slots[0],
		    lent_byte(FIRST, read_first));
	}
	for (uint32_t i = 0; i < COUNT(past); i++) {
		read_first = past[i];
		run(unit, &p, &out);
		check_bounds(unit, &out);
	}
}

/* -------------------------------------------------------------- copies */

/* Copies the whole view into a string of the heap and returns its view. */
static void
copy_lent(smlm_asm_t *code)
{
	smlm_op_mov(code, 4, BITS);
	smlm_op_build(code, 4, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
	smlm_op_putv(code, OWNER);
	smlm_op_seal(code, 4);
	smlm_op_ret(code, 4, 3);
}

/* Of the bytes that are read of a copy, each lies as far behind the last. */
enum { APART = 32 };

/* Takes, and reads some bytes of the string that the callback made. */
static void
take_and_read(smlm_asm_t *code)
{
	take(code, 4, FIRST, OUTER);
	for (uint32_t i = 0; i < RESULTS; i++) {
		smlm_op_li(code, 6, 8 * APART * i);
		smlm_op_ldw(code, 8 + i, 5, 8, 0);
	}
	smlm_op_ret(code, 8, RESULTS);
}

/*
 * A copy that takes several steps finds the lent bytes at each of them, also
 * where the engine stops between any two, and outlives the loan.
 */
static void
test_copied_out(smlm_unit_t *unit)
{
	program_t p = { .functions = { take_and_read, copy_lent },
	    .scopes = 1 };
	ended_t out;

	lends(FIRST, STORAGE - 1);
	for (uint32_t i = 0; i < 2; i++) {
		p.step_by_step = i == 1;
		run(unit, &p, &out);
		check_returned(unit, &out);
		for (uint32_t b = 0; b < RESULTS; b++)
			SMLM_CHECK_EQ(unit, out.slots[b],
			    lent_byte(FIRST, APART * b));
	}
}

static void
send_lent(smlm_asm_t *code)
{
	smlm_op_self(code, 4);
	smlm_op_send(code, 4, OWNER, SMLM_EXCHANGE_BYTES);
	smlm_op_ret(code, 4, 1);
}

/* Takes the message that the callback sent, whose bytes the scope lent. */
static void
take_and_receive(smlm_asm_t *code)
{
	smlm_label_t empty = smlm_asm_label(code);

	take(code, 4, FIRST, OUTER);
	smlm_op_reserve(code, SMLM_EXCHANGE_BYTES_WORDS);
	smlm_op_recv(code, 8, SMLM_EXCHANGE_BYTES);
	smlm_op_li(code, 4, 0);
	smlm_op_mov(code, 5, 10);
	smlm_op_jeqi(code, 5, 0, empty);
	smlm_op_ldw(code, 4, 8, 32, 0);
	smlm_asm_place(code, empty);
	smlm_op_ret(code, 4, 2);
}

/*
 * A message takes a copy of lent bytes with it, and of no bytes too, where the
 * driver lent none and named no address.
 */
static void
test_sent(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { take_and_receive,
	    send_lent }, .scopes = 1 };
	ended_t out;

	lends(FIRST, 40);
	run(unit, &p, &out);
	check_returned(unit, &out);
	SMLM_CHECK_EQ(unit, out.slots[0], (uint32_t)lent_bits(0, 32));
	SMLM_CHECK_EQ(unit, out.slots[1], 8 * 40);
	drivers[FIRST].bytes = NULL;
	drivers[FIRST].length = 0;
	run(unit, &p, &out);
	check_returned(unit, &out);
	SMLM_CHECK_EQ(unit, out.slots[1], 0);
}

static void
read_change_read(smlm_asm_t *code)
{
	smlm_op_ldw(code, 4, OWNER, 64, 0);
	smlm_op_li(code, 7, SWITCH);
	smlm_op_li(code, 6, 0);
	smlm_op_device(code, 6, 7, SWITCH, 0);
	smlm_op_ldw(code, 6, OWNER, 32, 0);
	smlm_op_ret(code, 4, 3);
}

/*
 * The engine copies nothing of what is lent: no arena of its holds it, a change
 * that the driver makes is read at the next load, and the scope takes the words
 * of its descriptor and no more.
 */
static void
test_copies_nothing(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { take_and_return,
	    read_change_read }, .scopes = 1 };
	ended_t out;

	lends(FIRST, 16);
	run(unit, &p, &out);
	check_returned(unit, &out);
	SMLM_CHECK_EQ(unit, copies_found, 0);
	SMLM_CHECK_EQ(unit, out.slots[1], (uint32_t)lent_bits(0, 32));
	for (uint32_t i = 0; i < 4; i++)
		SMLM_CHECK_EQ(unit, out.slots[2] >> 8 * (3 - i) & UINT8_MAX,
		    (uint8_t)(lent_byte(FIRST, i) + 1));
}

/* ------------------------------------------------------------- lifetime */

static void
return_first_byte(smlm_asm_t *code)
{
	smlm_op_ldw(code, 4, OWNER, 8, 0);
	smlm_op_ret(code, 4, 1);
}

static void
take_inside(smlm_asm_t *code)
{
	smlm_op_ldw(code, 6, OWNER, 8, 0);
	take(code, 8, SECOND, INNER);
	smlm_op_ldw(code, 7, OWNER, 8, 0);
	smlm_op_mov(code, 8, 9);
	smlm_op_ret(code, 6, 3);
}

/* Of two loans at one time each view reads its own, before and behind. */
static void
test_nested(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { take_and_return,
	    take_inside, return_first_byte }, .scopes = 2 };
	ended_t out;

	lends(FIRST, 6);
	lends(SECOND, 3);
	run(unit, &p, &out);
	check_returned(unit, &out);
	SMLM_CHECK_EQ(unit, out.slots[0], lent_byte(FIRST, 0));
	SMLM_CHECK_EQ(unit, out.slots[1], lent_byte(FIRST, 0));
	SMLM_CHECK_EQ(unit, out.slots[2], lent_byte(SECOND, 0));
	SMLM_CHECK(unit, drivers[FIRST].taken == 6 &&
	    drivers[SECOND].taken == 3);
}

/* The word that names the descriptor of a scope with none around it. */
static uint32_t kept;

static void
return_owner(smlm_asm_t *code)
{
	smlm_op_mov(code, 4, OWNER);
	smlm_op_ret(code, 4, 1);
}

/* Reads a byte by the kept word at bit read_first into slot 4. */
static void
read_kept(smlm_asm_t *code)
{
	put_word(code, 5, kept);
	put_word(code, 6, read_first);
	smlm_op_ldw(code, 4, 5, 8, 0);
}

static void
return_kept(smlm_asm_t *code)
{
	read_kept(code);
	smlm_op_ret(code, 4, 1);
}

static void
take_and_read_kept(smlm_asm_t *code)
{
	take(code, 8, FIRST, OUTER);
	return_kept(code);
}

/* Takes from one bus and then from the other, whose callback reads. */
static void
take_and_take(smlm_asm_t *code)
{
	take(code, 8, FIRST, OUTER);
	take(code, 4, SECOND, INNER);
	smlm_op_ret(code, 5, 1);
}

static void
take_and_take_and_read_kept(smlm_asm_t *code)
{
	take(code, 8, FIRST, OUTER);
	take(code, 8, SECOND, INNER);
	return_kept(code);
}

/*
 * The first process ends inside its scope.  The next takes and reads, and then
 * reads by the kept word, unless the byte it took is a wrong one.
 */
static void
end_or_read_kept(smlm_asm_t *code)
{
	smlm_label_t again = smlm_asm_label(code);
	smlm_label_t right = smlm_asm_label(code);

	smlm_op_device(code, 8, FIRST, FIRST, BUS_READ);
	smlm_op_jnz(code, 8, again);
	take(code, 8, FIRST, OUTER);
	smlm_asm_place(code, again);
	take(code, 8, FIRST, INNER);
	smlm_op_jeqi(code, 9, lent_byte(FIRST, 0), right);
	smlm_op_fault(code, SMLM_ISA_FAULT_OVERFLOW);
	smlm_asm_place(code, right);
	return_kept(code);
}

static void
end_inside(smlm_asm_t *code)
{
	smlm_op_fault(code, SMLM_ISA_FAULT_OVERFLOW);
}

/*
 * A word kept behind its scope's close names nothing: the read faults.  Inside
 * a later scope, whose descriptor lies where the first one's did, it reads
 * what is lent then, within its length, and never what the first lent.  After
 * the device's reset, which ended a loan that no closing did, it names nothing
 * again, though the next process reads what it is lent itself.
 */
static void
test_kept(smlm_unit_t *unit)
{
	static const program_t returns = { .functions = { take_and_return,
	    return_owner }, .scopes = 1 };
	static const program_t reads = { .functions = { take_and_read_kept,
	    return_owner }, .scopes = 1 };
	static const program_t reads_later = { .functions = { take_and_take,
	    return_owner, return_kept }, .scopes = 1 };
	static const program_t reads_last = { .functions = {
	    take_and_take_and_read_kept, return_owner, return_owner },
	    .scopes = 1 };
	static const program_t restarts = { .functions = { end_or_read_kept,
	    end_inside, return_first_byte }, .scopes = 1, .restarts = 1 };
	ended_t out;

	lends(FIRST, 6);
	lends(SECOND, 3);
	read_first = 0;
	run(unit, &returns, &out);
	check_returned(unit, &out);
	kept = out.slots[0];

	run(unit, &reads, &out);
	check_bounds(unit, &out);
	SMLM_CHECK_EQ(unit, drivers[FIRST].closed, 1);

	run(unit, &reads_later, &out);
	check_returned(unit, &out);
	SMLM_CHECK_EQ(unit, out.slots[0], lent_byte(SECOND, 0));
	read_first = 8 * 3;
	run(unit, &reads_later, &out);
	check_bounds(unit, &out);
	SMLM_CHECK_EQ(unit, drivers[SECOND].opened, 1);

	read_first = 0;
	run(unit, &reads_last, &out);
	check_bounds(unit, &out);
	SMLM_CHECK_EQ(unit, drivers[SECOND].closed, 1);

	run(unit, &restarts, &out);
	check_bounds(unit, &out);
	SMLM_CHECK(unit, drivers[FIRST].opened == 2 &&
	    drivers[FIRST].closed == 1 && drivers[FIRST].resets == 2);
}

/* ------------------------------------------------- what a driver answers */

static void
read_and_return_bits(smlm_asm_t *code)
{
	smlm_op_ldw(code, 4, OWNER, 8, 0);
	smlm_op_mov(code, 5, BITS);
	smlm_op_ret(code, 4, 2);
}

static void
return_bits(smlm_asm_t *code)
{
	smlm_op_ret(code, BITS, 1);
}

/*
 * Of more bytes than the interface lets a driver lend, the view, the reads and
 * the count at the close have the most that it does; and of bytes at no
 * address none.
 */
static void
test_lent_bounds(smlm_unit_t *unit)
{
	static const uint32_t lengths[] = { SMLM_LENT_BYTES_MAX,
	    SMLM_LENT_BYTES_MAX + 1, UINT32_MAX };
	static const program_t reads = { .functions = { take_and_return,
	    read_and_return_bits }, .scopes = 1 };
	static const program_t returns = { .functions = { take_and_return,
	    return_bits }, .scopes = 1 };
	ended_t out;

	for (uint32_t i = 0; i < COUNT(lengths); i++) {
		lends(FIRST, lengths[i]);
		run(unit, &reads, &out);
		check_returned(unit, &out);
		SMLM_CHECK_EQ(unit, out.slots[0], lent_byte(FIRST, 0));
		SMLM_CHECK_EQ(unit, out.slots[1], 8 * SMLM_LENT_BYTES_MAX);
		SMLM_CHECK_EQ(unit, drivers[FIRST].taken, SMLM_LENT_BYTES_MAX);
	}
	drivers[FIRST].bytes = NULL;
	drivers[FIRST].length = 5;
	run(unit, &returns, &out);
	check_returned(unit, &out);
	SMLM_CHECK(unit, out.slots[0] == 0 && drivers[FIRST].taken == 0);
	run(unit, &reads, &out);
	check_bounds(unit, &out);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_windows),
	SMLM_UNIT_CASE(test_bytes),
	SMLM_UNIT_CASE(test_copied_out),
	SMLM_UNIT_CASE(test_sent),
	SMLM_UNIT_CASE(test_copies_nothing),
	SMLM_UNIT_CASE(test_nested),
	SMLM_UNIT_CASE(test_kept),
	SMLM_UNIT_CASE(test_lent_bounds),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
