/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "fuzz_seeds.h"

/*
 * The schedule of every seed: quanta of 2, 1, 0 and MAXSTEP in turn, so
 * that a step of price 2 runs out of fuel under 1 and every step under 0,
 * a step of any price runs under the last (a RET's is 3 or more), and every
 * process of spec/isa still ends or yields within the calls the target
 * makes.
 */
static const uint8_t schedule[] = { 2, 1, 0, SMLM_ISA_MAXSTEP };

bool
smlm_fuzz_seed(const smlm_vector_t *v, uint8_t input[SMLM_FUZZ_MAX_INPUT],
    size_t *size)
{
	size_t at;

	if (v->table_bytes > SMLM_FUZZ_MAX_TABLE ||
	    v->code_bytes > SMLM_FUZZ_MAX_INPUT - SMLM_FUZZ_HEADER -
	    v->table_bytes - sizeof(schedule))
		return (false);
	input[0] = v->role == SMLM_ISA_ROLE_TEST ? 1 : 0;
	input[1] = (uint8_t)v->table_bytes;
	input[2] = sizeof(schedule);
	at = SMLM_FUZZ_HEADER;
	if (v->table_bytes > 0)
		memcpy(input + at, v->table, v->table_bytes);
	at += v->table_bytes;
	memcpy(input + at, schedule, sizeof(schedule));
	at += sizeof(schedule);
	if (v->code_bytes > 0)
		memcpy(input + at, v->code, v->code_bytes);
	*size = at + v->code_bytes;
	return (true);
}
