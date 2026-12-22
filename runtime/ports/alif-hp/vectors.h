/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What every vector table of the port's firmwares gives the system
 * exceptions: one handler, which waits.  Reset and the interrupt lines are
 * each table's own.
 */

#ifndef SMLM_ALIF_HP_VECTORS_H
#define SMLM_ALIF_HP_VECTORS_H

typedef void (*smlm_alif_hp_vector)(void);

/* The handlers, entered only by the core. */
[[noreturn]] void	smlm_alif_hp_reset(void);
[[noreturn]] void	smlm_alif_hp_exception(void);

/* The linker script's top of the main stack. */
extern uint32_t	smlm_alif_hp_stack_top[];

/* The index of an interrupt line's entry. */
#define	SMLM_ALIF_HP_VECTOR(irq)	(16 + (irq))

/*
 * The system exceptions' entries, all to the port's one handler; those but
 * HardFault's, for a table that takes the faults itself; and those but
 * SysTick's, for one that takes SysTick.
 */
#define	SMLM_ALIF_HP_EXCEPTION_VECTORS	\
	SMLM_ALIF_HP_NOT_SYSTICK_VECTORS, \
	[15] = smlm_alif_hp_exception	/* SysTick */
#define	SMLM_ALIF_HP_NOT_SYSTICK_VECTORS	\
	[3] = smlm_alif_hp_exception,	/* HardFault */ \
	SMLM_ALIF_HP_COMMON_VECTORS
#define	SMLM_ALIF_HP_OTHER_VECTORS	\
	SMLM_ALIF_HP_COMMON_VECTORS, \
	[15] = smlm_alif_hp_exception	/* SysTick */
#define	SMLM_ALIF_HP_COMMON_VECTORS	\
	[2] = smlm_alif_hp_exception,	/* NMI */ \
	[4] = smlm_alif_hp_exception,	/* MemManage */ \
	[5] = smlm_alif_hp_exception,	/* BusFault */ \
	[6] = smlm_alif_hp_exception,	/* UsageFault */ \
	[7] = smlm_alif_hp_exception,	/* SecureFault */ \
	[11] = smlm_alif_hp_exception,	/* SVCall */ \
	[12] = smlm_alif_hp_exception,	/* DebugMonitor */ \
	[14] = smlm_alif_hp_exception	/* PendSV */

#endif /* SMLM_ALIF_HP_VECTORS_H */
