/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the images of the bench tracer's tests to a directory:
 *
 *	traced_images DIRECTORY
 *
 * Each is a few instructions whose steps in one class of avoidable work are
 * counted by hand.  A comment names each step of the class; the test of
 * tools/avoidable-work holds the counts.  Function 0 is entered, function 1
 * is the one that it calls, where it does, and an object is a cell of two
 * words of no reference.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "container_samples.h"
#include "vectors.h"

#define	TOOL	"traced_images"

/* The shapes of an image: the cells, and arrays of elements of six words. */
#define	PAIR		SMLM_IMAGE_BUILTIN_SHAPES
#define	WIDE		(PAIR + 1)
#define	WIDE_WORDS	6

/* The last slot of every function, and the record of a call it makes. */
#define	LAST_SLOT	19
#define	RECORD		16

typedef struct {
	smlm_asm_t	code;
	uint32_t	callee;		/* where function 1 starts; 0: none */
} program_t;

/* Slot a becomes a new cell of slots b and b + 1. */
static void
cell(smlm_asm_t *p, uint32_t a, uint32_t b)
{
	smlm_op_reserve(p, 3);
	smlm_op_alloc(p, a, b, PAIR);
}

/* The next instruction starts function 1. */
static void
callee(program_t *program)
{
	program->callee = smlm_asm_next_pc(&program->code);
}

/*
 * Dead are seven steps: two constants, the sum that reads one of them and
 * the sum that reads that sum; and the first store, of the same bits as
 * the second, with its constant.
 */
static void
dead(program_t *program)
{
	smlm_asm_t *p = &program->code;

	smlm_op_li(p, 0, 5);		/* dead: a dead sum reads it */
	smlm_op_li(p, 1, 6);		/* dead: a dead sum reads it */
	smlm_op_li(p, 2, 7);		/* dead: a dead sum reads it */
	smlm_op_addo(p, 1, 0);		/* dead: a dead sum reads it */
	smlm_op_addo(p, 2, 1);		/* dead */
	smlm_op_li(p, 4, 1);		/* dead: a dead store reads it */
	smlm_op_li(p, 5, 1);
	cell(p, 3, 4);
	smlm_op_stf(p, 4, 3, PAIR, 0);	/* dead: overwritten unread */
	smlm_op_stf(p, 5, 3, PAIR, 0);
	smlm_op_ldf(p, 0, 3, PAIR, 0);
	smlm_op_ret(p, 0, 1);
}

/*
 * Known are three steps.  The callee stores to the field, so that the load
 * after the call is not, though the callee put the old value back.
 */
static void
known(program_t *program)
{
	smlm_asm_t *p = &program->code;

	smlm_op_li(p, 0, 3);
	smlm_op_li(p, 1, 4);
	smlm_op_addo(p, 0, 1);
	smlm_op_mov(p, 3, 0);
	smlm_op_addo(p, 3, 0);
	smlm_op_mov(p, 4, 0);
	smlm_op_addo(p, 4, 0);		/* known: the sum before */
	cell(p, 2, 0);
	smlm_op_ldf(p, 5, 2, PAIR, 0);	/* known: the cell was made of it */
	smlm_op_ldf(p, 6, 2, PAIR, 0);	/* known */
	smlm_op_mov(p, RECORD + 1, 2);
	smlm_op_call(p, RECORD, 1);
	smlm_op_ldf(p, 7, 2, PAIR, 0);
	smlm_op_ret(p, 7, 1);
	callee(program);
	smlm_op_li(p, 1, 9);
	smlm_op_ldf(p, 2, 0, PAIR, 0);
	smlm_op_stf(p, 1, 0, PAIR, 0);
	smlm_op_stf(p, 2, 0, PAIR, 0);
	smlm_op_ret(p, 0, 0);
}

/*
 * Settled are three steps: a test of a constant, and the second test of
 * each value of slot 0 but the last, which the first test sends away.
 */
static void
settled(program_t *program)
{
	smlm_asm_t *p = &program->code;
	const smlm_label_t end = smlm_asm_label(p);
	smlm_label_t loop;

	smlm_op_li(p, 2, 0);
	smlm_op_jeqi(p, 2, 1, end);	/* settled */
	smlm_op_li(p, 0, 0);
	smlm_op_li(p, 1, 1);
	smlm_op_addo(p, 0, 1);
	loop = smlm_asm_here(p);
	smlm_op_jeqi(p, 0, 3, end);
	smlm_op_jeqi(p, 0, 3, end);	/* settled, twice */
	smlm_op_addo(p, 0, 1);
	smlm_op_jmp(p, loop);
	smlm_asm_place(p, end);
	smlm_op_ret(p, 0, 1);
}

/*
 * Tested again are four steps: the second field of the first cell in the
 * first round, and all three loads in the second round.
 */
static void
tested(program_t *program)
{
	smlm_asm_t *p = &program->code;
	smlm_label_t loop;

	smlm_op_li(p, 0, 3);
	smlm_op_li(p, 1, 4);
	cell(p, RECORD + 1, 0);
	cell(p, RECORD + 2, 0);
	smlm_op_call(p, RECORD, 1);
	smlm_op_li(p, 0, 0);
	smlm_op_ret(p, 0, 1);
	callee(program);
	smlm_op_li(p, 5, 2);
	smlm_op_li(p, 6, 1);
	loop = smlm_asm_here(p);
	smlm_op_ldf(p, 2, 0, PAIR, 0);	/* tested in the second round */
	smlm_op_ldf(p, 3, 0, PAIR, 1);	/* tested in both */
	smlm_op_ldf(p, 4, 1, PAIR, 0);	/* tested in the second round */
	smlm_op_sub(p, 5, 6);
	smlm_op_jnz(p, 5, loop);
	smlm_op_ret(p, 0, 0);
}

/*
 * Constants again are two steps: the loop's, in its second and third round.
 * The callee loads the same one, once in each of its calls.
 */
static void
constant(program_t *program)
{
	smlm_asm_t *p = &program->code;
	smlm_label_t loop;

	smlm_op_li(p, 5, 3);
	loop = smlm_asm_here(p);
	smlm_op_li(p, 1, 1);		/* again, twice */
	smlm_op_call(p, RECORD, 1);
	smlm_op_sub(p, 5, 1);
	smlm_op_jnz(p, 5, loop);
	smlm_op_ret(p, 5, 1);
	callee(program);
	smlm_op_li(p, 0, 1);
	smlm_op_ret(p, 0, 0);
}

/* Known are both loads of the element: the array was made of its words. */
static void
wide(program_t *program)
{
	smlm_asm_t *p = &program->code;
	const uint32_t element = WIDE_WORDS;

	smlm_op_li(p, 0, 1);
	for (uint32_t i = 1; i <= element; i++)
		smlm_op_li(p, i, i + 1);
	smlm_op_allocn(p, 7, 0, WIDE);
	smlm_op_li(p, 8, 0);
	smlm_op_lde(p, 0, 7, WIDE, 8);	/* known */
	smlm_op_lde(p, 9, 7, WIDE, 8);	/* known */
	smlm_op_ret(p, 9 + element - 1, 1);
}

/*
 * A loop reads an array of three elements twice.  Known are two steps, the
 * loads of its first two rounds, which see the array made; no round of the
 * second reading is near the one that read its element before.
 */
static void
near(program_t *program)
{
	smlm_asm_t *p = &program->code;
	const uint32_t count = WIDE_WORDS + 1, index = count + 2;
	smlm_label_t loop;

	smlm_op_li(p, 0, 3);
	for (uint32_t i = 1; i < count; i++)
		smlm_op_li(p, i, i + 1);
	smlm_op_allocn(p, count, 0, WIDE);
	smlm_op_li(p, count + 1, 2 * 3);
	smlm_op_li(p, count + 3, 1);
	loop = smlm_asm_here(p);
	smlm_op_mov(p, index, count + 1);
	smlm_op_rem(p, index, 0);
	smlm_op_lde(p, 1, count, WIDE, index);	/* known, twice */
	smlm_op_sub(p, count + 1, count + 3);
	smlm_op_jnz(p, count + 1, loop);
	smlm_op_ret(p, 1, 1);
}

/*
 * Equal constants are not one value where they come from memory: of the
 * callee's sums and tests of two words that hold 0, only what repeats the
 * same word is known or settled, and its constant is loaded once.
 */
static void
equals(program_t *program)
{
	smlm_asm_t *p = &program->code;
	const smlm_label_t end = smlm_asm_label(p);

	smlm_op_li(p, 0, 0);
	smlm_op_li(p, 1, 0);		/* constant again */
	smlm_op_fits64(p, 0, 8);	/* settled */
	cell(p, RECORD + 1, 0);
	smlm_op_call(p, RECORD, 1);
	smlm_op_li(p, 0, 7);
	smlm_op_ret(p, 0, 1);
	callee(program);
	smlm_op_ldf(p, 1, 0, PAIR, 0);
	smlm_op_ldf(p, 2, 0, PAIR, 1);
	smlm_op_ldf(p, 3, 0, PAIR, 0);	/* known */
	smlm_op_jeqi(p, 1, 1, end);
	smlm_op_jeqi(p, 2, 1, end);
	smlm_op_jeqi(p, 3, 1, end);	/* settled */
	smlm_op_addoi(p, 1, 1, 3);
	smlm_op_addoi(p, 2, 2, 3);
	smlm_op_addoi(p, 3, 3, 3);	/* known */
	smlm_op_li(p, 4, 0);
	smlm_asm_place(p, end);
	smlm_op_ret(p, 0, 0);
}

/*
 * Of two constants added to fields the first is needed and the second dead,
 * whose field and slot nothing reads, and with it the constant that filled its
 * field; the load of the first sum is known.
 */
static void
sums(program_t *program)
{
	smlm_asm_t *p = &program->code;

	smlm_op_li(p, 0, 3);
	smlm_op_li(p, 1, 4);			/* dead: a dead step reads it */
	cell(p, 2, 0);
	smlm_op_addof(p, 5, 2, PAIR, 0, 1);
	smlm_op_addof(p, 7, 2, PAIR, 1, -1);	/* dead */
	smlm_op_ldf(p, 6, 2, PAIR, 0);		/* known: the sum */
	smlm_op_ret(p, 6, 1);
}

/*
 * Each of two rounds makes a cell in a region of its own, at one address, and
 * both loads of a round are known.
 */
static void
regions(program_t *program)
{
	smlm_asm_t *p = &program->code;
	smlm_label_t loop;

	smlm_op_li(p, 0, 3);
	smlm_op_li(p, 1, 4);
	smlm_op_li(p, 5, 2);
	smlm_op_li(p, 6, 1);
	loop = smlm_asm_here(p);
	smlm_op_li(p, 2, 64);
	smlm_op_enter(p, 2);
	smlm_op_allocr(p, 3, 0, PAIR);
	smlm_op_ldf(p, 4, 3, PAIR, 0);
	smlm_op_stf(p, 1, 3, PAIR, 0);
	smlm_op_ldf(p, 4, 3, PAIR, 0);
	smlm_op_leave(p);
	smlm_op_sub(p, 5, 6);
	smlm_op_jnz(p, 5, loop);
	smlm_op_ret(p, 4, 1);
}

static void
put_le(uint8_t *at, uint32_t value)
{
	for (int i = 0; i < 4; i++)
		at[i] = (uint8_t)(value >> 8 * i);
}

/* Writes the image of the program that write_code writes; false if it fails. */
static bool
write_program(const char *dir, const char *name,
    void (*write_code)(program_t *))
{
	program_t program = { .callee = 0 };
	uint8_t image[SMLM_SAMPLE_MAX], table[8], shapes[24];
	char path[1024];
	smlm_sample_t sample;
	uint32_t bytes;
	size_t size;
	FILE *out;
	bool written;
	int n;

	write_code(&program);
	bytes = smlm_asm_finish(&program.code);
	put_le(table, LAST_SLOT << 24);
	put_le(table + 4, program.callee | LAST_SLOT << 24);
	/* The shapes: their count, each kind and slots, and one bitmap. */
	put_le(shapes, 2);
	put_le(shapes + 4, SMLM_IMAGE_SHAPE_KIND_CELL);
	put_le(shapes + 8, 2);
	put_le(shapes + 12, SMLM_IMAGE_SHAPE_KIND_ARRAY);
	put_le(shapes + 16, WIDE_WORDS);
	put_le(shapes + 20, 0);
	sample = smlm_sample_image(program.code.bytes, bytes, table,
	    program.callee == 0 ? 4 : sizeof(table), shapes, sizeof(shapes),
	    NULL, 0);
	size = smlm_sample_encode(&sample, image);

	n = snprintf(path, sizeof(path), "%s/%s.img", dir, name);
	if (n < 0 || (size_t)n >= sizeof(path))
		return (false);
	out = fopen(path, "wb");
	if (out == NULL)
		return (false);
	written = fwrite(image, 1, size, out) == size;
	return (fclose(out) == 0 && written);
}

int
main(int argc, char *argv[])
{
	static const struct {
		const char	*name;
		void		(*write_code)(program_t *);
	} programs[] = {
		{ "dead", dead },
		{ "known", known },
		{ "settled", settled },
		{ "tested", tested },
		{ "constant", constant },
		{ "wide", wide },
		{ "near", near },
		{ "equals", equals },
		{ "regions", regions },
		{ "sums", sums },
	};

	if (argc != 2) {
		fputs("usage: " TOOL " DIRECTORY\n", stderr);
		return (1);
	}
	for (size_t i = 0; i < sizeof(programs) / sizeof(programs[0]); i++)
		if (!write_program(argv[1], programs[i].name,
		    programs[i].write_code)) {
			fprintf(stderr, TOOL ": cannot write %s\n",
			    programs[i].name);
			return (1);
		}
	return (0);
}
