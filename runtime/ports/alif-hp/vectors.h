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

/*
 * The lines of the input pins, those of the GPIO ports 0 to 14.  The table does
 * not bring the handler into a firmware with no input: its entries are zero there,
 * so that a stray interrupt goes to an address without the Thumb bit, which faults,
 * and the fault reports it.
 */
[[gnu::weak]] void	smlm_alif_hp_input_irq(void);
#define	SMLM_ALIF_HP_PIN_VECTOR(pin)	\
	[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_GPIO) + (pin)] = \
	    smlm_alif_hp_input_irq
#define	SMLM_ALIF_HP_PORT_VECTORS(port)	\
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 0), \
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 1), \
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 2), \
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 3), \
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 4), \
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 5), \
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 6), \
	SMLM_ALIF_HP_PIN_VECTOR((port) * 8 + 7)
#define	SMLM_ALIF_HP_INPUT_VECTORS	\
	SMLM_ALIF_HP_PORT_VECTORS(0), SMLM_ALIF_HP_PORT_VECTORS(1), \
	SMLM_ALIF_HP_PORT_VECTORS(2), SMLM_ALIF_HP_PORT_VECTORS(3), \
	SMLM_ALIF_HP_PORT_VECTORS(4), SMLM_ALIF_HP_PORT_VECTORS(5), \
	SMLM_ALIF_HP_PORT_VECTORS(6), SMLM_ALIF_HP_PORT_VECTORS(7), \
	SMLM_ALIF_HP_PORT_VECTORS(8), SMLM_ALIF_HP_PORT_VECTORS(9), \
	SMLM_ALIF_HP_PORT_VECTORS(10), SMLM_ALIF_HP_PORT_VECTORS(11), \
	SMLM_ALIF_HP_PORT_VECTORS(12), SMLM_ALIF_HP_PORT_VECTORS(13), \
	SMLM_ALIF_HP_PORT_VECTORS(14)

#endif /* SMLM_ALIF_HP_VECTORS_H */
