/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The analog inputs on the board, with nothing wired to it: a pad gives its own
 * converter the two rails, by its output and by its pulls, and the chip's
 * temperature sensor a voltage between them.  What a voltage of a source of its
 * own reads takes a wire.
 */

#include <stddef.h>
#include <stdint.h>

#include "hardware/structs/adc.h"
#include "hardware/structs/clocks.h"
#include "hardware/structs/io_bank0.h"
#include "hardware/structs/pads_bank0.h"
#include "hardware/structs/sio.h"
#include "hardware/structs/systick.h"
#include "pico/platform.h"

#include "analog.h"
#include "board.h"
#include "port_test.h"
#include "rp2040.h"

#define	CASE	"board_analog"

/* What a driven rail may be off by: 40 of 4,095 counts, 1% of the scale. */
enum { MARGIN = 640, MARGIN_MICROVOLTS = 33000 };

/* What a pull of some 60 kilohms leaves of a rail, against the pad's leakage. */
enum { PULLED_LOW_MOST = 200000, PULLED_HIGH_LEAST = 2500000 };

/*
 * The most cycles of a call, the conversion's 271 among them; and of one at a slow
 * converter, whose registers take longer to reach.
 */
enum { CALL_CYCLES = 700, SLOW_CALL_CYCLES = 1200 };

static bool
fail(const char *what, uint32_t value)
{
	return (smlm_port_test_fail(CASE, what, value));
}

static const smlm_device_t *
input_of(uint32_t input)
{
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (smlm_board.devices[i].state == &smlm_analog_inputs[input])
			return (&smlm_board.devices[i]);
	return (NULL);
}

/* Out of line, so that one function makes the call through the table. */
[[gnu::noinline]] static uint32_t
convert(uint32_t input, uint32_t operation)
{
	return ((uint32_t)smlm_analog_calls[operation](
	    &smlm_analog_inputs[input], 0, 0, 0));
}

static uint32_t
read(uint32_t input)
{
	return (convert(input, SMLM_KINDS_OPERATION_Analog_input_read));
}

static uint32_t
microvolts(uint32_t input)
{
	return (convert(input, SMLM_KINDS_OPERATION_Analog_input_microvolts));
}

static void
settle(void)
{
	const uint64_t from = smlm_rp2040_now_us();

	while (smlm_rp2040_now_us() < from + 200)
		continue;
}

/* The pad drives itself, its input buffer staying off. */
static void
drive(uint32_t input, bool high)
{
	const uint32_t pad = SMLM_RP2040_FIRST_ANALOG + input;

	if (high)
		sio_hw->gpio_set = 1u << pad;
	else
		sio_hw->gpio_clr = 1u << pad;
	sio_hw->gpio_oe_set = 1u << pad;
	pads_bank0_hw->io[pad] = PADS_BANK0_GPIO0_DRIVE_VALUE_4MA <<
	    PADS_BANK0_GPIO0_DRIVE_LSB;
	io_bank0_hw->io[pad].ctrl = IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_SIO_0 <<
	    IO_BANK0_GPIO0_CTRL_FUNCSEL_LSB;
}

static bool
near_rail(uint32_t input, bool high)
{
	const uint32_t part = read(input), volts = microvolts(input);

	if (high ? part < UINT16_MAX - MARGIN || part > UINT16_MAX :
	    part > MARGIN)
		return (fail("a rail read as", part));
	if (high ? volts < 3300000 - MARGIN_MICROVOLTS || volts > 3300000 :
	    volts > MARGIN_MICROVOLTS)
		return (fail("a rail in microvolts", volts));
	return (true);
}

/* Each input alone at one rail, with the others at the other. */
static bool
rails(uint32_t inputs)
{
	for (uint32_t alone = 0; alone < inputs; alone++)
		for (uint32_t high = 0; high < 2; high++) {
			for (uint32_t i = 0; i < inputs; i++)
				drive(i, (i == alone) == (high != 0));
			settle();
			for (uint32_t i = 0; i < inputs; i++)
				if (!near_rail(i, (i == alone) == (high != 0)))
					return (fail("of the input", i));
		}
	smlm_port_test_value(CASE, "low rail, part", (drive(0, false), settle(),
	    read(0)));
	smlm_port_test_value(CASE, "low rail, microvolts", microvolts(0));
	smlm_port_test_value(CASE, "high rail, part", (drive(0, true), settle(),
	    read(0)));
	smlm_port_test_value(CASE, "high rail, microvolts", microvolts(0));
	return (true);
}

/* A claim takes the pad from what drove it; its pulls move it, weakly. */
static bool
pulls(uint32_t inputs)
{
	for (uint32_t i = 0; i < inputs; i++) {
		const uint32_t pad = SMLM_RP2040_FIRST_ANALOG + i;
		uint32_t up, down;

		smlm_analog_configure(&smlm_analog_inputs[i], NULL, NULL,
		    SMLM_KINDS_END_Analog_input_release);
		if ((io_bank0_hw->io[pad].status &
		    IO_BANK0_GPIO0_STATUS_OETOPAD_BITS) != 0 ||
		    pads_bank0_hw->io[pad] != PADS_BANK0_GPIO0_OD_BITS)
			return (fail("a claimed pad is driven or pulled", i));
		pads_bank0_hw->io[pad] = PADS_BANK0_GPIO0_OD_BITS |
		    PADS_BANK0_GPIO0_PUE_BITS;
		settle();
		up = microvolts(i);
		pads_bank0_hw->io[pad] = PADS_BANK0_GPIO0_OD_BITS |
		    PADS_BANK0_GPIO0_PDE_BITS;
		settle();
		down = microvolts(i);
		pads_bank0_hw->io[pad] = PADS_BANK0_GPIO0_OD_BITS;
		smlm_port_test_value(CASE, "pulled up, microvolts", up);
		smlm_port_test_value(CASE, "pulled down, microvolts", down);
		if (down > PULLED_LOW_MOST || up < PULLED_HIGH_LEAST)
			return (fail("the pulls of the input", i));
	}
	return (true);
}

/*
 * A voltage between the rails, to be judged by a reader: the sensor gives 0.706 V
 * at 27 degrees and 1.721 mV less for each more (the datasheet, 4.9.5).
 */
static void
temperature(void)
{
	uint32_t volts;

	hw_set_bits(&adc_hw->cs, ADC_CS_TS_EN_BITS);
	settle();
	adc_hw->cs = 4u << ADC_CS_AINSEL_LSB | ADC_CS_TS_EN_BITS |
	    ADC_CS_START_ONCE_BITS | ADC_CS_EN_BITS;
	settle();
	volts = smlm_analog_scaled(adc_hw->result & ADC_RESULT_BITS,
	    smlm_analog_greatest, smlm_analog_full_scale);
	adc_hw->cs = ADC_CS_EN_BITS;
	smlm_port_test_value(CASE, "temperature sensor, microvolts", volts);
}

static uint32_t
cycles_of(uint32_t input, uint32_t *answer)
{
	const uint32_t from = systick_hw->cvr;

	*answer = read(input);
	return ((from - systick_hw->cvr) & M0PLUS_SYST_RVR_BITS);
}

/*
 * The converter's clock, its own of 48 MHz or, slow, a third of the crystal's 12,
 * twelve times slower.  With the clock off altogether an access of the
 * converter's registers does not return, so none is made meanwhile.
 */
static void
converter_clock(bool slow)
{
	clock_hw_t *const clock = &clocks_hw->clk[clk_adc];

	hw_clear_bits(&clock->ctrl, CLOCKS_CLK_ADC_CTRL_ENABLE_BITS);
	settle();
	clock->div = (slow ? 3u : 1u) << CLOCKS_CLK_ADC_DIV_INT_LSB;
	clock->ctrl = (slow ? CLOCKS_CLK_ADC_CTRL_AUXSRC_VALUE_XOSC_CLKSRC :
	    CLOCKS_CLK_ADC_CTRL_AUXSRC_VALUE_CLKSRC_PLL_USB) <<
	    CLOCKS_CLK_ADC_CTRL_AUXSRC_LSB;
	hw_set_bits(&clock->ctrl, CLOCKS_CLK_ADC_CTRL_ENABLE_BITS);
	settle();
}

/* A call takes its time and no more, whatever the converter does. */
static bool
times(void)
{
	uint32_t least = UINT32_MAX, most = 0, answer, cycles;

	systick_hw->rvr = M0PLUS_SYST_RVR_BITS;
	systick_hw->csr = M0PLUS_SYST_CSR_CLKSOURCE_BITS |
	    M0PLUS_SYST_CSR_ENABLE_BITS;
	drive(0, true);
	settle();
	for (uint32_t i = 0; i < 1000; i++) {
		cycles = cycles_of(0, &answer);
		if (answer < UINT16_MAX - MARGIN)
			return (fail("one of many reads", answer));
		if (cycles > most)
			most = cycles;
		if (cycles < least)
			least = cycles;
	}
	smlm_port_test_value(CASE, "least cycles of a read", least);
	smlm_port_test_value(CASE, "most cycles of a read", most);
	if (most > CALL_CYCLES)
		return (fail("cycles of a read", most));

	/* A conversion of 24 us: the call that starts it does not wait for it. */
	converter_clock(true);
	most = 0;
	for (uint32_t i = 0; i < 20; i++) {
		/* The conversion before is done, and the console's work too. */
		settle();
		cycles = cycles_of(0, &answer);
		if (cycles > most)
			most = cycles;
		if (cycles > SLOW_CALL_CYCLES)
			return (fail("an overdue read takes, cycles", cycles));
		if (answer != 0)
			return (fail("an overdue read answers", answer));
	}
	smlm_port_test_value(CASE, "most cycles of an overdue read", most);
	settle();
	/* What the high input's conversion gives is no answer of the low one's. */
	drive(1, false);
	for (uint32_t i = 0; i < 100; i++) {
		settle();
		(void)read(0);
		/* The low input's calls fall anywhere in the conversion. */
		busy_wait_at_least_cycles(i * 10);
		for (uint32_t j = 0; j < 4; j++) {
			answer = read(1);
			if (answer > MARGIN)
				return (fail("another input's answer", answer));
		}
	}
	converter_clock(false);
	answer = read(0);
	if (answer < UINT16_MAX - MARGIN)
		return (fail("after an overdue read", answer));
	adc_hw->cs = 0;
	settle();
	cycles = cycles_of(0, &answer);
	systick_hw->csr = 0;
	smlm_port_test_value(CASE, "switched off, cycles", cycles);
	return ((cycles <= CALL_CYCLES && answer == 0) ||
	    fail("switched off, answer", answer));
}

/* No device interrupts here. */
void
smlm_port_test_device_irq(void)
{
}

bool
smlm_port_test_run(void)
{
	uint32_t inputs = 0;

	while (inputs < SMLM_ANALOG_INPUTS && input_of(inputs) != NULL) {
		smlm_analog_configure(&smlm_analog_inputs[inputs], NULL, NULL,
		    SMLM_KINDS_END_Analog_input_release);
		inputs++;
	}
	smlm_port_test_value(CASE, "inputs", inputs);
	settle();
	temperature();
	return (smlm_port_test_report(CASE, inputs > 1 && rails(inputs) &&
	    pulls(inputs) && times()));
}
