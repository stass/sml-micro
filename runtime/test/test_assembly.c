/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Programs written by hand (assembly.h): the code of samples of spec/isa,
 * among them an instruction of each trailing kind, a branch each way and
 * operands beyond 15, equals the code that the specification states; and
 * each mistake stops the program with its message.
 */

#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#include "assembly.h"
#include "smlm_loop.h"
#include "unit.h"
#include "vectors.h"

/* A branch back, to a label placed before it. */
static void
test_golden(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	smlm_label_t loop, end;

	smlm_op_li(&p, 0, 3);
	smlm_op_li(&p, 1, 0);
	smlm_op_li(&p, 2, 1);
	loop = smlm_asm_here(&p);
	smlm_op_add(&p, 1, 0);
	smlm_op_sub(&p, 0, 2);
	smlm_op_jnz(&p, 0, loop);
	end = smlm_asm_here(&p);
	smlm_op_halt(&p, 1);
	SMLM_CHECK(unit, smlm_vector_is("isa/golden/golden", &p));
	/* The sample's own numbers: ADD at 12 and HALT at 22. */
	SMLM_CHECK(unit, smlm_asm_pc(&p, loop) == 12 && smlm_asm_pc(&p, end) == 22);
}

/* A branch forward, to a label placed after it, and wide operands. */
static void
test_wide(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };
	smlm_label_t past = smlm_asm_label(&p);

	smlm_op_li(&p, 255, 5);
	smlm_op_mov(&p, 200, 255);
	smlm_op_add(&p, 16, 200);
	smlm_op_jnz(&p, 16, past);
	smlm_op_nop(&p);
	smlm_asm_place(&p, past);
	smlm_op_halt(&p, 16);
	SMLM_CHECK(unit, smlm_vector_is("isa/wide_frame/wide_frame", &p));
}

/* The trailing kinds of a shape: alone, with a field, with an index. */
static void
test_shapes(smlm_unit_t *unit)
{
	smlm_asm_t fields = { .size = 0 }, elements = { .size = 0 };

	smlm_op_tag(&fields, 0, 1);
	smlm_op_ldf(&fields, 0, 1, 4, 1);
	smlm_op_stf(&fields, 0, 1, 5, 0);
	smlm_op_len(&fields, 0, 1, 7);
	smlm_op_len(&fields, 0, 1, 8);
	smlm_op_ldf(&fields, 0, 1, 9, 0);
	smlm_op_ldf(&fields, 17, 1, 4, 1);
	smlm_op_halt(&fields, 0);
	SMLM_CHECK(unit, smlm_vector_is("isa/fields/fields", &fields));

	smlm_op_lde(&elements, 3, 4, 4, 5);
	smlm_op_ste(&elements, 3, 4, 4, 5);
	smlm_op_lde(&elements, 3, 0, 5, 1);
	smlm_op_lde(&elements, 5, 4, 6, 5);
	smlm_op_ste(&elements, 5, 4, 6, 5);
	smlm_op_lde(&elements, 0, 4, 7, 5);
	smlm_op_ste(&elements, 0, 4, 7, 5);
	smlm_op_halt(&elements, 0);
	smlm_op_lde(&elements, 17, 18, 4, 19);
	smlm_op_halt(&elements, 0);
	SMLM_CHECK(unit, smlm_vector_is("isa/elements/elements", &elements));
}

/* The trailing kinds of a message descriptor and of a window. */
static void
test_descriptors_and_windows(smlm_unit_t *unit)
{
	static const uint32_t owners[] = { 0x0000, 0x0014, 0x0004 };
	smlm_asm_t messages = { .size = 0 }, windows = { .size = 0 };

	smlm_op_send(&messages, 2, 4, 0);
	smlm_op_sends(&messages, 4, 2, 3);
	smlm_op_nop(&messages);
	smlm_op_send(&messages, 0, 0, 2);
	smlm_op_self(&messages, 3);
	smlm_op_whereis(&messages, 2, 0);
	smlm_op_halt(&messages, 0);
	smlm_op_recv(&messages, 0, 0);
	smlm_op_recvr(&messages, 0, 0);
	smlm_op_halt(&messages, 0);
	smlm_op_recv(&messages, 244, 1);
	smlm_op_halt(&messages, 0);
	smlm_op_reserve(&messages, 18);
	smlm_op_recv(&messages, 0, 3);
	smlm_op_halt(&messages, 0);
	SMLM_CHECK(unit, smlm_vector_is("isa/messages/messages", &messages));

	for (size_t i = 0; i < sizeof(owners) / sizeof(owners[0]); i++) {
		smlm_op_li(&windows, 1, owners[i]);
		smlm_op_lih(&windows, 1, 0x8000);
		smlm_op_li(&windows, 2, 0);
		smlm_op_ldw(&windows, 0, 1, 8, 0);
		smlm_op_ldw(&windows, 3, 1, 8, 24);
		smlm_op_ldw(&windows, 4, 1, 64, 4);
		smlm_op_add(&windows, 0, 3);
		smlm_op_halt(&windows, 0);
	}
	SMLM_CHECK(unit, smlm_vector_is("isa/window/window", &windows));
}

/* The trailing kind of a function, with a slot and with a slot and a count. */
static void
test_calls(smlm_unit_t *unit)
{
	smlm_asm_t p = { .size = 0 };

	smlm_op_li(&p, 3, 5);				/* function 0 */
	smlm_op_li(&p, 4, 6);
	smlm_op_call(&p, 2, 1);
	smlm_op_ret(&p, 3, 1);
	smlm_op_add(&p, 0, 1);				/* function 1 */
	smlm_op_ret(&p, 0, 1);
	smlm_op_call(&p, 1, 2);				/* function 2 */
	smlm_op_ret(&p, 0, 0);
	smlm_op_li(&p, 2, 7);				/* function 3 */
	smlm_op_li(&p, 3, 8);
	smlm_op_tailcall(&p, 2, 2, 1);
	smlm_op_li(&p, 2, 9);				/* function 4 */
	smlm_op_li(&p, 14, 10);
	smlm_op_tailcall(&p, 2, 13, 5);
	smlm_op_ret(&p, 0, 0);				/* function 5 */
	smlm_op_li(&p, 3, 3);				/* function 6 */
	smlm_op_li(&p, 4, 4);
	smlm_op_call(&p, 2, 3);
	smlm_op_ret(&p, 3, 1);
	smlm_op_call(&p, 1, 0);				/* function 7 */
	smlm_op_mov(&p, 4, 2);
	smlm_op_li(&p, 5, 4);
	smlm_op_call(&p, 3, 8);
	smlm_op_ret(&p, 4, 1);
	smlm_op_add(&p, 1, 0);				/* function 8 */
	smlm_op_ret(&p, 1, 1);
	SMLM_CHECK(unit, smlm_vector_is("isa/calls/calls", &p));
}

static void
wide_slot(smlm_asm_t *p)
{
	smlm_op_mov(p, 0, 256);
}

static void
wide_constant(smlm_asm_t *p)
{
	smlm_op_li(p, 0, 0x10000);
}

static void
wide_index_slot(smlm_asm_t *p)
{
	smlm_op_lde(p, 0, 1, 4, 256);
}

static void
window_of_no_bit(smlm_asm_t *p)
{
	smlm_op_ldw(p, 0, 1, 0, 0);
}

static void
branch_nowhere(smlm_asm_t *p)
{
	smlm_op_jmp(p, smlm_asm_label(p));
	(void)smlm_asm_finish(p);
}

static void
branch_to_no_label(smlm_asm_t *p)
{
	smlm_op_jmp(p, (smlm_label_t){ 0 });
}

static void
label_of_another(smlm_asm_t *p)
{
	smlm_asm_t other = { .size = 0 };

	(void)smlm_asm_here(p);
	(void)smlm_asm_pc(p, smlm_asm_here(&other));
}

static void
code_after_the_finish(smlm_asm_t *p)
{
	(void)smlm_asm_finish(p);
	smlm_op_nop(p);
}

static void
pc_of_no_place(smlm_asm_t *p)
{
	(void)smlm_asm_pc(p, smlm_asm_label(p));
}

static void
two_places(smlm_asm_t *p)
{
	smlm_asm_place(p, smlm_asm_here(p));
}

static void
code_past_the_end(smlm_asm_t *p)
{
	for (uint32_t i = 0; i <= SMLM_ASM_BYTES; i++)
		smlm_op_nop(p);
}

static void
label_past_the_end(smlm_asm_t *p)
{
	for (uint32_t i = 0; i <= SMLM_ASM_LABELS; i++)
		(void)smlm_asm_label(p);
}

static void
branch_past_the_end(smlm_asm_t *p)
{
	const smlm_label_t here = smlm_asm_here(p);

	for (uint32_t i = 0; i <= SMLM_ASM_BRANCHES; i++)
		smlm_op_jmp(p, here);
}

static void
shape_by_value(smlm_asm_t *p)
{
	smlm_op_any(p, SMLM_ISA_OPCODE_LDF, 0, 1, 0, 0,
	    (smlm_label_t){ .number = 0 });
}

static void
number_of_no_opcode(smlm_asm_t *p)
{
	smlm_op_any(p, (smlm_isa_opcode_t)0xFF, 0, 0, 0, 0,
	    (smlm_label_t){ .number = 0 });
}

/* Each mistake, in a process of its own, aborts it with the message. */
static void
test_mistakes(smlm_unit_t *unit)
{
	static const struct {
		void		(*make)(smlm_asm_t *p);
		const char	*message;
	} mistakes[] = {
		{ wide_slot, "MOV: b is 256, at most 255\n" },
		{ wide_constant, "LI: k is 65536, at most 65535\n" },
		{ wide_index_slot, "LDE: slot is 256, at most 255\n" },
		{ window_of_no_bit, "LDW: the width less one is" },
		{ branch_nowhere, "a label has no place" },
		{ branch_to_no_label, "a label is not one of the program's" },
		{ label_of_another, "a label is not one of the program's" },
		{ code_after_the_finish, "the program is finished" },
		{ pc_of_no_place, "a label has no place" },
		{ two_places, "a label has two places" },
		{ code_past_the_end, "too much code" },
		{ label_past_the_end, "too many labels" },
		{ branch_past_the_end, "too many branches" },
		{ shape_by_value, "names a shape, a descriptor or a need" },
		{ number_of_no_opcode, "no such opcode" },
	};

	for (size_t i = 0; i < sizeof(mistakes) / sizeof(mistakes[0]); i++) {
		char said[256] = { 0 };
		size_t length = 0;
		ssize_t got;
		int ends[2], status;
		pid_t child;

		SMLM_CHECK(unit, pipe(ends) == 0);
		(void)fflush(NULL);
		child = fork();
		SMLM_CHECK(unit, child >= 0);
		if (child == 0) {
			smlm_asm_t p = { .size = 0 };

			(void)dup2(ends[1], STDERR_FILENO);
			mistakes[i].make(&p);
			_exit(0);
		}
		(void)close(ends[1]);
		while (length < sizeof(said) - 1 && (got = read(ends[0],
		    said + length, sizeof(said) - 1 - length)) > 0)
			length += (size_t)got;
		(void)close(ends[0]);
		SMLM_CHECK(unit, waitpid(child, &status, 0) == child);
		SMLM_CHECK(unit, WIFSIGNALED(status) &&
		    WTERMSIG(status) == SIGABRT &&
		    strstr(said, mistakes[i].message) != NULL);
	}
}

/* The loop that the build writes as constant data, from the same encoding. */
static void
test_timed_loop(smlm_unit_t *unit)
{
	static const uint8_t built[] = { SMLM_LOOP_CODE };
	smlm_asm_t p = { .size = 0 };
	smlm_label_t loop;

	smlm_op_li(&p, 0, SMLM_LOOP_ROUNDS);
	smlm_op_li(&p, 1, 0);
	smlm_op_li(&p, 2, 1);
	loop = smlm_asm_here(&p);
	smlm_op_add(&p, 1, 0);
	smlm_op_sub(&p, 0, 2);
	smlm_op_jnz(&p, 0, loop);
	smlm_op_halt(&p, 1);
	SMLM_CHECK(unit, smlm_asm_finish(&p) == SMLM_LOOP_BYTES &&
	    sizeof(built) == SMLM_LOOP_BYTES &&
	    memcmp(p.bytes, built, SMLM_LOOP_BYTES) == 0);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_golden),
	SMLM_UNIT_CASE(test_wide),
	SMLM_UNIT_CASE(test_shapes),
	SMLM_UNIT_CASE(test_descriptors_and_windows),
	SMLM_UNIT_CASE(test_calls),
	SMLM_UNIT_CASE(test_timed_loop),
	SMLM_UNIT_CASE(test_mistakes),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
