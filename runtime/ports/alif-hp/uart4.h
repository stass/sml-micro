/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * UART4's registers, a word apart, at the offsets the manual's Table 14-141
 * gives, and the fields more than one file uses.  Private to the port's C
 * files and its tests.
 */

#ifndef SMLM_ALIF_HP_UART4_H
#define SMLM_ALIF_HP_UART4_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
	volatile uint32_t	rbr_thr_dll;
	volatile uint32_t	ier_dlh;
	volatile uint32_t	iir_fcr;
	volatile uint32_t	lcr;
	volatile uint32_t	mcr;
	volatile const uint32_t	lsr;
	uint32_t		gap0[25];
	volatile const uint32_t	usr;
	uint32_t		gap1[2];
	volatile uint32_t	srr;
	uint32_t		gap2[13];
	volatile uint32_t	dlf;
} uart4_t;

static_assert(offsetof(uart4_t, lsr) == 0x14, "LSR");
static_assert(offsetof(uart4_t, usr) == 0x7c, "USR");
static_assert(offsetof(uart4_t, srr) == 0x88, "SRR");
static_assert(offsetof(uart4_t, dlf) == 0xc0, "DLF");

#define	UART4		((uart4_t *)(uintptr_t)0x4901c000u)
/* ier_dlh: an interrupt while the transmit FIFO is empty. */
#define	UART4_IER_THRE	(1u << 1)
/* lsr: the transmitter empty; clear while the UART is in reset. */
#define	UART4_LSR_TEMT	(1u << 6)

/* Each FIFO's length. */
#define	UART4_FIFO_BYTES	32u

#endif /* SMLM_ALIF_HP_UART4_H */
