/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The plain pins, from the board's table to Zephyr's GPIO interface (glue/pins.c):
 * what a pin was before leaves no trace, no output shows a level that was not
 * asked for, a read is followed by one report of the other level at most, and a
 * pin that no entry holds is nobody's here.  The fake's driver does with a pin
 * what the real one does: it leaves alone a pin given up that it never had, and
 * interrupts for as long as an enabled level is there.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "board.h"
#include "fake_gpio.h"
#include "input.h"
#include "pwm.h"
#include "smlm_zephyr.h"

enum { PINS = 32, WITHOUT_INTERRUPTS = 2, STORM = 100 };

const struct device smlm_fake_ports[SMLM_FAKE_PORTS] = { { 0 }, { 1 }, { 2 } };

/* A pin's registers, and the level that the world gives it. */
typedef struct pin {
	bool		had;
	bool		input;
	bool		output;
	bool		out;
	gpio_flags_t	pull;
	gpio_flags_t	asked;
	bool		world;
} pin_t;

static pin_t pins[SMLM_FAKE_PORTS][PINS];
static struct gpio_callback *callbacks[SMLM_FAKE_PORTS];
static uint32_t interrupts, rings;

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
	check(false, "the driver refused a pin", __LINE__);
	abort();
}

void
smlm_zephyr_doorbell_ring(void)
{
	rings++;
}

/* Nothing is converted here. */
uint32_t
smlm_zephyr_analog_count(uint32_t input)
{
	CHECK(input != input);
	return (0);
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

static pin_t *
at(uint32_t pin)
{
	return (&pins[pin / PINS][pin % PINS]);
}

static bool
level_of(const pin_t *pin)
{
	return (pin->output ? pin->out : pin->world);
}

/* Interrupts for as long as an enabled level is there. */
static void
settle(void)
{
	for (uint32_t i = 0; i < SMLM_FAKE_PORTS * PINS; i++) {
		pin_t *pin = at(i);

		for (uint32_t n = 0; pin->asked != 0 && level_of(pin) ==
		    (pin->asked == GPIO_INT_LEVEL_HIGH); n++) {
			struct gpio_callback *callback = callbacks[i / PINS];

			CHECK(n < STORM);
			interrupts++;
			if ((callback->pin_mask & BIT(i % PINS)) == 0)
				break;
			callback->handler(&smlm_fake_ports[i / PINS], callback,
			    BIT(i % PINS));
		}
	}
}

int
gpio_pin_configure(const struct device *port, uint8_t place, gpio_flags_t flags)
{
	pin_t *pin = &pins[port->number][place];

	if (flags == GPIO_DISCONNECTED && !pin->had)
		return (0);
	if ((flags & (GPIO_OUTPUT_INIT_HIGH | GPIO_OUTPUT_INIT_LOW)) != 0)
		pin->out = (flags & GPIO_OUTPUT_INIT_HIGH) != 0;
	pin->had = flags != GPIO_DISCONNECTED;
	pin->output = (flags & GPIO_OUTPUT) != 0;
	pin->input = (flags & GPIO_INPUT) != 0;
	pin->pull = flags & (GPIO_PULL_UP | GPIO_PULL_DOWN);
	if (!pin->had)
		pin->asked = 0;
	return (0);
}

int
gpio_pin_interrupt_configure(const struct device *port, uint8_t place,
    gpio_flags_t flags)
{
	pin_t *pin = &pins[port->number][place];

	if (port->number == WITHOUT_INTERRUPTS)
		return (-ENOTSUP);
	pin->asked = flags == GPIO_INT_DISABLE ? 0 : flags;
	return (0);
}

int
gpio_pin_get_raw(const struct device *port, uint8_t place)
{
	const pin_t *pin = &pins[port->number][place];

	CHECK(pin->input);
	return (level_of(pin));
}

int
gpio_add_callback(const struct device *port, struct gpio_callback *callback)
{
	callbacks[port->number] = callback;
	return (0);
}

static const smlm_device_t *
entry(uint32_t kind, const char *name)
{
	for (uint32_t i = 0; i < smlm_board.device_count; i++)
		if (smlm_board.devices[i].kind == &smlm_kinds_table[kind] &&
		    strcmp(smlm_board.devices[i].name, name) == 0)
			return (&smlm_board.devices[i]);
	check(false, name, __LINE__);
	return (NULL);
}

static void
test_output(void)
{
	const smlm_device_t *led = entry(SMLM_KINDS_KIND_Pin_output, "LED0");
	pin_t *pin = at(2 * 32 + 9);

	/* Another part left it driven, and the driver never had it. */
	*pin = (pin_t){ .output = true, .out = true, .pull = GPIO_PULL_UP };
	led->configure(led->state, NULL, NULL,
	    SMLM_KINDS_END_Pin_output_release);
	CHECK(!pin->output && !pin->input && pin->pull == 0);
	for (uint32_t i = 0; i < 4; i++) {
		(void)led->calls[SMLM_KINDS_OPERATION_Pin_output_set](led->state,
		    i % 2 == 0, 0, 0);
		CHECK(pin->output && pin->out == (i % 2 == 0));
		CHECK(smlm_zephyr_pin_high(2 * 32 + 9) == (i % 2 == 0));
	}
	led->reset(led->state);
	CHECK(!pin->output && !pin->input);
}

static bool
read_of(const smlm_device_t *input)
{
	const bool high = input->calls[SMLM_KINDS_OPERATION_Pin_input_read](
	    input->state, 0, 0, 0) != 0;

	settle();
	return (high);
}

static void
claim(const smlm_device_t *input, uint32_t pull)
{
	const int64_t parameters[] = { pull };

	input->configure(input->state, parameters, NULL,
	    SMLM_KINDS_END_Pin_input_release);
	settle();
}

static void
test_input(void)
{
	const smlm_device_t *button = entry(SMLM_KINDS_KIND_Pin_input, "BUTTON3");
	pin_t *pin = at(0 * 32 + 4);
	const uint32_t before = rings;

	/* What was asked before a claim is not reported. */
	*pin = (pin_t){ .output = true, .out = true, .world = true,
	    .asked = GPIO_INT_LEVEL_HIGH };
	claim(button, SMLM_KINDS_WORD_Pin_input_pull_up);
	CHECK(pin->input && !pin->output && pin->pull == GPIO_PULL_UP);
	CHECK(pin->asked == 0 && rings == before);
	CHECK(read_of(button) && rings == before);
	for (uint32_t i = 0; i < STORM; i++) {
		pin->world = i % 2 != 0;
		settle();
		CHECK(rings == before + 1 && button->ready->signaled == 1);
	}
	/* The pin is as it was read, and changes before it is asked about. */
	CHECK(read_of(button) && rings == before + 1);
	pin->world = false;
	settle();
	CHECK(rings == before + 2);
	button->reset(button->state);
	CHECK(pin->asked == 0 && pin->pull == GPIO_PULL_UP);
	claim(entry(SMLM_KINDS_KIND_Pin_input, "P0.04"),
	    SMLM_KINDS_WORD_Pin_input_pull_down);
	CHECK(pin->pull == GPIO_PULL_DOWN);
	claim(entry(SMLM_KINDS_KIND_Pin_input, "P0.04"),
	    SMLM_KINDS_WORD_Pin_input_pull_none);
	CHECK(pin->pull == 0);
}

/* A port without interrupts is read alone, and its entries name no flag. */
static void
test_untold(void)
{
	const smlm_device_t *input = entry(SMLM_KINDS_KIND_Pin_input, "P2.08");
	const uint32_t before = interrupts;

	CHECK(input->ready == NULL);
	claim(input, SMLM_KINDS_WORD_Pin_input_pull_down);
	CHECK(!read_of(input));
	at(2 * 32 + 8)->world = true;
	settle();
	CHECK(read_of(input) && interrupts == before);
	input->reset(input->state);
}

/* A pin that the firmware uses itself, on a port that has claimed ones. */
static void
test_others(void)
{
	pin_t *own = at(1 * 32 + 7);
	const uint32_t before = rings;

	claim(entry(SMLM_KINDS_KIND_Pin_input, "P1.11"),
	    SMLM_KINDS_WORD_Pin_input_pull_up);
	*own = (pin_t){ .had = true, .input = true,
	    .asked = GPIO_INT_LEVEL_LOW };
	settle();
	CHECK(own->asked == GPIO_INT_LEVEL_LOW && rings == before);
}

int
main(void)
{
	CHECK(smlm_fake_init() == 0);
	test_output();
	test_input();
	test_untold();
	test_others();
	return (0);
}
