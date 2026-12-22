/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A hand-assembled loop of three steps, for a test that times the
 * interpreter: the program's bytes, its function table and its result.
 * Included by one source of a test firmware.
 */

#ifndef SMLM_TEST_LOOP_PROGRAM_H
#define SMLM_TEST_LOOP_PROGRAM_H

#include <stdint.h>

#include "smlm_isa.h"

enum {
	/* The loop's rounds. */
	ROUNDS = 10000,
	/* Three steps before the loop, three each round, and the HALT. */
	DISPATCHES = 3 + 3 * ROUNDS + 1,
	CODE_BYTES = 22,
	CODE_UNITS = CODE_BYTES / 2,
	SLOTS = 3,
};

/* One code unit, low byte first: the opcode and its two slot operands. */
#define	UNIT(opcode, a, b)	(uint8_t)((a) << 4 | (b)), (opcode)
#define	VALUE(value)		(uint8_t)(value), (uint8_t)((value) >> 8)

/*
 * The sum of the numbers from ROUNDS down to 1, modulo 2^32:
 *         LI r0,ROUNDS; LI r1,0; LI r2,1
 *   loop: ADD r1,r0; SUB r0,r2; JNZ r0,loop
 *         HALT r1
 */
static const uint8_t code_rram[CODE_BYTES] = {
	UNIT(SMLM_ISA_OPCODE_LI, 0, 0), VALUE(ROUNDS),
	UNIT(SMLM_ISA_OPCODE_LI, 1, 0), VALUE(0),
	UNIT(SMLM_ISA_OPCODE_LI, 2, 0), VALUE(1),
	UNIT(SMLM_ISA_OPCODE_ADD, 1, 0),
	UNIT(SMLM_ISA_OPCODE_SUB, 0, 2),
	UNIT(SMLM_ISA_OPCODE_JNZ, 0, 0), VALUE(-4),
	UNIT(SMLM_ISA_OPCODE_HALT, 1, 0),
};
static const uint32_t sum = (uint32_t)ROUNDS * (ROUNDS + 1) / 2;

/* The function table: one function, its entry at 0 and its last slot. */
static const uint8_t table[] = { 0, 0, 0, SLOTS - 1 };

#undef UNIT
#undef VALUE

#endif /* SMLM_TEST_LOOP_PROGRAM_H */
