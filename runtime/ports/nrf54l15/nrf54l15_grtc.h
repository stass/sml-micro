/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The GRTC as the port's C uses it, after nrf.h: which compare channel and
 * interrupt serves what, the counter's range, and its sleep settings.  The
 * Secure application's register set and interrupt group are the GRTC's
 * group 2 (GRTC_IRQ_GROUP); the idle's wake and the test firmware's device
 * take groups 3 and 1, so each has a line and a priority of its own:
 * highest first, the alarm, the device (a posting source), the wake.
 */

#ifndef SMLM_NRF54L15_GRTC_PORT_H
#define	SMLM_NRF54L15_GRTC_PORT_H

#include <stdint.h>

static_assert(GRTC_IRQ_GROUP == 2,
    "the port is built for the Secure application core");

enum {
	SMLM_NRF54L15_CC_ALARM = 1,
	SMLM_NRF54L15_CC_WAKE = 2,
	SMLM_NRF54L15_CC_DEVICE = 3,
	SMLM_NRF54L15_GRTC_CHANNELS = sizeof(((NRF_GRTC_Type *)0)->CC) /
	    sizeof(((NRF_GRTC_Type *)0)->CC[0]),
	/*
	 * The wake time is one cycle of the 32.768 kHz clock, its reset
	 * value, ahead of a compare, enough for a wake from System ON's
	 * sleep; the sleep timeout keeps the counter awake that long and two
	 * cycles more.
	 */
	SMLM_NRF54L15_GRTC_WAKETIME = 1,
	SMLM_NRF54L15_GRTC_TIMEOUT = 4,
};

#define	SMLM_NRF54L15_IRQ_ALARM		GRTC_2_IRQn
#define	SMLM_NRF54L15_INTENSET_ALARM	INTENSET2
#define	SMLM_NRF54L15_IRQ_WAKE		GRTC_3_IRQn
#define	SMLM_NRF54L15_INTENSET_WAKE	INTENSET3
#define	SMLM_NRF54L15_INTENCLR_WAKE	INTENCLR3
#define	SMLM_NRF54L15_IRQ_DEVICE	GRTC_1_IRQn
#define	SMLM_NRF54L15_INTENSET_DEVICE	INTENSET1
#define	SMLM_NRF54L15_INTENCLR_DEVICE	INTENCLR1

/* Two to the counter's width: a compare's high half is its upper bits. */
#define	SMLM_NRF54L15_GRTC_LIMIT					\
	(((uint64_t)(GRTC_CC_CCH_CCH_Msk >> GRTC_CC_CCH_CCH_Pos) + 1) << 32)

/* Channel's compare event cleared, then its line's pending bit. */
void	smlm_nrf54l15_compare_clear(uint32_t channel, IRQn_Type irq);

/* Every channel and GRTC interrupt disabled, every compare event clear. */
void	smlm_nrf54l15_grtc_quiesce(void);

#endif /* SMLM_NRF54L15_GRTC_PORT_H */
