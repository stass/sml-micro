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
 *      below the stack, every interrupt masked, and no run begun, so a
 *      fault from here on finds the state its record reads;
 *   2. two memory regions, where the core's default map is wrong for this
 *      chip: the registers below 0x2000_0000 as Device memory, and MRAM
 *      read-only, both never executed, in fault handlers too;
 *   3. the machine quiet: this image's vector table in use, the timer and
 *      UART4 stopped, SysTick stopped, every interrupt line disabled with
 *      nothing pending, and PendSV and SysTick's pending states cleared,
 *      whatever an earlier life left;
 *   4. DTCM's initial contents copied from their load image in ITCM, by a
 *      scalar loop, and zeroed data cleared;
 *   5. access to the floating-point and vector registers, and the FPU's
 *      modes IEEE 754's: round to nearest, no flush to zero, no default
 *      NaN, IEEE half precision;
 *   6. both caches invalidated and enabled;
 *   7. the firmware run, interrupts still masked.
 *
 * Every fault escalates to HardFault; it and every other system exception
 * enter the fault record (fault.h), which moves to a stack of its own.
 * Nothing returns into code that faulted.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "vectors.h"

/* The linker script's symbols (alif_hp_sections.ld). */
extern uint32_t smlm_alif_hp_stack_limit[];
extern uint32_t smlm_alif_hp_data_load[];
extern uint32_t smlm_alif_hp_data_start[];
extern uint32_t smlm_alif_hp_data_end[];
extern uint32_t smlm_alif_hp_bss_start[];
extern uint32_t smlm_alif_hp_bss_end[];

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

/*
 * The vector table: the initial stack pointer, the system exceptions of
 * Armv8-M and the timer's line, the last one the port drives.  No other
 * line is enabled, so the table gives none an entry.
 */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_alif_hp_vector
    smlm_alif_hp_vectors[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER) + 1] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)smlm_alif_hp_stack_top,
	[1] = smlm_alif_hp_reset,
	SMLM_ALIF_HP_EXCEPTION_VECTORS,
	[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER)] = smlm_alif_hp_timer_irq,
};

/*
 * The regions of the Secure memory protection unit, the only ones set: the
 * chip's register blocks below 0x2000_0000 and its whole MRAM range (Alif's
 * E3 hardware reference manual, AHRM0007 v2.11, Table 9-1), whatever part
 * of it this part holds.
 */
#define	SMLM_ALIF_HP_REGISTERS_BASE	0x1a000000u
#define	SMLM_ALIF_HP_REGISTERS_LAST	0x1affffffu
#define	SMLM_ALIF_HP_MRAM_BASE		0x80000000u
#define	SMLM_ALIF_HP_MRAM_LAST		0x82ffffffu
static_assert(SMLM_ALIF_HP_REGISTERS_BASE % 32 == 0 &&
    SMLM_ALIF_HP_REGISTERS_LAST % 32 == 31 &&
    SMLM_ALIF_HP_MRAM_BASE % 32 == 0 && SMLM_ALIF_HP_MRAM_LAST % 32 == 31,
    "a region is a whole number of 32-byte units");

/*
 * The attribute bytes the regions index: Device-nGnRE, which is neither
 * gathered nor reordered, and Normal write-through memory that allocates on
 * a read, as the default map has MRAM.
 */
#define	SMLM_ALIF_HP_ATTR_DEVICE	0u
#define	SMLM_ALIF_HP_ATTR_MRAM		1u
#define	SMLM_ALIF_HP_ATTRIBUTES		\
	((0x04u << MPU_MAIR0_Attr0_Pos) | (0xaau << MPU_MAIR0_Attr1_Pos))

/* RBAR's access field: privileged code may write, or only read. */
#define	SMLM_ALIF_HP_AP_WRITE	(0u << MPU_RBAR_AP_Pos)
#define	SMLM_ALIF_HP_AP_READ	(2u << MPU_RBAR_AP_Pos)

/* A region, never executed, from base to the last byte before a boundary. */
static void
set_region(uint32_t number, uint32_t base, uint32_t last, uint32_t access,
    uint32_t attribute)
{
	MPU->RNR = number;
	MPU->RBAR = base | access | MPU_RBAR_XN_Msk;
	MPU->RLAR = (last & MPU_RLAR_LIMIT_Msk) |
	    (attribute << MPU_RLAR_AttrIndx_Pos) | MPU_RLAR_EN_Msk;
}

/*
 * A core reset leaves the unit off with every region disabled.  When the
 * reset path is entered again without one, the unit is on and each write to
 * a region, the attributes and the control stores the value that is there:
 * the unit is never turned off, so the regions hold throughout.  The
 * default map stays the background.  It runs before DTCM is loaded, so it
 * reads no constant there.
 */
static void
set_regions(void)
{
	uint32_t control = MPU_CTRL_PRIVDEFENA_Msk | MPU_CTRL_ENABLE_Msk;

#ifndef SMLM_ALIF_HP_SEED_REGIONS_NOT_IN_HANDLERS
	control |= MPU_CTRL_HFNMIENA_Msk;
#endif
	MPU->MAIR0 = SMLM_ALIF_HP_ATTRIBUTES;
#ifndef SMLM_ALIF_HP_SEED_NO_REGISTER_REGION
	set_region(0, SMLM_ALIF_HP_REGISTERS_BASE, SMLM_ALIF_HP_REGISTERS_LAST,
	    SMLM_ALIF_HP_AP_WRITE, SMLM_ALIF_HP_ATTR_DEVICE);
#endif
#ifndef SMLM_ALIF_HP_SEED_NO_MRAM_REGION
	set_region(1, SMLM_ALIF_HP_MRAM_BASE, SMLM_ALIF_HP_MRAM_LAST,
	    SMLM_ALIF_HP_AP_READ, SMLM_ALIF_HP_ATTR_MRAM);
#endif
	__DMB();
	MPU->CTRL = control;
	__DSB();
	__ISB();
}

void
smlm_alif_hp_interrupts_off(void)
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
 * The devices first, since a line stays high, and pending, while its event
 * is raised.  It runs before DTCM is loaded, so nothing it calls reads a
 * constant or a variable there.
 */
static void
quiesce(void)
{
	/* The table's address, the base of ITCM, as at a core reset. */
	SCB->VTOR = 0;
#ifndef SMLM_ALIF_HP_SEED_KEEP_TIMER
	smlm_alif_hp_channel_stop();
#endif
	smlm_alif_hp_console_stop();
	smlm_alif_hp_interrupts_off();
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
	smlm_alif_hp_run_none();
	set_regions();
	quiesce();
	load_dtcm();
	fpu_on();
	SCB_EnableICache();
	SCB_EnableDCache();
	smlm_alif_hp_firmware();
}
