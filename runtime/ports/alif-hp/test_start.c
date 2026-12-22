/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The start's firmware: whether the core began from this image's own vector
 * table.  Its reset entry keeps the stack pointer it finds and its own
 * address before anything else, then goes on to startup; the test reports
 * both, and the runner compares them with the first two words of the ELF it
 * loaded.  Two firmwares are built from this file, whose tables name
 * different stacks and different entries (SMLM_ALIF_HP_START_SLED and
 * SMLM_ALIF_HP_START_BELOW), so a core started with the values of the image
 * loaded before shows them.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "test_support.h"
#include "vectors.h"

/* The entry's label in start_code. */
[[noreturn]] void	smlm_alif_hp_start_entry(void);

/*
 * The words between the stack this table names and the stack's top.  The
 * last two hold what the entry kept: startup clears no part of the stack,
 * and nothing is pushed above the pointer the core starts with.
 */
#define	KEPT_WORDS	2
static_assert(SMLM_ALIF_HP_START_BELOW >= KEPT_WORDS &&
    SMLM_ALIF_HP_START_BELOW % 2 == 0,
    "the stack starts below the kept words, at a multiple of eight bytes");

/*
 * This firmware's table, at the base of ITCM: the linker places its
 * sections ahead of the port library's, whose own table then lies unused
 * behind it.
 */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_alif_hp_vector smlm_alif_hp_start_vectors[16] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)(smlm_alif_hp_stack_top -
	    SMLM_ALIF_HP_START_BELOW),
	[1] = smlm_alif_hp_start_entry,
	SMLM_ALIF_HP_EXCEPTION_VECTORS,
};

/*
 * The entry, after a sled of SMLM_ALIF_HP_START_SLED no-ops.  Its first
 * instruction reads the program counter, which on this core reads as the
 * instruction's own address plus four; the next takes the stack pointer, which
 * nothing has moved.  Both go to the two words under the stack's top, and
 * startup runs as if it had been entered itself.  No C: a compiled prologue
 * could move the stack pointer first.
 *
 * The two firmwares' sleds start at one address, where the one without
 * no-ops has its entry.  So a core that is sent to that entry in the other
 * image reaches the other's entry with the stack it was sent with, and its
 * report shows that stack instead of running into code by chance.
 */
[[gnu::naked, gnu::used]] static void
start_code(void)
{
	__asm__ volatile (
	    ".rept %c0\n\t"
	    "nop\n\t"
	    ".endr\n\t"
	    ".globl smlm_alif_hp_start_entry\n\t"
	    ".type smlm_alif_hp_start_entry, %%function\n\t"
	    ".thumb_func\n"
	    "smlm_alif_hp_start_entry:\n\t"
	    "mov r1, pc\n\t"
	    "mov r0, sp\n\t"
	    "subs r1, r1, #4\n\t"
	    "movw r2, #:lower16:smlm_alif_hp_stack_top\n\t"
	    "movt r2, #:upper16:smlm_alif_hp_stack_top\n\t"
	    "strd r0, r1, [r2, #-8]\n\t"
	    "b smlm_alif_hp_reset"
	    : : "i" (SMLM_ALIF_HP_START_SLED));
}

void
smlm_alif_hp_firmware(void)
{
	uint32_t sp = smlm_alif_hp_stack_top[-2];
	uint32_t pc = smlm_alif_hp_stack_top[-1];
	smlm_alif_hp_run_t run;

	smlm_alif_hp_clock_start(0);
	run = smlm_alif_hp_run_begin(SMLM_ALIF_HP_BUILD);

	smlm_alif_hp_test_word(&run, "start sp", sp);
	smlm_alif_hp_test_word(&run, "start pc", pc);
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}
