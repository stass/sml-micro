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

#include "smlm_zephyr.h"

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

/*
 * How much later a test may see a time than it would alone: the radio's
 * handlers and the threads above the engine's come first.
 */
#ifdef SMLM_ZEPHYR_RADIO
#define	SMLM_ZEPHYR_TEST_LATER_US	1000
#else
#define	SMLM_ZEPHYR_TEST_LATER_US	0
#endif

/* The kernel's ticks in a millisecond, rounded up, under port_test.h's name. */
extern const uint32_t	smlm_port_test_ms;

/* The least ticks that hold so many microseconds, for a time that a test sets. */
static inline uint64_t
smlm_zephyr_ticks_of(uint32_t us)
{
	return (((uint64_t)us * smlm_zephyr_tick_hz + 999999) / 1000000);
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

/* When the core last went to sleep, by its cycle counter. */
uint32_t	smlm_zephyr_asleep_at(void);

/*
 * Keeps the core busy above the engine thread once, for so many microseconds
 * from a time on: by the handler of a kernel timer, or by the source's thread,
 * which the handler wakes.
 */
void	smlm_zephyr_burden_at(uint64_t at, uint32_t us, bool by_thread);

/*
 * The radio, in a firmware that has one.  The main thread starts it at boot, or
 * behind radio_go where the firmware's code says that it waits, and radio_stop
 * ends it.  started is
 * positive until the start has ended, and then zero or its error.  sent counts
 * the packets behind each of which the radio's interrupt came, latest_us is
 * the longest that one took from the packet's end to where the controller has
 * told the radio what comes next, since it was last asked, and allows_us how
 * long the controller gives it.
 */
extern const bool	smlm_zephyr_radio_waits;

void		smlm_zephyr_radio_go(void);
void		smlm_zephyr_radio_stop(void);
int32_t		smlm_zephyr_radio_started(void);
uint32_t	smlm_zephyr_radio_sent(void);
uint32_t	smlm_zephyr_radio_latest_us(void);
uint32_t	smlm_zephyr_radio_allows_us(void);

/* Where Zephyr's settings are written, and its storage, as offsets in flash. */
typedef struct smlm_zephyr_span {
	uint32_t	from;
	uint32_t	to;
} smlm_zephyr_span_t;

smlm_zephyr_span_t	smlm_zephyr_settings_span(void);
smlm_zephyr_span_t	smlm_zephyr_storage_span(void);

/* The most bytes of the engine thread's stack that were ever written. */
uint32_t	smlm_zephyr_stack_deepest(void);

/*
 * The core's own cycle counter, which wraps at 32 bits, and its start.  A sleep
 * of the core can lose it: start it again behind one.
 */
#define	SMLM_ZEPHYR_TEST_CYCLES_PER_US	128

void		smlm_zephyr_cycles_start(void);
uint32_t	smlm_zephyr_cycles(void);

#endif /* SMLM_ZEPHYR_TEST_SOURCE_H */
