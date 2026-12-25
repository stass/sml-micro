/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The watch of LED1's pad (test_pad.h).  A channel of the port's GPIOTE that no
 * driver has sees each edge, and through one DPPI channel the timer takes its time
 * and the EGU interrupts.  An edge waits in the timer until the next, so that
 * interrupt comes before all of Zephyr's, the radio's and what its locks mask: it
 * calls nothing of the kernel.
 */

#include <zephyr/init.h>
#include <zephyr/kernel.h>

#include <hal/nrf_dppi.h>
#include <hal/nrf_egu.h>
#include <hal/nrf_gpio.h>
#include <hal/nrf_gpiote.h>
#include <hal/nrf_timer.h>

#include "test_pad.h"

#define	PAD		NRF_GPIO_PIN_MAP(1, 10)
#define	EDGE_CHANNEL	7
#define	LINK		15

static uint32_t edges[SMLM_ZEPHYR_PAD_EDGES] __noinit;
static volatile uint32_t count;
static volatile bool lost;
static bool first_rises;

ISR_DIRECT_DECLARE(edge)
{
	const uint32_t at = nrf_timer_cc_get(NRF_TIMER20, NRF_TIMER_CC_CHANNEL0);

	nrf_egu_event_clear(NRF_EGU20, NRF_EGU_EVENT_TRIGGERED0);
	if (count == SMLM_ZEPHYR_PAD_EDGES ||
	    smlm_zephyr_pad_high() != (first_rises == (count % 2 == 0))) {
		lost = true;
		return (0);
	}
	edges[count] = at;
	count = count + 1;
	return (0);
}

static int
pad_ready(void)
{
	const nrf_gpio_pin_input_t connected = NRF_GPIO_PIN_INPUT_CONNECT;

	nrf_gpio_reconfigure(PAD, NULL, &connected, NULL, NULL, NULL);
	nrf_timer_mode_set(NRF_TIMER20, NRF_TIMER_MODE_TIMER);
	nrf_timer_bit_width_set(NRF_TIMER20, NRF_TIMER_BIT_WIDTH_32);
	nrf_timer_prescaler_set(NRF_TIMER20, 0);
	nrf_timer_task_trigger(NRF_TIMER20, NRF_TIMER_TASK_START);
	nrf_gpiote_publish_set(NRF_GPIOTE20, NRF_GPIOTE_EVENT_IN_7, LINK);
	nrf_timer_subscribe_set(NRF_TIMER20, NRF_TIMER_TASK_CAPTURE0, LINK);
	nrf_egu_subscribe_set(NRF_EGU20, NRF_EGU_TASK_TRIGGER0, LINK);
	nrf_egu_int_enable(NRF_EGU20, NRF_EGU_INT_TRIGGERED0);
	nrf_dppi_channels_enable(NRF_DPPIC20, BIT(LINK));
	IRQ_DIRECT_CONNECT(DT_IRQN(DT_NODELABEL(egu20)), 0, edge, 0);
	NVIC_SetPriority(DT_IRQN(DT_NODELABEL(egu20)), 0);
	return (0);
}

SYS_INIT(pad_ready, APPLICATION, 90);

void
smlm_zephyr_pad_watch(void)
{
	const unsigned int key = irq_lock();

	count = 0;
	lost = false;
	nrf_gpiote_event_configure(NRF_GPIOTE20, EDGE_CHANNEL, PAD,
	    NRF_GPIOTE_POLARITY_TOGGLE);
	nrf_gpiote_event_enable(NRF_GPIOTE20, EDGE_CHANNEL);
	nrf_egu_event_clear(NRF_EGU20, NRF_EGU_EVENT_TRIGGERED0);
	NVIC_ClearPendingIRQ(DT_IRQN(DT_NODELABEL(egu20)));
	first_rises = !smlm_zephyr_pad_high();
	irq_enable(DT_IRQN(DT_NODELABEL(egu20)));
	irq_unlock(key);
}

smlm_zephyr_pad_record_t
smlm_zephyr_pad_unwatch(void)
{
	irq_disable(DT_IRQN(DT_NODELABEL(egu20)));
	nrf_gpiote_event_disable(NRF_GPIOTE20, EDGE_CHANNEL);
	return ((smlm_zephyr_pad_record_t){ .edges = edges, .count = count,
	    .first_rises = first_rises, .lost = lost });
}

bool
smlm_zephyr_pad_high(void)
{
	return (nrf_gpio_pin_read(PAD) != 0);
}

uint32_t
smlm_zephyr_pad_steps(void)
{
	nrf_timer_task_trigger(NRF_TIMER20, NRF_TIMER_TASK_CAPTURE1);
	return (nrf_timer_cc_get(NRF_TIMER20, NRF_TIMER_CC_CHANNEL1));
}
