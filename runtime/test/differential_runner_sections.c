/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes, into the directory its first argument names, the sections that the
 * differential runner's tests at its cap on fuel run:
 *
 *	functions  the function table of either program: function 0, a leaf
 *	           whose frame is the words it returns, and function 1, the
 *	           program's main
 *	at_cap     the code of a program that ends having spent exactly the
 *	           fuel its second argument gives, and returns 0
 *	past_cap   that code with a step of one fuel more before its loop
 *	empty      a section of no bytes
 *
 * Exits 0 when all are written, 1 otherwise, with a diagnostic.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "assembly.h"
#include "smlm_isa.h"

#define	TOOL	"differential_runner_sections"

/*
 * The words the leaf returns, which make its RET a step of the highest
 * price, so the fuel is spent in few steps; and the calls of it in one
 * round of the loop, for rounds of so much fuel that their count fits an LI.
 */
#define	LEAF_WORDS	13
#define	LOOP_CALLS	4

/* The program that spends a given fuel, and the entry of its function main. */
typedef struct code {
	smlm_asm_t	program;
	uint32_t	main;
} code_t;

static bool	program(uint32_t fuel, uint32_t more, code_t *c);
static bool	write_section(const char *dir, const char *name,
    const uint8_t *bytes, size_t size);

int
main(int argc, char *argv[])
{
	/* The entry of each, then its last slot. */
	/* The function table: each function's entry, then its last slot. */
	uint8_t functions[] = {
		0, 0, 0, LEAF_WORDS - 1, 0, 0, 0, 2 + LEAF_WORDS,
	};
	code_t at, past;
	unsigned long fuel;

	if (argc != 3) {
		fputs("usage: " TOOL " DIRECTORY FUEL\n", stderr);
		return (1);
	}
	fuel = strtoul(argv[2], NULL, 10);
	if (fuel > UINT32_MAX || !program((uint32_t)fuel, 0, &at) ||
	    !program((uint32_t)fuel, 1, &past)) {
		fputs(TOOL ": no program spends that fuel\n", stderr);
		return (1);
	}
	functions[4] = (uint8_t)at.main;
	return (write_section(argv[1], "functions", functions,
	    sizeof(functions)) &&
	    write_section(argv[1], "at_cap", at.program.bytes,
	    at.program.size) &&
	    write_section(argv[1], "past_cap", past.program.bytes,
	    past.program.size) &&
	    write_section(argv[1], "empty", NULL, 0) ? 0 : 1);
}

/* The fuel of a step of op whose count is words. */
static uint32_t
cost(smlm_isa_opcode_t op, uint32_t words)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return ((uint32_t)info.cost +
	    (info.pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT ? words : 0));
}

/*
 * The program that spends fuel, and more on NOPs beside that:
 *	leaf: RET r0,LEAF_WORDS
 *	main: LI r0,rounds; LI r1,1; NOPs
 *	loop: SUB r0,r1; CALL r2,leaf, LOOP_CALLS times; JNZ r0,loop
 *	      RET r0,1
 * The NOPs, of one fuel each, spend what whole rounds leave.  False when a
 * NOP costs otherwise, no count of rounds that an LI holds gives fuel, or
 * the NOPs do not fit.
 */
static bool
program(uint32_t fuel, uint32_t more, code_t *c)
{
	const uint32_t ends = 2 * cost(SMLM_ISA_OPCODE_LI, 0) +
	    cost(SMLM_ISA_OPCODE_RET, 1);
	const uint32_t round = cost(SMLM_ISA_OPCODE_SUB, 0) +
	    LOOP_CALLS * (cost(SMLM_ISA_OPCODE_CALL, 0) +
	    cost(SMLM_ISA_OPCODE_RET, LEAF_WORDS)) +
	    cost(SMLM_ISA_OPCODE_JNZ, 0);
	smlm_asm_t *p = &c->program;
	smlm_label_t loop;
	uint32_t rounds;

	if (fuel < ends + round || cost(SMLM_ISA_OPCODE_NOP, 0) != 1 ||
	    round > SMLM_ASM_BYTES / SMLM_ISA_CODE_UNIT_BYTES / 2)
		return (false);
	rounds = (fuel - ends) / round;
	if (rounds > INT16_MAX)
		return (false);
	*c = (code_t){ .main = 0 };
	smlm_op_ret(p, 0, LEAF_WORDS);
	c->main = smlm_asm_next_pc(p);
	smlm_op_li(p, 0, rounds);
	smlm_op_li(p, 1, 1);
	for (uint32_t i = (fuel - ends) % round + more; i > 0; i--)
		smlm_op_nop(p);
	loop = smlm_asm_here(p);
	smlm_op_sub(p, 0, 1);
	for (int i = 0; i < LOOP_CALLS; i++)
		smlm_op_call(p, 2, 0);
	smlm_op_jnz(p, 0, loop);
	smlm_op_ret(p, 0, 1);
	(void)smlm_asm_finish(p);
	return (true);
}

/* Writes size bytes to the file name in dir. */
static bool
write_section(const char *dir, const char *name, const uint8_t *bytes,
    size_t size)
{
	char path[1024];
	FILE *out;
	bool written;
	int n;

	n = snprintf(path, sizeof(path), "%s/%s", dir, name);
	if (n < 0 || (size_t)n >= sizeof(path)) {
		fputs(TOOL ": the path is too long\n", stderr);
		return (false);
	}
	out = fopen(path, "wb");
	written = out != NULL && (size == 0 ||
	    fwrite(bytes, 1, size, out) == size);
	if ((out != NULL && fclose(out) != 0) || !written) {
		fprintf(stderr, TOOL ": cannot write %s\n", name);
		return (false);
	}
	return (true);
}
