/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The fault record of an M-profile port (fault.h). */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "fault.h"
#include "fault_port.h"

extern uint32_t SMLM_FAULT_MAIN_LIMIT[];
extern uint32_t SMLM_FAULT_MAIN_TOP[];

/* A macro's value as text, for the entry's assembly. */
#define	TEXT_OF(name)	#name
#define	TEXT(name)	TEXT_OF(name)

/* The fault status bits that say the frame was stacked while faulting. */
#define	STACKING_FAULTS	(SCB_CFSR_MSTKERR_Msk | SCB_CFSR_STKERR_Msk | \
	SCB_CFSR_STKOF_Msk)

/*
 * The frame's size: eight words, or with the floating-point state the
 * frame reserves (EXC_RETURN.FType clear) twenty-six; the return address
 * is the seventh word either way.
 */
enum {
	FRAME_BYTES = 8 * 4,
	FP_FRAME_BYTES = 26 * 4,
	RETURN_ADDRESS_OFFSET = 6 * 4,
};

smlm_fault_frame_t
smlm_fault_frame(uintptr_t sp, uint32_t exc_return, uint32_t cfsr,
    uintptr_t stack_limit, uintptr_t stack_top)
{
	const smlm_fault_frame_t missing = { .present = false };
	size_t bytes = (exc_return & (1u << 4)) != 0 ? FRAME_BYTES :
	    FP_FRAME_BYTES;

	/*
	 * Only the main stack's frame, in the default layout: the firmware
	 * never runs on the process stack, and the extra state of a
	 * secure-to-non-secure entry (EXC_RETURN.DCRS clear) never arises in
	 * an all-secure image.
	 */
	if ((exc_return & (1u << 2)) != 0 || (exc_return & (1u << 5)) == 0)
		return (missing);
	if ((cfsr & STACKING_FAULTS) != 0)
		return (missing);
#ifndef SMLM_FAULT_SEED_FRAME_RANGE
	if (sp < stack_limit || sp >= stack_top || bytes > stack_top - sp)
		return (missing);
#else
	(void)bytes;
	(void)stack_limit;
	(void)stack_top;
#endif
	return ((smlm_fault_frame_t){ .present = true,
	    .return_address_at = sp + RETURN_ADDRESS_OFFSET });
}

[[gnu::weak]] void
smlm_fault_lines(void)
{
}

/* Writes "fault NAME VALUE" as the test's own text. */
static void
fault_word(const char *name, uint32_t value)
{
	static const char digits[] = "0123456789abcdef";
	char text[32] = "fault ";
	size_t at = 6;

	for (const char *c = name; *c != '\0' && at < sizeof(text) - 10; c++)
		text[at++] = *c;
	text[at++] = ' ';
	for (int shift = 28; shift >= 0; shift -= 4)
		text[at++] = digits[(value >> shift) & 0xfu];
	text[at] = '\0';
	smlm_fault_say(text);
}

/*
 * The record: the exception number, the fault status registers, each fault
 * address register only where its valid bit is set, and the return address
 * from a frame the check admits, else that the frame is missing; then the
 * firmware's own lines.  A fault in here locks the core up.
 */
[[noreturn, gnu::used]] static void
report(uintptr_t sp, uint32_t exc_return)
{
	uint32_t cfsr = SCB->CFSR;
	smlm_fault_frame_t frame = smlm_fault_frame(sp, exc_return, cfsr,
	    (uintptr_t)SMLM_FAULT_MAIN_LIMIT, (uintptr_t)SMLM_FAULT_MAIN_TOP);

	smlm_fault_begin();
	fault_word("exception", __get_IPSR());
	fault_word("cfsr", cfsr);
	fault_word("hfsr", SCB->HFSR);
	fault_word("sfsr", SCB->SFSR);
	if ((SCB->SFSR & SCB_SFSR_SFARVALID_Msk) != 0)
		fault_word("sfar", SCB->SFAR);
	if ((cfsr & SCB_CFSR_MMARVALID_Msk) != 0)
		fault_word("mmfar", SCB->MMFAR);
	if ((cfsr & SCB_CFSR_BFARVALID_Msk) != 0)
		fault_word("bfar", SCB->BFAR);
	if (frame.present)
		fault_word("pc", *(const uint32_t *)frame.return_address_at);
	else
		smlm_fault_say("fault frame missing");
	smlm_fault_lines();
	smlm_fault_end();
}

/*
 * The stack pointer and EXC_RETURN as the core left them; interrupts
 * masked; the faulted context's pending lazy floating-point state dropped
 * (FPCCR.LSPACT cleared, FPCCR at 0xE000EF34), since nothing returns to it
 * and its preservation would write the faulted stack under the new limit
 * (without the clear, a fault on a stack outside the main one locked the
 * nRF54L15 up after the record's first line, by a mechanism not
 * explained); then the fault handler's own stack and its limit, so nothing
 * more is pushed on a stack that may have overflowed.  Nothing is pushed
 * until the stack pointer is inside the new range.  No C: a compiled
 * prologue could push first.
 */
[[gnu::naked]] void
smlm_hard_fault(void)
{
	__asm__ volatile (
	    "mrs r0, msp\n\t"
	    "mov r1, lr\n\t"
	    "cpsid i\n\t"
	    "ldr r2, =0xE000EF34\n\t"
	    "ldr r3, [r2]\n\t"
	    "bic r3, r3, #1\n\t"
	    "str r3, [r2]\n\t"
	    "ldr r2, =" TEXT(SMLM_FAULT_STACK_LIMIT) "\n\t"
	    "msr msplim, r2\n\t"
	    "ldr r2, =" TEXT(SMLM_FAULT_STACK_TOP) "\n\t"
	    "mov sp, r2\n\t"
#ifdef SMLM_FAULT_SEED_FRAME_OWN_STACK
	    "mov r0, sp\n\t"
#endif
	    "b report\n\t"
	    ".ltorg");
}
