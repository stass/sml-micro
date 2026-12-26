/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The analog input, from the board's table through the driver and the glue, over a
 * fake of Zephyr's ADC interface: both scales at every count, and that no call
 * outlasts its time, whatever the converter does.  The fake's converter has one
 * conversion at a time, which writes its result when it ends, and its driver keeps
 * a caller for good that asks for a second meanwhile.
 */

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "analog.h"
#include "board.h"
#include "fake_adc.h"
#include "load_two.h"
#include "pwm.h"
#include "smlm_zephyr.h"

#define	GREATEST	1023
#define	FULL_MICROVOLTS	1800000

enum {
	CONVERSION_US = 14,
	/* What a call takes, whatever the converter does. */
	CALL_US = 18,
	LONGEST_US = 10 * CALL_US,
	NEVER_US = 1000000000,
};

const struct device smlm_fake_converter = { 0 };

static struct {
	bool			set_up;
	/* What the pad has, and the driver's word on a conversion. */
	int16_t			level;
	int			error;
	int64_t			takes;
	/* The conversion that is under way. */
	struct k_poll_signal	*signal;
	int16_t			*result;
	int64_t			ends;
	uint32_t		asked;
} converter = { .takes = CONVERSION_US };

static int64_t time_us, called;
static uint32_t released;

#define	CHECK(condition)	check((condition), #condition, __LINE__)

static void
check(bool condition, const char *text, int line)
{
	if (condition)
		return;
	fprintf(stderr, "line %d: %s\n", line, text);
	exit(1);
}

void
k_panic(void)
{
	check(false, "the driver refused a conversion", __LINE__);
	abort();
}

/* ---- the converter ---- */

static void
pass(int64_t us)
{
	time_us += us;
	if (converter.signal == NULL || converter.ends > time_us)
		return;
	if (converter.error == 0)
		*converter.result = converter.level;
	(void)k_poll_signal_raise(converter.signal, converter.error);
	converter.signal = NULL;
}

int
adc_channel_setup_dt(const struct adc_dt_spec *spec)
{
	CHECK(spec->channel_id == SMLM_FAKE_CHANNEL);
	converter.set_up = true;
	return (0);
}

int
adc_read_async(const struct device *dev, const struct adc_sequence *sequence,
    struct k_poll_signal *signal)
{
	if (converter.signal != NULL)
		check(false, "asked beside another, which waits for good",
		    __LINE__);
	if (dev != &smlm_fake_converter || !converter.set_up ||
	    sequence->channels != 1u << SMLM_FAKE_CHANNEL ||
	    sequence->resolution != SMLM_FAKE_RESOLUTION)
		return (-EINVAL);
	if (sequence->buffer_size < sizeof(*converter.result))
		return (-ENOMEM);
	CHECK(signal->raised == 0);
	converter.signal = signal;
	converter.result = sequence->buffer;
	converter.ends = time_us + converter.takes;
	converter.asked++;
	return (0);
}

void
k_busy_wait(uint32_t us)
{
	pass(us);
	if (time_us - called > LONGEST_US)
		check(false, "a wait for good", __LINE__);
}

/* ---- the pads ---- */

void
smlm_zephyr_pin_release(uint32_t pin)
{
	CHECK(pin == 1 * 32 + 12);
	released++;
}

void
smlm_zephyr_pin_drive(uint32_t pin, bool high)
{
	(void)high;
	CHECK(pin != pin);
}

void
smlm_zephyr_pin_claim(uint32_t pin, bool up, bool down)
{
	(void)up;
	(void)down;
	CHECK(pin != pin);
}

bool
smlm_zephyr_pin_high(uint32_t pin)
{
	CHECK(pin != pin);
	return (false);
}

void
smlm_zephyr_pin_ask(uint32_t pin, bool high)
{
	(void)high;
	CHECK(pin != pin);
}

void
smlm_zephyr_pin_forget(uint32_t pin)
{
	CHECK(pin != pin);
}

void
smlm_zephyr_doorbell_ring(void)
{
	CHECK(false);
}

/* No case here reaches a PWM channel. */
void
smlm_pwm_release(uint32_t pad)
{
	CHECK(pad != pad);
}

void
smlm_pwm_level(uint32_t pad, bool high)
{
	(void)high;
	CHECK(pad != pad);
}

bool
smlm_pwm_wave(uint32_t pad, uint32_t period, uint32_t high)
{
	(void)period;
	(void)high;
	CHECK(pad != pad);
	return (false);
}

/* ---- the cases ---- */

static const smlm_device_t *
knob(void)
{
	const smlm_device_t *device = smlm_board.devices;

	while (device->kind != &smlm_kinds_table[SMLM_KINDS_KIND_Analog_input])
		device++;
	CHECK(strcmp(device->name, "P1.12") == 0);
	return (device);
}

static uint32_t
convert(uint32_t operation)
{
	const smlm_device_t *input = knob();

	called = time_us;
	return ((uint32_t)input->calls[operation](input->state, 0, 0, 0));
}

static uint32_t
read_part(void)
{
	return (convert(SMLM_KINDS_OPERATION_Analog_input_read));
}

static uint32_t
read_microvolts(void)
{
	return (convert(SMLM_KINDS_OPERATION_Analog_input_microvolts));
}

/* The pad is free of everything digital, and nothing is converted for it. */
static void
test_claim(void)
{
	const smlm_device_t *input = knob();

	input->configure(input->state, NULL, NULL,
	    SMLM_KINDS_END_Analog_input_release);
	CHECK(released == 1 && converter.set_up);
	input->reset(input->state);
	CHECK(released == 1 && converter.asked == 0);
}

/* The count's part of full, to the nearest: the greatest count is odd, so no tie. */
static uint32_t
nearest(int32_t count, uint32_t full)
{
	return ((uint32_t)((2 * (uint64_t)count * full + GREATEST) /
	    (2 * GREATEST)));
}

/* Every count, on both scales, in one conversion for each call. */
static void
test_scales(void)
{
	for (int32_t count = 0; count <= GREATEST; count++) {
		const uint32_t before = converter.asked;
		const int64_t from = time_us;

		converter.level = (int16_t)count;
		CHECK(read_part() == nearest(count, UINT16_MAX));
		CHECK(read_microvolts() == nearest(count, FULL_MICROVOLTS));
		CHECK(converter.asked == before + 2);
		CHECK(time_us == from + (int64_t)2 * CALL_US);
	}
	CHECK(read_part() == UINT16_MAX);
	CHECK(read_microvolts() == FULL_MICROVOLTS);
}

/*
 * A conversion that outlasts its call answers 0 at the call's time, and every other
 * 0 at once, with none asked for, until it has ended.
 */
static void
test_outlasting(void)
{
	static const int64_t takes[] = { NEVER_US, 10 * CALL_US, CALL_US + 1 };

	converter.level = GREATEST;
	for (uint32_t i = 0; i < ARRAY_SIZE(takes); i++) {
		const uint32_t before = converter.asked;
		int64_t from = time_us;

		converter.takes = takes[i];
		CHECK(read_part() == 0);
		CHECK(time_us == from + CALL_US);
		from = time_us;
		for (uint32_t k = 0; k < 100; k++)
			CHECK(read_part() == 0 && read_microvolts() == 0);
		CHECK(time_us == from && converter.asked == before + 1);
		pass(takes[i]);
		converter.takes = CONVERSION_US;
		CHECK(read_part() == UINT16_MAX);
		CHECK(converter.asked == before + 2);
	}
	/* The last that is in time. */
	converter.takes = CALL_US;
	CHECK(read_part() == UINT16_MAX);
	converter.takes = CONVERSION_US;
}

/* One that the driver gives up is 0, and not the result before it. */
static void
test_failed(void)
{
	converter.level = GREATEST;
	CHECK(read_part() == UINT16_MAX);
	converter.error = -EIO;
	CHECK(read_part() == 0);
	converter.error = 0;
	CHECK(read_part() == UINT16_MAX);
}

/* The pad has one use at a time, in one app or in two. */
static void
test_two_at_once(void)
{
	const uint32_t analog = SMLM_KINDS_KIND_Analog_input;
	char line[256];
	smlm_unit_t unit = { 0 };

	CHECK(smlm_load_two(&unit, analog, "P1.12", SMLM_KINDS_KIND_Pin_output,
	    "P1.12", line, sizeof(line)) == SMLM_ERR_CATALOG);
	CHECK(strcmp(line, "lamp: blue = \"P1.12\": P1.12 is the same pin as "
	    "P1.12, which this app itself uses (red)") == 0);
	CHECK(smlm_load_two(&unit, SMLM_KINDS_KIND_Pin_input, "P1.12", analog,
	    "P1.12", line, sizeof(line)) == SMLM_ERR_CATALOG);
	CHECK(smlm_load_two(&unit, analog, "P1.12", SMLM_KINDS_KIND_Pin_output,
	    "P1.11", line, sizeof(line)) == SMLM_OK);
	CHECK(smlm_load_two(&unit, analog, "P1.12", SMLM_KINDS_KIND_Pwm_output,
	    "LED1", line, sizeof(line)) == SMLM_OK);
}

int
main(void)
{
	CHECK(smlm_fake_init() == 0);
	test_claim();
	test_scales();
	test_outlasting();
	test_failed();
	test_two_at_once();
	return (0);
}
