/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The load mode of a firmware that is loaded over its serial port, on the
 * host's board, against the vectors that the format's specification judged:
 * the start, the request, and every order of the frames.
 */

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fuzz_loader.h"
#include "loader_board.h"
#include "loader_line.h"
#include "slot_header.h"
#include "slot_report.h"
#include "smlm_loader_vectors.h"
#include "smlmicro.h"
#include "unit.h"

#define COUNT(array)	(sizeof(array) / sizeof((array)[0]))

enum {
	OWN = 7,
	OTHER = 9,
	/* The most bytes of a line here, a data frame too long among them. */
	LINE_ROOM = 1024,
};

/* A choice of the load mode, for the command of this number or for none. */
static smlm_start_choice_t
to_load(uint32_t number)
{
	return ((smlm_start_choice_t){ .mode = SMLM_SLOT_START_MODE_LOAD,
	    .number = number });
}

static const smlm_reset_record_t by_software = { .software = true };

/* ---- lines -------------------------------------------------------------- */

/* The image that a begin of this length announces: its bytes and its digest. */
static uint8_t
image_byte(uint32_t length, uint32_t at)
{
	return ((uint8_t)(length * 31 + at * 7 + (at >> 8)));
}

static void
digest_of(uint32_t length, uint8_t digest[SMLM_SLOT_HEADER_DIGEST_SIZE])
{
	for (uint32_t i = 0; i < SMLM_SLOT_HEADER_DIGEST_SIZE; i++)
		digest[i] = (uint8_t)(length + i);
}

/*
 * Spells the line of an arrival, which finds a transfer of length bytes, into
 * out, and gives its bytes; a line that is not spelled right has one character
 * changed behind its check.
 */
static size_t
spell(const smlm_loader_arrival_t *a, uint8_t out[static LINE_ROOM])
{
	uint8_t bytes[LINE_ROOM / 2];
	smlm_loader_line_t line = { .kind = a->line, .number = a->number,
	    .length = a->bytes, .offset = a->offset };
	size_t count;

	if (a->line == SMLM_SLOT_LOADER_LINE_DATA) {
		if (a->bytes > sizeof(bytes))
			abort();
		for (uint32_t i = 0; i < a->bytes; i++)
			bytes[i] = image_byte(a->length, a->offset + i);
		line.bytes = (smlm_loader_span_t){ bytes, a->bytes };
	}
	digest_of(a->bytes, line.digest);
	count = smlm_loader_line_write(&line, out, LINE_ROOM);
	if (count == 0)
		abort();
	if (a->spelled == 0)
		out[count - 2] ^= 1;
	return (count);
}

/* The one line that the board said since its output was emptied. */
static bool
said(loader_board_t *board, smlm_loader_line_t *line)
{
	uint8_t *start = board->out;
	size_t count = board->out_count;

	if (count > 0 && *start == '\n') {
		start++;
		count--;
	}
	return (count > 1 && memchr(start, '\n', count) == start + count - 1 &&
	    smlm_loader_line_read(start, count - 1, SMLM_SLOT_SIDE_TO_HOST,
	    line));
}

/* Each kind of line, as the vectors spell it, is read and written back. */
static void
test_lines(smlm_unit_t *unit)
{
	for (size_t i = 0; i < COUNT(smlm_loader_samples); i++) {
		const smlm_loader_sample_t *sample = &smlm_loader_samples[i];
		const size_t count = strlen(sample->text);
		uint8_t line[LINE_ROOM], text[LINE_ROOM];
		smlm_loader_line_t read;

		memcpy(line, sample->text, count);
		SMLM_CHECK(unit, smlm_loader_line_read(line, count,
		    sample->side, &read));
		SMLM_CHECK_EQ(unit, read.kind, sample->kind);
		SMLM_CHECK_EQ(unit, read.number, 0x0123cdef);
		if (sample->kind == SMLM_SLOT_LOADER_LINE_DATA)
			SMLM_CHECK(unit, read.bytes.count == 4 &&
			    memcmp(read.bytes.untrusted, "smlm", 4) == 0);
		SMLM_CHECK(unit, smlm_loader_line_write(&read, text,
		    sizeof(text)) == count + 1);
		SMLM_CHECK(unit, memcmp(text, sample->text, count) == 0);
		SMLM_CHECK(unit, smlm_loader_line_write(&read, text, count) ==
		    0);
		memcpy(line, sample->text, count);
		SMLM_CHECK(unit, !smlm_loader_line_read(line, count,
		    sample->side == SMLM_SLOT_SIDE_TO_BOARD ?
		    SMLM_SLOT_SIDE_TO_HOST : SMLM_SLOT_SIDE_TO_BOARD, &read));
		for (size_t at = 0; at < count; at++) {
			memcpy(line, sample->text, count);
			line[at] ^= 1;
			SMLM_CHECK(unit, !smlm_loader_line_read(line, count,
			    sample->side, &read));
			memcpy(line, sample->text, count);
			SMLM_CHECK(unit, !smlm_loader_line_read(line, at,
			    sample->side, &read));
		}
	}
}

/* A line whose check is right and whose fields are not of their forms is none. */
static void
test_misspelled(smlm_unit_t *unit)
{
	for (size_t i = 0; i < COUNT(smlm_loader_misspelled); i++) {
		const smlm_loader_sample_t *sample = &smlm_loader_misspelled[i];
		const size_t count = strlen(sample->text);
		uint8_t line[LINE_ROOM];
		smlm_loader_line_t read;

		memcpy(line, sample->text, count);
		if (smlm_loader_line_read(line, count, sample->side, &read))
			smlm_unit_fail(unit, __FILE__, __LINE__, sample->text);
	}
}

/* ---- the start ---------------------------------------------------------- */

static smlm_reset_record_t
record_of(smlm_slot_reset_reason_t reason)
{
	return ((smlm_reset_record_t){
		.power = reason == SMLM_SLOT_RESET_REASON_POWER,
		.pin = reason == SMLM_SLOT_RESET_REASON_HAND,
		.watchdog = reason == SMLM_SLOT_RESET_REASON_WATCHDOG,
		.software = reason == SMLM_SLOT_RESET_REASON_SOFTWARE,
		.other = reason == SMLM_SLOT_RESET_REASON_OTHER,
	});
}

static bool
mark_cleared(const loader_board_t *board)
{
	static const uint8_t none[SMLM_SLOT_MARK_SIZE];

	return (memcmp(board->mark, none, sizeof(none)) == 0);
}

/* A start after each reason, over no mark and each kind of one. */
static void
test_starts(smlm_unit_t *unit)
{
	loader_board_t board;

	board_begin(&board, false);
	for (size_t i = 0; i < COUNT(smlm_loader_starts); i++) {
		const smlm_loader_start_t *start = &smlm_loader_starts[i];
		smlm_start_choice_t choice;

		if (start->mark != 0)
			smlm_restart_with_mark(&board.port.restart,
			    (smlm_slot_mark_kind_t)start->mark, OWN);
		choice = smlm_restart_choose(&board.port.restart,
		    record_of(start->reason));
		SMLM_CHECK_EQ(unit, choice.mode, start->mode);
		SMLM_CHECK_EQ(unit, choice.number, start->numbered ? OWN : 0);
		SMLM_CHECK(unit, mark_cleared(&board));
	}
	board_end(&board);
}

/* Several reasons at once, and none; and a mark with any bit changed. */
static void
test_start_reasons(smlm_unit_t *unit)
{
	loader_board_t board;

	board_begin(&board, false);
	for (uint32_t bits = 0; bits < 32; bits++) {
		const smlm_reset_record_t record = { .power = bits & 1,
		    .pin = (bits >> 1) & 1, .watchdog = (bits >> 2) & 1,
		    .software = (bits >> 3) & 1, .other = (bits >> 4) & 1 };
		const bool taken = bits == 8;
		const bool failed = (bits & 7) == 4;
		smlm_start_choice_t choice;

		smlm_restart_with_mark(&board.port.restart,
		    SMLM_SLOT_MARK_KIND_LOAD, OWN);
		choice = smlm_restart_choose(&board.port.restart, record);
		SMLM_CHECK_EQ(unit, choice.mode == SMLM_SLOT_START_MODE_LOAD,
		    taken || failed);
		SMLM_CHECK_EQ(unit, choice.number, taken ? OWN : 0);
	}
	for (size_t bit = 0; bit < 8 * SMLM_SLOT_MARK_SIZE; bit++) {
		smlm_restart_with_mark(&board.port.restart,
		    SMLM_SLOT_MARK_KIND_LOAD, OWN);
		board.mark[bit / 8] ^= (uint8_t)(1u << bit % 8);
		SMLM_CHECK_EQ(unit, smlm_restart_choose(&board.port.restart,
		    by_software).mode, SMLM_SLOT_START_MODE_NORMAL);
		SMLM_CHECK(unit, mark_cleared(&board));
	}
	board_end(&board);
}

/* ---- the request -------------------------------------------------------- */

/*
 * Gives the normal mode of a start with this number the bytes, in pieces of that
 * size, and checks that it obeys a request of the number want, or none for 0.
 */
static void
check_obeys(smlm_unit_t *unit, uint32_t number, const uint8_t *bytes,
    size_t count, size_t piece, uint32_t want)
{
	smlm_request_reader_t reader;
	smlm_start_choice_t choice;
	loader_board_t board;

	board_begin(&board, false);
	smlm_request_reader_begin(&reader, &board.port.restart, number);
	for (size_t at = 0; at < count; at += piece)
		smlm_request_reader_take(&reader, bytes + at,
		    count - at < piece ? count - at : piece);
	SMLM_CHECK_EQ(unit, board.operations, 0);
	SMLM_CHECK(unit, board.resets <= 1);
	SMLM_CHECK_EQ(unit, mark_cleared(&board), board.resets == 0);
	choice = smlm_restart_choose(&board.port.restart, by_software);
	SMLM_CHECK_EQ(unit, choice.mode, board.resets == 0 ?
	    SMLM_SLOT_START_MODE_NORMAL : SMLM_SLOT_START_MODE_LOAD);
	SMLM_CHECK_EQ(unit, choice.number, want);
	board_end(&board);
}

/* The normal mode takes a request of another command and no other line. */
static void
test_request(smlm_unit_t *unit)
{
	uint8_t line[LINE_ROOM + 1], long_line[2 * LINE_ROOM];
	size_t count;

	for (size_t i = 0; i < COUNT(smlm_loader_requests); i++) {
		const smlm_loader_request_t *r = &smlm_loader_requests[i];

		if (r->mode != SMLM_SLOT_START_MODE_NORMAL)
			continue;
		count = spell(&(smlm_loader_arrival_t){
		    .line = SMLM_SLOT_LOADER_LINE_REQUEST, .spelled = 1,
		    .number = r->own ? OWN : OTHER }, line);
		for (size_t piece = 1; piece <= count; piece++)
			check_obeys(unit, OWN, line, count, piece, r->outcome ==
			    SMLM_LOADER_REQUEST_ENTER ? OTHER : 0);
	}
	for (size_t i = 0; i < COUNT(smlm_loader_arrivals); i++) {
		const smlm_loader_arrival_t *a = &smlm_loader_arrivals[i];
		const bool enters = a->line == SMLM_SLOT_LOADER_LINE_REQUEST &&
		    a->number != 0 && a->spelled != 0;

		if (a->mine != 0)
			continue;
		count = spell(a, line);
		check_obeys(unit, 0, line, count, count, enters ? a->number :
		    0);
	}
	/* Behind other bytes of its line, cut, or without its newline. */
	count = spell(&(smlm_loader_arrival_t){
	    .line = SMLM_SLOT_LOADER_LINE_REQUEST, .spelled = 1,
	    .number = OTHER }, line);
	for (size_t before = 1; before < LINE_ROOM - count; before += 7) {
		memset(long_line, 'x', before);
		memcpy(long_line + before, line, count);
		check_obeys(unit, 0, long_line, before + count, 16, 0);
		long_line[before - 1] = '\n';
		check_obeys(unit, 0, long_line, before + count, 16, OTHER);
	}
	for (size_t cut = 0; cut < count; cut++)
		check_obeys(unit, 0, line, cut, 16, 0);
	/* Of two in one piece, the first; what comes after it is not read. */
	memcpy(long_line, line, count);
	(void)spell(&(smlm_loader_arrival_t){
	    .line = SMLM_SLOT_LOADER_LINE_REQUEST, .spelled = 1,
	    .number = OTHER + 1 }, long_line + count);
	check_obeys(unit, 0, long_line, 2 * count, 2 * count, OTHER);
	/* Nor any of the lines that the board itself says. */
	for (size_t i = 0; i < COUNT(smlm_loader_samples); i++)
		if (smlm_loader_samples[i].side == SMLM_SLOT_SIDE_TO_HOST) {
			(void)snprintf((char *)line, sizeof(line), "%s\n",
			    smlm_loader_samples[i].text);
			check_obeys(unit, 0, line, strlen((char *)line), 16, 0);
		}
}

/* ---- the frames --------------------------------------------------------- */

/* The transfer as this test counts it, apart from the loader. */
typedef struct {
	uint32_t	begun, length, have;
} counted_t;

static smlm_loader_state_t
state_of(uint32_t mine, const counted_t *t)
{
	if (mine == 0)
		return (SMLM_LOADER_UNASKED);
	if (t->begun == 0)
		return (SMLM_LOADER_ASKED);
	return (t->have < t->length ? SMLM_LOADER_RECEIVING :
	    SMLM_LOADER_COMPLETE);
}

static bool
may_lead(smlm_loader_state_t from, smlm_slot_loader_line_t line,
    smlm_loader_state_t to)
{
	for (size_t i = 0; i < COUNT(smlm_loader_leads); i++)
		if (smlm_loader_leads[i].state == from &&
		    smlm_loader_leads[i].line == line &&
		    smlm_loader_leads[i].to == to)
			return (true);
	return (false);
}

/* Checks what the loader's reset left: the mark, and the slot's header. */
static void
check_reset(smlm_unit_t *unit, loader_board_t *board,
    const smlm_loader_arrival_t *a)
{
	const bool request = a->line == SMLM_SLOT_LOADER_LINE_REQUEST;
	uint8_t digest[SMLM_SLOT_HEADER_DIGEST_SIZE];
	const smlm_start_choice_t choice = smlm_restart_choose(
	    &board->port.restart, by_software);
	smlm_slot_program_t program;
	smlm_slot_slot_state_t slot;

	SMLM_CHECK_EQ(unit, board->resets, 1);
	SMLM_CHECK_EQ(unit, choice.number, a->number);
	SMLM_CHECK_EQ(unit, choice.mode, request ? SMLM_SLOT_START_MODE_LOAD :
	    SMLM_SLOT_START_MODE_NORMAL);
	slot = smlm_slot_read_header(board->slot, BOARD_UNIT, BOARD_CAPACITY,
	    &program);
	if (a->line == SMLM_SLOT_LOADER_LINE_CLEAR)
		SMLM_CHECK_EQ(unit, slot, SMLM_SLOT_SLOT_STATE_NONE);
	if (a->line != SMLM_SLOT_LOADER_LINE_END)
		return;
	SMLM_CHECK_EQ(unit, slot, SMLM_SLOT_SLOT_STATE_PRESENT);
	SMLM_CHECK_EQ(unit, program.length, a->length);
	digest_of(a->length, digest);
	SMLM_CHECK(unit, memcmp(program.digest, digest, sizeof(digest)) == 0);
	for (uint32_t i = 0; i < a->length; i++)
		SMLM_CHECK_EQ(unit, board->slot[BOARD_UNIT + i],
		    image_byte(a->length, i));
}

/*
 * A failure of the memory under one line: how, and at which of the operations
 * that the line leads to; 0 for a memory that works.
 */
typedef struct {
	uint32_t	at;
	board_failure_t	how;
} fault_t;

static const fault_t faults[] = { { 0, BOARD_HALF }, { 1, BOARD_HALF },
	{ 1, BOARD_NOTHING }, { 1, BOARD_SILENT }, { 1, BOARD_READ },
	{ 2, BOARD_HALF } };

/*
 * Gives the loader the line of the arrival, whose transfer is t, over a memory
 * with that fault; checks what becomes of it against the vector and counts it
 * in t.
 */
static void
arrive(smlm_unit_t *unit, loader_board_t *board, smlm_loader_t *loader,
    const smlm_loader_arrival_t *a, fault_t fault, counted_t *t)
{
	const smlm_loader_state_t from = state_of(a->mine, t);
	const uint32_t operations = board->operations;
	uint8_t line[LINE_ROOM];
	smlm_loader_line_t answer = { 0 };
	size_t count = spell(a, line);

	SMLM_CHECK_EQ(unit, from, a->state);
	board->fail_at = fault.at == 0 ? 0 : operations + fault.at;
	board->fails = fault.how;
	board->failed = false;
	board->out_count = 0;
	board_give(board, loader, line, count);
	SMLM_CHECK(unit, board->in_count == 0);
	SMLM_CHECK(unit, board->broken == NULL);
	if (a->verdict != SMLM_LOADER_TAKEN) {
		SMLM_CHECK_EQ(unit, board->operations, operations);
		SMLM_CHECK_EQ(unit, board->resets, 0);
	}
	if (a->verdict == SMLM_LOADER_DROPPED) {
		SMLM_CHECK(unit, board->out_count == 0);
		return;
	}
	SMLM_CHECK(unit, !board->failed || board->resets == 0);
	if (board->resets != 0) {
		SMLM_CHECK(unit, board->out_count == 0);
		SMLM_CHECK(unit, may_lead(from, a->line, SMLM_LOADER_RESET));
		check_reset(unit, board, a);
		return;
	}
	SMLM_CHECK(unit, said(board, &answer));
	SMLM_CHECK_EQ(unit, answer.number, a->mine);
	if (a->verdict == SMLM_LOADER_REFUSED) {
		SMLM_CHECK_EQ(unit, answer.kind, SMLM_SLOT_LOADER_LINE_REFUSES);
		SMLM_CHECK_EQ(unit, answer.rule, a->rule);
		return;
	}
	if (board->failed) {
		SMLM_CHECK_EQ(unit, answer.kind, SMLM_SLOT_LOADER_LINE_REFUSES);
		SMLM_CHECK_EQ(unit, answer.rule, SMLM_SLOT_REFUSAL_MEMORY);
		*t = (counted_t){ 0 };
		SMLM_CHECK_EQ(unit, state_of(a->mine, t),
		    SMLM_LOADER_AFTER_FAILURE);
		return;
	}
	if (a->line == SMLM_SLOT_LOADER_LINE_BEGIN)
		*t = (counted_t){ .begun = 1, .length = a->bytes };
	else if (a->line == SMLM_SLOT_LOADER_LINE_DATA)
		t->have += a->bytes;
	SMLM_CHECK(unit, may_lead(from, a->line, state_of(a->mine, t)));
	if (a->line == SMLM_SLOT_LOADER_LINE_REQUEST) {
		SMLM_CHECK_EQ(unit, answer.kind, SMLM_SLOT_LOADER_LINE_OPENING);
		return;
	}
	SMLM_CHECK_EQ(unit, answer.kind, SMLM_SLOT_LOADER_LINE_EXPECTS);
	SMLM_CHECK_EQ(unit, answer.offset, t->have);
}

/* What a slot holds before a load mode. */
enum { SLOT_NONE, SLOT_FOREIGN, SLOT_PRESENT, SLOTS };

static void
fill_slot(loader_board_t *board, int slot)
{
	smlm_slot_header_fields_t header = { .magic = SMLM_SLOT_MAGIC,
	    .format = SMLM_SLOT_FORMAT, .length = 500 };

	if (slot == SLOT_FOREIGN)
		memset(board->slot, 0x5a, 2 * BOARD_UNIT);
	if (slot == SLOT_PRESENT) {
		smlm_slot_put_header(board->slot, &header);
		memset(board->slot + BOARD_UNIT, 0xa5, header.length);
	}
}

/*
 * A point that an order of lines leads to: the one before it, or -1, and the
 * line that led here from there, with the fault of the memory under it.
 */
typedef struct {
	int		before;
	size_t		arrival;
	fault_t		fault;
	counted_t	transfer;
	uint64_t	key;
} point_t;

/*
 * Everything that the loader's next step may depend on, as one number: the
 * transfer, and of the slot the header's unit and how much of an image stands,
 * since the board refuses to let the loader read more.
 */
static uint64_t
key_of(const loader_board_t *board, const smlm_loader_t *loader)
{
	const smlm_loader_transfer_t *t = &loader->transfer;
	const uint32_t words[] = { t->open, t->length, t->have, board->covered };
	uint64_t key = UINT64_C(0xcbf29ce484222325);

#define	MIX(bytes, count)						\
	for (size_t i = 0; i < (count); i++)				\
		key = (key ^ ((const uint8_t *)(bytes))[i]) *		\
		    UINT64_C(0x100000001b3);
	MIX(words, sizeof(words))
	MIX(t->digest, sizeof(t->digest))
	MIX(board->slot, BOARD_UNIT)
#undef MIX
	return (key);
}

static bool
finds(const smlm_loader_arrival_t *a, uint32_t mine, const counted_t *t)
{
	return (a->mine == mine && a->begun == t->begun &&
	    a->length == t->length && a->have == t->have);
}

/* Takes a new board to the point, by the lines that lead there. */
static void
go_to(smlm_unit_t *unit, loader_board_t *board, smlm_loader_t *loader,
    const point_t *points, int point, counted_t *t)
{
	if (points[point].before < 0)
		return;
	go_to(unit, board, loader, points, points[point].before, t);
	arrive(unit, board, loader, &smlm_loader_arrivals[points[point].arrival],
	    points[point].fault, t);
}

/*
 * Every order of lines, of any length: from each point that is reached, each
 * line that the vectors have for its state, over a memory that works and with
 * each fault where the line is taken, until no order leads to a new one.
 * *reached is how many points.
 */
static void
every_order(smlm_unit_t *unit, uint32_t mine, int slot, bool erase_first,
    size_t *reached)
{
	static point_t points[4096];
	size_t count = 1;

	points[0] = (point_t){ .before = -1 };
	for (size_t at = 0; at < count; at++) {
		size_t lines = 0;

		for (size_t i = 0; i < COUNT(faults) *
		    COUNT(smlm_loader_arrivals); i++) {
			const size_t arrival = i / COUNT(faults);
			const smlm_loader_arrival_t *a =
			    &smlm_loader_arrivals[arrival];
			const fault_t fault = faults[i % COUNT(faults)];
			counted_t t = { 0 };
			loader_board_t board;
			smlm_loader_t loader;
			uint64_t key;
			size_t same = 0;

			if (!finds(a, mine, &points[at].transfer) ||
			    (fault.at != 0 && a->verdict != SMLM_LOADER_TAKEN))
				continue;
			lines++;
			board_begin(&board, erase_first);
			fill_slot(&board, slot);
			SMLM_CHECK(unit, smlm_loader_begin(&loader, &board.port,
			    to_load(mine)));
			board_give(&board, &loader, NULL, 0);
			if (at == 0)
				points[0].key = key_of(&board, &loader);
			go_to(unit, &board, &loader, points, (int)at, &t);
			arrive(unit, &board, &loader, a, fault, &t);
			if (smlm_unit_failed(unit)) {
				board_end(&board);
				return;
			}
			key = key_of(&board, &loader);
			while (same < count && points[same].key != key)
				same++;
			if (board.resets == 0 && same == count &&
			    count < COUNT(points))
				points[count++] = (point_t){ .before = (int)at,
				    .arrival = arrival, .fault = fault,
				    .transfer = t, .key = key };
			board_end(&board);
		}
		SMLM_CHECK(unit, lines > 0);
	}
	SMLM_CHECK(unit, count < COUNT(points));
	*reached = count;
}

static void
test_every_order(smlm_unit_t *unit)
{
	size_t points = 0, reached = 0;

	for (int slot = 0; slot < SLOTS; slot++)
		for (int way = 0; way < 2; way++) {
			every_order(unit, OWN, slot, way != 0, &reached);
			points += reached;
			every_order(unit, 0, slot, way != 0, &reached);
			SMLM_CHECK(unit, reached == 1);
		}
	SMLM_CHECK(unit, points > 50);
	printf("every_order: %zu points\n", points);
}

/* Each vector on its own, its transfer led to by full frames. */
static void
test_arrivals(smlm_unit_t *unit)
{
	const size_t orders = COUNT(smlm_loader_arrivals);

	for (size_t i = 0; i < orders + COUNT(smlm_loader_cases); i++) {
		const smlm_loader_arrival_t *a = i < orders ?
		    &smlm_loader_arrivals[i] : &smlm_loader_cases[i - orders];
		smlm_loader_arrival_t lead = { .mine = a->mine,
		    .line = SMLM_SLOT_LOADER_LINE_BEGIN, .number = a->mine,
		    .spelled = 1, .bytes = a->length,
		    .state = SMLM_LOADER_ASKED, .verdict = SMLM_LOADER_TAKEN };
		counted_t t = { 0 };
		loader_board_t board;
		smlm_loader_t loader;

		board_begin(&board, false);
		SMLM_CHECK(unit, smlm_loader_begin(&loader, &board.port,
		    to_load(a->mine)));
		board_give(&board, &loader, NULL, 0);
		if (a->begun != 0)
			arrive(unit, &board, &loader, &lead, faults[0], &t);
		while (a->begun != 0 && t.have < a->have) {
			lead.line = SMLM_SLOT_LOADER_LINE_DATA;
			lead.state = SMLM_LOADER_RECEIVING;
			lead.length = a->length;
			lead.offset = lead.have = t.have;
			lead.bytes = a->have - t.have < SMLM_SLOT_DATA_BYTES ?
			    a->have - t.have : SMLM_SLOT_DATA_BYTES;
			arrive(unit, &board, &loader, &lead, faults[0], &t);
		}
		SMLM_CHECK(unit, finds(a, a->mine, &t));
		arrive(unit, &board, &loader, a, faults[0], &t);
		board_end(&board);
	}
}

/*
 * Sends a whole load of length bytes and whatever the loader answers; the board
 * then holds the image and its header.
 */
static void
load(smlm_unit_t *unit, uint32_t length, bool erase_first, bool whole)
{
	smlm_loader_arrival_t a = { .mine = OWN, .number = OWN, .spelled = 1,
	    .line = SMLM_SLOT_LOADER_LINE_BEGIN, .bytes = length };
	uint8_t line[LINE_ROOM];
	loader_board_t board;
	smlm_loader_t loader;

	board_begin(&board, erase_first);
	fill_slot(&board, erase_first ? SLOT_FOREIGN : SLOT_PRESENT);
	SMLM_CHECK(unit, smlm_loader_begin(&loader, &board.port, to_load(OWN)));
	board_give(&board, &loader, line, spell(&a, line));
	a.length = length;
	a.line = SMLM_SLOT_LOADER_LINE_DATA;
	while (a.offset < length) {
		a.bytes = length - a.offset < SMLM_SLOT_DATA_BYTES ?
		    length - a.offset : SMLM_SLOT_DATA_BYTES;
		board.out_count = 0;
		board_give(&board, &loader, line, spell(&a, line));
		a.offset += a.bytes;
	}
	a.line = SMLM_SLOT_LOADER_LINE_END;
	board.out_count = 0;
	board_give(&board, &loader, line, spell(&a, line));
	SMLM_CHECK(unit, board.broken == NULL);
	if (whole)
		check_reset(unit, &board, &a);
	else
		SMLM_CHECK(unit, board.resets == 0 && board.headers == 0);
	board_end(&board);
}

/* Loads whose last bytes end a block, a frame, a unit and the slot, or do not. */
static void
test_loads(smlm_unit_t *unit)
{
	static const uint32_t ends[] = { 0, 16, 384, 768, 4096, 12288,
	    BOARD_CAPACITY };

	for (size_t i = 0; i < COUNT(ends); i++)
		for (uint32_t less = 0; less <= 17 && less <= ends[i]; less++) {
			load(unit, ends[i] - less, false, true);
			load(unit, ends[i] - less, true, true);
			if (smlm_unit_failed(unit))
				return;
		}
}

/* An image larger than the slot is not begun, and no byte of it is written. */
static void
test_too_long(smlm_unit_t *unit)
{
	load(unit, BOARD_CAPACITY + 1, false, false);
	load(unit, BOARD_CAPACITY + SMLM_SLOT_DATA_BYTES, false, false);
}

/* ---- time and the console ----------------------------------------------- */

/* No traffic moves the deadline of a load mode that was asked for. */
static void
test_deadline(smlm_unit_t *unit)
{
	const smlm_loader_arrival_t refused = { .number = OWN, .spelled = 1,
	    .line = SMLM_SLOT_LOADER_LINE_END };
	uint8_t line[LINE_ROOM], noise[SMLM_LOADER_PASS_BYTES];
	const size_t count = spell(&refused, line);

	memset(noise, 'x', sizeof(noise));
	for (int traffic = 0; traffic < 3; traffic++)
		for (uint32_t mine = 0; mine <= OWN; mine += OWN) {
			const uint64_t start = 12345;
			loader_board_t board;
			smlm_loader_t loader;

			board_begin(&board, false);
			board.now = start;
			SMLM_CHECK(unit, smlm_loader_begin(&loader, &board.port,
			    to_load(mine)));
			while (board.now < start + SMLM_SLOT_LOAD_DEADLINE_MS) {
				board.out_count = 0;
				if (traffic == 0)
					board_give(&board, &loader, NULL, 0);
				else if (traffic == 1)
					board_give(&board, &loader, noise,
					    sizeof(noise));
				else
					board_give(&board, &loader, line, count);
				SMLM_CHECK_EQ(unit, board.resets, 0);
				board.now += 97;
			}
			if (traffic == 1)
				board_give(&board, &loader, noise,
				    sizeof(noise));
			else
				board_give(&board, &loader, line, count);
			SMLM_CHECK_EQ(unit, board.resets, mine != 0);
			SMLM_CHECK(unit, mark_cleared(&board));
			SMLM_CHECK_EQ(unit, board.operations, 0);
			SMLM_CHECK_EQ(unit, smlm_loader_pass(&loader) ==
			    SMLM_NEVER, mine != 0);
			board_end(&board);
		}
}

/* The opening line says the board and what brought the mode, at an interval. */
static void
test_opening(smlm_unit_t *unit)
{
	for (uint32_t mine = 0; mine <= OWN; mine += OWN) {
		loader_board_t board;
		smlm_loader_t loader;
		smlm_loader_line_t line;

		board_begin(&board, false);
		SMLM_CHECK(unit, smlm_loader_begin(&loader, &board.port, to_load(mine)));
		for (int i = 0; i < 3; i++) {
			board.out_count = 0;
			SMLM_CHECK(unit, smlm_loader_pass(&loader) ==
			    board.now + SMLM_SLOT_REPORT_INTERVAL_MS);
			SMLM_CHECK_EQ(unit, board.out[0], '\n');
			SMLM_CHECK(unit, said(&board, &line) &&
			    line.kind == SMLM_SLOT_LOADER_LINE_OPENING);
			SMLM_CHECK_EQ(unit, line.number, mine);
			SMLM_CHECK_EQ(unit, line.brought_by, mine == 0 ?
			    SMLM_SLOT_BROUGHT_BY_WATCHDOG :
			    SMLM_SLOT_BROUGHT_BY_REQUEST);
			SMLM_CHECK_EQ(unit, line.format, SMLM_SLOT_FORMAT);
			board.out_count = 0;
			board.now += SMLM_SLOT_REPORT_INTERVAL_MS - 1;
			SMLM_CHECK(unit, smlm_loader_pass(&loader) ==
			    board.now + 1);
			SMLM_CHECK(unit, board.out_count == 0);
			board.now++;
		}
		board_end(&board);
	}
}

/* An answer waits for the line before it, and only the last one waits. */
static void
test_answer_waits(smlm_unit_t *unit)
{
	const smlm_loader_arrival_t begin = { .number = OWN, .spelled = 1,
	    .line = SMLM_SLOT_LOADER_LINE_BEGIN, .bytes = 1000 };
	const smlm_loader_arrival_t end = { .number = OWN, .spelled = 1,
	    .line = SMLM_SLOT_LOADER_LINE_END };
	const char *want = "refuses ";
	uint8_t line[LINE_ROOM], *second;
	loader_board_t board;
	smlm_loader_t loader;

	board_begin(&board, false);
	SMLM_CHECK(unit, smlm_loader_begin(&loader, &board.port, to_load(OWN)));
	SMLM_CHECK(unit, smlm_loader_pass(&loader) ==
	    SMLM_SLOT_REPORT_INTERVAL_MS);
	board.now = SMLM_SLOT_REPORT_INTERVAL_MS;
	board.room = 10;
	(void)smlm_loader_pass(&loader);
	board.room = 0;
	board.out_count = 0;
	SMLM_CHECK(unit, smlm_loader_pass(&loader) > board.now &&
	    smlm_loader_pass(&loader) < board.now + 100);
	board_give(&board, &loader, line, spell(&begin, line));
	board_give(&board, &loader, line, spell(&end, line));
	SMLM_CHECK(unit, board.out_count == 0);
	board.room = 3;
	for (int i = 0; i < 100; i++)
		(void)smlm_loader_pass(&loader);
	second = memchr(board.out, '\n', board.out_count);
	SMLM_CHECK(unit, second != NULL &&
	    memcmp(second + 1, want, strlen(want)) == 0);
	SMLM_CHECK(unit, second != NULL && memchr(second + 1, '\n',
	    board.out_count - (size_t)(second + 1 - board.out)) ==
	    board.out + board.out_count - 1);
	board_end(&board);
}

/* A port whose units do not hold what the loader writes is refused. */
static void
test_units(smlm_unit_t *unit)
{
	static const struct {
		uint32_t	unit_bytes, block_bytes, capacity;
		bool		held;
	} ports[] = {
		{ 4096, 16, 262144, true }, { 4096, 384, 4096, false },
		{ 384, 384, 384, true }, { 4096, 0, 4096, false },
		{ 4096, 512, 4096, false }, { 4096, 256, 4096, false },
		{ 0, 16, 4096, false }, { 256, 16, 4096, false },
		{ 4096, 16, 4097, false }, { 4096, 16, 0xfffff000, false },
		{ 0x80000000, 16, 0x80000000, false },
	};

	for (size_t i = 0; i < COUNT(ports); i++) {
		loader_board_t board;
		smlm_loader_t loader;

		board_begin(&board, false);
		board.port.unit_bytes = ports[i].unit_bytes;
		board.port.block_bytes = ports[i].block_bytes;
		board.port.capacity = ports[i].capacity;
		SMLM_CHECK_EQ(unit, smlm_loader_begin(&loader, &board.port, to_load(OWN)),
		    ports[i].held);
		SMLM_CHECK(unit, !smlm_loader_begin(&loader, &board.port,
		    (smlm_start_choice_t){
		    .mode = SMLM_SLOT_START_MODE_NORMAL }));
		board_end(&board);
	}
}

/* ---- the report of a result --------------------------------------------- */

/* A report whose opening line is a result's is that command's, however long. */
static void
test_result(smlm_unit_t *unit)
{
	static const char *const identities[] = { BOARD_IDENTITY,
	    "smlmicro 00000001 "
	    "vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv "
	    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n" };
	/* No identity lines: another kind, a short format, no version, no board, a
	 * control byte, and a version of 49 characters. */
	static const char *const none[] = { "none\n", "smlmicro\n",
	    "smlmicro 1 0.1.0 board\n", "smlmicro 00000001  board\n",
	    "smlmicro 00000001 0.1.0 \n", "smlmicro 00000001 0.1.0\n",
	    "smlmicro 00000001 0.1.0 a\tboard\n",
	    "smlmicro 00000001 vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv b\n",
	};
	char line[SMLM_SLOT_ANSWER_LINE_BYTES], text[LINE_ROOM];
	static smlm_slot_reader_t reader;

	for (size_t i = 0; i < COUNT(identities); i++) {
		smlm_slot_reading_t reading = SMLM_SLOT_READING_MORE;

		SMLM_CHECK(unit, smlm_loader_result_line(identities[i], OWN,
		    line));
		(void)snprintf(text, sizeof(text), "\n%snone\nend\n", line);
		smlm_slot_reader_begin(&reader);
		for (size_t at = 0; text[at] != '\0'; at++)
			reading = smlm_slot_reader_take(&reader,
			    (uint8_t)text[at]);
		SMLM_CHECK_EQ(unit, reading, SMLM_SLOT_READING_WHOLE);
		SMLM_CHECK_EQ(unit, reader.report.number, OWN);
		SMLM_CHECK_EQ(unit, reader.report.identity.format,
		    SMLM_SLOT_FORMAT);
		text[strlen(line) - 2] ^= 1;
		for (size_t at = 0; text[at] != '\0'; at++)
			SMLM_CHECK_EQ(unit, smlm_slot_reader_take(&reader,
			    (uint8_t)text[at]), SMLM_SLOT_READING_MORE);
	}
	for (size_t i = 0; i < COUNT(none); i++)
		SMLM_CHECK(unit, !smlm_loader_result_line(none[i], OWN, line));
	/* A plain identity line gives a report of no command. */
	for (const char *at = BOARD_IDENTITY "none\nend\n"; *at != '\0'; at++)
		(void)smlm_slot_reader_take(&reader, (uint8_t)*at);
	SMLM_CHECK_EQ(unit, reader.report.number, 0);
}

/* Every committed finding of the fuzz target replays without a crash. */
static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[1u << 14];
	char path[1024];
	struct dirent *entry;
	DIR *dir = opendir(SMLM_FUZZ_LOADER_FINDINGS);

	SMLM_CHECK(unit, dir != NULL);
	while (dir != NULL && (entry = readdir(dir)) != NULL) {
		FILE *file;
		const int n = snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_LOADER_FINDINGS, entry->d_name);

		if (entry->d_name[0] == '.' ||
		    strcmp(entry->d_name, "README.md") == 0)
			continue;
		file = n < 0 || (size_t)n >= sizeof(path) ? NULL :
		    fopen(path, "rb");
		SMLM_CHECK(unit, file != NULL);
		if (file == NULL)
			continue;
		smlm_fuzz_loader(input, fread(input, 1, sizeof(input), file));
		(void)fclose(file);
	}
	if (dir != NULL)
		(void)closedir(dir);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_lines),
	SMLM_UNIT_CASE(test_misspelled),
	SMLM_UNIT_CASE(test_starts),
	SMLM_UNIT_CASE(test_start_reasons),
	SMLM_UNIT_CASE(test_request),
	SMLM_UNIT_CASE(test_arrivals),
	SMLM_UNIT_CASE(test_every_order),
	SMLM_UNIT_CASE(test_loads),
	SMLM_UNIT_CASE(test_too_long),
	SMLM_UNIT_CASE(test_deadline),
	SMLM_UNIT_CASE(test_opening),
	SMLM_UNIT_CASE(test_answer_waits),
	SMLM_UNIT_CASE(test_units),
	SMLM_UNIT_CASE(test_result),
	SMLM_UNIT_CASE(test_findings_replay),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
