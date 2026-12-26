/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a board's file holds the devicetree's PWM channels to: element n of the
 * property pwms of the node zephyr,user is its unit's channel 0, and the one pad
 * of that unit is the given one.  The unit's next channel has none, since the glue
 * may use it to keep the unit running.
 */

#ifndef SMLM_ZEPHYR_CHANNEL_PAD_H
#define	SMLM_ZEPHYR_CHANNEL_PAD_H

#include <zephyr/devicetree.h>
#include <zephyr/dt-bindings/pinctrl/nrf-pinctrl.h>

#define	CHANNEL_GROUP(n)						\
	DT_CHILD(DT_PINCTRL_BY_IDX(DT_PWMS_CTLR_BY_IDX(			\
	DT_PATH(zephyr_user), n), 0, 0), group1)
#define	CHANNEL_IS(n, pad)						\
	(DT_PWMS_CHANNEL_BY_IDX(DT_PATH(zephyr_user), n) == 0 &&	\
	DT_PROP_LEN(CHANNEL_GROUP(n), psels) == 1 &&			\
	(DT_PROP_BY_IDX(CHANNEL_GROUP(n), psels, 0) & NRF_PIN_MSK) == (pad))

#endif /* !SMLM_ZEPHYR_CHANNEL_PAD_H */
