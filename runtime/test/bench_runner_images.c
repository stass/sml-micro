/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the images the bench runner's tests run, into the directory its
 * one argument names:
 *
 *	returns.img    an app whose main is the process "yield" of the
 *	               instruction set's vectors as an app, which yields
 *	               once and returns 42
 *	starts.img     an app whose instructions start a known number of times
 *	               and which ends in a fault (starts_image)
 *	malformed.img  the container fuzz target's first forbidden seed,
 *	               which the container reader refuses
 *
 * Exits 0 when all are written, 1 otherwise, with a diagnostic.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "container_samples.h"
#include "vectors.h"

#define	TOOL	"bench_runner_images"

/* The rounds of the loop, more than one turn's fuel pays for. */
#define	STARTS_ROUNDS		3000

/*
 *	main: LI r0,3000        once
 *	      LI r1,0           once
 *	      LI r2,1           once
 *	loop: CALL r4,leaf      3000 times
 *	      SUB r0,r2         3000 times
 *	      MOV r16,r0        3000 times, a prefix and its instruction
 *	      JNZ r0,loop       3000 times, not taken by the last
 *	      JNZ r1,end        once, not taken
 *	      YIELD             once
 *	      DIVU r2,r1        once: divides by zero, which faults
 *	end:  RET r0,1          never
 *	leaf: RET 0             3000 times
 */
static size_t
starts_image(uint8_t *image)
{
	/* The ID of the function leaf. */
	enum { LEAF = 1 };
	/* The function table: the entry of each, then its last slot. */
	uint8_t table[] = { 0, 0, 0, 16, 0, 0, 0, 0 };
	smlm_asm_t p = { .size = 0 };
	const smlm_label_t end = smlm_asm_label(&p);
	smlm_label_t leaf, loop;

	smlm_op_li(&p, 0, STARTS_ROUNDS);
	smlm_op_li(&p, 1, 0);
	smlm_op_li(&p, 2, 1);
	loop = smlm_asm_here(&p);
	smlm_op_call(&p, 4, LEAF);
	smlm_op_sub(&p, 0, 2);
	smlm_op_mov(&p, 16, 0);
	smlm_op_jnz(&p, 0, loop);
	smlm_op_jnz(&p, 1, end);
	smlm_op_yield(&p);
	smlm_op_divu(&p, 2, 1);
	smlm_asm_place(&p, end);
	smlm_op_ret(&p, 0, 1);
	leaf = smlm_asm_here(&p);
	smlm_op_ret(&p, 0, 0);
	table[4 * LEAF] = (uint8_t)smlm_asm_pc(&p, leaf);
	return (smlm_sample_program(p.bytes, smlm_asm_finish(&p), table,
	    sizeof(table), image));
}

static bool	write_image(const char *dir, const char *name,
    const uint8_t *bytes, size_t size);

int
main(int argc, char *argv[])
{
	const smlm_named_sample_t *samples;
	uint8_t image[SMLM_SAMPLE_MAX];
	smlm_asm_t yield = { .size = 0 };
	smlm_vector_t v;
	size_t count, i, size;

	if (argc != 2) {
		fputs("usage: " TOOL " DIRECTORY\n", stderr);
		return (1);
	}
	v = smlm_vector_yield_app(&yield, 42);
	size = smlm_sample_program(v.code, v.code_bytes, v.table,
	    v.table_bytes, image);
	if (size == 0 || !write_image(argv[1], "returns.img", image, size))
		return (1);

	size = starts_image(image);
	if (size == 0 || !write_image(argv[1], "starts.img", image, size))
		return (1);

	/* The bases come first, then the forbidden samples. */
	samples = smlm_samples(&count);
	for (i = 0; i < count; i++)
		if (samples[i].rule != SMLM_CONTAINER_ACCEPTED)
			break;
	if (i == count) {
		fputs(TOOL ": no forbidden container sample\n", stderr);
		return (1);
	}
	size = smlm_sample_encode(&samples[i].sample, image);
	if (!write_image(argv[1], "malformed.img", image, size))
		return (1);
	return (0);
}

/* Writes size bytes to the file name in dir. */
static bool
write_image(const char *dir, const char *name, const uint8_t *bytes,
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
	if (out == NULL) {
		fprintf(stderr, TOOL ": cannot write %s\n", name);
		return (false);
	}
	written = fwrite(bytes, 1, size, out) == size;
	if (fclose(out) != 0 || !written) {
		fprintf(stderr, TOOL ": cannot write %s\n", name);
		return (false);
	}
	return (true);
}
