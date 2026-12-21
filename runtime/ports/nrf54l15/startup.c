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
 *   6. initialized data copied and zeroed data cleared, the console
 *      started, interrupts unmasked, and the firmware run.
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

#include "nrf54l15.h"
#include "nrf54l15_grtc.h"

/* The linker script's symbols (nrf54l15_sections.ld). */
extern uint32_t smlm_nrf54l15_stack_limit[];
extern uint32_t smlm_nrf54l15_stack_top[];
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
void	smlm_nrf54l15_hard_fault(void);
[[noreturn]] void	smlm_nrf54l15_fault_report(uintptr_t sp,
			    uint32_t exc_return);

/* A firmware without a device of its own takes its interrupt as a fault. */
[[gnu::weak, gnu::alias("smlm_nrf54l15_hard_fault")]] void
smlm_nrf54l15_device_irq(void);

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
 * firmware's device.  An entry left zero sends a stray interrupt to
 * address 0 without the Thumb bit, which faults, and the fault reports it.
 */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_nrf54l15_vector smlm_nrf54l15_vectors[16 + GPIOTE30_1_IRQn + 1] = {
	[0] = (smlm_nrf54l15_vector)(uintptr_t)smlm_nrf54l15_stack_top,
	[1] = smlm_nrf54l15_reset,
	[2] = smlm_nrf54l15_hard_fault,		/* NMI */
	[3] = smlm_nrf54l15_hard_fault,
	[4] = smlm_nrf54l15_hard_fault,		/* MemManage */
	[5] = smlm_nrf54l15_hard_fault,		/* BusFault */
	[6] = smlm_nrf54l15_hard_fault,		/* UsageFault */
	[7] = smlm_nrf54l15_hard_fault,		/* SecureFault */
	[11] = smlm_nrf54l15_hard_fault,	/* SVCall */
	[12] = smlm_nrf54l15_hard_fault,	/* DebugMonitor */
	[14] = smlm_nrf54l15_hard_fault,	/* PendSV */
	[15] = smlm_nrf54l15_hard_fault,	/* SysTick */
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
 * counting, and UARTE20 stopped and disabled; then every interrupt line
 * disabled, and only after that what is pending cleared, so no source
 * still driving a line pends it again.
 */
static void
quiesce(void)
{
	smlm_nrf54l15_grtc_quiesce();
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

	for (uint32_t *from = smlm_nrf54l15_data_load,
	    *to = smlm_nrf54l15_data_start; to < smlm_nrf54l15_data_end; )
		*to++ = *from++;
	for (uint32_t *to = smlm_nrf54l15_bss_start;
	    to < smlm_nrf54l15_bss_end; )
		*to++ = 0;
	smlm_nrf54l15_boot_found = boot;

	smlm_nrf54l15_console_init();
	__asm__ volatile ("cpsie i" : : : "memory");
	smlm_nrf54l15_main();
}

/* The fault status bits that say the frame was stacked while faulting. */
#define	SMLM_NRF54L15_STACKING_FAULTS	(SCB_CFSR_MSTKERR_Msk | \
	SCB_CFSR_STKERR_Msk | SCB_CFSR_STKOF_Msk)

/*
 * The frame's size: eight words, or with the floating-point state the
 * frame reserves (EXC_RETURN.FType clear) twenty-six; the return address
 * is the seventh word either way.
 */
enum {
	SMLM_NRF54L15_FRAME_BYTES = 8 * 4,
	SMLM_NRF54L15_FP_FRAME_BYTES = 26 * 4,
	SMLM_NRF54L15_RETURN_ADDRESS_OFFSET = 6 * 4,
};

smlm_nrf54l15_frame_t
smlm_nrf54l15_fault_frame(uintptr_t sp, uint32_t exc_return, uint32_t cfsr,
    uintptr_t stack_limit, uintptr_t stack_top)
{
	const smlm_nrf54l15_frame_t missing = { .present = false };
	size_t bytes = (exc_return & (1u << 4)) != 0 ?
	    SMLM_NRF54L15_FRAME_BYTES : SMLM_NRF54L15_FP_FRAME_BYTES;

	/*
	 * Only the main stack's frame, in the default layout: the firmware
	 * never runs on the process stack, and the extra state of a
	 * secure-to-non-secure entry (EXC_RETURN.DCRS clear) never arises in
	 * an all-secure image.
	 */
	if ((exc_return & (1u << 2)) != 0 || (exc_return & (1u << 5)) == 0)
		return (missing);
	if ((cfsr & SMLM_NRF54L15_STACKING_FAULTS) != 0)
		return (missing);
#ifndef SMLM_NRF54L15_SEED_FRAME_RANGE
	if (sp < stack_limit || sp >= stack_top || bytes > stack_top - sp)
		return (missing);
#else
	(void)bytes;
	(void)stack_limit;
	(void)stack_top;
#endif
	return ((smlm_nrf54l15_frame_t){ .present = true,
	    .return_address_at = sp + SMLM_NRF54L15_RETURN_ADDRESS_OFFSET });
}

/*
 * HardFault: the stack pointer and EXC_RETURN as the core left them; the
 * faulted context's pending lazy floating-point state dropped (FPCCR.LSPACT
 * cleared, FPCCR at 0xE000EF34), since nothing returns to it and its
 * preservation would write the faulted stack under the new limit (without
 * the clear, a fault on a stack outside the main one locked the core up
 * after the record's first line, by a mechanism not explained); then the
 * fault handler's own stack and its limit, so nothing more is pushed on a
 * stack that may have overflowed.  Nothing is pushed until the stack
 * pointer is inside the new range.  No C: a compiled prologue could push
 * first.
 */
[[gnu::naked]] void
smlm_nrf54l15_hard_fault(void)
{
	__asm__ volatile (
	    "mrs r0, msp\n\t"
	    "mov r1, lr\n\t"
	    "ldr r2, =0xE000EF34\n\t"
	    "ldr r3, [r2]\n\t"
	    "bic r3, r3, #1\n\t"
	    "str r3, [r2]\n\t"
	    "ldr r2, =smlm_nrf54l15_fault_stack_limit\n\t"
	    "msr msplim, r2\n\t"
	    "ldr r2, =smlm_nrf54l15_fault_stack_top\n\t"
	    "mov sp, r2\n\t"
#ifdef SMLM_NRF54L15_SEED_FRAME_OWN_STACK
	    "mov r0, sp\n\t"
#endif
	    "b smlm_nrf54l15_fault_report\n\t"
	    ".ltorg");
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
	(void)smlm_nrf54l15_write_out(text);
}

/*
 * The fault record: the exception number, the fault status registers,
 * each fault address register only where its valid bit is set, and the
 * return address from a frame the check admits, else that the frame is
 * missing; then the firmware's own lines, and, when a block is open, the
 * end line, faulted, which makes the record the run's result.
 * Then the handler waits; a fault in here locks the core up.
 */
void
smlm_nrf54l15_fault_report(uintptr_t sp, uint32_t exc_return)
{
	uint32_t cfsr = SCB->CFSR;
	smlm_nrf54l15_frame_t frame = smlm_nrf54l15_fault_frame(sp,
	    exc_return, cfsr, (uintptr_t)smlm_nrf54l15_stack_limit,
	    (uintptr_t)smlm_nrf54l15_stack_top);

	/*
	 * A transmit the fault interrupted is stopped, and the record starts
	 * on a line of its own.  The interrupted chunk's bytes were added to
	 * the block's CRC-32 whole, so a block it was part of ends with a
	 * checksum that does not match what arrived, and gives no result.
	 */
	if (smlm_nrf54l15_console_abort())
		(void)smlm_nrf54l15_write("\n", 1);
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
		(void)smlm_nrf54l15_write_out("fault frame missing");
	smlm_nrf54l15_fault_lines();
	(void)smlm_nrf54l15_write_end(SMLM_RUN_RESULT_FAULTED, 0);
	smlm_nrf54l15_wait_for_good();
}
