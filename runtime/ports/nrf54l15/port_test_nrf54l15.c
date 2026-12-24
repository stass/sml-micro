/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's side of the ports' shared tests (port_test.h), and their
 * firmware's entry.  The GRTC's device channel plays the device.
 */

#include "nrf54l15.h"
#include "port_test.h"
#include "test_device.h"

const uint32_t smlm_port_test_ms = SMLM_NRF54L15_TICK_HZ / 1000;
const bool smlm_port_test_board_clock = true;
const bool smlm_port_test_idle_keeps_mask = true;

uint64_t
smlm_port_test_now(void)
{
	return (smlm_nrf54l15_now());
}

void
smlm_port_test_doorbell_ring(void)
{
	smlm_nrf54l15_doorbell_ring();
}

void
smlm_port_test_doorbell_clear(void)
{
	smlm_nrf54l15_doorbell_clear();
}

void
smlm_port_test_idle_until(uint64_t wake)
{
	smlm_nrf54l15_idle_until(wake);
}

bool
smlm_port_test_post(uint32_t queue, const smlm_event_t *event)
{
	return (smlm_nrf54l15_post(queue, event));
}

void
smlm_port_test_quiesce(void)
{
	smlm_nrf54l15_quiesce();
}

smlm_err
smlm_port_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	smlm_nrf54l15_arenas_t place = smlm_nrf54l15_arenas();
	const smlm_arena_t arenas[] = {
		{ place.normal, place.normal_bytes, SMLM_MEMORY_NORMAL },
	};

	return (smlm_nrf54l15_init(out, arenas, 1, config));
}

void
smlm_port_test_device_at(uint64_t at)
{
	smlm_nrf54l15_device_at(at);
}

bool
smlm_port_test_device_fired(void)
{
	return (smlm_nrf54l15_device_fired());
}

void
smlm_port_test_device_off(void)
{
	smlm_nrf54l15_device_off();
}

/* The device with its line off, and the line alone. */
bool
smlm_port_test_source_on(uint32_t number)
{
	switch (number) {
	case 0:
		smlm_nrf54l15_device_at(SMLM_NEVER - 1);
		smlm_nrf54l15_device_line(false);
		return (true);
	case 1:
		smlm_nrf54l15_device_line(true);
		return (true);
	default:
		return (false);
	}
}

void
smlm_port_test_sources_off(void)
{
	smlm_nrf54l15_device_off();
}

bool
smlm_port_test_quiet(void)
{
	return (smlm_nrf54l15_grtc_quiet() && smlm_nrf54l15_lines_quiet());
}

/* No watchdog runs. */
void
smlm_port_test_pass(void)
{
}

void
smlm_port_test_say(const char *line)
{
	(void)smlm_nrf54l15_write_out(line);
}

void
smlm_nrf54l15_device_irq(void)
{
	smlm_port_test_device_irq();
}

void
smlm_nrf54l15_main(void)
{
	bool ok;

	smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);
	ok = smlm_port_test_run();
	smlm_nrf54l15_run_end(ok ? SMLM_RUN_RESULT_PASSED :
	    SMLM_RUN_RESULT_FAILED, ok ? 0 : 1);
}
