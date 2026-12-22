/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The park image: the HP core's boot entry on a board set up for test
 * runs.  The Secure Enclave releases the core only when its boot table
 * names an HP image, and this one exists only for that.  It is a vector
 * table at the base of ITCM and one loop with interrupts masked; it turns
 * nothing on (no clock, device, cache or FPU), so nothing it could leave
 * running needs to be listed or stopped before a load replaces it.  Every
 * exception the core can take with interrupts masked, NMI and the faults,
 * enters the same loop, so a halted core is always found there; the
 * exception number in IPSR then says how it got there.
 */

#include <stdint.h>

#include "alif_hp.h"

/*
 * The initial stack pointer, 8 KB into DTCM.  Nothing here uses a stack, so
 * it is no symbol of the link: a set-up board holds this image, and the setup
 * check compares its bytes, which no change of the firmware's layout may
 * change.
 */
#define	PARK_STACK	0x20002000u

[[noreturn]] void	smlm_alif_hp_park(void);

typedef void (*smlm_alif_hp_vector)(void);

extern const smlm_alif_hp_vector	smlm_alif_hp_vectors[];

/* The initial stack pointer, then the fifteen system exceptions. */
[[gnu::section(".vectors")]]
const smlm_alif_hp_vector smlm_alif_hp_vectors[16] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)PARK_STACK,
	[1] = smlm_alif_hp_park,
	[2] = smlm_alif_hp_park,	/* NMI */
	[3] = smlm_alif_hp_park,	/* HardFault */
	[4] = smlm_alif_hp_park,	/* MemManage */
	[5] = smlm_alif_hp_park,	/* BusFault */
	[6] = smlm_alif_hp_park,	/* UsageFault */
	[7] = smlm_alif_hp_park,	/* SecureFault */
	[11] = smlm_alif_hp_park,	/* SVCall */
	[12] = smlm_alif_hp_park,	/* DebugMonitor */
	[14] = smlm_alif_hp_park,	/* PendSV */
	[15] = smlm_alif_hp_park,	/* SysTick */
};

[[noreturn]] void
smlm_alif_hp_park(void)
{
	__disable_irq();
	for (;;)
		;
}
