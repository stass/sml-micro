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

#include "lending_bus.h"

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
