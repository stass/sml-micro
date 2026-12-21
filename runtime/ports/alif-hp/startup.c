/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Reset and exception entry of the HP core's firmware.  The core starts
 * in Secure state from the vector table at the base of ITCM, whoever put
 * the image there: the Secure Enclave at a cold boot, or the debugger
 * before a core reset.  Startup cannot tell the two apart and needs not.
 *
 * The reset path brings the core to what the runtime assumes before any
 * of the firmware's code runs, in this order:
 *   1. the main stack's limit, so an overflow faults instead of writing
 *      below the stack, and every interrupt masked;
 *   2. the machine quiet: SysTick stopped, every interrupt line disabled
 *      with nothing pending, and PendSV and SysTick's pending states
 *      cleared, whatever an earlier life left;
 *   3. DTCM's initial contents copied from their load image in ITCM, by a
 *      scalar loop, and zeroed data cleared;
 *   4. access to the floating-point and vector registers, and the FPU's
 *      modes IEEE 754's: round to nearest, no flush to zero, no default
 *      NaN, IEEE half precision;
 *   5. both caches invalidated and enabled;
 *   6. the firmware run.
 *
 * Every fault escalates to HardFault; it and every other system exception
 * enter one handler, which waits with interrupts masked.  Nothing returns
 * into code that faulted.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"

/* The linker script's symbols (alif_hp_sections.ld). */
extern uint32_t smlm_alif_hp_stack_limit[];
extern uint32_t smlm_alif_hp_stack_top[];
extern uint32_t smlm_alif_hp_data_load[];
extern uint32_t smlm_alif_hp_data_start[];
extern uint32_t smlm_alif_hp_data_end[];
extern uint32_t smlm_alif_hp_bss_start[];
extern uint32_t smlm_alif_hp_bss_end[];

/* The handlers the vector table names; each is entered only by the core. */
[[noreturn]] void	smlm_alif_hp_reset(void);
[[noreturn]] void	smlm_alif_hp_exception(void);

/*
 * The mode fields of FPSCR and FPDSCR, at the same bits in both:
 * alternative half precision (AHP), default NaN (DN), flush-to-zero of
 * single and double precision (FZ) and of half precision (FZ16), and the
 * rounding mode (RMode).  Zero in each is IEEE 754's behavior.
 */
#define	SMLM_ALIF_HP_FPSCR_MODES	(FPU_FPDSCR_AHP_Msk | \
	FPU_FPDSCR_DN_Msk | FPU_FPDSCR_FZ_Msk | FPU_FPDSCR_FZ16_Msk | \
	FPU_FPDSCR_RMode_Msk)

/* CPACR's fields for coprocessors 10 and 11: full access to both. */
#define	SMLM_ALIF_HP_CPACR_FP	((3u << 20) | (3u << 22))

/* The NVIC's enable and pending words that hold every line, one bit each. */
#define	SMLM_ALIF_HP_NVIC_WORDS	((SMLM_ALIF_HP_IRQ_LINES + 31) / 32)
static_assert(SMLM_ALIF_HP_NVIC_WORDS <= sizeof NVIC->ICER / sizeof NVIC->ICER[0],
    "the device has more interrupt lines than CMSIS-Core's NVIC holds");

typedef void (*smlm_alif_hp_vector)(void);

/*
 * The vector table: the initial stack pointer and the fifteen system
 * exceptions of Armv8-M.  The port drives no device interrupt, and every
 * line is disabled at reset, so the table has no entry for one.
 */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_alif_hp_vector smlm_alif_hp_vectors[16] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)smlm_alif_hp_stack_top,
	[1] = smlm_alif_hp_reset,
	[2] = smlm_alif_hp_exception,	/* NMI */
	[3] = smlm_alif_hp_exception,	/* HardFault */
	[4] = smlm_alif_hp_exception,	/* MemManage */
	[5] = smlm_alif_hp_exception,	/* BusFault */
	[6] = smlm_alif_hp_exception,	/* UsageFault */
	[7] = smlm_alif_hp_exception,	/* SecureFault */
	[11] = smlm_alif_hp_exception,	/* SVCall */
	[12] = smlm_alif_hp_exception,	/* DebugMonitor */
	[14] = smlm_alif_hp_exception,	/* PendSV */
	[15] = smlm_alif_hp_exception,	/* SysTick */
};

static void
quiesce(void)
{
	SysTick->CTRL = 0;
	for (uint32_t i = 0; i < SMLM_ALIF_HP_NVIC_WORDS; i++) {
		NVIC->ICER[i] = UINT32_MAX;
		NVIC->ICPR[i] = UINT32_MAX;
	}
	SCB->ICSR = SCB_ICSR_PENDSVCLR_Msk | SCB_ICSR_PENDSTCLR_Msk;
	__DSB();
	__ISB();
}

/*
 * Word by word, through volatile accesses, so the compiler makes neither
 * a library call nor a vector loop of it: nothing but scalar loads reads
 * ITCM as data.
 */
static void
load_dtcm(void)
{
	volatile const uint32_t *from = smlm_alif_hp_data_load;
	volatile uint32_t *to = smlm_alif_hp_data_start;

	while (to < smlm_alif_hp_data_end)
		*to++ = *from++;
	for (to = smlm_alif_hp_bss_start; to < smlm_alif_hp_bss_end; to++)
		*to = 0;
}

static void
fpu_on(void)
{
	SCB->CPACR |= SMLM_ALIF_HP_CPACR_FP;
	__DSB();
	__ISB();
	__set_FPSCR(__get_FPSCR() & ~SMLM_ALIF_HP_FPSCR_MODES);
	FPU->FPDSCR &= ~SMLM_ALIF_HP_FPSCR_MODES;
}

void
smlm_alif_hp_reset(void)
{
	__set_MSPLIM((uint32_t)(uintptr_t)smlm_alif_hp_stack_limit);
	__disable_irq();
	quiesce();
	load_dtcm();
	fpu_on();
	SCB_EnableICache();
	SCB_EnableDCache();
	smlm_alif_hp_firmware();
}

void
smlm_alif_hp_exception(void)
{
	__disable_irq();
	for (;;)
		;
}
