/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A device for the port's test firmware (test_device.c), outside the port's
 * library and its interface: device_at makes a GRTC channel raise its
 * interrupt at at (at once for a passed time) on a line of its own, between
 * the alarm's priority and the wake's; device_fired, from its handler,
 * clears its event and reports whether it had fired; device_off disables
 * it, its interrupt and its line; device_line turns its line alone on or
 * off.  The handler, smlm_nrf54l15_device_irq,
 * is the firmware's; the vector table names it, and without one the
 * device's interrupt is a fault.
 */

#ifndef SMLM_NRF54L15_TEST_DEVICE_H
#define	SMLM_NRF54L15_TEST_DEVICE_H

#include <stdbool.h>
#include <stdint.h>

void	smlm_nrf54l15_device_at(uint64_t at);
bool	smlm_nrf54l15_device_fired(void);
void	smlm_nrf54l15_device_off(void);
void	smlm_nrf54l15_device_line(bool on);
void	smlm_nrf54l15_device_irq(void);

#endif /* SMLM_NRF54L15_TEST_DEVICE_H */
