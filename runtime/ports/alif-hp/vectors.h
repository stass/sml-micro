/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What every vector table of the port's firmwares gives the system
 * exceptions: the fault record's entry.  Reset and the interrupt lines are
 * each table's own.
 */

#ifndef SMLM_ALIF_HP_VECTORS_H
#define SMLM_ALIF_HP_VECTORS_H

#include "fault.h"

typedef void (*smlm_alif_hp_vector)(void);

/* The handlers, entered only by the core. */
[[noreturn]] void	smlm_alif_hp_reset(void);

/*
 * The image's one vector table, at the base of ITCM.  The linker takes the
 * port's from the library (vectors.c) only when the firmware defines none.
 */
extern const smlm_alif_hp_vector	smlm_alif_hp_vectors[];

/* The linker script's top of the main stack. */
extern uint32_t	smlm_alif_hp_stack_top[];

/* The index of an interrupt line's entry. */
#define	SMLM_ALIF_HP_VECTOR(irq)	(16 + (irq))

/*
 * The system exceptions' entries, all to the fault record; those but
 * HardFault's, for a table that takes the faults itself; and those but
 * SysTick's, for one that takes SysTick.
 */
#define	SMLM_ALIF_HP_EXCEPTION_VECTORS	\
	SMLM_ALIF_HP_NOT_SYSTICK_VECTORS, \
	[15] = smlm_hard_fault	/* SysTick */
#define	SMLM_ALIF_HP_NOT_SYSTICK_VECTORS	\
	[3] = smlm_hard_fault,	/* HardFault */ \
	SMLM_ALIF_HP_COMMON_VECTORS
#define	SMLM_ALIF_HP_OTHER_VECTORS	\
	SMLM_ALIF_HP_COMMON_VECTORS, \
	[15] = smlm_hard_fault	/* SysTick */
#define	SMLM_ALIF_HP_COMMON_VECTORS	\
	[2] = smlm_hard_fault,	/* NMI */ \
	[4] = smlm_hard_fault,	/* MemManage */ \
	[5] = smlm_hard_fault,	/* BusFault */ \
	[6] = smlm_hard_fault,	/* UsageFault */ \
	[7] = smlm_hard_fault,	/* SecureFault */ \
	[11] = smlm_hard_fault,	/* SVCall */ \
	[12] = smlm_hard_fault,	/* DebugMonitor */ \
	[14] = smlm_hard_fault	/* PendSV */

#endif /* SMLM_ALIF_HP_VECTORS_H */
