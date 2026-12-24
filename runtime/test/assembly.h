/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A program written by hand in C (hosted): its code, one instruction after
 * another, and labels for its places.  The instructions are the functions
 * smlm_op_<mnemonic>() of smlm_ops.h, included below, which is generated from
 * the rows of spec/isa and alone knows how an instruction is laid out.
 *
 *	smlm_asm_t p = { .size = 0 };
 *	smlm_label_t past = smlm_asm_label(&p);
 *
 *	smlm_op_jnz(&p, 0, past);
 *	smlm_op_li(&p, 1, 7);
 *	smlm_asm_place(&p, past);
 *	smlm_op_halt(&p, 1);
 *	bytes = smlm_asm_finish(&p);	(of p.bytes, now ready to admit)
 *
 * A mistake in the program stops the test program with a message: an operand
 * wider than its field, a label of another program or one that is branched to
 * or asked for and has no place, an instruction after the program is finished,
 * or more code or labels than the program holds.
 */

#ifndef SMLM_TEST_ASSEMBLY_H
#define SMLM_TEST_ASSEMBLY_H

#include <stdbool.h>
#include <stdint.h>

/* The most bytes of code, labels and branches of one program. */
#define	SMLM_ASM_BYTES		1024
#define	SMLM_ASM_LABELS		32
#define	SMLM_ASM_BRANCHES	32

/* A program being written; begins zeroed, and stays where its labels are made. */
typedef struct smlm_asm smlm_asm_t;

/* A place in the code of one program; zeroed it names none. */
typedef struct smlm_label smlm_label_t;

struct smlm_label {
	const smlm_asm_t	*program;
	uint32_t		 number;
};

/* A branch whose delta, delta_bytes bytes at at, waits for its target. */
typedef struct smlm_asm_branch smlm_asm_branch_t;

struct smlm_asm_branch {
	uint32_t	at;
	uint32_t	delta_bytes;
	uint32_t	from;	/* the byte the delta counts from */
	smlm_label_t	target;
};

struct smlm_asm {
	uint8_t			bytes[SMLM_ASM_BYTES];
	uint32_t		size;
	bool			finished;
	uint32_t		labels;
	uint32_t		branches;
	/* By a label's number less one: whether it has a place, and its byte. */
	bool			placed[SMLM_ASM_LABELS];
	int32_t			places[SMLM_ASM_LABELS];
	smlm_asm_branch_t	branch[SMLM_ASM_BRANCHES];
};

/* A new label, whose place smlm_asm_place() gives. */
smlm_label_t	smlm_asm_label(smlm_asm_t *p);

/* Makes the next instruction the place of label, which has none yet. */
void	smlm_asm_place(smlm_asm_t *p, smlm_label_t label);

/*
 * Gives label a place that no program has, before units before PC 0: a branch
 * to it is malformed on purpose, for a test that admission refuses it.
 */
void	smlm_asm_malformed_place(smlm_asm_t *p, smlm_label_t label,
    uint32_t before);

/* A new label whose place is the next instruction. */
smlm_label_t	smlm_asm_here(smlm_asm_t *p);

/* The PC of label's place. */
uint32_t	smlm_asm_pc(const smlm_asm_t *p, smlm_label_t label);

/* The PC of the next instruction. */
uint32_t	smlm_asm_next_pc(const smlm_asm_t *p);

/*
 * Writes the delta of every branch and returns the bytes of the code, which
 * is p->bytes and takes no instruction after.  Before it admission refuses
 * code that branches: each delta leaves the code.
 */
uint32_t	smlm_asm_finish(smlm_asm_t *p);

/*
 * For smlm_ops.h, and for a test that puts a label inside an instruction, whose
 * bytes it then appends itself.
 */

/* Stops the test program with a message that names mistake. */
_Noreturn void	smlm_asm_stop(const char *mistake);

/* Appends the size low bytes of value, least significant first. */
void	smlm_asm_put(smlm_asm_t *p, uint32_t value, uint32_t size);

/*
 * Appends a branch delta of size bytes, which counts from byte from of the
 * code to target.
 */
void	smlm_asm_put_delta(smlm_asm_t *p, smlm_label_t target, uint32_t from,
    uint32_t size);

/* Stops unless value, the operand what of an instruction op, is at most most. */
void	smlm_asm_fits(const char *op, const char *what, uint32_t value,
    uint32_t most);

#include "smlm_ops.h"	/* the instructions, over what is declared above */

#endif /* !SMLM_TEST_ASSEMBLY_H */
