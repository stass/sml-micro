/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The cases of a stream's driver: stream_cases.h. */

#include <stdbool.h>
#include <stdint.h>

#include "smlm_kind_Stream_reader.h"
#include "smlm_kind_Stream_writer.h"
#include "stream_cases.h"

enum {
	ROOM = SMLM_KINDS_OPERATION_Stream_reader_room,
	TAKE = SMLM_KINDS_OPERATION_Stream_reader_take,
	SEND = SMLM_KINDS_OPERATION_Stream_writer_send,
	EMPTY = SMLM_KINDS_ERROR_Stream_reader_take_Empty,
	LOST = SMLM_KINDS_ERROR_Stream_reader_take_Lost,
	BUSY = SMLM_KINDS_ERROR_Stream_writer_send_Busy,
	DROP_INPUT = SMLM_KINDS_END_Stream_reader_drop,
	DROP = SMLM_KINDS_END_Stream_writer_drop,
	DRAIN = SMLM_KINDS_END_Stream_writer_drain,
};

/* The ways in which a stream stops, by their bits, as each kind numbers them. */
static const uint32_t reader_stops[] = {
	SMLM_KINDS_ERROR_Stream_reader_take_Closed,
	SMLM_KINDS_ERROR_Stream_reader_take_Failed };
static const uint32_t writer_stops[] = {
	SMLM_KINDS_ERROR_Stream_writer_send_Closed,
	SMLM_KINDS_ERROR_Stream_writer_send_Failed };

enum { STOPS = 2 };

/* How many turns a random run has. */
enum { TURNS = 2000 };

/* Ends the case, which failed, unless the condition holds. */
#define	REQUIRE(condition) do {						\
	if (!(condition))						\
		return ((uint32_t)__LINE__);				\
} while (0)

/* Ends the case where a part of it failed. */
#define	PASS(part) do {							\
	const uint32_t failed_at = (part);				\
									\
	if (failed_at != 0)						\
		return (failed_at);					\
} while (0)

/* ---------------------------------------------------- the stream at hand */

/* Byte at of what a stream carries; a byte left out shifts all behind it. */
static uint8_t
byte_at(uint32_t at)
{
	return ((uint8_t)(at * 167 + (at >> 8) * 13));
}

/* Whether the bytes are those of the stream from at on. */
static bool
carries(const uint8_t *bytes, uint32_t count, uint32_t at)
{
	for (uint32_t i = 0; i < count; i++)
		if (bytes[i] != byte_at(at + i))
			return (false);
	return (true);
}

/* Whether the driver signaled since this was asked last. */
static bool
signaled(const smlm_stream_t *s)
{
	const bool is = s->device->ready->signaled != 0;

	s->device->ready->signaled = 0;
	return (is);
}

/* Whether the hardware can stop in the way of this place in the lists above. */
static bool
can_stop(const smlm_stream_t *s, uint32_t way)
{
	static_assert(STREAM_CLOSES == 1u << 0 && STREAM_FAILS == 1u << 1);
	return ((s->stops >> way & 1) != 0);
}

static void
reset(const smlm_stream_t *s)
{
	s->device->reset(s->device->state);
}

/* The next bytes of the stream arrive, from *at on, which moves behind them. */
static void
arrive(const smlm_stream_t *s, uint32_t *at, uint32_t count)
{
	uint8_t bytes[2 * STREAM_ROOM_MOST];

	for (uint32_t i = 0; i < count; i++)
		bytes[i] = byte_at(*at + i);
	*at += count;
	s->arrive(s->hardware, bytes, count);
}

/* What an opening came to: the case, or 0, with what it carries or lends. */
typedef struct {
	uint32_t	status;
	uint32_t	carried;
	smlm_lent_t	lent;
} opened_t;

static opened_t
open(const smlm_stream_t *s, uint32_t operation)
{
	opened_t opened = { .status = 0 };
	const uint64_t words = s->device->scopes[operation].open(
	    s->device->state, 0, 0, 0, &opened.lent);

	opened.status = (uint32_t)words;
	opened.carried = (uint32_t)(words >> 32);
	return (opened);
}

static void
use(const smlm_stream_t *s, uint32_t count)
{
	s->device->scopes[TAKE].close(s->device->state, count);
}

/* A take that is lent just count bytes, those from at on, and uses used. */
static uint32_t
takes(const smlm_stream_t *s, uint32_t at, uint32_t count, uint32_t used)
{
	const opened_t o = open(s, TAKE);

	REQUIRE(o.status == 0 && o.lent.length == count);
	REQUIRE(carries(o.lent.bytes, count, at));
	use(s, used);
	return (0);
}

/* A take that is declined with the case, which carries the number. */
static uint32_t
declines(const smlm_stream_t *s, uint32_t status, uint32_t carried)
{
	const opened_t o = open(s, TAKE);

	REQUIRE(o.status == status);
	REQUIRE(status != LOST || o.carried == carried);
	return (0);
}

/* ------------------------------------------------------------- a reader */

/* The room is the same whatever the device's state. */
static uint32_t
answers_room(const smlm_stream_t *s)
{
	REQUIRE((uint32_t)s->device->calls[ROOM](s->device->state, 0, 0, 0) ==
	    s->room);
	return (0);
}

static uint32_t
begin_reader(const smlm_stream_t *s)
{
	REQUIRE(s->room >= STREAM_ROOM_LEAST && s->room <= STREAM_ROOM_MOST);
	s->renew(s->hardware, DROP_INPUT);
	(void)signaled(s);
	PASS(answers_room(s));
	PASS(declines(s, EMPTY, 0));
	/* What found nothing owes nothing. */
	REQUIRE(!signaled(s));
	return (0);
}

/* A take that used nothing has its bytes again, with those that follow. */
static uint32_t
took_nothing(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;

	(void)seed;
	PASS(begin_reader(s));
	arrive(s, &at, 2);
	REQUIRE(signaled(s));
	PASS(takes(s, 0, 2, 0));
	/* Bytes that remain wake nobody by themselves. */
	REQUIRE(!signaled(s));
	arrive(s, &at, 1);
	REQUIRE(signaled(s));
	PASS(takes(s, 0, 3, 3));
	REQUIRE(!signaled(s));
	PASS(declines(s, EMPTY, 0));
	return (0);
}

/* The program is told of a frame that stood behind the one it took. */
static uint32_t
frame_behind_another(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;

	(void)seed;
	PASS(begin_reader(s));
	arrive(s, &at, 7);
	REQUIRE(signaled(s));
	PASS(takes(s, 0, 7, 4));
	REQUIRE(signaled(s));
	PASS(takes(s, 4, 3, 3));
	REQUIRE(!signaled(s));
	return (0);
}

/* A loss is told where it stands, and counts as input taken. */
static uint32_t
loss_with_a_frame_behind(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;

	(void)seed;
	if (s->waits)
		return (0);
	PASS(begin_reader(s));
	arrive(s, &at, s->room + 3);
	(void)signaled(s);
	PASS(takes(s, 0, s->room, s->room));
	REQUIRE(signaled(s));
	arrive(s, &at, 4);
	(void)signaled(s);
	PASS(answers_room(s));
	PASS(declines(s, LOST, 3));
	REQUIRE(signaled(s));
	PASS(takes(s, s->room + 3, 4, 4));
	REQUIRE(!signaled(s));
	/* With nothing behind it, the report is all there is. */
	arrive(s, &at, s->room + 1);
	PASS(takes(s, s->room + 7, s->room, s->room));
	PASS(declines(s, LOST, 1));
	PASS(declines(s, EMPTY, 0));
	return (0);
}

/* The bytes in front of a loss that make no frame are dropped, and told. */
static uint32_t
frame_cut_by_a_loss(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;

	(void)seed;
	if (s->waits)
		return (0);
	PASS(begin_reader(s));
	arrive(s, &at, s->room + 3);
	(void)signaled(s);
	PASS(takes(s, 0, s->room, s->room - 2));
	REQUIRE(signaled(s));
	/* These are behind the gap, and never lent with what is before it. */
	arrive(s, &at, 4);
	(void)signaled(s);
	PASS(takes(s, s->room - 2, 2, 0));
	REQUIRE(signaled(s));
	PASS(declines(s, LOST, 5));
	REQUIRE(signaled(s));
	PASS(takes(s, s->room + 3, 4, 4));
	return (0);
}

/* A source that waits loses nothing, and what waited is told when it comes. */
static uint32_t
waits_for_room(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;

	(void)seed;
	if (!s->waits)
		return (0);
	PASS(begin_reader(s));
	arrive(s, &at, s->room + 3);
	(void)signaled(s);
	PASS(takes(s, 0, s->room, 0));
	REQUIRE(!signaled(s));
	PASS(takes(s, 0, s->room, 1));
	s->settle(s->hardware);
	REQUIRE(signaled(s));
	PASS(takes(s, 1, s->room, s->room));
	s->settle(s->hardware);
	REQUIRE(signaled(s));
	PASS(takes(s, s->room + 1, 2, 2));
	PASS(declines(s, EMPTY, 0));
	return (0);
}

/* A take that is lent just the count bytes from at on, and is left open. */
static uint32_t
lends(const smlm_stream_t *s, uint32_t at, uint32_t count, opened_t *o)
{
	*o = open(s, TAKE);
	REQUIRE(o->status == 0 && o->lent.length == count);
	REQUIRE(carries(o->lent.bytes, count, at));
	return (0);
}

/*
 * What arrives during a callback leaves the lent bytes as they are, is told, and
 * is lent with those of which the callback used none.  One loan at a time.
 */
static uint32_t
arrives_while_lent(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;
	opened_t o;

	(void)seed;
	PASS(begin_reader(s));
	arrive(s, &at, 3);
	PASS(lends(s, 0, 3, &o));
	REQUIRE(open(s, TAKE).status == EMPTY);
	PASS(answers_room(s));
	(void)signaled(s);
	arrive(s, &at, s->room - 3);
	REQUIRE(carries(o.lent.bytes, 3, 0));
	use(s, 0);
	REQUIRE(signaled(s));
	PASS(takes(s, 0, s->room, s->room));
	PASS(declines(s, EMPTY, 0));
	return (0);
}

/*
 * A loss during a callback too.  Where the callback was lent fewer bytes than
 * stand in front of it, the rest may complete its frame, so nothing is dropped.
 */
static uint32_t
loss_while_lent(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;
	opened_t o;

	(void)seed;
	if (s->waits)
		return (0);
	PASS(begin_reader(s));
	arrive(s, &at, 3);
	PASS(lends(s, 0, 3, &o));
	(void)signaled(s);
	arrive(s, &at, s->room);
	REQUIRE(carries(o.lent.bytes, 3, 0));
	use(s, 0);
	REQUIRE(signaled(s));
	PASS(takes(s, 0, s->room, 0));
	REQUIRE(signaled(s));
	PASS(declines(s, LOST, s->room + 3));

	arrive(s, &at, s->room);
	PASS(lends(s, s->room + 3, s->room, &o));
	arrive(s, &at, 2);
	REQUIRE(carries(o.lent.bytes, s->room, s->room + 3));
	(void)signaled(s);
	use(s, s->room);
	REQUIRE(signaled(s));
	PASS(declines(s, LOST, 2));
	return (0);
}

/* The longest frame is lent whole wherever the one before it ended. */
static uint32_t
longest_frame_everywhere(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0;

	(void)seed;
	PASS(begin_reader(s));
	for (uint32_t before = 1; before < s->room; before++) {
		arrive(s, &at, before);
		PASS(takes(s, at - before, before, before));
		arrive(s, &at, s->room - 1);
		PASS(takes(s, at - (s->room - 1), s->room - 1, 0));
		arrive(s, &at, 1);
		PASS(takes(s, at - s->room, s->room, s->room));
	}
	return (0);
}

/* The stream has stopped: each take says so, and nothing more is told. */
static uint32_t
stays_stopped(const smlm_stream_t *s, uint32_t how)
{
	for (uint32_t again = 0; again < 3; again++) {
		PASS(declines(s, how, 0));
		REQUIRE(!signaled(s));
	}
	return (answers_room(s));
}

/*
 * An end and a failure come behind all that arrived before them, are answered
 * from then on, and are told once.
 */
static uint32_t
reader_stops_last(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at;

	(void)seed;
	for (uint32_t i = 0; i < STOPS; i++) {
		if (!can_stop(s, i))
			continue;
		at = 0;
		PASS(begin_reader(s));
		arrive(s, &at, 5);
		(void)signaled(s);
		s->stop(s->hardware, reader_stops[i]);
		REQUIRE(signaled(s));
		PASS(takes(s, 0, 5, 2));
		REQUIRE(signaled(s));
		PASS(takes(s, 2, 3, 0));
		REQUIRE(signaled(s));
		PASS(declines(s, LOST, 3));
		REQUIRE(signaled(s));
		PASS(stays_stopped(s, reader_stops[i]));

		PASS(begin_reader(s));
		s->stop(s->hardware, reader_stops[i]);
		REQUIRE(signaled(s));
		PASS(stays_stopped(s, reader_stops[i]));
	}
	return (0);
}

/* A stop during a callback, with bytes behind the lent ones and without. */
static uint32_t
reader_stops_while_lent(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at;
	opened_t o;

	(void)seed;
	for (uint32_t i = 0; i < STOPS; i++) {
		if (!can_stop(s, i))
			continue;
		at = 0;
		PASS(begin_reader(s));
		arrive(s, &at, 3);
		PASS(lends(s, 0, 3, &o));
		arrive(s, &at, 2);
		(void)signaled(s);
		s->stop(s->hardware, reader_stops[i]);
		REQUIRE(signaled(s));
		REQUIRE(carries(o.lent.bytes, 3, 0));
		use(s, 0);
		(void)signaled(s);
		PASS(lends(s, 0, 5, &o));
		use(s, 5);
		REQUIRE(signaled(s));
		PASS(stays_stopped(s, reader_stops[i]));

		/* The callback was lent all there is in front of the end. */
		at = 0;
		PASS(begin_reader(s));
		arrive(s, &at, 3);
		PASS(lends(s, 0, 3, &o));
		s->stop(s->hardware, reader_stops[i]);
		(void)signaled(s);
		use(s, 0);
		REQUIRE(signaled(s));
		PASS(declines(s, LOST, 3));
		REQUIRE(signaled(s));
		PASS(stays_stopped(s, reader_stops[i]));
	}
	return (0);
}

/* Nothing of a holder reaches the next, a span still lent among it. */
static uint32_t
reader_reset(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at;
	opened_t o;

	(void)seed;
	for (uint32_t i = 0; i <= STOPS; i++) {
		if (i < STOPS && !can_stop(s, i))
			continue;
		at = 0;
		PASS(begin_reader(s));
		arrive(s, &at, s->room + (s->waits ? 0 : 1));
		PASS(lends(s, 0, s->room, &o));
		if (i < STOPS)
			s->stop(s->hardware, reader_stops[i]);
		(void)signaled(s);
		/* The holder of a moment ends too, amid the first reset. */
		reset(s);
		PASS(answers_room(s));
		PASS(declines(s, EMPTY, 0));
		reset(s);
		s->settle(s->hardware);
		REQUIRE(signaled(s));
		PASS(answers_room(s));
		PASS(declines(s, EMPTY, 0));
		arrive(s, &at, 2);
		REQUIRE(signaled(s));
		PASS(takes(s, at - 2, 2, 2));
		PASS(declines(s, EMPTY, 0));
	}
	return (0);
}

/* The next number of a run, below below. */
static uint32_t
draw(uint32_t *seed, uint32_t below)
{
	*seed ^= *seed << 13;
	*seed ^= *seed >> 17;
	*seed ^= *seed << 5;
	return ((*seed >> 8) % below);
}

/*
 * A random run: a program that waits for a frame of frame bytes and has come to
 * at in a stream of which arrived bytes have come, and how that has stopped, or 0.
 */
typedef struct {
	const smlm_stream_t	*stream;
	uint32_t		 seed;
	uint32_t		 arrived;
	uint32_t		 at;
	uint32_t		 frame;
	uint32_t		 stopped;
} run_t;

/* The hardware does something, or nothing. */
static void
happens(run_t *run)
{
	const smlm_stream_t *s = run->stream;
	const uint32_t what = draw(&run->seed, 200), way = what % STOPS;

	if (run->stopped != 0)
		return;
	if (what < STOPS) {
		/* A failure may keep back what still waits at the source. */
		if (!can_stop(s, way) ||
		    (s->waits && run->arrived - run->at > s->room))
			return;
		run->stopped = reader_stops[way];
		s->stop(s->hardware, run->stopped);
	} else if (what < 100 &&
	    (!s->waits || run->arrived - run->at < s->room)) {
		arrive(s, &run->arrived, 1 + draw(&run->seed, s->room + 2));
	}
}

/* The holder ends, unless bytes still wait at the source, which are the next's. */
static bool
ends(run_t *run)
{
	const smlm_stream_t *s = run->stream;

	s->settle(s->hardware);
	if (draw(&run->seed, 100) != 0 ||
	    (s->waits && run->arrived - run->at > s->room))
		return (false);
	reset(s);
	s->settle(s->hardware);
	run->at = run->arrived;
	run->stopped = 0;
	return (true);
}

/*
 * One attempt of the program, which takes a frame, passes a loss or gets nothing,
 * and in whose callback anything may happen.
 */
static uint32_t
attempt(run_t *run)
{
	const smlm_stream_t *s = run->stream;
	const opened_t o = open(s, TAKE);

	if (o.status == LOST) {
		/* Of a source that waits only a frame that a stop cuts is lost. */
		REQUIRE(!s->waits || run->stopped != 0);
		REQUIRE(o.carried > 0 && o.carried <= run->arrived - run->at);
		run->at += o.carried;
	} else if (o.status != 0) {
		REQUIRE(o.status == EMPTY || o.status == run->stopped);
		REQUIRE(o.status == EMPTY || run->at == run->arrived);
	} else {
		REQUIRE(o.lent.length > 0 && o.lent.length <= s->room);
		happens(run);
		REQUIRE(open(s, TAKE).status == EMPTY);
		REQUIRE(carries(o.lent.bytes, o.lent.length, run->at));
		if (ends(run))
			return (0);
		if (o.lent.length >= run->frame) {
			use(s, run->frame);
			run->at += run->frame;
			run->frame = 1 + draw(&run->seed, s->room);
		} else {
			use(s, 0);
		}
	}
	s->settle(s->hardware);
	return (0);
}

/*
 * The program is told of nothing more: it has passed every byte that arrived,
 * but for the start of a frame, and knows how the stream has stopped.
 */
static uint32_t
rests(const run_t *run)
{
	const smlm_stream_t *s = run->stream;
	const opened_t o = open(s, TAKE);

	if (o.status == 0) {
		REQUIRE(run->stopped == 0);
		REQUIRE(run->at + o.lent.length == run->arrived);
		REQUIRE(o.lent.length < s->room);
		use(s, 0);
	} else {
		REQUIRE(o.status == (run->stopped != 0 ? run->stopped : EMPTY));
		REQUIRE(run->at == run->arrived);
	}
	REQUIRE(!signaled(s));
	return (0);
}

/* Random runs of a program that attempts only when it is told. */
static uint32_t
reader_at_random(const smlm_stream_t *s, uint32_t seed)
{
	run_t run = { .stream = s, .seed = seed | 1, .frame = 1 };
	uint32_t told;

	PASS(begin_reader(s));
	for (uint32_t turn = 0; turn < TURNS; turn++) {
		happens(&run);
		(void)ends(&run);
		if (draw(&run.seed, 4) != 0) {
			if (signaled(s))
				PASS(attempt(&run));
			continue;
		}
		for (told = 0; signaled(s); told++) {
			REQUIRE(told <= 100 * s->room);
			PASS(attempt(&run));
		}
		PASS(rests(&run));
	}
	return (0);
}

const smlm_stream_case_t smlm_reader_cases[SMLM_READER_CASES] = {
	{ "took_nothing", took_nothing },
	{ "frame_behind_another", frame_behind_another },
	{ "loss_with_a_frame_behind", loss_with_a_frame_behind },
	{ "frame_cut_by_a_loss", frame_cut_by_a_loss },
	{ "waits_for_room", waits_for_room },
	{ "arrives_while_lent", arrives_while_lent },
	{ "loss_while_lent", loss_while_lent },
	{ "longest_frame_everywhere", longest_frame_everywhere },
	{ "reader_stops_last", reader_stops_last },
	{ "reader_stops_while_lent", reader_stops_while_lent },
	{ "reader_reset", reader_reset },
	{ "reader_at_random", reader_at_random },
};

/* ------------------------------------------------------------- a writer */

static uint32_t
begin_writer(const smlm_stream_t *s, uint32_t end)
{
	REQUIRE(s->room >= STREAM_ROOM_LEAST && s->room <= STREAM_ROOM_MOST);
	s->renew(s->hardware, end);
	(void)signaled(s);
	return (0);
}

/* The writer is out of room, or not yet quiet. */
static uint32_t
busy(const smlm_stream_t *s)
{
	REQUIRE(open(s, SEND).status == BUSY);
	return (0);
}

/*
 * A send of the count bytes from at on: whether it was accepted.  Without room
 * for them all it writes what fits and fails, as a builder's caller does.  room is
 * what it was lent, 0 where the writer was busy.
 */
static uint32_t
sends(const smlm_stream_t *s, uint32_t at, uint32_t count, uint32_t *room,
    bool *accepted)
{
	const smlm_scope_t *send = &s->device->scopes[SEND];
	const opened_t o = open(s, SEND);

	*room = 0;
	*accepted = false;
	if (o.status == BUSY)
		return (0);
	REQUIRE(o.status == 0);
	REQUIRE(o.lent.length > 0 && o.lent.length <= STREAM_ROOM_MOST);
	*room = o.lent.length;
	*accepted = count <= o.lent.length;
	for (uint32_t i = 0; i < count && i < o.lent.length; i++)
		o.lent.room[i] = byte_at(at + i);
	if (*accepted)
		send->close(s->device->state, count);
	else
		send->discard(s->device->state);
	return (0);
}

/* A send of count bytes with before others still to go out, which is accepted. */
static uint32_t
accepts(const smlm_stream_t *s, uint32_t at, uint32_t count, uint32_t before)
{
	uint32_t room;
	bool accepted;

	PASS(sends(s, at, count, &room, &accepted));
	REQUIRE(accepted && room + before >= s->room);
	return (0);
}

/* Sends of one byte each, from *at on, until the writer is busy. */
static uint32_t
fills(const smlm_stream_t *s, uint32_t *at)
{
	uint32_t room;
	bool accepted;

	for (uint32_t i = 0; i <= 2 * STREAM_ROOM_MOST; i++) {
		PASS(sends(s, *at, 1, &room, &accepted));
		if (!accepted)
			return (0);
		++*at;
	}
	/* Its hardware holds more than its room. */
	REQUIRE(false);
	return (0);
}

/* The hardware sends just count bytes, those from at on, and has no more. */
static uint32_t
went_out(const smlm_stream_t *s, uint32_t at, uint32_t count)
{
	uint8_t bytes[STREAM_ROOM_MOST];
	uint32_t out = 0, more;

	while ((more = s->send(s->hardware, bytes, sizeof(bytes))) > 0) {
		REQUIRE(more <= count - out);
		REQUIRE(carries(bytes, more, at + out));
		out += more;
	}
	REQUIRE(out == count);
	s->settle(s->hardware);
	return (0);
}

/* Blocks go out whole, one behind the other. */
static uint32_t
sends_in_order(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = s->room;

	(void)seed;
	PASS(begin_writer(s, DRAIN));
	PASS(accepts(s, 0, 3, 0));
	PASS(accepts(s, 3, 0, 3));
	PASS(accepts(s, 3, s->room - 3, 3));
	PASS(fills(s, &at));
	/* The program's own sends owe nothing. */
	REQUIRE(!signaled(s));
	PASS(went_out(s, 0, at));
	REQUIRE(signaled(s));
	PASS(accepts(s, at, 1, 0));
	PASS(went_out(s, at, 1));
	return (0);
}

/*
 * A frame that found too little room, though some, is not sent in part, and its
 * program is told when the room grows, as is one that was refused as busy.
 */
static uint32_t
too_little_room(const smlm_stream_t *s, uint32_t seed)
{
	uint32_t at = 0, room = s->room;
	bool accepted;

	(void)seed;
	PASS(begin_writer(s, DRAIN));
	while (room >= s->room) {
		REQUIRE(at <= 4 * STREAM_ROOM_MOST);
		PASS(accepts(s, at, 1, at));
		at++;
		/* More than any room, of which it writes what fits. */
		PASS(sends(s, at, STREAM_ROOM_MOST + 1, &room, &accepted));
		REQUIRE(!accepted);
	}
	REQUIRE(!signaled(s));
	PASS(went_out(s, 0, at));
	REQUIRE(signaled(s));
	PASS(accepts(s, at, s->room, 0));
	PASS(went_out(s, at, s->room));
	at += s->room;

	(void)signaled(s);
	room = at;
	PASS(fills(s, &at));
	PASS(busy(s));
	REQUIRE(!signaled(s));
	PASS(went_out(s, room, at - room));
	REQUIRE(signaled(s));
	return (0);
}

/* One loan at a time; what a callback wrote and failed is never sent. */
static uint32_t
lent_once(const smlm_stream_t *s, uint32_t seed)
{
	opened_t o;

	(void)seed;
	PASS(begin_writer(s, DRAIN));
	o = open(s, SEND);
	REQUIRE(o.status == 0 && o.lent.length >= s->room);
	PASS(busy(s));
	for (uint32_t i = 0; i < s->room; i++)
		o.lent.room[i] = 0xEE;
	s->device->scopes[SEND].discard(s->device->state);
	REQUIRE(!signaled(s));
	PASS(accepts(s, 0, 2, 0));
	PASS(went_out(s, 0, 2));
	return (0);
}

/* A reset whose work is done, by which the driver has signaled. */
static uint32_t
reset_whole(const smlm_stream_t *s)
{
	(void)signaled(s);
	reset(s);
	s->settle(s->hardware);
	REQUIRE(signaled(s));
	return (0);
}

/* The writer has stopped: each send says so, and nothing more is told. */
static uint32_t
sends_nothing_more(const smlm_stream_t *s, uint32_t how)
{
	uint8_t bytes[STREAM_ROOM_MOST];

	for (uint32_t again = 0; again < 3; again++) {
		REQUIRE(open(s, SEND).status == how);
		REQUIRE(!signaled(s));
	}
	/* And not behind the reset. */
	PASS(reset_whole(s));
	REQUIRE(s->send(s->hardware, bytes, sizeof(bytes)) == 0);
	PASS(accepts(s, 9, 2, 0));
	PASS(went_out(s, 9, 2));
	return (0);
}

/* A stop that fails accepted bytes is told once and answered until the reset. */
static uint32_t
writer_stops_told(const smlm_stream_t *s, uint32_t seed)
{
	(void)seed;
	for (uint32_t i = 0; i < STOPS; i++) {
		if (!can_stop(s, i))
			continue;
		PASS(begin_writer(s, DRAIN));
		PASS(accepts(s, 0, 5, 0));
		(void)signaled(s);
		s->stop(s->hardware, writer_stops[i]);
		REQUIRE(signaled(s));
		PASS(sends_nothing_more(s, writer_stops[i]));
	}
	return (0);
}

/* A stop during a callback, which a close cannot refuse, nor a discard. */
static uint32_t
writer_stops_while_lent(const smlm_stream_t *s, uint32_t seed)
{
	const smlm_scope_t *send = &s->device->scopes[SEND];
	opened_t o;

	(void)seed;
	for (uint32_t i = 0; i < 2 * STOPS; i++) {
		if (!can_stop(s, i / 2))
			continue;
		PASS(begin_writer(s, DRAIN));
		PASS(accepts(s, 0, 5, 0));
		o = open(s, SEND);
		REQUIRE(o.status == 0);
		(void)signaled(s);
		s->stop(s->hardware, writer_stops[i / 2]);
		REQUIRE(signaled(s));
		o.lent.room[0] = 0xEE;
		if (i % 2 == 0)
			send->close(s->device->state, 1);
		else
			send->discard(s->device->state);
		(void)signaled(s);
		PASS(sends_nothing_more(s, writer_stops[i / 2]));
	}
	return (0);
}

/* What was accepted goes out behind the holder's end, and then it is told. */
static uint32_t
drains(const smlm_stream_t *s, uint32_t seed)
{
	uint8_t bytes[STREAM_ROOM_MOST];
	opened_t o;

	(void)seed;
	PASS(begin_writer(s, DRAIN));
	PASS(accepts(s, 0, 5, 0));
	/* With a span lent, of which nothing is sent. */
	o = open(s, SEND);
	REQUIRE(o.status == 0);
	o.lent.room[0] = 0xEE;
	reset(s);
	PASS(busy(s));
	REQUIRE(s->send(s->hardware, bytes, 2) == 2 && carries(bytes, 2, 0));
	/* A second holder ends meanwhile. */
	reset(s);
	PASS(busy(s));
	(void)signaled(s);
	PASS(went_out(s, 2, 3));
	REQUIRE(signaled(s));
	PASS(accepts(s, 5, 1, 0));
	for (uint32_t i = 0; i < STOPS; i++) {
		if (!can_stop(s, i))
			continue;
		/* A failure of what the next holder did not send is not its own. */
		reset(s);
		(void)signaled(s);
		s->stop(s->hardware, writer_stops[i]);
		s->settle(s->hardware);
		REQUIRE(signaled(s));
		PASS(accepts(s, 6 + i, 1, 0));
	}
	return (0);
}

/* Of what was accepted no more goes out than the hardware had. */
static uint32_t
drops(const smlm_stream_t *s, uint32_t seed)
{
	uint8_t bytes[STREAM_ROOM_MOST];
	uint32_t count;

	(void)seed;
	PASS(begin_writer(s, DROP));
	PASS(accepts(s, 0, s->room, 0));
	REQUIRE(s->send(s->hardware, bytes, 1) == 1 && carries(bytes, 1, 0));
	reset(s);
	(void)signaled(s);
	count = s->send(s->hardware, bytes, sizeof(bytes));
	REQUIRE(count < s->room - 1 && carries(bytes, count, 1));
	s->settle(s->hardware);
	REQUIRE(signaled(s));
	PASS(accepts(s, 40, 2, 0));
	PASS(went_out(s, 40, 2));
	return (0);
}

/*
 * Random runs of a program that sends frames, and that waits only once it was
 * refused: every byte that was accepted goes out, in order and once.
 */
static uint32_t
writer_at_random(const smlm_stream_t *s, uint32_t seed)
{
	uint8_t bytes[STREAM_ROOM_MOST];
	uint32_t at = 0, out = 0, frame = 1, room, count;
	bool waits = false, accepted;

	seed |= 1;
	PASS(begin_writer(s, DRAIN));
	for (uint32_t turn = 0; turn < TURNS; turn++) {
		if (signaled(s))
			waits = false;
		if (!waits) {
			PASS(sends(s, at, frame, &room, &accepted));
			/* The room of a transfer may come back with its end. */
			REQUIRE(at != out || room >= s->room);
			if (accepted) {
				at += frame;
				frame = 1 + draw(&seed, s->room);
			}
			waits = !accepted;
		}
		if (draw(&seed, 3) == 0) {
			count = s->send(s->hardware, bytes,
			    1 + draw(&seed, s->room));
			REQUIRE(count <= at - out);
			REQUIRE(carries(bytes, count, out));
			out += count;
			s->settle(s->hardware);
		}
	}
	/* With all of it out there is room for any frame, and it was told. */
	PASS(went_out(s, out, at - out));
	REQUIRE(signaled(s) || !waits);
	return (0);
}

const smlm_stream_case_t smlm_writer_cases[SMLM_WRITER_CASES] = {
	{ "sends_in_order", sends_in_order },
	{ "too_little_room", too_little_room },
	{ "lent_once", lent_once },
	{ "writer_stops_told", writer_stops_told },
	{ "writer_stops_while_lent", writer_stops_while_lent },
	{ "drains", drains },
	{ "drops", drops },
	{ "writer_at_random", writer_at_random },
};
