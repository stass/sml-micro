/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The device header CMSIS-Core asks of its user, for the Cortex-M55-HP of
 * an Alif Ensemble E3 part: the core's configuration, the interrupt
 * numbers, and the addresses of what the port drives.  Each value comes
 * from Alif's E3 hardware reference manual (AHRM0007 v2.11, cited as the
 * manual) or from the core's own identification registers as the debugger
 * read them on the board; nothing of Alif's device pack is used.  The
 * memories' extents are the link's (alif_hp.ld), where the manual's
 * global memory map is cited.
 */

#ifndef SMLM_ALIF_HP_H
#define SMLM_ALIF_HP_H

/*
 * The core's configuration, read from its identification registers:
 * CPUID names a Cortex-M55 r1p0; MVFR0-2 a scalar FPU of single and double
 * precision and MVE for integers and floats; CLIDR both L1 caches; PMU_TYPE
 * eight event counters.  The security extension is implemented and the
 * core starts in Secure state; the port configures no SAU region.
 */
#define	__CM55_REV		0x0100u
#define	__FPU_PRESENT		1u
#define	__FPU_DP		1u
#define	__MVE_PRESENT		1u
#define	__MVE_FP		1u
#define	__DSP_PRESENT		1u
#define	__MPU_PRESENT		1u
#define	__SAUREGION_PRESENT	1u
#define	__ICACHE_PRESENT	1u
#define	__DCACHE_PRESENT	1u
#define	__VTOR_PRESENT		1u
#define	__PMU_PRESENT		1u
#define	__PMU_NUM_EVENTCNT	8u
#define	__Vendor_SysTickConfig	0u

/*
 * The NVIC takes 480 external interrupts with 256 priority levels, so
 * eight priority bits (the manual, 2.1.1).
 */
#define	__NVIC_PRIO_BITS	8u
#define	SMLM_ALIF_HP_IRQ_LINES	480u

/*
 * The exception numbers CMSIS-Core's functions take: the system exceptions
 * of Armv8-M below zero, the device's interrupt lines from zero.  Of those
 * it names the port's: the UART's, that of pin 0 of GPIO port 0, which the lines
 * of the other pins of the ports 0 to 14 follow in order, and the first request
 * of the universal timer's channel 0 (the manual's Table 10-19).
 */
typedef enum IRQn {
	NonMaskableInt_IRQn = -14,
	HardFault_IRQn = -13,
	MemoryManagement_IRQn = -12,
	BusFault_IRQn = -11,
	UsageFault_IRQn = -10,
	SecureFault_IRQn = -9,
	SVCall_IRQn = -5,
	DebugMonitor_IRQn = -4,
	PendSV_IRQn = -2,
	SysTick_IRQn = -1,
	SMLM_ALIF_HP_IRQ_UART4 = 128,
	SMLM_ALIF_HP_IRQ_GPIO = 179,
	SMLM_ALIF_HP_IRQ_TIMER = 377,
} IRQn_Type;

#include "core_cm55.h"

#endif /* SMLM_ALIF_HP_H */
