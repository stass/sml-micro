/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the test of ticks (port_test.h) asks of the nRF54L15: its clock counts
 * microseconds itself, and the core's cycle counter stands while it sleeps.
 */

#include <stdint.h>

#include "measure.h"
#include "nrf54l15.h"
#include "port_test.h"

uint64_t
smlm_port_test_us_since(uint64_t tick)
{
	static_assert(SMLM_NRF54L15_TICK_HZ == 1000000, "a tick is not a us");

	return (smlm_nrf54l15_now() - tick);
}

void
smlm_port_test_awake_start(void)
{
	smlm_measure_cycles_start();
}

uint32_t
smlm_port_test_awake(void)
{
	return (smlm_measure_cycles());
}
