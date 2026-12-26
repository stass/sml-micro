/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The streams of the fake: fake_stream.h. */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "fake_stream.h"
#include "smlm_fake.h"
#include "smlm_kinds.h"
#include "smlm_kinds_fake.h"

enum {
	ROOM = SMLM_KINDS_OPERATION_Stream_reader_room,
	TAKE = SMLM_KINDS_OPERATION_Stream_reader_take,
	SEND = SMLM_KINDS_OPERATION_Stream_writer_send,
	EMPTY = SMLM_KINDS_ERROR_Stream_reader_take_Empty,
	LOST = SMLM_KINDS_ERROR_Stream_reader_take_Lost,
	BUSY = SMLM_KINDS_ERROR_Stream_writer_send_Busy,
	DROP = SMLM_KINDS_END_Stream_writer_drop,
};

/* The faults that a build may plant, one at a time, for the cases to catch. */
enum {
	SEED_MORE_UNTOLD = 1,		/* a frame behind the one taken */
	SEED_LOSS_NOT_INPUT,		/* the report of a loss */
	SEED_CUT_UNTOLD,		/* a frame that a loss cuts */
	SEED_LOSS_CLOSES_UP,		/* bytes on both sides of a gap, as one */
	SEED_UNSEEN_DROPPED,		/* what came while the callback ran */
	SEED_STOP_FIRST,		/* an end in front of what arrived */
	SEED_FAILURE_OVER_RESET,
	SEED_INPUT_OVER_RESET,
	SEED_TOLD_AFTER_BUSY_ONLY,	/* room that grows */
	SEED_SENDS_DISCARDED,
	SEED_DRAIN_FAILURE_KEPT,
	SEED_QUIET_UNTOLD,		/* behind a reset */
	SEED_STOP_MISSED,		/* while a callback runs */
};
#ifndef FAKE_STREAM_SEED
#define	FAKE_STREAM_SEED	0
#endif

/* The bytes that a writer's hardware takes ahead, and what waits at a source. */
enum { AHEAD = 3, SOURCE = 3 * STREAM_ROOM_MOST };

/*
 * A stream.  A reader's bytes are those held and not yet taken, a writer's those
 * accepted and not yet out.  A program sees just what the generated functions
 * answer by step.
 */
typedef struct {
	smlm_fake_t		fake;
	smlm_fake_answer_t	step;		/* the script, for the next call */
	uint8_t			bytes[STREAM_ROOM_MOST + AHEAD];
	uint32_t		have;
	uint32_t		capacity;
	uint32_t		manner;		/* a FAKE_ constant */
	uint32_t		stopped;	/* 0, or the case that answers it */
	uint32_t		end;		/* the policy */
	bool			resetting;	/* until the hardware has settled */
	/* A reader's gap: lost bytes are missing behind the first front. */
	bool			gapped;
	uint32_t		front;
	uint32_t		lost;
	/* What a reader's source holds back. */
	uint8_t			source[SOURCE];
	uint32_t		waiting;
	/* A writer's. */
	uint8_t			lent[STREAM_ROOM_MOST];
	uint32_t		transfer;	/* bytes still to go of one */
	uint32_t		gone;		/* and those out already */
	bool			draining;	/* for a holder that ended */
	bool			refused;	/* as busy, since the last signal */
} stream_t;

static stream_t streams[FAKE_STREAMS];
static smlm_ready_t ready[FAKE_STREAMS];

static void
notify(const stream_t *s)
{
	smlm_device_ready(&ready[s - streams]);
}

/* Writes the script's next step. */
static void
foresee(stream_t *s, uint32_t operation, uint32_t status, uint32_t carried)
{
	s->step = (smlm_fake_answer_t){ .operation = operation,
	    .words = (uint64_t)carried << 32 | status };
	s->fake.script = &s->step;
	s->fake.steps = 1;
	s->fake.taken = 0;
}

/* The first count bytes are held no longer. */
static void
let_go(stream_t *s, uint32_t count)
{
	s->have -= count;
	memmove(s->bytes, s->bytes + count, s->have);
}

/* ------------------------------------------------------------- a reader */

/* The bytes that follow each other from the first. */
static uint32_t
run_of(const stream_t *s)
{
	return (s->gapped && FAKE_STREAM_SEED != SEED_LOSS_CLOSES_UP ?
	    s->front : s->have);
}

/* How the stream has stopped, once nothing waits in front of that, or 0. */
static uint32_t
stop_of(const stream_t *s)
{
	return (s->waiting > 0 ? 0 : s->stopped);
}

/* Whether a take would find something other than nothing. */
static bool
has_input(const stream_t *s)
{
	return (s->have > 0 || s->gapped || stop_of(s) != 0);
}

static uint64_t
answer_room(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	stream_t *s = state;

	foresee(s, ROOM, s->capacity, 0);
	return (smlm_kinds_fake_Stream_reader[ROOM](&s->fake, first, second,
	    third));
}

static uint64_t
open_take(void *state, uint32_t first, uint32_t second, uint32_t third,
    smlm_lent_t *lent)
{
	stream_t *s = state;
	const uint32_t run = run_of(s);

	if (s->fake.lends != 0 || s->resetting) {
		foresee(s, TAKE, EMPTY, 0);
	} else if (s->stopped != 0 && FAKE_STREAM_SEED == SEED_STOP_FIRST) {
		foresee(s, TAKE, s->stopped, 0);
	} else if (run > 0) {
		foresee(s, TAKE, 0, 0);
		s->step.lent = (smlm_lent_t){ .bytes = s->bytes, .length = run };
	} else if (s->gapped) {
		foresee(s, TAKE, LOST, s->lost);
		s->gapped = false;
		if (has_input(s) && FAKE_STREAM_SEED != SEED_LOSS_NOT_INPUT)
			notify(s);
	} else {
		foresee(s, TAKE, stop_of(s) != 0 ? stop_of(s) : EMPTY, 0);
	}
	return (smlm_kinds_fakescopes_Stream_reader[TAKE].open(&s->fake, first,
	    second, third, lent));
}

/* Bytes are lost where the gap is; the count stays at its most. */
static void
lose(stream_t *s, uint32_t count)
{
	s->lost = count < UINT32_MAX - s->lost ? s->lost + count : UINT32_MAX;
}

/* The bytes in front of a gap or a stop complete no frame: they are lost too. */
static void
drop_run(stream_t *s, uint32_t run)
{
	if (!s->gapped)
		s->lost = 0;
	s->gapped = true;
	s->front = 0;
	lose(s, run);
	let_go(s, run);
}

/* What waits at the source comes as far as there is room, and is told. */
static void
refill(stream_t *s)
{
	uint32_t come = s->capacity - s->have;

	if (come > s->waiting)
		come = s->waiting;
	if (come == 0)
		return;
	memcpy(s->bytes + s->have, s->source, come);
	s->have += come;
	s->waiting -= come;
	memmove(s->source, s->source + come, s->waiting);
	notify(s);
}

static void
close_take(void *state, uint32_t count)
{
	stream_t *s = state;
	const uint32_t run = run_of(s);
	const bool lent_all = s->fake.lent.length == run ||
	    FAKE_STREAM_SEED == SEED_UNSEEN_DROPPED;
	const bool ends = count == 0 && lent_all &&
	    (s->gapped || stop_of(s) != 0);

	smlm_kinds_fakescopes_Stream_reader[TAKE].close(&s->fake, count);
	if (ends) {
		drop_run(s, run);
		if (FAKE_STREAM_SEED != SEED_CUT_UNTOLD)
			notify(s);
		return;
	}
	if (s->gapped)
		s->front -= count;
	let_go(s, count);
	if (count > 0 && has_input(s) && FAKE_STREAM_SEED != SEED_MORE_UNTOLD)
		notify(s);
	if (s->manner == FAKE_WAITS_FOR_CLOSE)
		refill(s);
}

/* A byte that comes finds room or is lost. */
static void
receive(stream_t *s, uint8_t byte)
{
	if (s->have < s->capacity) {
		s->bytes[s->have++] = byte;
	} else if (s->gapped) {
		/* One gap at a time: it takes in what is behind it. */
		lose(s, s->have - s->front + 1);
		s->have = s->front;
	} else {
		s->gapped = true;
		s->front = s->have;
		s->lost = 1;
	}
}

static void
arrive(void *hardware, const uint8_t *bytes, uint32_t count)
{
	stream_t *s = hardware;

	if (s->manner != FAKE_LOSES) {
		if (count > SOURCE - s->waiting)
			abort();
		memcpy(s->source + s->waiting, bytes, count);
		s->waiting += count;
		refill(s);
		return;
	}
	for (uint32_t i = 0; i < count; i++)
		receive(s, bytes[i]);
	notify(s);
}

static void
reset_reader(void *state)
{
	stream_t *s = state;

	smlm_fake_reset(&s->fake);
	if (FAKE_STREAM_SEED != SEED_INPUT_OVER_RESET)
		s->have = 0;
	s->gapped = false;
	if (FAKE_STREAM_SEED != SEED_FAILURE_OVER_RESET)
		s->stopped = 0;
	s->resetting = true;
}

/* ------------------------------------------------------------- a writer */

/* The bytes that the hardware has taken ahead. */
static uint32_t
ahead_of(const stream_t *s)
{
	if (s->manner != FAKE_AHEAD)
		return (0);
	return (s->have < AHEAD ? s->have : AHEAD);
}

static uint32_t
room_of(const stream_t *s)
{
	return (s->capacity - (s->have + s->gone - ahead_of(s)));
}

/* What is accepted goes out as one transfer, once none is running. */
static void
transfers(stream_t *s)
{
	if (s->manner == FAKE_BY_TRANSFERS && s->transfer == 0) {
		s->transfer = s->have;
		s->gone = 0;
	}
}

/* Nothing that was accepted goes out but the first count bytes. */
static void
keep(stream_t *s, uint32_t count)
{
	s->have = count;
	s->transfer = s->gone = 0;
}

static uint64_t
open_send(void *state, uint32_t first, uint32_t second, uint32_t third,
    smlm_lent_t *lent)
{
	stream_t *s = state;
	const uint32_t room = room_of(s);

	if (s->stopped != 0 && !s->resetting) {
		foresee(s, SEND, s->stopped, 0);
	} else if (s->fake.lends != 0 || s->resetting || s->draining ||
	    room == 0) {
		foresee(s, SEND, BUSY, 0);
		s->refused = true;
	} else {
		foresee(s, SEND, 0, 0);
		s->step.lent = (smlm_lent_t){ .room = s->lent, .length = room };
	}
	return (smlm_kinds_fakescopes_Stream_writer[SEND].open(&s->fake, first,
	    second, third, lent));
}

/* A writer that failed while it lent takes no bytes: they are lost with it. */
static void
close_send(void *state, uint32_t count)
{
	stream_t *s = state;

	if (s->stopped == 0) {
		memcpy(s->bytes + s->have, s->lent, count);
		s->have += count;
		transfers(s);
	}
	smlm_kinds_fakescopes_Stream_writer[SEND].close(&s->fake, count);
}

static void
discard_send(void *state)
{
	stream_t *s = state;

	if (FAKE_STREAM_SEED == SEED_SENDS_DISCARDED)
		s->bytes[s->have++] = s->lent[0];
	smlm_kinds_fakescopes_Stream_writer[SEND].discard(&s->fake);
}

static uint32_t
send(void *hardware, uint8_t *bytes, uint32_t most)
{
	stream_t *s = hardware;
	const bool whole = s->manner != FAKE_BY_TRANSFERS;
	const uint32_t there = whole ? s->have : s->transfer;
	const uint32_t count = most < there ? most : there;

	memcpy(bytes, s->bytes, count);
	let_go(s, count);
	if (count > 0 && !whole) {
		s->gone += count;
		s->transfer -= count;
		transfers(s);
	}
	if (s->have == 0)
		s->draining = false;
	if (count > 0 && !s->resetting && s->gone == 0 &&
	    (s->refused || FAKE_STREAM_SEED != SEED_TOLD_AFTER_BUSY_ONLY)) {
		s->refused = false;
		notify(s);
	}
	return (count);
}

static void
reset_writer(void *state)
{
	stream_t *s = state;

	smlm_fake_reset(&s->fake);
	/* What the hardware took ahead goes out under either policy. */
	if (s->stopped != 0)
		keep(s, 0);
	else if (s->end == DROP)
		keep(s, ahead_of(s));
	if (FAKE_STREAM_SEED != SEED_FAILURE_OVER_RESET)
		s->stopped = 0;
	s->draining = s->have > 0;
	s->resetting = true;
}

/* ------------------------------------------------------------- hardware */

/*
 * The stream has ended or failed.  A writer's accepted bytes go nowhere; where
 * they were an earlier holder's, that is no failure of the next one's.
 */
static void
stop(void *hardware, uint32_t how)
{
	stream_t *s = hardware;
	const bool missed = FAKE_STREAM_SEED == SEED_STOP_MISSED &&
	    s->fake.lends != 0;

	if (s == &streams[FAKE_WRITER])
		keep(s, 0);
	if (!missed &&
	    (!s->draining || FAKE_STREAM_SEED == SEED_DRAIN_FAILURE_KEPT))
		s->stopped = how;
	s->draining = false;
	notify(s);
}

/* A reset's work ends, and a source that waits finds the room there is. */
static void
settle(void *hardware)
{
	stream_t *s = hardware;

	if (s->resetting) {
		s->resetting = false;
		if (!s->draining && FAKE_STREAM_SEED != SEED_QUIET_UNTOLD)
			notify(s);
	}
	refill(s);
}

static void
configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	stream_t *s = state;

	smlm_fake_configure(&s->fake, parameters, strings, end);
	s->end = end;
}

static void
renew(void *hardware, uint32_t end)
{
	stream_t *s = hardware;

	*s = (stream_t){ .capacity = s->capacity, .manner = s->manner };
	ready[s - streams] = (smlm_ready_t){ 0 };
	configure(s, NULL, NULL, end);
}

static smlm_device_call_t *const reader_calls[] = { [ROOM] = answer_room,
	[TAKE] = NULL };
static const smlm_scope_t reader_scopes[] = {
	[TAKE] = { .open = open_take, .close = close_take } };
static smlm_device_call_t *const writer_calls[] = { [SEND] = NULL };
static const smlm_scope_t writer_scopes[] = {
	[SEND] = { open_send, close_send, discard_send } };
static const uint8_t ends[] = { 1, 2 };

const smlm_device_t fake_devices[FAKE_STREAMS] = {
	[FAKE_READER] = { .kind = &smlm_kinds_table[SMLM_KINDS_KIND_Stream_reader],
	    .calls = reader_calls, .scopes = reader_scopes,
	    .reset = reset_reader, .configure = configure,
	    .state = &streams[FAKE_READER], .ready = &ready[FAKE_READER],
	    .name = "UART0", .ends = ends,
	    .end_count = SMLM_KINDS_ENDS_Stream_reader, .unit = FAKE_READER,
	    .places = 1 },
	[FAKE_WRITER] = { .kind = &smlm_kinds_table[SMLM_KINDS_KIND_Stream_writer],
	    .calls = writer_calls, .scopes = writer_scopes,
	    .reset = reset_writer, .configure = configure,
	    .state = &streams[FAKE_WRITER], .ready = &ready[FAKE_WRITER],
	    .name = "UART0", .ends = ends,
	    .end_count = SMLM_KINDS_ENDS_Stream_writer, .unit = FAKE_WRITER,
	    .places = 1 } };

smlm_stream_t
fake_stream(uint32_t which, uint32_t room, uint32_t manner)
{
	const bool reads = which == FAKE_READER;

	streams[which].capacity = room;
	streams[which].manner = manner;
	return ((smlm_stream_t){ .device = &fake_devices[which],
	    .hardware = &streams[which], .room = room,
	    .stops = STREAM_CLOSES | STREAM_FAILS, .waits = reads && manner != FAKE_LOSES,
	    .renew = renew, .settle = settle, .stop = stop,
	    .arrive = reads ? arrive : NULL, .send = reads ? NULL : send });
}

uint32_t
fake_strays(void)
{
	return (streams[FAKE_READER].fake.strays +
	    streams[FAKE_WRITER].fake.strays);
}
