/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a process writes into the room that a driver lends it, and what the
 * driver is told to send: images written by hand, each callback of which names
 * its writer in two slots.
 */

#include "lending_bus.h"

/* A callback's frame: its closure, the writer in a pair, and slots of its own. */
enum { WRITER = 1, LENGTH = 3, VALUE, VIEW, SEALED = 8 };

enum { ROOM = 6 };

/* The scoped call at slot at: a fill of device by the callback function. */
static void
fill(smlm_asm_t *code, uint32_t at, uint32_t device, uint32_t function)
{
	smlm_op_alloc(code, at + 1, 0,
	    SMLM_IMAGE_BUILTIN_SHAPES + function - OUTER);
	smlm_op_li(code, at + 4, device);
	smlm_op_open(code, at, at + 4, device, BUS_FILL);
	smlm_op_callc(code, at);
	smlm_op_close(code, at, device, BUS_FILL);
}

/* The bus lends capacity bytes of room, in the manner, and no bytes to read. */
static void
lends_room(uint32_t device, uint32_t capacity, manner_t manner)
{
	drivers[device].room_bytes = capacity;
	drivers[device].manner = manner;
}

/* Byte i of what the programs append, never two alike in a room. */
static uint8_t
value(uint32_t i)
{
	return ((uint8_t)(0x31 + 7 * i));
}

/* Reserves the bits in LENGTH; a refusal goes on at the next instruction. */
static void
reserve(smlm_asm_t *code)
{
	const smlm_label_t next = smlm_asm_label(code);

	smlm_op_buildw(code, LENGTH, WRITER, next);
	smlm_asm_place(code, next);
}

/*
 * An append to the writer of bytes bytes of value(), from first on, each a field
 * of 3 bits and one of 5.  A refusal goes on behind the seal, its number in
 * LENGTH; a seal leaves zero there.
 */
static void
append(smlm_asm_t *code, uint32_t first, uint32_t bytes)
{
	const smlm_label_t past = smlm_asm_label(code);

	smlm_op_li(code, LENGTH, 8 * bytes);
	smlm_op_buildw(code, LENGTH, WRITER, past);
	for (uint32_t i = first; i < first + bytes; i++) {
		smlm_op_li(code, VALUE, value(i) >> 5);
		smlm_op_put(code, VALUE, 2);
		smlm_op_li(code, VALUE, value(i) & 0x1F);
		smlm_op_put(code, VALUE, 4);
	}
	smlm_op_seal(code, LENGTH);
	smlm_asm_place(code, past);
}

/* Returns word as the callback's result, zero for an Ok, and LENGTH after it. */
static void
return_word(smlm_asm_t *code, uint32_t word)
{
	smlm_op_mov(code, SEALED + 1, LENGTH);
	put_word(code, SEALED, word);
	smlm_op_ret(code, SEALED, 2);
}

/* A fill of the first bus, whose outcome and callback's result are returned. */
static void
fill_and_return(smlm_asm_t *code)
{
	fill(code, 4, FIRST, OUTER);
	smlm_op_ret(code, 4, RESULTS);
}

/* The device has sent count bytes, of value() from first on, and no other. */
static void
check_sent(smlm_unit_t *unit, uint32_t device, uint32_t first, uint32_t count)
{
	const driver_t *d = &drivers[device];

	SMLM_CHECK_EQ(unit, d->sent_bytes, count);
	for (uint32_t i = 0; i < count; i++)
		SMLM_CHECK_EQ(unit, d->sent[i], value(first + i));
}

/* The room of the device is as it was lent from byte count on, and before it. */
static void
check_unwritten(smlm_unit_t *unit, uint32_t device, uint32_t count)
{
	const driver_t *d = &drivers[device];

	SMLM_CHECK_EQ(unit, d->room[0], UNSENT);
	for (uint32_t i = 1 + count; i < STORAGE; i++)
		SMLM_CHECK_EQ(unit, d->room[i], UNSENT);
}

/* The process ended with fault, the driver of device was told by its reset. */
static void
check_abandoned(smlm_unit_t *unit, const ended_t *out, uint32_t device,
    smlm_isa_fault_t fault)
{
	const driver_t *d = &drivers[device];

	SMLM_CHECK_EQ(unit, out->end.result, SMLM_ISA_RESULT_FAULTED);
	SMLM_CHECK_EQ(unit, out->end.fault, fault);
	SMLM_CHECK(unit, d->closed == 0 && d->discarded == 0 &&
	    d->sent_bytes == UINT32_MAX && d->resets == 1);
}

/* The process returned, the fill's outcome zero, and nothing is lent. */
static void
check_filled(smlm_unit_t *unit, const ended_t *out)
{
	SMLM_CHECK_EQ(unit, out->end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, out->slots[0], 0);
	for (uint32_t d = FIRST; d <= SECOND; d++)
		SMLM_CHECK_EQ(unit, drivers[d].closed + drivers[d].discarded,
		    drivers[d].opened);
}

/* ------------------------------------------------------- what is counted */

/* The appends of the test at hand, in bytes, and the word that ends each. */
static uint32_t appends[2], returned;

static void
append_twice(smlm_asm_t *code)
{
	append(code, 0, appends[0]);
	append(code, appends[0], appends[1]);
	return_word(code, returned);
}

/*
 * Two appends of every length up to past the room, stopped at every step too:
 * the driver sends the bytes of those that fit, in one piece, and no byte
 * behind them or beside the room is written.
 */
static void
test_fill_counts(smlm_unit_t *unit)
{
	static const program_t runs[] = {
		{ .functions = { fill_and_return, append_twice }, .fills = 1 },
		{ .functions = { fill_and_return, append_twice }, .fills = 1,
		    .step_by_step = true } };
	ended_t out;

	lends_room(FIRST, ROOM, LENDS_ONCE);
	returned = 0;
	for (uint32_t c = 0; c < 2 * (ROOM + 2) * (ROOM + 2); c++) {
		uint32_t first = c / 2 % (ROOM + 2);
		uint32_t second = c / 2 / (ROOM + 2);
		uint32_t counted = first <= ROOM ? first : 0;
		const uint32_t from = first <= ROOM ? 0 : first;
		const bool fits = second <= ROOM - counted;

		/* Of a first that was refused, the second alone is sent. */
		if (first > ROOM && !fits)
			continue;
		appends[0] = first;
		appends[1] = second;
		run(unit, &runs[c % 2], &out);
		check_filled(unit, &out);
		SMLM_CHECK_EQ(unit, out.slots[2], fits ?
		    SMLM_ISA_APPEND_OUTCOME_COMMITTED : second > ROOM ?
		    SMLM_ISA_APPEND_OUTCOME_TOO_LARGE :
		    SMLM_ISA_APPEND_OUTCOME_FULL);
		counted += fits ? second : 0;
		check_sent(unit, FIRST, from, counted);
		check_unwritten(unit, FIRST, counted);
		SMLM_CHECK(unit, drivers[FIRST].closed == 1);
	}
}

/*
 * Any word but zero is an error: the driver sends nothing of what was counted,
 * and the word stays in the result.  An Ok of nothing sends an empty fill.
 */
static void
test_fill_discards(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { fill_and_return,
	    append_twice }, .fills = 1 };
	static const uint32_t words[] = { 1, 2, UINT32_C(1) << 31, UINT32_MAX };
	ended_t out;

	lends_room(FIRST, ROOM, LENDS_ONCE);
	appends[0] = 3;
	appends[1] = 0;
	for (uint32_t i = 0; i < COUNT(words); i++) {
		returned = words[i];
		run(unit, &p, &out);
		check_filled(unit, &out);
		SMLM_CHECK_EQ(unit, out.slots[1], words[i]);
		SMLM_CHECK(unit, drivers[FIRST].discarded == 1 &&
		    drivers[FIRST].sent_bytes == UINT32_MAX);
	}
	returned = 0;
	appends[0] = 0;
	run(unit, &p, &out);
	check_filled(unit, &out);
	check_sent(unit, FIRST, 0, 0);
	SMLM_CHECK_EQ(unit, drivers[FIRST].discarded, 0);
}

/* What was withdrawn is not sent, though it stands in the room. */
static void
append_and_truncate(smlm_asm_t *code)
{
	append(code, 0, 5);
	smlm_op_li(code, VALUE, 2);
	smlm_op_truncw(code, VALUE, WRITER);
	append(code, 2, 1);
	return_word(code, 0);
}

static void
test_fill_truncates(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { fill_and_return,
	    append_and_truncate }, .fills = 1 };
	ended_t out;

	lends_room(FIRST, ROOM, LENDS_ONCE);
	run(unit, &p, &out);
	check_filled(unit, &out);
	check_sent(unit, FIRST, 0, 3);
	SMLM_CHECK_EQ(unit, drivers[FIRST].room[1 + 4], value(4));
}

/* ------------------------------------------------ fills that never close */

/* An append of two bytes, one byte of them written. */
static void
begin_append(smlm_asm_t *code)
{
	append(code, 0, 2);
	smlm_op_li(code, LENGTH, 16);
	reserve(code);
	smlm_op_put(code, VALUE, 7);
}

static void
seal_short(smlm_asm_t *code)
{
	begin_append(code);
	smlm_op_seal(code, LENGTH);
	return_word(code, 0);
}

static void
return_in_append(smlm_asm_t *code)
{
	begin_append(code);
	return_word(code, 0);
}

static void
write_past_append(smlm_asm_t *code)
{
	begin_append(code);
	smlm_op_put(code, VALUE, 8);
	return_word(code, 0);
}

static void
raise_count(smlm_asm_t *code)
{
	append(code, 0, 2);
	smlm_op_li(code, VALUE, 3);
	smlm_op_truncw(code, VALUE, WRITER);
	return_word(code, 0);
}

static void
fail(smlm_asm_t *code)
{
	append(code, 0, 2);
	smlm_op_fault(code, SMLM_ISA_FAULT_OVERFLOW);
}

static void
return_in_region(smlm_asm_t *code)
{
	append(code, 0, 2);
	smlm_op_li(code, VALUE, 0);
	smlm_op_enter(code, VALUE);
	return_word(code, 0);
}

static void
return_error_in_region(smlm_asm_t *code)
{
	append(code, 0, 2);
	smlm_op_li(code, VALUE, 0);
	smlm_op_enter(code, VALUE);
	return_word(code, 1);
}

/*
 * A callback that ends its process, or leaves a build or a region open for the
 * closing: what it had committed is not sent, and the driver hears of it by its
 * reset alone.
 */
static void
test_fill_abandoned(smlm_unit_t *unit)
{
	static const struct {
		program_t		p;
		smlm_isa_fault_t	fault;
	} each[] = {
		{ { .functions = { fill_and_return, seal_short }, .fills = 1 },
		    SMLM_ISA_FAULT_BOUNDS },
		{ { .functions = { fill_and_return, return_in_append },
		    .fills = 1 }, SMLM_ISA_FAULT_BOUNDS },
		{ { .functions = { fill_and_return, write_past_append },
		    .fills = 1 }, SMLM_ISA_FAULT_BOUNDS },
		{ { .functions = { fill_and_return, raise_count }, .fills = 1 },
		    SMLM_ISA_FAULT_BOUNDS },
		{ { .functions = { fill_and_return, fail }, .fills = 1 },
		    SMLM_ISA_FAULT_OVERFLOW },
		{ { .functions = { fill_and_return, return_in_region },
		    .fills = 1 }, SMLM_ISA_FAULT_REGION_LIMIT },
		{ { .functions = { fill_and_return, return_error_in_region },
		    .fills = 1 }, SMLM_ISA_FAULT_REGION_LIMIT },
	};
	ended_t out;

	lends_room(FIRST, ROOM, LENDS_ONCE);
	for (uint32_t i = 0; i < COUNT(each); i++) {
		run(unit, &each[i].p, &out);
		check_abandoned(unit, &out, FIRST, each[i].fault);
	}
}

/* ------------------------------------------------- which writer is named */

/* An append of two bytes to the writer whose number is that of an opening. */
static uint32_t opening;

static void
append_to_opening(smlm_asm_t *code)
{
	smlm_op_li(code, WRITER, opening);
	smlm_op_li(code, WRITER + 1, 0);
	append(code, 0, 2);
	return_word(code, 0);
}

static void
return_ok(smlm_asm_t *code)
{
	return_word(code, 0);
}

static void
fill_and_append(smlm_asm_t *code)
{
	fill(code, 9, FIRST, OUTER);
	append_to_opening(code);
}

static void
fill_and_fill(smlm_asm_t *code)
{
	fill(code, 4, FIRST, OUTER);
	fill(code, 4, SECOND, INNER);
	smlm_op_ret(code, 4, RESULTS);
}

static void
take_and_append(smlm_asm_t *code)
{
	take(code, 4, SECOND, OUTER);
	smlm_op_ret(code, 4, RESULTS);
}

/*
 * A number names the writer of its own opening while that is open, and nothing
 * behind the close, inside a later fill whose record lies where the first one's
 * did, before any opening, or inside a take, which has no number.
 */
static void
test_fill_names(smlm_unit_t *unit)
{
	static const program_t closed = { .functions = { fill_and_append,
	    return_ok }, .fills = 1 };
	static const program_t later = { .functions = { fill_and_fill, return_ok,
	    append_to_opening }, .fills = 1 };
	static const program_t taken = { .functions = { take_and_append,
	    append_to_opening }, .scopes = 1 };
	ended_t out;

	lends(SECOND, 4);
	lends_room(FIRST, ROOM, LENDS_ONCE);
	lends_room(SECOND, ROOM, LENDS_ONCE);
	opening = 0;
	run(unit, &closed, &out);
	check_bounds(unit, &out);
	check_sent(unit, FIRST, 0, 0);
	check_unwritten(unit, FIRST, 0);

	run(unit, &later, &out);
	check_abandoned(unit, &out, SECOND, SMLM_ISA_FAULT_BOUNDS);
	check_unwritten(unit, FIRST, 0);
	check_unwritten(unit, SECOND, 0);
	opening = 1;
	run(unit, &later, &out);
	check_filled(unit, &out);
	check_sent(unit, FIRST, 0, 0);
	check_sent(unit, SECOND, 0, 2);
	opening = 2;
	run(unit, &later, &out);
	check_abandoned(unit, &out, SECOND, SMLM_ISA_FAULT_BOUNDS);

	opening = 0;
	run(unit, &taken, &out);
	check_abandoned(unit, &out, SECOND, SMLM_ISA_FAULT_BOUNDS);
}

/* Appends to its own writer before and after a fill of the second bus. */
static void
fill_inside(smlm_asm_t *code)
{
	append(code, 0, 2);
	fill(code, 9, SECOND, INNER);
	append(code, 2, 1);
	return_word(code, 0);
}

/* Each of two open writers writes the room of its own device alone. */
static void
test_fill_nested(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { fill_and_return,
	    fill_inside, append_to_opening }, .fills = 2 };
	ended_t out;

	lends_room(FIRST, 3, LENDS_ONCE);
	lends_room(SECOND, ROOM, LENDS_ONCE);
	opening = 1;
	run(unit, &p, &out);
	check_filled(unit, &out);
	check_sent(unit, FIRST, 0, 3);
	check_sent(unit, SECOND, 0, 2);
	check_unwritten(unit, FIRST, 3);
	check_unwritten(unit, SECOND, 2);
}

/* ------------------------------------------------------- what is read */

/* The word of the record at the start of the scratch, told by a take. */
static uint32_t record;

static void
return_record(smlm_asm_t *code)
{
	smlm_op_ret(code, OWNER, 1);
}

static void
take_and_return_record(smlm_asm_t *code)
{
	take(code, 4, FIRST, OUTER);
	smlm_op_ret(code, 5, RESULTS);
}

/* Names what the scope that was opened first lends, as a view of 8 bytes. */
static void
put_view(smlm_asm_t *code)
{
	put_word(code, VIEW, record);
	smlm_op_li(code, VIEW + 1, 0);
	smlm_op_li(code, VIEW + 2, 64);
}

/* Copies the view into the writer, and lets the switch look for the copy. */
static void
copy_view(smlm_asm_t *code)
{
	put_view(code);
	smlm_op_mov(code, LENGTH, VIEW + 2);
	reserve(code);
	smlm_op_putv(code, VIEW);
	smlm_op_seal(code, LENGTH);
	smlm_op_li(code, VALUE, SWITCH);
	smlm_op_device(code, LENGTH, VALUE, SWITCH, 0);
	return_word(code, 0);
}

static void
read_record(smlm_asm_t *code)
{
	append(code, 0, ROOM);
	put_view(code);
	smlm_op_ldw(code, VALUE, VIEW, 8, 0);
	return_word(code, 0);
}

static void
fill_from_take(smlm_asm_t *code)
{
	fill(code, 9, SECOND, INNER);
	smlm_op_ret(code, 9, 1);
}

static void
learn_record(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { take_and_return_record,
	    return_record }, .scopes = 1 };
	ended_t out;

	lends(FIRST, 8);
	run(unit, &p, &out);
	check_returned(unit, &out);
	record = out.slots[0];
}

/*
 * Bytes that one driver lends go into the room of another, and stand nowhere in
 * the engine's memory on the way.
 */
static void
test_fill_copies_nothing(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { take_and_return_record,
	    fill_from_take, copy_view }, .scopes = 1, .fills = 1 };
	ended_t out;

	learn_record(unit);
	lends_room(SECOND, 8, LENDS_ONCE);
	run(unit, &p, &out);
	SMLM_CHECK_EQ(unit, out.end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, copies_found, 0);
	SMLM_CHECK_EQ(unit, drivers[SECOND].sent_bytes, 8);
	for (uint32_t i = 0; i < 8; i++)
		SMLM_CHECK_EQ(unit, drivers[SECOND].sent[i],
		    lent_byte(FIRST, i));
	check_unwritten(unit, SECOND, 8);
}

/* A word that names the writer's record reads neither it nor the room. */
static void
test_room_unread(smlm_unit_t *unit)
{
	static const program_t reads = { .functions = { fill_and_return,
	    read_record }, .fills = 1 };
	static const program_t copies = { .functions = { fill_and_return,
	    copy_view }, .fills = 1 };
	ended_t out;

	learn_record(unit);
	lends_room(FIRST, 8, LENDS_ONCE);
	run(unit, &reads, &out);
	check_abandoned(unit, &out, FIRST, SMLM_ISA_FAULT_BOUNDS);
	run(unit, &copies, &out);
	check_abandoned(unit, &out, FIRST, SMLM_ISA_FAULT_BOUNDS);
}

/* ------------------------------------------------ what a driver answers */

/* Fills the first bus again while its room is lent, and then appends. */
static void
fill_again(smlm_asm_t *code)
{
	append(code, 0, 4);
	fill(code, 9, FIRST, INNER);
	append(code, 4, 2);
	return_word(code, 0);
}

static void
take_in_fill(smlm_asm_t *code)
{
	take(code, 9, FIRST, INNER);
	return_word(code, 0);
}

static void
fill_in_take(smlm_asm_t *code)
{
	fill(code, 9, FIRST, INNER);
	return_word(code, 0);
}

/*
 * A driver that lends again while it has lent already, bytes or room, ends the
 * process at that opening: no byte of either room moves.
 */
static void
test_second_loan(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { fill_and_return, fill_again,
	    return_ok }, .fills = 2 };
	static const program_t mixed[] = {
		{ .functions = { fill_and_return, take_in_fill, return_ok },
		    .fills = 1, .scopes = 1 },
		{ .functions = { take_and_return_record, fill_in_take,
		    return_ok }, .fills = 1, .scopes = 1 } };
	ended_t out;

	lends(FIRST, 8);
	lends_room(FIRST, ROOM, LENDS_AGAIN);
	for (uint32_t i = 0; i < COUNT(mixed); i++) {
		run(unit, &mixed[i], &out);
		check_abandoned(unit, &out, FIRST, SMLM_ISA_FAULT_BOUNDS);
		SMLM_CHECK_EQ(unit, drivers[FIRST].opened, 2);
	}
	run(unit, &p, &out);
	check_abandoned(unit, &out, FIRST, SMLM_ISA_FAULT_BOUNDS);
	SMLM_CHECK_EQ(unit, drivers[FIRST].opened, 2);
	check_unwritten(unit, FIRST, 4);
}

/* Room at no address ends the process, and of too much the first bytes count. */
static void
test_room_bounds(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { fill_and_return,
	    append_twice }, .fills = 1 };
	ended_t out;

	returned = 0;
	appends[0] = 2;
	appends[1] = 0;
	lends_room(FIRST, ROOM, LENDS_NOWHERE);
	run(unit, &p, &out);
	check_abandoned(unit, &out, FIRST, SMLM_ISA_FAULT_BOUNDS);
	appends[1] = 1;
	lends_room(FIRST, UINT32_MAX, LENDS_ONCE);
	run(unit, &p, &out);
	check_filled(unit, &out);
	check_sent(unit, FIRST, 0, 3);
}

/* Ends the first process inside a fill; the next one names that writer. */
static void
end_or_append(smlm_asm_t *code)
{
	const smlm_label_t again = smlm_asm_label(code);

	smlm_op_li(code, 7, FIRST);
	smlm_op_device(code, 4, 7, FIRST, BUS_ALL);
	smlm_op_jnz(code, 4, again);
	fill(code, 9, FIRST, OUTER);
	smlm_asm_place(code, again);
	append_to_opening(code);
}

/* Ends the first process inside a fill; the next one's own is number 0 too. */
static void
end_or_fill(smlm_asm_t *code)
{
	const smlm_label_t again = smlm_asm_label(code);

	smlm_op_li(code, 7, FIRST);
	smlm_op_device(code, 4, 7, FIRST, BUS_ALL);
	smlm_op_jnz(code, 4, again);
	fill(code, 9, FIRST, OUTER);
	smlm_asm_place(code, again);
	fill(code, 9, FIRST, INNER);
	smlm_op_ret(code, 9, 1);
}

/* What a process had written, and its writer's number, end with it. */
static void
test_fill_restarts(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { end_or_append, fail },
	    .fills = 1, .restarts = 1 };
	static const program_t numbered = { .functions = { end_or_fill, fail,
	    append_to_opening }, .fills = 1, .restarts = 1 };
	ended_t out;

	lends_room(FIRST, ROOM, LENDS_ONCE);
	opening = 0;
	run(unit, &p, &out);
	check_bounds(unit, &out);
	SMLM_CHECK(unit, drivers[FIRST].opened == 1 &&
	    drivers[FIRST].closed == 0 && drivers[FIRST].resets == 2 &&
	    drivers[FIRST].sent_bytes == UINT32_MAX);
	check_unwritten(unit, FIRST, 2);

	run(unit, &numbered, &out);
	SMLM_CHECK_EQ(unit, out.end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK(unit, drivers[FIRST].opened == 2 &&
	    drivers[FIRST].closed == 1);
	check_sent(unit, FIRST, 0, 2);
}

/*
 * A driver that declines writes its status and its callback never runs; and
 * without room for the writer's record no driver is asked.
 */
static void
test_fill_unopened(smlm_unit_t *unit)
{
	static const program_t p = { .functions = { fill_and_return, fail },
	    .fills = 1 };
	static const program_t narrow = { .functions = { fill_and_return, fail },
	    .scopes = 1 };
	ended_t out;

	lends_room(FIRST, ROOM, DECLINES);
	run(unit, &p, &out);
	SMLM_CHECK_EQ(unit, out.end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, out.slots[0], 1);
	lends_room(FIRST, ROOM, LENDS_ONCE);
	run(unit, &narrow, &out);
	check_abandoned(unit, &out, FIRST, SMLM_ISA_FAULT_REGION_LIMIT);
	SMLM_CHECK_EQ(unit, drivers[FIRST].opened, 0);
}

/* A board whose driver lacks a function of its fill is refused. */
static void
test_fill_functions(smlm_unit_t *unit)
{
	for (uint32_t i = 0; i < 4; i++) {
		smlm_scope_t scopes[BUS_OPERATIONS];
		smlm_device_t own[DEVICES];
		smlm_board_t bad = board;
		smlm_config_t cfg = { .apps = 1, .normal_bytes = 1u << 15,
		    .kinds = sample_kinds, .kind_count = SAMPLE_KINDS,
		    .board = &bad };
		smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

		memcpy(scopes, sample_scopes, sizeof(scopes));
		memcpy(own, devices, sizeof(own));
		own[FIRST].scopes = scopes;
		bad.devices = own;
		if (i == 1)
			scopes[BUS_FILL].open = NULL;
		else if (i == 2)
			scopes[BUS_FILL].close = NULL;
		else if (i == 3)
			scopes[BUS_FILL].discard = NULL;
		SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg),
		    i == 0 ? SMLM_OK : SMLM_ERR_CONFIG);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_fill_counts),
	SMLM_UNIT_CASE(test_fill_discards),
	SMLM_UNIT_CASE(test_fill_truncates),
	SMLM_UNIT_CASE(test_fill_abandoned),
	SMLM_UNIT_CASE(test_fill_names),
	SMLM_UNIT_CASE(test_fill_nested),
	SMLM_UNIT_CASE(test_fill_copies_nothing),
	SMLM_UNIT_CASE(test_room_unread),
	SMLM_UNIT_CASE(test_second_loan),
	SMLM_UNIT_CASE(test_room_bounds),
	SMLM_UNIT_CASE(test_fill_restarts),
	SMLM_UNIT_CASE(test_fill_unopened),
	SMLM_UNIT_CASE(test_fill_functions),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
