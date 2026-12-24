/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The faults a port's test firmware provokes (fault_cases.h). */

#include <stdbool.h>
#include <stdint.h>

#include "fault.h"
#include "fault_cases.h"
#include "fault_port.h"

#if defined(SMLM_FAULT_CASE_undefined)

/*
 * The label is global and of no type, so the ELF's symbol table gives the
 * instruction's address as it is, which the board case compares with the
 * record's return address.
 */
void
smlm_fault_provoke(void)
{
	__asm__ volatile (
	    ".globl smlm_fault_undefined\n"
	    "smlm_fault_undefined:\n\t"
	    "udf #0");
}

#elif defined(SMLM_FAULT_CASE_outside)

void
smlm_fault_provoke(void)
{
	/* A stack for the fault's frame, outside the main stack's range. */
	[[gnu::aligned(8)]] static uint8_t outside[256];

	__asm__ volatile (
	    "msr msplim, %0\n\t"
	    "mov sp, %1\n\t"
	    "udf #0"
	    : : "r"(outside), "r"(outside + sizeof(outside)));
}

#elif defined(SMLM_FAULT_CASE_stack_limit)

extern uint32_t SMLM_FAULT_MAIN_LIMIT[];

enum {
	OVERRUN_BYTES = 512,
	GUARD_BYTES = 64,
	GUARD_BYTE = 0xa5,
};

/* The overrun's stack; its lowest GUARD_BYTES lie below its limit. */
[[gnu::aligned(8)]] static uint8_t overrun[OVERRUN_BYTES];

static bool
guard_intact(void)
{
	for (int i = 0; i < GUARD_BYTES; i++)
		if (overrun[i] != GUARD_BYTE)
			return (false);
	return (true);
}

void
smlm_fault_lines(void)
{
	smlm_fault_say(guard_intact() ? "stack guard intact" :
	    "stack guard overwritten");
}

/*
 * Lowers the stack 32 bytes at a time, storing a word at each step, until
 * it reaches the buffer's start.  The limit stops the first step below it,
 * before it writes; without a limit the stores overwrite the guard and the
 * stack comes back.
 */
void
smlm_fault_provoke(void)
{
	uintptr_t limit = (uintptr_t)overrun + GUARD_BYTES;
	uintptr_t main_limit = (uintptr_t)SMLM_FAULT_MAIN_LIMIT;
	uintptr_t main_limit_set;

	__asm__ volatile ("mrs %0, msplim" : "=r"(main_limit_set));
	smlm_fault_say(main_limit_set == main_limit ? "stack limit set" :
	    "stack limit not set");
#ifdef SMLM_FAULT_SEED_NO_STACK_LIMIT
	limit = 0;
#endif
	for (int i = 0; i < GUARD_BYTES; i++)
		overrun[i] = GUARD_BYTE;
	__asm__ volatile (
	    "mov r4, sp\n\t"
	    "msr msplim, %[limit]\n\t"
	    "mov sp, %[top]\n"
	    "1:\n\t"
	    "sub sp, sp, #32\n\t"
	    "str %[top], [sp]\n\t"
	    "cmp sp, %[bottom]\n\t"
	    "bhi 1b\n\t"
	    "mov sp, r4\n\t"
	    "msr msplim, %[main_limit]"
	    :
	    : [limit] "r"(limit), [top] "r"(overrun + sizeof(overrun)),
	      [bottom] "r"(overrun), [main_limit] "r"(main_limit)
	    : "r4", "cc", "memory");
	smlm_fault_lines();
}

#elif defined(SMLM_FAULT_CASE_loop_store) || defined(SMLM_FAULT_CASE_data_run)

enum { COPIED_WORDS = 4, ANSWER = 42 };

uint32_t	smlm_fault_in_loop(void);

/*
 * A function that the link places among the code that runs from RAM, of two
 * instructions; the memory behind it is the loop's as far as the copy reads.
 */
[[gnu::section(".smlm_loop"), gnu::noinline, gnu::aligned(4)]] uint32_t
smlm_fault_in_loop(void)
{
	return (ANSWER);
}

#ifdef SMLM_FAULT_CASE_data_run
/* What the function is copied into. */
[[gnu::aligned(4)]] static uint32_t smlm_fault_copied[COPIED_WORDS];
#endif

/* Calls the code of a function at an address. */
[[gnu::noinline]] static uint32_t
smlm_fault_run(uintptr_t code)
{
	return (((uint32_t (*)(void))(code | 1))());
}

void
smlm_fault_provoke(void)
{
	uintptr_t in_loop = (uintptr_t)smlm_fault_in_loop & ~(uintptr_t)1;

	if (smlm_fault_run(in_loop) != ANSWER) {
		smlm_fault_say("the code in RAM did not run");
		return;
	}
#ifdef SMLM_FAULT_CASE_loop_store
	*(volatile uint32_t *)in_loop = 0;
	if (*(const volatile uint32_t *)in_loop == 0)
		smlm_fault_say("the code in RAM was written");
#else
	for (int i = 0; i < COPIED_WORDS; i++)
		((volatile uint32_t *)smlm_fault_copied)[i] =
		    ((const volatile uint32_t *)in_loop)[i];
	__asm__ volatile ("dsb\n\tisb");
	if (smlm_fault_run((uintptr_t)smlm_fault_copied) == ANSWER)
		smlm_fault_say("data was run");
#endif
}

#else
#error "no SMLM_FAULT_CASE_ for this build"
#endif
