/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Reset and exception entry of the nRF54L15 firmware.  The core starts in
 * Secure state from the vector table at address 0 and never leaves that
 * state: the SAU stays off, so every address is secure.
 *
 * The reset path brings the device to what the runtime assumes before any
 * of the firmware's code runs, in this order:
 *   1. the main stack's limit, so an overflow faults instead of writing
 *      below the stack, and every interrupt masked;
 *   2. nrfx's SystemInit, which sets the CPU to 128 MHz before any
 *      peripheral that runs from the high-frequency clock starts, copies
 *      the trims, applies the errata workarounds nrfx detects, opens debug
 *      and enables the FPU; first, so debug is open before anything that
 *      can hang;
 *   3. erratum 38's workaround when nrfx's predicate reports this silicon
 *      (SystemInit does not apply it), and the constant-latency sub-mode,
 *      held from here on so a soft reset is made under erratum 63's
 *      condition;
 *   4. the machine quiet: every GRTC channel and interrupt disabled,
 *      UARTE20 stopped and disabled, and every interrupt line disabled with
 *      nothing pending, whatever an earlier life left running;
 *   5. the FPU's modes, both crystals, the engine's clock (the GRTC's
 *      counter, started and never stopped), the RRAM cache, the reset reasons
 *      read and cleared, the open block an earlier life left closed unless
 *      that life marked it for a re-entry and no reset came since, the
 *      watchdogs' state read;
 *   6. the interpreter's loop and initialized data copied, RAM's access
 *      set, zeroed data cleared, the console started, interrupts unmasked, and the firmware run.
 *
 * Every fault escalates to HardFault, whose handler moves to a stack of
 * its own and writes a fault record; every other system exception takes
 * the same handler, whose record names its exception number.  Nothing returns into code that
 * faulted.
 */

#include <stddef.h>
#include <stdint.h>

#include "nrf.h"
#include "nrf54l_erratas.h"

#include "fault.h"
#include "nrf54l15.h"
#include "nrf54l15_grtc.h"

/* The linker script's symbols (nrf54l15_sections.ld). */
extern uint32_t smlm_nrf54l15_stack_limit[];
extern uint32_t smlm_nrf54l15_stack_top[];
extern uint32_t smlm_nrf54l15_loop_load[];
extern uint32_t smlm_nrf54l15_loop_start[];
extern uint32_t smlm_nrf54l15_loop_end[];
extern uint32_t smlm_nrf54l15_data_load[];
extern uint32_t smlm_nrf54l15_data_start[];
extern uint32_t smlm_nrf54l15_data_end[];
extern uint32_t smlm_nrf54l15_bss_start[];
extern uint32_t smlm_nrf54l15_bss_end[];
extern uint8_t smlm_nrf54l15_normal_start[];
extern uint8_t smlm_nrf54l15_normal_end[];
extern uint8_t smlm_nrf54l15_dma_start[];
extern uint8_t smlm_nrf54l15_dma_end[];

/* The handlers the vector table names; each is entered only by the core. */
void	smlm_nrf54l15_reset(void);

/* The test device's, the fault record's entry unless a firmware has one. */
void	smlm_nrf54l15_device_irq(void);

/* The input pins', which the table does not bring into a firmware with none. */
[[gnu::weak]] void	smlm_nrf54l15_input_p0_irq(void);
[[gnu::weak]] void	smlm_nrf54l15_input_p1_irq(void);

/*
 * The register that keeps the peripheral power domain on, erratum 38's
 * workaround, which the device headers do not name.
 */
#define	SMLM_NRF54L15_ERRATUM_38_FORCE_ON	((volatile uint32_t *)0x500CAC04u)

/*
 * The bounds of startup's waits for a crystal, in iterations of a loop
 * that reads one register, each taking at least one cycle at 128 MHz, so
 * the wait lasts no less than the crystal's start-up time: 10 ms for the
 * 32 MHz crystal, a second for the 32.768 kHz one.  A crystal that misses
 * its bound is reported after the ready line, and the device runs on the
 * internal oscillator it falls back to.
 */
enum {
	SMLM_NRF54L15_HFXO_WAIT = 128000000 / 100,
	SMLM_NRF54L15_LFXO_WAIT = 128000000,
};

/* All of the chip's RAM, whatever part of it the link uses. */
#define	SMLM_NRF54L15_RAM_BASE	0x20000000u
#define	SMLM_NRF54L15_RAM_LAST	0x2003ffffu

/*
 * The mode fields of FPSCR and FPDSCR, at the same bits in both:
 * alternative half precision (AHP), default NaN (DN), flush-to-zero (FZ)
 * and the rounding mode (RMode).  Zero in each is IEEE 754's behavior.
 */
#define	SMLM_NRF54L15_FPSCR_MODES	(FPU_FPDSCR_AHP_Msk | \
	FPU_FPDSCR_DN_Msk | FPU_FPDSCR_FZ_Msk | FPU_FPDSCR_RMode_Msk)

typedef void (*smlm_nrf54l15_vector)(void);

/*
 * The vector table: the initial stack pointer, the fifteen system
 * exceptions of Armv8-M, then one entry for each of the device's
 * interrupts: the GRTC lines of the alarm, the idle's wake and the test
 * firmware's device, and the events of the ports that have input pins.
 * An entry left zero sends a stray interrupt to address 0 without the Thumb
 * bit, which faults, and the fault reports it.
 */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_nrf54l15_vector smlm_nrf54l15_vectors[16 + GPIOTE30_1_IRQn + 1] = {
	[0] = (smlm_nrf54l15_vector)(uintptr_t)smlm_nrf54l15_stack_top,
	[1] = smlm_nrf54l15_reset,
	[2] = smlm_hard_fault,		/* NMI */
	[3] = smlm_hard_fault,
	[4] = smlm_hard_fault,		/* MemManage */
	[5] = smlm_hard_fault,		/* BusFault */
	[6] = smlm_hard_fault,		/* UsageFault */
	[7] = smlm_hard_fault,		/* SecureFault */
	[11] = smlm_hard_fault,	/* SVCall */
	[12] = smlm_hard_fault,	/* DebugMonitor */
	[14] = smlm_hard_fault,	/* PendSV */
	[15] = smlm_hard_fault,	/* SysTick */
	[16 + GPIOTE20_0_IRQn] = smlm_nrf54l15_input_p1_irq,
	[16 + GPIOTE30_0_IRQn] = smlm_nrf54l15_input_p0_irq,
	[16 + SMLM_NRF54L15_IRQ_DEVICE] = smlm_nrf54l15_device_irq,
	[16 + SMLM_NRF54L15_IRQ_ALARM] = smlm_nrf54l15_alarm_irq,
	[16 + SMLM_NRF54L15_IRQ_WAKE] = smlm_nrf54l15_wake_irq,
};

/* What the reset path found, written once after data is cleared. */
static smlm_nrf54l15_boot_t smlm_nrf54l15_boot_found;

smlm_nrf54l15_boot_t
smlm_nrf54l15_boot(void)
{
	return (smlm_nrf54l15_boot_found);
}

smlm_nrf54l15_arenas_t
smlm_nrf54l15_arenas(void)
{
	return (smlm_nrf54l15_arenas_t){
		.normal = smlm_nrf54l15_normal_start,
		.normal_bytes = (size_t)(smlm_nrf54l15_normal_end -
		    smlm_nrf54l15_normal_start),
		.dma = smlm_nrf54l15_dma_start,
		.dma_bytes = (size_t)(smlm_nrf54l15_dma_end -
		    smlm_nrf54l15_dma_start),
	};
}

/* Waits up to bound reads for *event to be set; reports whether it was. */
static bool
wait_event(volatile uint32_t *event, uint32_t bound)
{
	for (uint32_t i = 0; i < bound; i++)
		if (*event != 0)
			return (true);
	return (false);
}

/*
 * The devices a life of this firmware starts made quiet: every GRTC
 * channel and interrupt disabled with its events cleared, the counter left
 * counting, the input pins' interrupts disabled, and UARTE20 stopped and
 * disabled; then every interrupt line
 * disabled, and only after that what is pending cleared, so no source
 * still driving a line pends it again.
 */
static void
quiesce(void)
{
	smlm_nrf54l15_grtc_quiesce();
	smlm_nrf54l15_inputs_quiesce();
	NRF_UARTE20_S->INTENCLR = 0xffffffffu;
#ifndef SMLM_NRF54L15_SEED_KEEP_RECEIVE
	smlm_nrf54l15_console_stop();
#else
	smlm_nrf54l15_console_drain();
#endif
	NRF_UARTE20_S->ENABLE = UARTE_ENABLE_ENABLE_Disabled <<
	    UARTE_ENABLE_ENABLE_Pos;
	for (size_t i = 0; i < sizeof(NVIC->ICER) / sizeof(NVIC->ICER[0]); i++)
		NVIC->ICER[i] = 0xffffffffu;
	__DSB();
	__ISB();
	for (size_t i = 0; i < sizeof(NVIC->ICPR) / sizeof(NVIC->ICPR[0]); i++)
		NVIC->ICPR[i] = 0xffffffffu;
	__DSB();
	__ISB();
}

/*
 * The modes the runtime relies on: rounding to nearest, subnormals kept,
 * NaNs propagated, IEEE half precision.  FPSCR gets them for the reset
 * code and the engine thread, FPDSCR for every handler, whose new context
 * takes its modes from it.  SystemInit has enabled the FPU.
 */
static void
fpu_modes(void)
{
	FPU->FPDSCR &= ~SMLM_NRF54L15_FPSCR_MODES;
	__set_FPSCR(__get_FPSCR() & ~SMLM_NRF54L15_FPSCR_MODES);
	__ISB();
}

/* Starts both crystals and keeps them running; reports which started. */
static void
crystals(smlm_nrf54l15_boot_t *boot)
{
	NRF_CLOCK_S->EVENTS_XOSTARTED = 0;
	NRF_CLOCK_S->TASKS_XOSTART = 1;
	boot->hfxo_started = wait_event(&NRF_CLOCK_S->EVENTS_XOSTARTED,
	    SMLM_NRF54L15_HFXO_WAIT);

	NRF_CLOCK_S->LFCLK.SRC = CLOCK_LFCLK_SRC_SRC_LFXO <<
	    CLOCK_LFCLK_SRC_SRC_Pos;
	NRF_CLOCK_S->EVENTS_LFCLKSTARTED = 0;
	NRF_CLOCK_S->TASKS_LFCLKSTART = 1;
	boot->lfxo_started = wait_event(&NRF_CLOCK_S->EVENTS_LFCLKSTARTED,
	    SMLM_NRF54L15_LFXO_WAIT);
}

/* Copies initialized contents from RRAM to [start, end) in RAM. */
static void
load(const uint32_t *from, uint32_t *start, const uint32_t *end)
{
	for (uint32_t *to = start; to < end; )
		*to++ = *from++;
}

/*
 * A region of the memory protection unit over [start, end), whole units of
 * 32 bytes, with the access that RBAR's fields give and the attributes at
 * index 0; none for an empty range.
 */
static void
set_region(uint32_t number, uintptr_t start, uintptr_t end, uint32_t access)
{
	MPU->RNR = number;
	MPU->RBAR = start | access;
	MPU->RLAR = start == end ? 0 :
	    ((end - 1) & MPU_RLAR_LIMIT_Msk) | MPU_RLAR_EN_Msk;
}

/*
 * What the core may do with RAM once the interpreter's loop lies there: run
 * and read the loop and not write it; read and write the rest and not run
 * it, in every handler too.  All other addresses keep the default map, and
 * so do RAM's memory attributes, which a region must state again: normal
 * memory, written back, allocated on a read and a write.
 */
static void
protect_ram(void)
{
	uintptr_t loop = (uintptr_t)smlm_nrf54l15_loop_start;
	uintptr_t loop_end = (uintptr_t)smlm_nrf54l15_loop_end;

	MPU->MAIR0 = 0xffu << MPU_MAIR0_Attr0_Pos;
	set_region(0, SMLM_NRF54L15_RAM_BASE, loop, MPU_RBAR_XN_Msk);
	set_region(1, loop, loop_end, 2u << MPU_RBAR_AP_Pos);
	set_region(2, loop_end, SMLM_NRF54L15_RAM_LAST + 1, MPU_RBAR_XN_Msk);
	__DMB();
#ifndef SMLM_NRF54L15_SEED_RAM_UNPROTECTED
	MPU->CTRL = MPU_CTRL_PRIVDEFENA_Msk | MPU_CTRL_HFNMIENA_Msk |
	    MPU_CTRL_ENABLE_Msk;
#endif
	__DSB();
	__ISB();
}

void
smlm_nrf54l15_reset(void)
{
	smlm_nrf54l15_boot_t boot = { 0 };

	/*
	 * MSPLIM: a push below the limit raises a stack-overflow fault
	 * before it writes.  First, so it guards everything after.
	 */
	__asm__ volatile ("msr msplim, %0" : : "r"(smlm_nrf54l15_stack_limit));
	__asm__ volatile ("cpsid i" : : : "memory");
	/* On when the path is entered again, and the loop is written below. */
	MPU->CTRL = 0;
	__DSB();
	__ISB();

	SystemInit();
	if (nrf54l_errata_38())
		*SMLM_NRF54L15_ERRATUM_38_FORCE_ON = 1;
	NRF_POWER_S->TASKS_CONSTLAT = 1;

	quiesce();
	fpu_modes();

	crystals(&boot);
	smlm_nrf54l15_clock_start();
	NRF_ICACHE->ENABLE = CACHE_ENABLE_ENABLE_Enabled <<
	    CACHE_ENABLE_ENABLE_Pos;
	boot.reset_reasons = NRF_RESET_S->RESETREAS;
	NRF_RESET_S->RESETREAS = boot.reset_reasons;
	smlm_nrf54l15_block_boot(boot.reset_reasons);
	boot.watchdog_reset = (boot.reset_reasons &
	    (RESET_RESETREAS_DOG0_Msk | RESET_RESETREAS_DOG1_Msk)) != 0;
	boot.watchdog_running =
	    (NRF_WDT30_S->RUNSTATUS & WDT_RUNSTATUS_RUNSTATUSWDT_Msk) != 0 ||
	    (NRF_WDT31_S->RUNSTATUS & WDT_RUNSTATUS_RUNSTATUSWDT_Msk) != 0;

	load(smlm_nrf54l15_loop_load, smlm_nrf54l15_loop_start,
	    smlm_nrf54l15_loop_end);
	load(smlm_nrf54l15_data_load, smlm_nrf54l15_data_start,
	    smlm_nrf54l15_data_end);
	protect_ram();
	for (uint32_t *to = smlm_nrf54l15_bss_start;
	    to < smlm_nrf54l15_bss_end; )
		*to++ = 0;
	smlm_nrf54l15_boot_found = boot;

	smlm_nrf54l15_console_init();
	__asm__ volatile ("cpsie i" : : : "memory");
	smlm_nrf54l15_main();
}

/*
 * A transmit the fault interrupted is stopped, and the record starts on a
 * line of its own.  The interrupted chunk's bytes were added to the block's
 * CRC-32 whole, so a block it was part of ends with a checksum that does not
 * match what arrived, and gives no result.
 */
void
smlm_fault_begin(void)
{
	if (smlm_nrf54l15_console_abort())
		(void)smlm_nrf54l15_write("\n", 1);
}

void
smlm_fault_say(const char *line)
{
	(void)smlm_nrf54l15_write_out(line);
}

void
smlm_fault_end(void)
{
	(void)smlm_nrf54l15_write_end(SMLM_RUN_RESULT_FAULTED, 0);
	smlm_nrf54l15_wait_for_good();
}
