/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AN547's side of the ports' shared tests (port_test.h), and their
 * firmware's entry.  System timer 2 plays the device.
 */

#include "an547.h"
#include "port_test.h"
#include "test_an547.h"

const uint32_t smlm_port_test_ms = SMLM_AN547_TICK_HZ / 1000;
const bool smlm_port_test_board_clock = false;
const bool smlm_port_test_idle_keeps_mask = true;

uint64_t
smlm_port_test_now(void)
{
	return smlm_an547_now();
}

void
smlm_port_test_doorbell_ring(void)
{
	smlm_an547_doorbell_ring();
}

void
smlm_port_test_doorbell_clear(void)
{
	smlm_an547_doorbell_clear();
}

void
smlm_port_test_idle_until(uint64_t wake)
{
	smlm_an547_idle_until(wake);
}

bool
smlm_port_test_post(uint32_t queue, const smlm_event_t *event)
{
	return smlm_an547_post(queue, event);
}

void
smlm_port_test_quiesce(void)
{
	smlm_an547_quiesce();
}

smlm_err
smlm_port_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	return test_init(out, config);
}

static void
timer_at(uint64_t at)
{
	smlm_an547_timer_t *timer = smlm_an547_timer(2);

	timer->cval_lo = (uint32_t)at;
	timer->cval_hi = (uint32_t)(at >> 32);
	timer->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
}

void
smlm_port_test_device_at(uint64_t at)
{
	timer_at(at);
	*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_DEVICE;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
}

bool
smlm_port_test_device_fired(void)
{
	bool fired = smlm_an547_timer(2)->ctl != 0;

	smlm_an547_timer(2)->ctl = 0;
	__builtin_arm_dsb(0xf);
	return fired;
}

void
smlm_port_test_device_off(void)
{
	smlm_an547_timer(2)->ctl = 0;
	*smlm_an547_nvic_icer = 1u << SMLM_AN547_IRQ_DEVICE;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	*smlm_an547_nvic_icpr = 1u << SMLM_AN547_IRQ_DEVICE;
}

/* The last of the NVIC's words of lines that the core implements. */
static uint32_t
last_word(void)
{
	return *smlm_an547_ictr & SMLM_AN547_ICTR_INTLINESNUM;
}

/*
 * The device's line, the device itself, and the last line the core
 * implements, which nothing drives.
 */
bool
smlm_port_test_source_on(uint32_t number)
{
	switch (number) {
	case 0:
		*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_DEVICE;
		return true;
	case 1:
		timer_at(SMLM_NEVER);
		return true;
	case 2:
		smlm_an547_nvic_iser[last_word()] = 1u << 31;
		return true;
	default:
		return false;
	}
}

void
smlm_port_test_sources_off(void)
{
	smlm_port_test_device_off();
	smlm_an547_nvic_icer[last_word()] = 1u << 31;
}

bool
smlm_port_test_quiet(void)
{
	if (smlm_an547_timer(2)->ctl != 0)
		return false;
	for (uint32_t w = 0; w <= last_word(); w++)
		if (smlm_an547_nvic_iser[w] != 0 || smlm_an547_nvic_ispr[w] != 0)
			return false;
	return true;
}

/* No watchdog runs. */
void
smlm_port_test_pass(void)
{
}

void
smlm_port_test_say(const char *line)
{
	smlm_an547_puts(line);
	smlm_an547_puts("\n");
}

void
smlm_an547_device_irq(void)
{
	smlm_port_test_device_irq();
}

int
smlm_an547_main(void)
{
	return smlm_port_test_run() ? SMLM_AN547_EXIT_PASS :
	    SMLM_AN547_EXIT_FAIL;
}
