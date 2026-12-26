/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Streams: the cases of every stream's driver over the generated fake; and the
 * model's executions of a program that watches a stream and attempts a take or a
 * send at each message, replayed with the engine's own scoped calls.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "container_samples.h"
#include "defs.h"
#include "exchange_samples.h"
#include "fake_stream.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_kinds.h"
#include "smlm_kinds_fake.h"
#include "smlm_watch_traces.h"
#include "smlmicro.h"
#include "unit.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
#define	WORD		SMLM_EXCHANGE_WORD

enum {
	TAKE = SMLM_KINDS_OPERATION_Stream_reader_take,
	SEND = SMLM_KINDS_OPERATION_Stream_writer_send,
	EMPTY = SMLM_KINDS_ERROR_Stream_reader_take_Empty,
	LOST = SMLM_KINDS_ERROR_Stream_reader_take_Lost,
	BUSY = SMLM_KINDS_ERROR_Stream_writer_send_Busy,
};

/* ---------------------------------------------------- the driver's cases */

/*
 * Runs the cases with small, odd and large room, each over hardware of every
 * manner, and the random ones by seeds.
 */
static void
run_cases(smlm_unit_t *unit, uint32_t which, const smlm_stream_case_t *cases,
    uint32_t count)
{
	static const uint32_t rooms[] = { STREAM_ROOM_LEAST, 13,
	    STREAM_ROOM_MOST };
	smlm_stream_t stream;
	uint32_t line;

	for (uint32_t r = 0; r < FAKE_MANNERS * COUNT(rooms); r++) {
		stream = fake_stream(which, rooms[r / FAKE_MANNERS],
		    r % FAKE_MANNERS);
		for (uint32_t c = 0; c < count; c++)
			for (uint32_t seed = 1; seed <= 20; seed++) {
				line = cases[c].run(&stream, seed);
				if (line != 0)
					smlm_unit_fail(unit, "stream_cases.c",
					    (int)line, cases[c].name);
				SMLM_CHECK_EQ(unit, line, 0);
				SMLM_CHECK_EQ(unit, fake_strays(), 0);
			}
	}
}

static void
test_reader_cases(smlm_unit_t *unit)
{
	run_cases(unit, FAKE_READER, smlm_reader_cases, SMLM_READER_CASES);
}

static void
test_writer_cases(smlm_unit_t *unit)
{
	run_cases(unit, FAKE_WRITER, smlm_writer_cases, SMLM_WRITER_CASES);
}

/* ---------------------------------------------------- the model's replay */

/* The trace being replayed, the line it has come to and the stream's part. */
static const smlm_watch_trace_t *trace;
static uint32_t line;
static smlm_stream_t stream;
static smlm_unit_t *judge;

static bool
at_line(uint32_t first, uint32_t last)
{
	return (line < trace->count && trace->lines[line].action >= first &&
	    trace->lines[line].action <= last);
}

/*
 * Carries out the acts of the driver's context that come next: a byte arrives or
 * goes out, by which the flag is set.
 */
static void
replay_context(void)
{
	uint32_t was = 0;
	uint8_t byte = 0;

	for (; at_line(0, SMLM_WATCH_RING); line++) {
		if (trace->lines[line].action == SMLM_WATCH_PUBLISH) {
			was = stream.device->ready->signaled;
			if (trace->takes)
				stream.arrive(stream.hardware, &byte, 1);
			else
				(void)stream.send(stream.hardware, &byte, 1);
		} else if (trace->lines[line].action == SMLM_WATCH_SETFLAG &&
		    trace->lines[line].value != was) {
			smlm_unit_fail(judge, __FILE__, __LINE__, trace->name);
		}
	}
}

/* Passes the lines of the host, of the engine and of the program's receive. */
static void
replay_pass(void)
{
	while (line < trace->count && !at_line(0, SMLM_WATCH_RING) &&
	    !at_line(SMLM_WATCH_ATTEMPT, SMLM_WATCH_ATTEMPT))
		line++;
}

/* The operation that came to answer is the next attempt of the trace. */
static void
attempted(uint32_t answer)
{
	replay_pass();
	if (!at_line(SMLM_WATCH_ATTEMPT, SMLM_WATCH_ATTEMPT) ||
	    trace->lines[line].value != answer) {
		smlm_unit_fail(judge, __FILE__, __LINE__, trace->name);
		return;
	}
	line++;
	replay_context();
}

/* The functions of the stream's one operation, which say what it came to. */
static const smlm_scope_t *
inner(void)
{
	return (&fake_devices[trace->takes ? FAKE_READER : FAKE_WRITER]
	    .scopes[trace->takes ? TAKE : SEND]);
}

static uint64_t
open_replayed(void *state, uint32_t first, uint32_t second, uint32_t third,
    smlm_lent_t *lent)
{
	const uint64_t words = inner()->open(state, first, second, third, lent);

	if (words == 0)
		return (words);
	if (words == (uint64_t)(trace->takes ? EMPTY : BUSY))
		attempted(SMLM_WATCH_NOTHING);
	else if (trace->takes && (uint32_t)words == LOST)
		attempted(SMLM_WATCH_LOST);
	else
		smlm_unit_fail(judge, __FILE__, __LINE__, trace->name);
	return (words);
}

static void
close_replayed(void *state, uint32_t count)
{
	inner()->close(state, count);
	attempted(count == 0 ? SMLM_WATCH_TOOLITTLE : SMLM_WATCH_FRAME);
}

static void
discard_replayed(void *state)
{
	inner()->discard(state);
	attempted(SMLM_WATCH_TOOLITTLE);
}

/* ------------------------------------------------------------- programs */

/* The program and the callback that its scoped call enters. */
enum { MAIN, CALLBACK, FUNCTIONS };

enum { SLOTS = 16, AT = 4, FRAME_BITS = 16 };

/* Watches its stream and attempts operation at each message. */
static void
attempter(smlm_asm_t *code, uint32_t operation)
{
	smlm_label_t again;

	smlm_op_li(code, 0, 0);
	smlm_op_li(code, 1, 7);
	smlm_op_watch(code, 0, 1, WORD);
	again = smlm_asm_here(code);
	smlm_op_recv(code, 2, WORD);
	smlm_op_alloc(code, AT + 1, 0, SMLM_IMAGE_BUILTIN_SHAPES);
	smlm_op_li(code, AT + 4, 0);
	smlm_op_open(code, AT, AT + 4, 0, operation);
	smlm_op_callc(code, AT);
	smlm_op_close(code, AT, 0, operation);
	smlm_op_jmp(code, again);
}

/* Uses a frame of two bytes, or nothing of fewer: of three at most are lent. */
static void
takes_a_frame(smlm_asm_t *code)
{
	enum { BITS = 3 };

	smlm_op_shr(code, BITS, 4);
	smlm_op_shl(code, BITS, 1);
	smlm_op_ret(code, BITS, 1);
}

/* Writes a frame of two bytes, or fails where they find no room. */
static void
writes_a_frame(smlm_asm_t *code)
{
	enum { WRITER = 1, LENGTH = 3, VALUE, RESULT = 8 };
	const smlm_label_t past = smlm_asm_label(code);

	smlm_op_li(code, LENGTH, FRAME_BITS);
	smlm_op_buildw(code, LENGTH, WRITER, past);
	smlm_op_li(code, VALUE, 0x5A);
	smlm_op_put(code, VALUE, 7);
	smlm_op_put(code, VALUE, 7);
	smlm_op_seal(code, LENGTH);
	smlm_asm_place(code, past);
	smlm_op_mov(code, RESULT, LENGTH);
	smlm_op_mov(code, RESULT + 1, LENGTH);
	smlm_op_ret(code, RESULT, 2);
}

static void
put_le(uint8_t *to, uint32_t word)
{
	for (uint32_t i = 0; i < 4; i++)
		to[i] = (uint8_t)(word >> 8 * i);
}

/* The image of the program that takes or sends, or 0. */
static size_t
image_of(bool takes, uint8_t image[SMLM_SAMPLE_MAX])
{
	/* The callback's closure, without a payload. */
	uint8_t shapes[SMLM_IMAGE_SHAPE_HEAD_SIZE + 8] = { 1 };
	const smlm_class_t class = { .stack_bytes = 512, .heap_space_bytes = 1024,
	    .scratch_bytes = 128, SMLM_STARTS(1), .needs = 1,
	    .mailbox = WORD + 1, .mailbox_bytes = 64, .registrations = 1 };
	smlm_image_word_field_info_t kind = { .shift = 0 };
	smlm_image_word_field_info_t link = { .shift = 0 };
	smlm_sample_need_t need = { .field = "line", .end = 1 };
	uint8_t table[4 * FUNCTIONS];
	smlm_asm_t code = { 0 };

	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_KIND, &kind);
	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_LINK, &link);
	memcpy(need.kind, stream.device->kind->identification,
	    sizeof(need.kind));
	put_le(table, SMLM_EXCHANGE_FUNCTION(smlm_asm_next_pc(&code), SLOTS));
	attempter(&code, takes ? TAKE : SEND);
	put_le(table + 4, SMLM_EXCHANGE_FUNCTION(smlm_asm_next_pc(&code), SLOTS));
	if (takes)
		takes_a_frame(&code);
	else
		writes_a_frame(&code);
	put_le(shapes + SMLM_IMAGE_SHAPE_HEAD_SIZE,
	    (uint32_t)SMLM_IMAGE_SHAPE_KIND_CLOSURE << kind.shift);
	put_le(shapes + SMLM_IMAGE_SHAPE_HEAD_SIZE + 4, (uint32_t)CALLBACK << link.shift);
	return (smlm_sample_lending_app(code.bytes, smlm_asm_finish(&code),
	    table, sizeof(table), &class, 1, smlm_exchange_schemas,
	    SMLM_EXCHANGE_SCHEMA_WORDS, &need, 0, shapes, sizeof(shapes),
	    image));
}

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* A stream whose holder has all the bytes to come, or no room, at first. */
static void
begin_stream(void)
{
	const smlm_device_t *device;
	smlm_lent_t lent;

	stream = fake_stream(trace->takes ? FAKE_READER : FAKE_WRITER,
	    trace->cap,
	    trace->takes ? FAKE_LOSES : FAKE_BY_BYTES);
	device = stream.device;
	stream.renew(stream.hardware, 1);
	if (trace->takes)
		return;
	if (device->scopes[SEND].open(device->state, 0, 0, 0, &lent) != 0)
		abort();
	memset(lent.room, 0, lent.length);
	device->scopes[SEND].close(device->state, lent.length);
}

static void
replay(smlm_unit_t *unit)
{
	const smlm_scope_t scopes[] = {
	    [0] = { open_replayed, close_replayed, discard_replayed },
	    [1] = { .open = open_replayed, .close = close_replayed } };
	static const smlm_unit_t units[1];
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	const smlm_binding_t binding = { .field = "line", .end = 1 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	uint8_t image[SMLM_SAMPLE_MAX];
	smlm_device_t device;
	smlm_board_t board;
	smlm_config_t cfg;
	smlm_engine_t *e;
	smlm_result_t r;
	uint32_t from;
	size_t size;

	/* A send is a kind's first operation and a take its second. */
	static_assert(SEND == 0 && TAKE == 1);
	begin_stream();
	device = *stream.device;
	device.scopes = scopes;
	device.unit = 0;
	board = (smlm_board_t){ .devices = &device, .units = units,
	    .device_count = 1, .unit_count = 1 };
	cfg = (smlm_config_t){ .apps = 1, .normal_bytes = 1u << 15,
	    .kinds = smlm_kinds_table, .kind_count = SMLM_KINDS_COUNT,
	    .board = &board };
	size = image_of(trace->takes, image);
	SMLM_CHECK(unit, size != 0);
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	arena.base = smlm_unit_alloc(arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&e, &arena, 1, &cfg, &port), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_load(e, &(smlm_image_t){ .bytes = image,
	    .size = size }, &(smlm_policy_t){ .bindings = &binding,
	    .binding_count = 1 }, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(e), SMLM_OK);
	line = 0;
	do {
		from = line;
		do
			r = smlm_run(e, 100000, SMLM_NEVER);
		while (r.wake == 0 || device.ready->signaled != 0);
		SMLM_CHECK(unit, r.wake == SMLM_NEVER);
		replay_pass();
		replay_context();
		SMLM_CHECK(unit, line > from && !smlm_unit_failed(unit));
	} while (line < trace->count);
	free(arena.base);
}

/*
 * Each execution of the model but those with a restart: the same attempts come
 * to the same, in the same order, and there is no other.
 */
static void
test_model_traces(smlm_unit_t *unit)
{
	uint32_t replayed = 0;

	judge = unit;
	for (uint32_t t = 0; t < COUNT(smlm_watch_traces); t++) {
		uint32_t restarts = 0;

		trace = &smlm_watch_traces[t];
		for (uint32_t i = 0; i < trace->count; i++)
			restarts += trace->lines[i].action == SMLM_WATCH_RESTART;
		if (restarts > 0)
			continue;
		SMLM_CHECK_EQ(unit, 8 * trace->frame, FRAME_BITS);
		replay(unit);
		SMLM_CHECK(unit, !smlm_unit_failed(unit));
		SMLM_CHECK_EQ(unit, fake_strays(), 0);
		replayed++;
	}
	SMLM_CHECK_EQ(unit, replayed, 2);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_reader_cases),
	SMLM_UNIT_CASE(test_writer_cases),
	SMLM_UNIT_CASE(test_model_traces),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
