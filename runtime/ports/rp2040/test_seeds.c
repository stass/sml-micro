/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test firmware of the watchdog rule, the fault path and the guard,
 * one build per case (SMLM_RP2040_CASE).  Each writes progress marks into
 * the witness; the host clears the witness before the load and reads it
 * back from BOOTSEL, so every case ends with positive observations: the
 * last progress mark, the number of starts, and the reason register that
 * startup read when it sent the board to BOOTSEL (TIMER for an expiry,
 * FORCE for HardFault's reset).
 *
 * healthy      runs, returns, and the port feeds until the run deadline.
 * hang         spins in thread mode with interrupts enabled, unfed.
 * handler_hang spins in PendSV with interrupts masked.
 * fault        one unaligned word load; with SMLM_RP2040_ALIGNED an
 *              aligned one, after which the second mark appears and the
 *              firmware hangs.
 * overrun      recurses past the stack into the guard.
 * guard        reads the word just below SRAM, inside the guard.
 * below_sram   the probe: the same read with the MPU off; the second mark
 *              and the word read appear only if nothing faults.
 * clocks       the probe: SysTick's clk_sys cycles over a timer window.
 */

#include <stdint.h>

#include "hardware/structs/mpu.h"
#include "hardware/structs/scb.h"
#include "hardware/structs/systick.h"

#include "rp2040.h"

enum {
	BEFORE = 1,
	AFTER = 2,
	IN_HANDLER = 3,
};

const uint32_t smlm_rp2040_run_deadline_us = SMLM_RP2040_RUN_DEADLINE_US;

/* The clock cross-check's window. */
#define WINDOW_US	10000u

/* The address just below SRAM, in the guard. */
#define BELOW_SRAM	((volatile const uint32_t *)(SRAM_BASE - 4u))

[[noreturn, maybe_unused]] static void
hang(void)
{
	for (;;)
		;
}

#if defined(SMLM_RP2040_CASE_overrun)
/*
 * Each level keeps a frame that the next call cannot reuse, and the call
 * is not a tail call, so the stack only grows.
 */
[[gnu::noinline]] static uint32_t
recurse(volatile uint32_t depth)
{
	volatile uint32_t frame[8] = { depth };

	if (depth == UINT32_MAX)
		return frame[0];
	return recurse(depth + 1) + frame[0];
}
#endif

#if defined(SMLM_RP2040_CASE_fault)
static uint32_t words[2] = { 0x11223344u, 0x55667788u };
#endif

#if defined(SMLM_RP2040_CASE_clocks)
/*
 * The clock cross-check: SysTick's count of clk_sys cycles over a window of
 * 10000 us of the timer, 1250000 at 125 MHz with the tick at 1 us.
 */
static uint32_t
systick_cycles_per_window(void)
{
	uint64_t start;
	uint32_t from;

	systick_hw->rvr = M0PLUS_SYST_RVR_BITS;
	systick_hw->cvr = 0;
	systick_hw->csr = M0PLUS_SYST_CSR_CLKSOURCE_BITS |
	    M0PLUS_SYST_CSR_ENABLE_BITS;
	start = smlm_rp2040_now_us();
	from = systick_hw->cvr;
	while (smlm_rp2040_now_us() - start < WINDOW_US)
		;
	return (from - systick_hw->cvr) & M0PLUS_SYST_RVR_BITS;
}
#endif

#if defined(SMLM_RP2040_CASE_handler_hang)
void
smlm_rp2040_pendsv(void)
{
	smlm_rp2040_progress(IN_HANDLER);
	__asm__ volatile ("cpsid i" : : : "memory");
	hang();
}
#endif

void
smlm_rp2040_main(void)
{
	smlm_rp2040_progress(BEFORE);
#if defined(SMLM_RP2040_CASE_healthy)
	return;
#elif defined(SMLM_RP2040_CASE_hang)
	hang();
#elif defined(SMLM_RP2040_CASE_handler_hang)
	scb_hw->icsr = M0PLUS_ICSR_PENDSVSET_BITS;
	hang();
#elif defined(SMLM_RP2040_CASE_fault)
#if defined(SMLM_RP2040_ALIGNED)
	smlm_rp2040_witness.value =
	    *(volatile const uint32_t *)(uintptr_t)&words[1];
#else
	smlm_rp2040_witness.value =
	    *(volatile const uint32_t *)((uintptr_t)&words[0] + 1u);
#endif
	smlm_rp2040_progress(AFTER);
	hang();
#elif defined(SMLM_RP2040_CASE_clocks)
	smlm_rp2040_witness.value = systick_cycles_per_window();
	smlm_rp2040_progress(AFTER);
#elif defined(SMLM_RP2040_CASE_overrun)
	smlm_rp2040_witness.value = recurse(0);
	smlm_rp2040_progress(AFTER);
	hang();
#elif defined(SMLM_RP2040_CASE_guard) || defined(SMLM_RP2040_CASE_below_sram)
#if defined(SMLM_RP2040_CASE_below_sram)
	mpu_hw->ctrl = 0;
	__asm__ volatile ("dsb\n\tisb" : : : "memory");
#endif
	smlm_rp2040_witness.value = *BELOW_SRAM;
	smlm_rp2040_progress(AFTER);
	hang();
#else
#error "SMLM_RP2040_CASE_<name> names no case of this file"
#endif
}
