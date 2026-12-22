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
 * that it ignores the attribute, an error under the runtime's flags.  With
 * SMLM_TAIL_SWIFT defined, whether the target is 32-bit Arm, the one whose own
 * convention passes four arguments in registers, and the compiler builds them
 * under the swiftcall convention, the first parameter in its context register.
 * A callee keeps that register for its caller, so the compiler makes the call
 * a jump only where it sees that the parameter is passed on unchanged, which it
 * does not without optimization, and refuses it elsewhere.
 */

#include <stdint.h>

typedef struct smlm_probe smlm_probe_t;

struct smlm_probe {
	uint32_t	sum;
};

#if defined(SMLM_TAIL_PRESERVE_NONE)
#define	TAIL_CONVENTION	[[clang::preserve_none]]
#define	TAIL_HOME
#elif defined(SMLM_TAIL_SWIFT)
#ifndef __arm__
#error "the target's own convention passes a step's arguments in registers"
#endif
#define	TAIL_CONVENTION	[[clang::swiftcall]]
#define	TAIL_HOME	[[clang::swift_context]]
#else
#define	TAIL_CONVENTION
#define	TAIL_HOME
#endif

#define	TAIL_PARAMS							\
	(TAIL_HOME smlm_probe_t *home, const uint8_t *code,		\
	uint32_t *slots, uint32_t pc, uint32_t left) TAIL_CONVENTION

typedef uint32_t smlm_probe_step_t TAIL_PARAMS;

static smlm_probe_step_t add;
static smlm_probe_step_t stop;

static smlm_probe_step_t *const table[] = { add, stop };

uint32_t	smlm_tail_probe(smlm_probe_t *home, const uint8_t *code,
    uint32_t *slots);

static uint32_t
add TAIL_PARAMS
{
	slots[0] += code[pc];
	[[clang::musttail]] return (table[code[pc + 1] & 1](home, code, slots,
	    pc + 1, left - 1));
}

static uint32_t
stop TAIL_PARAMS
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
