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

#include "smlm_isa.h"

#define	TOOL	"differential_runner_sections"

/*
 * The words the leaf returns, which make its RET a step of the highest
 * price, so the fuel is spent in few steps; the calls of it in one round of
 * the loop, for rounds of so much fuel that their count fits an LI; and the
 * most units of a program.
 */
#define	LEAF_WORDS	13
#define	LOOP_CALLS	4
#define	UNITS_MAX	256

/* The code of a program under construction and the fuel of its steps. */
typedef struct code {
	uint8_t		bytes[UNITS_MAX * SMLM_ISA_CODE_UNIT_BYTES];
	size_t		size;
	uint32_t	fuel;
} code_t;

static void	put(code_t *c, smlm_isa_opcode_t op, uint32_t a, uint32_t b);
static void	put_value(code_t *c, int32_t value);
static void	put_loop(code_t *c);
static bool	program(uint32_t fuel, uint32_t more, code_t *c);
static bool	write_section(const char *dir, const char *name,
    const uint8_t *bytes, size_t size);

int
main(int argc, char *argv[])
{
	/* The entry of each, then its last slot. */
	static const uint8_t functions[] = {
		0, 0, 0, LEAF_WORDS - 1, 1, 0, 0, 2 + LEAF_WORDS,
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
	return (write_section(argv[1], "functions", functions,
	    sizeof(functions)) &&
	    write_section(argv[1], "at_cap", at.bytes, at.size) &&
	    write_section(argv[1], "past_cap", past.bytes, past.size) &&
	    write_section(argv[1], "empty", NULL, 0) ? 0 : 1);
}

/* Appends the unit of op with its operands, and the fuel of its step. */
static void
put(code_t *c, smlm_isa_opcode_t op, uint32_t a, uint32_t b)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	c->fuel += (uint32_t)info.cost;
	if (info.pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT)
		c->fuel += b;
	c->bytes[c->size++] = (uint8_t)(a << 4 | b);
	c->bytes[c->size++] = (uint8_t)op;
}

/* Appends the trailing unit of a step. */
static void
put_value(code_t *c, int32_t value)
{
	c->bytes[c->size++] = (uint8_t)value;
	c->bytes[c->size++] = (uint8_t)((uint32_t)value >> 8);
}

/* Appends loop: SUB r0,r1; CALL r2,leaf, LOOP_CALLS times; JNZ r0,loop. */
static void
put_loop(code_t *c)
{
	put(c, SMLM_ISA_OPCODE_SUB, 0, 1);
	for (int i = 0; i < LOOP_CALLS; i++) {
		put(c, SMLM_ISA_OPCODE_CALL, 2, 0);
		put_value(c, 0);
	}
	put(c, SMLM_ISA_OPCODE_JNZ, 0, 0);
	put_value(c, -(2 * LOOP_CALLS + 3));
}

/*
 * The program that spends fuel, and more on NOPs beside that:
 *	leaf: RET r0,LEAF_WORDS
 *	main: LI r0,rounds; LI r1,1; NOPs; the loop; RET r0,1
 * The NOPs, of one fuel each, spend what whole rounds leave.  False when a
 * NOP costs otherwise or no count of rounds that an LI holds gives fuel.
 */
static bool
program(uint32_t fuel, uint32_t more, code_t *c)
{
	code_t ends = { .size = 0 }, leaf = { .size = 0 };
	code_t loop = { .size = 0 }, nop = { .size = 0 };
	uint32_t round, rounds;

	put(&ends, SMLM_ISA_OPCODE_LI, 0, 0);
	put(&ends, SMLM_ISA_OPCODE_LI, 1, 0);
	put(&ends, SMLM_ISA_OPCODE_RET, 0, 1);
	put(&nop, SMLM_ISA_OPCODE_NOP, 0, 0);
	put(&leaf, SMLM_ISA_OPCODE_RET, 0, LEAF_WORDS);
	put_loop(&loop);
	round = loop.fuel + LOOP_CALLS * leaf.fuel;
	if (fuel < ends.fuel + round || nop.fuel != 1 || round > UNITS_MAX / 2)
		return (false);
	rounds = (fuel - ends.fuel) / round;
	if (rounds > INT16_MAX)
		return (false);
	*c = leaf;
	put(c, SMLM_ISA_OPCODE_LI, 0, 0);
	put_value(c, (int32_t)rounds);
	put(c, SMLM_ISA_OPCODE_LI, 1, 0);
	put_value(c, 1);
	for (uint32_t i = (fuel - ends.fuel) % round + more; i > 0; i--)
		put(c, SMLM_ISA_OPCODE_NOP, 0, 0);
	put_loop(c);
	put(c, SMLM_ISA_OPCODE_RET, 0, 1);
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
