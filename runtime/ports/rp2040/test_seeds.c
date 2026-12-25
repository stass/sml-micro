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
 * overrun_above
 *              the seed of the guard's place: the same recursion on a stack
 *              placed above check words, as a firmware linked with its stack
 *              above its data has it, stopped just past the stack's end;
 *              the value is the number of check words it changed.
 * guard        reads the word just below SRAM, inside the guard.
 * below_sram   the probe: the same read with the MPU off; the second mark
 *              and the word read appear only if nothing faults.
 * clocks       the probe: SysTick's clk_sys cycles over a timer window, and
 *              the ring oscillator's rate in kHz as the detail: the rate
 *              the watchdog's tick divides until phase 3 moves clk_ref to
 *              the crystal.
 * flash_probe  the probe: the flash's JEDEC identifier as the value and its
 *              status registers 1 and 2 as the detail's low two bytes, read
 *              from SRAM with the boot ROM's flash routines.
 */

#include <stdint.h>

#include "hardware/clocks.h"
#include "hardware/structs/io_qspi.h"
#include "hardware/structs/mpu.h"
#include "hardware/structs/scb.h"
#include "hardware/structs/ssi.h"
#include "hardware/structs/systick.h"

#include "rp2040.h"

enum {
	BEFORE = 1,
	AFTER = 2,
	IN_HANDLER = 3,
};

const uint64_t smlm_rp2040_run_deadline_us = SMLM_RP2040_RUN_DEADLINE_US;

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

#if defined(SMLM_RP2040_CASE_overrun_above)
/*
 * The seed's memory: a stack of STACK_WORDS above CHECK_WORDS check words,
 * and the recursion's floor halfway into the check words.  One level of
 * the recursion takes 12 words, fewer than the 32 below the floor, so the
 * deepest frame stays inside the check words.
 */
#define CHECK_WORDS	64u
#define STACK_WORDS	448u
#define CHECK		0x5eed5eedu

alignas(8) static uint32_t area[CHECK_WORDS + STACK_WORDS];

/* The recursion of overrun, until a frame lies below floor. */
[[gnu::noinline]] static uint32_t
recurse_to(volatile uint32_t depth, uintptr_t floor)
{
	volatile uint32_t frame[8] = { depth };

	if ((uintptr_t)frame < floor)
		return frame[0];
	return recurse_to(depth + 1, floor) + frame[0];
}

[[gnu::noinline]] static uint32_t
recurse_from(uintptr_t floor)
{
	return recurse_to(0, floor);
}

/* Calls fn(arg) with the stack pointer at top, and restores it after. */
[[gnu::naked, gnu::noinline]] static uint32_t
call_on_stack([[maybe_unused]] uint32_t (*fn)(uintptr_t),
    [[maybe_unused]] uintptr_t arg, [[maybe_unused]] uint32_t *top)
{
	__asm__ volatile (
	    "push {r4, lr}\n\t"
	    "mov r4, sp\n\t"
	    "mov sp, r2\n\t"
	    "mov r2, r0\n\t"
	    "mov r0, r1\n\t"
	    "blx r2\n\t"
	    "mov sp, r4\n\t"
	    "pop {r4, pc}\n\t");
}

static uint32_t
changed_check_words(void)
{
	uint32_t changed = 0;

	for (uint32_t i = 0; i < CHECK_WORDS; i++)
		area[i] = CHECK;
	(void)call_on_stack(recurse_from,
	    (uintptr_t)&area[CHECK_WORDS / 2u], &area[CHECK_WORDS + STACK_WORDS]);
	for (uint32_t i = 0; i < CHECK_WORDS; i++)
		changed += area[i] != CHECK;
	return changed;
}
#endif

#if defined(SMLM_RP2040_CASE_flash_probe)
/*
 * The boot ROM's function table, as startup finds its reboot: the halfword
 * pointers at 0x14 (the table) and 0x18 (its lookup function).
 */
#define ROM_FUNC_TABLE		((const uint16_t *)0x14)
#define ROM_TABLE_LOOKUP	((const uint16_t *)0x18)
#define ROM_CODE(a, b)		((uint32_t)(a) | (uint32_t)(b) << 8)

typedef void (*rom_routine_t)(void);

static rom_routine_t
rom_routine(uint32_t code)
{
	typedef void *(*lookup_t)(const uint16_t *table, uint32_t code);
	lookup_t lookup = (lookup_t)(uintptr_t)*ROM_TABLE_LOOKUP;

	return (rom_routine_t)lookup(
	    (const uint16_t *)(uintptr_t)*ROM_FUNC_TABLE, code);
}

/* Drives the flash's chip select through the pad's output override. */
static void
chip_select(uint32_t level)
{
	hw_write_masked(&io_qspi_hw->io[1].ctrl,
	    level << IO_QSPI_GPIO_QSPI_SS_CTRL_OUTOVER_LSB,
	    IO_QSPI_GPIO_QSPI_SS_CTRL_OUTOVER_BITS);
}

/*
 * One command of count bytes in standard SPI, as the boot ROM's exit from
 * XIP leaves the interface: each byte sent, then the byte received in its
 * place.
 */
static void
command(uint8_t *bytes, uint32_t count)
{
	chip_select(IO_QSPI_GPIO_QSPI_SS_CTRL_OUTOVER_VALUE_LOW);
	for (uint32_t i = 0; i < count; i++) {
		while ((ssi_hw->sr & SSI_SR_TFNF_BITS) == 0)
			;
		ssi_hw->dr0 = bytes[i];
		while ((ssi_hw->sr & SSI_SR_RFNE_BITS) == 0)
			;
		bytes[i] = (uint8_t)ssi_hw->dr0;
	}
	chip_select(IO_QSPI_GPIO_QSPI_SS_CTRL_OUTOVER_VALUE_HIGH);
}

/*
 * Reads the JEDEC identifier (9Fh) and status registers 1 (05h) and 2
 * (35h) with XIP off and interrupts masked, then returns the flash to XIP
 * in the boot ROM's slow serial mode, in which it stays readable until the
 * watchdog's reset runs the stage 2 again.  Interrupts stay masked: the
 * case hangs after it.
 */
static void
flash_probe(void)
{
	rom_routine_t connect = rom_routine(ROM_CODE('I', 'F'));
	rom_routine_t exit_xip = rom_routine(ROM_CODE('E', 'X'));
	rom_routine_t flush = rom_routine(ROM_CODE('F', 'C'));
	rom_routine_t enter_xip = rom_routine(ROM_CODE('C', 'X'));
	uint8_t jedec[4] = { 0x9f };
	uint8_t status1[2] = { 0x05 };
	uint8_t status2[2] = { 0x35 };

	__asm__ volatile ("cpsid i" : : : "memory");
	connect();
	exit_xip();
	command(jedec, sizeof jedec);
	command(status1, sizeof status1);
	command(status2, sizeof status2);
	flush();
	enter_xip();
	smlm_rp2040_witness.value = (uint32_t)jedec[1] << 16 |
	    (uint32_t)jedec[2] << 8 | jedec[3];
	smlm_rp2040_witness.detail = (uint32_t)status1[1] |
	    (uint32_t)status2[1] << 8;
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
	smlm_rp2040_witness.detail =
	    frequency_count_khz(CLOCKS_FC0_SRC_VALUE_ROSC_CLKSRC);
	smlm_rp2040_progress(AFTER);
#elif defined(SMLM_RP2040_CASE_overrun_above)
	smlm_rp2040_witness.value = changed_check_words();
	smlm_rp2040_progress(AFTER);
	hang();
#elif defined(SMLM_RP2040_CASE_flash_probe)
	flash_probe();
	smlm_rp2040_progress(AFTER);
	hang();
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
