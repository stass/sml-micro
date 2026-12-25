/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The converter for a test (test_converter.h).  The probe is a compare of the timer
 * that times LED1's edges, which runs from the start, at the radio's priority: the
 * kernel's locks keep both out.
 */

#include <zephyr/drivers/adc.h>
#include <zephyr/dt-bindings/adc/nrf-saadc.h>
#include <zephyr/init.h>
#include <zephyr/kernel.h>

#include <hal/nrf_cache.h>
#include <hal/nrf_saadc.h>
#include <hal/nrf_timer.h>

#include "test_converter.h"

#define	CONVERTER	DT_NODELABEL(adc)
#define	SUPPLY_CHANNEL	7
#define	PROBE_IRQ	DT_IRQN(DT_NODELABEL(timer20))

uint32_t
smlm_zephyr_supply_mv(void)
{
	/* Of 3.6 V, a quarter of which is the reference. */
	static const struct adc_channel_cfg supply = {
		.gain = ADC_GAIN_1_4,
		.reference = ADC_REF_INTERNAL,
		.acquisition_time = ADC_ACQ_TIME(ADC_ACQ_TIME_MICROSECONDS, 10),
		.channel_id = SUPPLY_CHANNEL,
		.input_positive = NRF_SAADC_VDD,
	};
	const struct device *converter = DEVICE_DT_GET(CONVERTER);
	int16_t count = 0;
	const struct adc_sequence sequence = {
		.channels = BIT(SUPPLY_CHANNEL),
		.buffer = &count,
		.buffer_size = sizeof(count),
		.resolution = 10,
	};

	if (adc_channel_setup(converter, &supply) != 0)
		return (0);
	/* Half a microsecond to convert, as the board's file gives its input. */
	NRF_SAADC->CH[SUPPLY_CHANNEL].CONFIG |= 1u << SAADC_CH_CONFIG_TCONV_Pos;
	if (adc_read(converter, &sequence) != 0)
		return (0);
	return ((uint32_t)count * 3600 / 1023);
}

void
smlm_zephyr_converter_ends(bool on)
{
	if (on)
		irq_enable(DT_IRQN(CONVERTER));
	else
		irq_disable(DT_IRQN(CONVERTER));
}

void
smlm_zephyr_cache_empty(void)
{
	nrf_cache_task_trigger(NRF_ICACHE, NRF_CACHE_TASK_INVALIDATECACHE);
	__ISB();
}

static uint32_t every;
static volatile uint32_t latest, probes;

static void
probe(const void *unused)
{
	const uint32_t due = nrf_timer_cc_get(NRF_TIMER20, NRF_TIMER_CC_CHANNEL2);
	uint32_t behind;

	ARG_UNUSED(unused);
	nrf_timer_task_trigger(NRF_TIMER20, NRF_TIMER_TASK_CAPTURE3);
	behind = nrf_timer_cc_get(NRF_TIMER20, NRF_TIMER_CC_CHANNEL3) - due;
	nrf_timer_event_clear(NRF_TIMER20, NRF_TIMER_EVENT_COMPARE2);
	probes = probes + 1;
	if (behind > latest)
		latest = behind;
	/* The next, behind as many as have passed. */
	nrf_timer_cc_set(NRF_TIMER20, NRF_TIMER_CC_CHANNEL2,
	    due + (behind / every + 1) * every);
}

void
smlm_zephyr_probe_start(uint32_t steps)
{
	IRQ_CONNECT(PROBE_IRQ, 0, probe, NULL, 0);
	every = steps;
	latest = 0;
	probes = 0;
	nrf_timer_task_trigger(NRF_TIMER20, NRF_TIMER_TASK_CAPTURE3);
	nrf_timer_cc_set(NRF_TIMER20, NRF_TIMER_CC_CHANNEL2,
	    nrf_timer_cc_get(NRF_TIMER20, NRF_TIMER_CC_CHANNEL3) + steps);
	nrf_timer_event_clear(NRF_TIMER20, NRF_TIMER_EVENT_COMPARE2);
	nrf_timer_int_enable(NRF_TIMER20, NRF_TIMER_INT_COMPARE2_MASK);
	irq_enable(PROBE_IRQ);
}

uint32_t
smlm_zephyr_probe_stop(uint32_t *count)
{
	irq_disable(PROBE_IRQ);
	nrf_timer_int_disable(NRF_TIMER20, NRF_TIMER_INT_COMPARE2_MASK);
	*count = probes;
	return (latest);
}
