/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP core's side of the ports' shared tests (port_test.h), and their
 * firmware's entry.  The core's own SysTick, which nothing else here uses,
 * plays the device: it counts the core's clock over 24 bits, and the
 * test's vector table names its handler.
 */

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "port_test.h"
#include "test_support.h"
#include "vectors.h"

/* SysTick counts the core's clock, which ticks with the engine's here. */
static_assert(SMLM_ALIF_HP_TICK_HZ == SMLM_ALIF_HP_BUS_HZ,
    "a tick of SysTick is a tick of the engine's clock");

const uint32_t smlm_port_test_ms = SMLM_ALIF_HP_TICK_HZ / 1000;
const bool smlm_port_test_board_clock = true;
const bool smlm_port_test_idle_keeps_mask = false;
/* Programs on this board are charged fuel step by step. */
const uint32_t smlm_port_test_options = SMLM_OPTION_NO_BLOCK_CHARGING;

static smlm_alif_hp_run_t run;

/* This firmware's own vector table. */
[[gnu::section(".vectors")]]
const smlm_alif_hp_vector
    smlm_alif_hp_vectors[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER) + 1] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)smlm_alif_hp_stack_top,
	[1] = smlm_alif_hp_reset,
	SMLM_ALIF_HP_NOT_SYSTICK_VECTORS,
	[15] = smlm_port_test_device_irq,
	[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER)] = smlm_alif_hp_timer_irq,
};

uint64_t
smlm_port_test_now(void)
{
	return (smlm_alif_hp_now());
}

void
smlm_port_test_doorbell_ring(void)
{
	smlm_alif_hp_doorbell_ring();
}

void
smlm_port_test_doorbell_clear(void)
{
	smlm_alif_hp_doorbell_clear();
}

void
smlm_port_test_idle_until(uint64_t wake)
{
	smlm_alif_hp_idle_until(wake);
}

bool
smlm_port_test_post(uint32_t queue, const smlm_event_t *event)
{
	return (smlm_alif_hp_post(queue, event));
}

void
smlm_port_test_quiesce(void)
{
	smlm_alif_hp_quiesce();
}

smlm_err
smlm_port_test_init(smlm_engine_t **out, const smlm_config_t *config)
{
	return (smlm_alif_hp_test_init(out, config));
}

/*
 * The furthest time SysTick can count to is 42 ms ahead, and a later one is
 * cut to it.  It counts down through zero, and the interrupt comes at the
 * step to zero.
 */
void
smlm_port_test_device_at(uint64_t at)
{
	uint64_t now = smlm_alif_hp_now();
	uint64_t ahead = at > now ? at - now : 1;

	if (ahead > SysTick_LOAD_RELOAD_Msk)
		ahead = SysTick_LOAD_RELOAD_Msk;
	SysTick->LOAD = (uint32_t)ahead;
	SysTick->VAL = 0;
	SysTick->CTRL = SysTick_CTRL_CLKSOURCE_Msk | SysTick_CTRL_TICKINT_Msk |
	    SysTick_CTRL_ENABLE_Msk;
	__DSB();
	__ISB();
}

/* SysTick counts on after an interrupt, so it may have raised another. */
bool
smlm_port_test_device_fired(void)
{
	bool fired = (SysTick->CTRL & SysTick_CTRL_ENABLE_Msk) != 0;

	smlm_port_test_device_off();
	return (fired);
}

void
smlm_port_test_device_off(void)
{
	SysTick->CTRL = 0;
	__DSB();
	SCB->ICSR = SCB_ICSR_PENDSTCLR_Msk;
	__DSB();
	__ISB();
}

/* The device, and the UART's line, which the polled console never raises. */
bool
smlm_port_test_source_on(uint32_t number)
{
	switch (number) {
	case 0:
		smlm_port_test_device_at(SMLM_NEVER);
		return (true);
	case 1:
		NVIC_EnableIRQ(SMLM_ALIF_HP_IRQ_UART4);
		return (true);
	default:
		return (false);
	}
}

void
smlm_port_test_sources_off(void)
{
	smlm_port_test_device_off();
	NVIC_DisableIRQ(SMLM_ALIF_HP_IRQ_UART4);
}

/*
 * Lines of devices the port does not drive are pending whenever the core
 * starts, so only the lines' enables are looked at.
 */
bool
smlm_port_test_quiet(void)
{
	if (SysTick->CTRL != 0 || (SCB->ICSR & SCB_ICSR_PENDSTSET_Msk) != 0)
		return (false);
	for (uint32_t line = 0; line < SMLM_ALIF_HP_IRQ_LINES; line++)
		if ((NVIC_GetEnableIRQ((IRQn_Type)line) != 0) !=
		    (line == SMLM_ALIF_HP_IRQ_TIMER))
			return (false);
	return (true);
}

void
smlm_port_test_say(const char *line)
{
	smlm_alif_hp_run_out(&run, line);
}

void
smlm_alif_hp_firmware(void)
{
	bool ok;

	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	__enable_irq();
	ok = smlm_port_test_run();
	smlm_alif_hp_run_end(&run, ok ? SMLM_RUN_RESULT_PASSED :
	    SMLM_RUN_RESULT_FAILED, 0);
}
