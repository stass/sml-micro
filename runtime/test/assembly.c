/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A program written by hand in C: its bytes, its labels, its branches. */

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "assembly.h"
#include "smlm_isa.h"

static _Noreturn void
stop(const char *mistake)
{
	(void)fprintf(stderr, "a program written by hand: %s\n", mistake);
	abort();
}

void
smlm_asm_fits(const char *op, const char *what, uint32_t value, uint32_t most)
{
	if (value <= most)
		return;
	(void)fprintf(stderr, "%s: %s is %" PRIu32 ", at most %" PRIu32 "\n", op,
	    what, value, most);
	stop("an operand is too wide");
}

/* Where p keeps the place of label. */
static uint32_t
label_index(const smlm_asm_t *p, smlm_label_t label)
{
	if (label.program != p || label.number == 0 ||
	    label.number > p->labels)
		stop("a label is not one of the program's");
	return (label.number - 1);
}

smlm_label_t
smlm_asm_label(smlm_asm_t *p)
{
	if (p->labels == SMLM_ASM_LABELS)
		stop("too many labels");
	p->labels++;
	return ((smlm_label_t){ .program = p, .number = p->labels });
}

void
smlm_asm_place(smlm_asm_t *p, smlm_label_t label)
{
	const uint32_t index = label_index(p, label);

	if (p->places[index] != 0)
		stop("a label has two places");
	p->places[index] = p->size + 1;
}

smlm_label_t
smlm_asm_here(smlm_asm_t *p)
{
	const smlm_label_t label = smlm_asm_label(p);

	smlm_asm_place(p, label);
	return (label);
}

/* The byte of the code that label's place begins at. */
static uint32_t
place_of(const smlm_asm_t *p, smlm_label_t label)
{
	const uint32_t index = label_index(p, label);

	if (p->places[index] == 0)
		stop("a label has no place");
	return (p->places[index] - 1);
}

uint32_t
smlm_asm_pc(const smlm_asm_t *p, smlm_label_t label)
{
	return (place_of(p, label) / SMLM_ISA_CODE_UNIT_BYTES);
}

uint32_t
smlm_asm_next_pc(const smlm_asm_t *p)
{
	return (p->size / SMLM_ISA_CODE_UNIT_BYTES);
}

/* Stores the size low bytes of value at at, least significant first. */
static void
store(uint8_t *at, uint32_t value, uint32_t size)
{
	for (uint32_t i = 0; i < size; i++)
		at[i] = (uint8_t)(value >> 8 * i);
}

void
smlm_asm_put(smlm_asm_t *p, uint32_t value, uint32_t size)
{
	if (p->finished)
		stop("the program is finished");
	if (size > SMLM_ASM_BYTES - p->size)
		stop("too much code");
	store(p->bytes + p->size, value, size);
	p->size += size;
}

void
smlm_asm_put_delta(smlm_asm_t *p, smlm_label_t target, uint32_t from,
    uint32_t size)
{
	if (p->branches == SMLM_ASM_BRANCHES)
		stop("too many branches");
	(void)label_index(p, target);
	p->branch[p->branches++] = (smlm_asm_branch_t){ .at = p->size,
	    .delta_bytes = size, .from = from, .target = target };
	/* The least delta, which leaves any code, until the program is finished. */
	smlm_asm_put(p, UINT32_C(1) << (8 * size - 1), size);
}

uint32_t
smlm_asm_finish(smlm_asm_t *p)
{
	/* Code of SMLM_ASM_BYTES bytes has no delta that its field cannot hold. */
	static_assert(SMLM_ASM_BYTES <= INT16_MAX);

	for (uint32_t i = 0; i < p->branches; i++) {
		const smlm_asm_branch_t *b = &p->branch[i];
		const int32_t bytes = (int32_t)place_of(p, b->target) -
		    (int32_t)b->from;

		store(p->bytes + b->at,
		    (uint32_t)(bytes / SMLM_ISA_CODE_UNIT_BYTES),
		    b->delta_bytes);
	}
	p->finished = true;
	return (p->size);
}
