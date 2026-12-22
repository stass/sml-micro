/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Whether the compiler builds the tail-call dispatch strategy of
 * runtime/src/interp.c for the target: step functions of its signature
 * that end with a call marked musttail through a table of them, which the
 * compiler must turn into a jump or refuse.  With SMLM_TAIL_PRESERVE_NONE
 * defined, whether it builds them under the preserve_none calling
 * convention: a compiler that lacks the convention for the target warns
 * that it ignores the attribute, an error under the runtime's flags.
 */

#include <stdint.h>

typedef struct smlm_probe smlm_probe_t;

struct smlm_probe {
	uint32_t	sum;
};

#ifdef SMLM_TAIL_PRESERVE_NONE
#define	TAIL_CONVENTION	[[clang::preserve_none]]
#else
#define	TAIL_CONVENTION
#endif

typedef uint32_t smlm_probe_step_t(smlm_probe_t *home, const uint8_t *code,
    uint32_t *slots, uint32_t pc, uint32_t left) TAIL_CONVENTION;

static smlm_probe_step_t add;
static smlm_probe_step_t stop;

static smlm_probe_step_t *const table[] = { add, stop };

uint32_t	smlm_tail_probe(smlm_probe_t *home, const uint8_t *code,
    uint32_t *slots);

static uint32_t
add(smlm_probe_t *home, const uint8_t *code, uint32_t *slots, uint32_t pc,
    uint32_t left)
{
	slots[0] += code[pc];
	[[clang::musttail]] return (table[code[pc + 1] & 1](home, code, slots,
	    pc + 1, left - 1));
}

static uint32_t
stop(smlm_probe_t *home, const uint8_t *code, uint32_t *slots, uint32_t pc,
    uint32_t left)
{
	(void)code;
	home->sum = slots[0];
	return (pc + left);
}

uint32_t
smlm_tail_probe(smlm_probe_t *home, const uint8_t *code, uint32_t *slots)
{
	return (table[code[0] & 1](home, code, slots, 0, 100));
}
