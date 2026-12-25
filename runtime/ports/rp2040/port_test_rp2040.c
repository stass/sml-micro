/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's side of the ports' shared tests (port_test.h), and their
 * firmware's entry.  The timer's third alarm plays the device.  The watchdog
 * is fed by the test's own loop, once a pass, by the idle and by every line
 * written, and never by the engine: a run of the engine that does not return
 * within the watchdog's period ends in BOOTSEL.
 */

#include "hardware/structs/nvic.h"
#include "hardware/structs/timer.h"
#include "hardware/sync.h"

#include "port_test.h"
#include "rp2040.h"
#include "timer.h"

#define DEVICE		(1u << SMLM_RP2040_ALARM_DEVICE)
#define DEVICE_LINE	SMLM_RP2040_ALARM_LINE(SMLM_RP2040_ALARM_DEVICE)

enum {
	STARTED = 1,
	ENDED = 2,
};

const uint64_t smlm_rp2040_run_deadline_us = SMLM_RP2040_RUN_DEADLINE_US;

const uint32_t smlm_port_test_ms = SMLM_RP2040_TICK_HZ / 1000;
const bool smlm_port_test_board_clock = true;
const bool smlm_port_test_idle_keeps_mask = true;

/* The time the device interrupts at. */
static uint64_t device_time;

uint64_t
smlm_port_test_now(void)
{
	return (smlm_rp2040_now_us());
}

void
smlm_port_test_doorbell_ring(void)
{
	smlm_rp2040_doorbell_ring();
}

void
smlm_port_test_doorbell_clear(void)
{
	smlm_rp2040_doorbell_clear();
}

void
smlm_port_test_idle_until(uint64_t wake)
{
	smlm_rp2040_idle_until(wake);
}

bool
smlm_port_test_post(uint32_t queue, const smlm_event_t *event)
{
	return (smlm_rp2040_post(queue, event));
}

void
smlm_port_test_quiesce(void)
{
	smlm_rp2040_quiesce();
}

smlm_err
smlm_port_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	return (smlm_rp2040_init(out, config));
}

void
smlm_port_test_device_at(uint64_t at)
{
	uint32_t mask = save_and_disable_interrupts();

	device_time = at;
	smlm_rp2040_alarm_arm(SMLM_RP2040_ALARM_DEVICE, at);
	hw_set_bits(&timer_hw->inte, DEVICE);
	nvic_hw->iser = DEVICE_LINE;
	restore_interrupts(mask);
}

bool
smlm_port_test_device_fired(void)
{
	return (smlm_rp2040_alarm_reached(SMLM_RP2040_ALARM_DEVICE,
	    device_time));
}

void
smlm_port_test_device_off(void)
{
	nvic_hw->icer = DEVICE_LINE;
	__dsb();
	__isb();
	hw_clear_bits(&timer_hw->inte, DEVICE);
	smlm_rp2040_alarm_off(SMLM_RP2040_ALARM_DEVICE);
}

/* The alarm armed, its interrupt let through by the timer, and the line. */
bool
smlm_port_test_source_on(uint32_t number)
{
	switch (number) {
	case 0:
		smlm_rp2040_alarm_arm(SMLM_RP2040_ALARM_DEVICE, SMLM_NEVER - 1);
		return (true);
	case 1:
		hw_set_bits(&timer_hw->inte, DEVICE);
		return (true);
	case 2:
		nvic_hw->iser = DEVICE_LINE;
		return (true);
	default:
		return (false);
	}
}

void
smlm_port_test_sources_off(void)
{
	smlm_port_test_device_off();
}

bool
smlm_port_test_quiet(void)
{
	return (smlm_rp2040_quiet());
}

void
smlm_port_test_pass(void)
{
	smlm_rp2040_feed();
}

void
smlm_port_test_say(const char *line)
{
	smlm_rp2040_run_out(line);
}

void
smlm_rp2040_device_irq(void)
{
	smlm_port_test_device_irq();
}

void
smlm_rp2040_main(void)
{
	bool ok;

	smlm_rp2040_console_init();
	smlm_rp2040_run_begin(SMLM_RP2040_BUILD);
	smlm_rp2040_progress(STARTED);
	ok = smlm_port_test_run();
	smlm_rp2040_run_end(ok ? SMLM_RUN_RESULT_PASSED :
	    SMLM_RUN_RESULT_FAILED, ok ? 0 : 1);
	smlm_rp2040_progress(ENDED);
}
