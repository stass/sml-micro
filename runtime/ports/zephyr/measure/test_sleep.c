/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Most of an hour of sleeping and waking: the core sleeps until a time or a ring, for
 * lengths that move over a few milliseconds, and writes a line each minute.  A
 * reset within it ends the runner's block, so a run that ends is one without a
 * reset, and says how often it slept.
 */

#include <stdbool.h>
#include <stdint.h>

#include "port_test.h"
#include "smlm_zephyr.h"
#include "test_source.h"

/* An hour is the longest that the board's runner waits for a run. */
#define	MINUTES		59
#define	LEAST_US	300
#define	SPAN_US		3700
#define	STEP_US		61
#define	RING_US		200

void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
	smlm_zephyr_doorbell_ring();
}

static bool
test_minutes(void)
{
	uint32_t sleeps = 0;

	for (uint32_t minute = 0; minute < MINUTES; minute++) {
		uint64_t end = smlm_port_test_now() + (uint64_t)60000 *
		    smlm_port_test_ms;

		while (smlm_port_test_now() < end) {
			uint64_t wake = smlm_port_test_now() +
			    smlm_zephyr_ticks_of(LEAST_US +
			    sleeps * STEP_US % SPAN_US);

			smlm_zephyr_doorbell_clear();
			/* Every other wake is a handler's ring. */
			if (sleeps++ % 2 == 0)
				smlm_port_test_device_at(wake -
				    smlm_zephyr_ticks_of(RING_US));
			smlm_zephyr_idle_until(wake);
		}
		smlm_port_test_device_off();
		smlm_port_test_value("minute", "sleeps", sleeps);
	}
	return (true);
}

bool
smlm_port_test_run(void)
{
	return (smlm_port_test_report("minutes", test_minutes()));
}
