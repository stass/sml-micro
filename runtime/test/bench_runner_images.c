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
 *	               instruction set's vectors (LI r0,7; YIELD; HALT r0)
 *	               with 7 made 42 and its HALT, which an app may not
 *	               hold, made RET r0,1: it yields once and returns 42
 *	starts.img     an app whose instructions start a known number of times
 *	               and which ends in a fault (starts_code)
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

/* One code unit, low byte first: the opcode and its two operand fields. */
#define	UNIT(opcode, a, b)	(uint8_t)((a) << 4 | (b)), (opcode)
#define	VALUE(value)		(uint8_t)(value), (uint8_t)((value) >> 8)

/* The rounds of the loop, more than one turn's fuel pays for. */
#define	STARTS_ROUNDS		3000

/*
 *	 0  main: LI r0,3000        once
 *	 2        LI r1,0           once
 *	 4        LI r2,1           once
 *	 6  loop: CALL r4,leaf      3000 times
 *	 8        SUB r0,r2         3000 times
 *	 9        WIDE MOV r16,r0   3000 times, a prefix and its instruction
 *	11        JNZ r0,loop       3000 times, not taken by the last
 *	13        JNZ r1,end        once, not taken
 *	15        YIELD             once
 *	16        DIVU r2,r1        once: divides by zero, which faults
 *	17  end:  RET r0,1          never
 *	18  leaf: RET 0             3000 times
 */
static const uint8_t starts_code[] = {
	UNIT(SMLM_ISA_OPCODE_LI, 0, 0), VALUE(STARTS_ROUNDS),
	UNIT(SMLM_ISA_OPCODE_LI, 1, 0), VALUE(0),
	UNIT(SMLM_ISA_OPCODE_LI, 2, 0), VALUE(1),
	UNIT(SMLM_ISA_OPCODE_CALL, 4, 0), VALUE(1),
	UNIT(SMLM_ISA_OPCODE_SUB, 0, 2),
	UNIT(SMLM_ISA_WIDE_PREFIX, 1, 0), UNIT(SMLM_ISA_OPCODE_MOV, 0, 0),
	UNIT(SMLM_ISA_OPCODE_JNZ, 0, 0), VALUE(-7),
	UNIT(SMLM_ISA_OPCODE_JNZ, 1, 0), VALUE(2),
	UNIT(SMLM_ISA_OPCODE_YIELD, 0, 0),
	UNIT(SMLM_ISA_OPCODE_DIVU, 2, 1),
	UNIT(SMLM_ISA_OPCODE_RET, 0, 1),
	UNIT(SMLM_ISA_OPCODE_RET, 0, 0),
};

/* Its function table: each function's entry, then its last slot. */
static const uint8_t starts_table[] = { 0, 0, 0, 16, 18, 0, 0, 0 };

static bool	write_image(const char *dir, const char *name,
    const uint8_t *bytes, size_t size);

int
main(int argc, char *argv[])
{
	const smlm_vector_edit_t edits[] = {
		{ .at = 1, .was = 7, .now = 42 },
		{ .at = 3, .was = 0x0700, .now = 0x2201 },
	};
	const smlm_named_sample_t *samples;
	uint8_t code[SMLM_SAMPLE_MAX], image[SMLM_SAMPLE_MAX];
	const smlm_process_vector_t *yield;
	smlm_vector_t v;
	size_t count, i, size;

	if (argc != 2) {
		fputs("usage: " TOOL " DIRECTORY\n", stderr);
		return (1);
	}
	yield = smlm_process_vector_named("isa/yield/yield");
	if (yield == NULL) {
		fputs(TOOL ": no vector isa/yield/yield\n", stderr);
		return (1);
	}
	v = smlm_vector_edited(yield->program, code, sizeof(code), edits, 2);
	size = smlm_sample_program(v.code, v.code_bytes, v.table,
	    v.table_bytes, image);
	if (size == 0 || !write_image(argv[1], "returns.img", image, size))
		return (1);

	size = smlm_sample_program(starts_code, sizeof(starts_code),
	    starts_table, sizeof(starts_table), image);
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
