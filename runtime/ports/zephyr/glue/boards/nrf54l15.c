/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the nRF54L15 needs beside Zephyr: the writes that an erratum and the
 * converter ask for and Zephyr does not make, the chip's own word of reset reasons, which the
 * runner reads, and the hold of constant latency for a reset by software.
 * The one source of the port that includes a device header.
 */

#include <errno.h>
#include <hal/nrf_reset.h>
#include <hal/nrf_wdt.h>
#include <nrf_sys_event.h>
#include <nrfx.h>
#ifdef CONFIG_SMLMICRO_ANALOG
#include <nrfx_saadc.h>
#endif
#include <zephyr/init.h>

#include "board.h"
#include "smlm_zephyr.h"

#include <zephyr/devicetree.h>
#include <zephyr/drivers/adc.h>
#include <zephyr/dt-bindings/adc/nrf-saadc.h>
#include <zephyr/dt-bindings/pinctrl/nrf-pinctrl.h>
#include <zephyr/sys/util.h>

#ifdef CONFIG_SMLMICRO_PINS
/*
 * The devicetree's ports are in the order of the pads' numbers, and those with
 * interrupts take them from the latch, erratum 114's workaround.
 */
#define	PORT(n)		DT_PHANDLE_BY_IDX(DT_PATH(zephyr_user), ports, n)
BUILD_ASSERT(DT_PROP_LEN(DT_PATH(zephyr_user), ports) == 3 &&
    DT_PROP(PORT(0), port) == 0 && DT_PROP(PORT(1), port) == 1 &&
    DT_PROP(PORT(2), port) == 2, "the devicetree's ports");
BUILD_ASSERT(DT_PROP(PORT(0), latch_detect) && DT_PROP(PORT(1), latch_detect),
    "the ports' latch");
#endif

#ifdef CONFIG_PWM
/* The devicetree's channels are the outputs of the board's table, in its order. */
#define	CHANNEL_PAD(n)							\
	(DT_PROP_BY_IDX(DT_CHILD(DT_PINCTRL_BY_IDX(DT_PWMS_CTLR_BY_IDX(	\
	DT_PATH(zephyr_user), n), 0, 0), group1), psels, 0) & NRF_PIN_MSK)

BUILD_ASSERT(DT_PROP_LEN(DT_PATH(zephyr_user), pwms) ==
    SMLM_ZEPHYR_PWM_OUTPUTS, "the devicetree's PWM channels");
BUILD_ASSERT(CHANNEL_PAD(0) == SMLM_ZEPHYR_LED1, "the first PWM channel");
BUILD_ASSERT(CHANNEL_PAD(1) == SMLM_ZEPHYR_LED3, "the second PWM channel");
#endif

#ifdef CONFIG_SMLMICRO_ANALOG
/* The devicetree's channel is the board's table's input, at its full scale. */
#define	INPUT							\
	DT_CHILD_BY_UNIT_ADDR_INT(DT_IO_CHANNELS_CTLR_BY_IDX(		\
	DT_PATH(zephyr_user), 0), DT_IO_CHANNELS_INPUT_BY_IDX(		\
	DT_PATH(zephyr_user), 0))
BUILD_ASSERT(DT_PROP_LEN(DT_PATH(zephyr_user), io_channels) ==
    SMLM_ZEPHYR_ANALOG_INPUTS, "the devicetree's analog inputs");
BUILD_ASSERT(DT_PROP(INPUT, zephyr_input_positive) == NRF_SAADC_AIN5 &&
    SMLM_ZEPHYR_ANALOG_PAD_OF(0) == 1 * 32 + 12, "the first analog input");
BUILD_ASSERT(DT_STRING_TOKEN(INPUT, zephyr_reference) == ADC_REF_INTERNAL &&
    DT_STRING_TOKEN(INPUT, zephyr_gain) == ADC_GAIN_1_2 &&
    SMLM_ZEPHYR_ANALOG_FULL_MV == 2 * NRFX_SAADC_REF_INTERNAL_VALUE &&
    DT_PROP(INPUT, zephyr_resolution) == SMLM_ZEPHYR_ANALOG_BITS,
    "the first analog input's scale");
/* The time of the board's wait. */
BUILD_ASSERT(DT_PROP(INPUT, zephyr_acquisition_time) ==
    ADC_ACQ_TIME(ADC_ACQ_TIME_MICROSECONDS, 5), "the first analog input's time");

/*
 * A conversion's time of half a microsecond, for which the datasheet states its
 * figures.  Zephyr's driver leaves 0 there, which the chip does not admit.
 */
static int
give_conversions_time(void)
{
	const uint32_t n = DT_REG_ADDR(INPUT);

	NRF_SAADC->CH[n].CONFIG = (NRF_SAADC->CH[n].CONFIG &
	    ~SAADC_CH_CONFIG_TCONV_Msk) | 1u << SAADC_CH_CONFIG_TCONV_Pos;
	return (0);
}

/* Behind the glue's setup of the channel. */
SYS_INIT(give_conversions_time, APPLICATION, 1);
#endif

/*
 * The register that keeps the peripheral power domain on, erratum 38's
 * workaround: a wake while the domain goes idle can reset the chip.  The MDK
 * gives it no name, and nothing of Zephyr's writes it.
 */
#define	SMLM_NRF54L15_ERRATUM_38_FORCE_ON	((volatile uint32_t *)0x500CAC04u)

static int
keep_peripheral_domain_on(void)
{
	if (nrf54l_errata_38())
		*SMLM_NRF54L15_ERRATUM_38_FORCE_ON = 1;
	return (0);
}

SYS_INIT(keep_peripheral_domain_on, EARLY, 0);

smlm_zephyr_boot_t
smlm_zephyr_board_boot(void)
{
	smlm_zephyr_boot_t boot = {
		.reset_reasons = nrf_reset_resetreas_get(NRF_RESET),
		.watchdog_running = nrf_wdt_started_check(NRF_WDT30) ||
		    nrf_wdt_started_check(NRF_WDT31),
	};

	nrf_reset_resetreas_clear(NRF_RESET, boot.reset_reasons);
	return (boot);
}

/* A reset by software is to be made in constant latency: erratum 63. */
bool
smlm_zephyr_board_reset_ready(void)
{
	return (nrf_sys_event_request_global_constlat() == 0);
}
