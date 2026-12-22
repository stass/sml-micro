/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The universal timer's registers that the port and its probes use, at the
 * offsets the manual's Table 12-15 gives, with the fields they set.  The
 * port runs channel 0.  Private to the port's C files.
 */

#ifndef SMLM_ALIF_HP_UTIMER_H
#define SMLM_ALIF_HP_UTIMER_H

#include <stddef.h>
#include <stdint.h>

/* The global block; the registers the port uses have a bit per channel. */
typedef struct {
	volatile uint32_t	cntr_start;
	volatile uint32_t	cntr_stop;
	volatile uint32_t	cntr_clear;
	volatile const uint32_t	cntr_running;
	volatile uint32_t	driver_oen;
	uint32_t		gap0[3];
	volatile uint32_t	clock_enable;
} utimer_global_t;

static_assert(offsetof(utimer_global_t, clock_enable) == 0x20,
    "UTIMER_GLB_CLOCK_ENABLE");

/* The source registers: the events that start, stop, clear or move a count. */
enum {
	UTIMER_START_1 = 1,
	UTIMER_STOP_1 = 3,
	UTIMER_CLEAR_1 = 5,
	UTIMER_SOURCES = 19,
};

/* One channel's block. */
typedef struct {
	volatile uint32_t	sources[UTIMER_SOURCES];
	uint32_t		gap0[13];
	volatile uint32_t	cntr_ctrl;
	uint32_t		gap1[2];
	volatile uint32_t	compare_ctrl_a;
	volatile uint32_t	compare_ctrl_b;
	volatile uint32_t	buf_op_ctrl;
	uint32_t		gap2[2];
	volatile uint32_t	cntr;		/* written only while stopped */
	volatile uint32_t	cntr_ptr;	/* the last value of a period */
	uint32_t		gap3[10];
	volatile uint32_t	compare_a;
	uint32_t		gap4[17];
	volatile uint32_t	chan_interrupt;	/* a set bit clears its event */
	volatile uint32_t	chan_interrupt_mask;
} utimer_channel_t;

static_assert(offsetof(utimer_channel_t, cntr_ctrl) == 0x80,
    "CNTR_CTRL");
static_assert(offsetof(utimer_channel_t, buf_op_ctrl) == 0x94,
    "BUF_OP_CTRL");
static_assert(offsetof(utimer_channel_t, cntr) == 0xa0, "CNTR");
static_assert(offsetof(utimer_channel_t, compare_a) == 0xd0,
    "COMPARE_A");
static_assert(offsetof(utimer_channel_t, chan_interrupt) == 0x118,
    "CHAN_INTERRUPT");

#define	UTIMER	\
	((utimer_global_t *)(uintptr_t)0x48000000u)
#define	UTIMER_CH0	\
	((utimer_channel_t *)(uintptr_t)0x48001000u)
#define	UTIMER_CH0_BIT	(1u << 0)

/* sources[*_1]: the global block's start, stop or clear acts on it. */
#define	UTIMER_PGM_EN	(1u << 31)
/* cntr_ctrl: the counter enabled, upward from zero to cntr_ptr. */
#define	UTIMER_CNTR_EN	(1u << 0)
/* compare_ctrl_a: the match enabled, its driver off. */
#define	UTIMER_COMPARE_EN	(1u << 11)
/* chan_interrupt and its mask: compare A's event, and all eight. */
#define	UTIMER_COMPARE_A	(1u << 0)
#define	UTIMER_EVENTS	0xffu

#endif /* SMLM_ALIF_HP_UTIMER_H */
