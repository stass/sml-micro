/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the test firmware has beside the port: something that happens at a
 * time, seen from a handler or from a thread above the engine's, interrupts
 * masked as the kernel masks them, and a finer clock than the kernel's.  No
 * name of Zephyr's appears here.
 */

#ifndef SMLM_ZEPHYR_TEST_SOURCE_H
#define	SMLM_ZEPHYR_TEST_SOURCE_H

#include <stdbool.h>
#include <stdint.h>

/* A thread's name and priority, for the record of the firmware's threads. */
#define	SMLM_ZEPHYR_TEST_THREAD		"publisher"
#define	SMLM_ZEPHYR_TEST_PRIORITY	0

/*
 * source_at has fired called once at that time, at once for one that has
 * passed, by the kernel timer's handler or by a thread that the handler wakes.
 * source_off stops one that is still to come.
 */
void	smlm_zephyr_source_at(uint64_t at, bool by_thread,
	    void (*fired)(void));
void	smlm_zephyr_source_off(void);

/*
 * Masks interrupts for the engine thread, and undoes it with what the mask
 * returned.  A wait of the thread opens them until it returns.
 */
uint32_t	smlm_zephyr_mask(void);
void		smlm_zephyr_unmask(uint32_t key);

/* The kernel's whole ticks in a millisecond, under port_test.h's name. */
extern const uint32_t	smlm_port_test_ms;

/* The least ticks that hold so many microseconds, for a time that a test sets. */
static inline uint64_t
smlm_zephyr_ticks_of(uint32_t us)
{
	return (((uint64_t)us * smlm_port_test_ms + 999) / 1000);
}

/* The microseconds since the clock reached a tick, to the microsecond. */
uint64_t	smlm_zephyr_us_since(uint64_t tick);

/*
 * A count that goes on at one rate while the core is awake and stands while it
 * sleeps; it wraps at 32 bits.
 */
uint32_t	smlm_zephyr_awake(void);

/*
 * Interrupts the engine thread again and again: by the handler of a kernel
 * timer, and at every other time by the source's thread too, which the handler
 * wakes.  Each writes all of the FPU's registers and its modes, the registers
 * by code that its compiler saves them for.  disturbed counts the times that
 * the engine thread was the one interrupted, those that the thread followed, and
 * those interrupted at a place from from to below to.
 */
typedef struct smlm_zephyr_disturbed {
	uint32_t	handlers;
	uint32_t	threads;
	uint32_t	inside;
} smlm_zephyr_disturbed_t;

/* Writes all of the FPU's registers and its modes, telling the compiler. */
void			smlm_zephyr_write_registers(void);

void			smlm_zephyr_disturb(uintptr_t from, uintptr_t to);
smlm_zephyr_disturbed_t	smlm_zephyr_disturbed(void);
smlm_zephyr_disturbed_t	smlm_zephyr_disturb_off(void);

/* The most bytes of the engine thread's stack that were ever written. */
uint32_t	smlm_zephyr_stack_deepest(void);

/* The core's own cycle counter, which wraps at 32 bits, and its start. */
void		smlm_zephyr_cycles_start(void);
uint32_t	smlm_zephyr_cycles(void);

#endif /* SMLM_ZEPHYR_TEST_SOURCE_H */
