/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Seed: a converter that is connected to P1.11 where P1.12 is asked for. */

#include <nrfx_saadc.h>

int	__real_nrfx_saadc_channel_config(const nrfx_saadc_channel_t *channel);
int	__wrap_nrfx_saadc_channel_config(const nrfx_saadc_channel_t *channel);

int
__wrap_nrfx_saadc_channel_config(const nrfx_saadc_channel_t *channel)
{
	nrfx_saadc_channel_t other = *channel;

	if (other.pin_p == NRFX_ANALOG_EXTERNAL_AIN5)
		other.pin_p = NRFX_ANALOG_EXTERNAL_AIN4;
	return (__real_nrfx_saadc_channel_config(&other));
}
