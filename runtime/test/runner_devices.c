/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The devices of the runners: see runner_devices.h. */

#include <inttypes.h>
#include <stdio.h>
#include <string.h>

#include "devices.h"
#include "runner_devices.h"

#define	ANALOG_INPUT_ID	{ 0x22, 0x76, 0x6d, 0x49, 0x60, 0x80, 0x26, 0xa1 }
#define	COLOR_LED_STRIP_ID						\
	{ 0xbd, 0xc7, 0xae, 0x49, 0x32, 0x27, 0x8f, 0xd1 }
#define	PIN_INPUT_ID	{ 0x94, 0xe3, 0x7c, 0xae, 0x53, 0x34, 0x67, 0xdb }
#define	PIN_OUTPUT_ID	{ 0x0e, 0xff, 0x75, 0x3d, 0xb2, 0x15, 0xf5, 0x22 }
#define	PWM_OUTPUT_ID	{ 0x4c, 0x63, 0xee, 0x04, 0x09, 0x62, 0xaf, 0xcc }
#define	PROBE_ID	{ 0x71, 0xcb, 0x84, 0x6b, 0x72, 0xfb, 0x54, 0x9f }

enum { ANALOG_INPUT, COLOR_LED_STRIP, PIN_INPUT, PIN_OUTPUT, PWM_OUTPUT, PROBE,
	RUNNER_KINDS };

/* Each table is in the order of the operations' names. */
static const smlm_operation_t analog_operations[] = {
	{ .results = 1, .units = 1 },				/* microvolts */
	{ .results = 1, .units = 1 } };				/* read */
static const smlm_operation_t strip_operations[] = {
	{ .results = 1, .units = 1 },				/* length */
	{ .arguments = 2, .results = 1, .units = 1 },		/* set */
	{ .results = 1, .units = 1 } };				/* show */
static const smlm_operation_t input_operations[] = {
	{ .results = 1, .units = 1 } };
static const smlm_operation_t pin_operations[] = {
	{ .arguments = 1, .units = 1 } };
static const smlm_operation_t pwm_operations[] = {
	{ .arguments = 2, .results = 1, .units = 2 } };
static const smlm_operation_t probe_operations[] = {
	{ .units = 0 },						/* drop */
	{ .results = 2, .form = SMLM_FORM_TAKE_PREFIX, .units = 1 }, /* part */
	{ .arguments = 2, .results = 2, .units = 2 },		/* read */
	{ .results = 2, .units = 0 },				/* ready */
	{ .arguments = 1, .results = 1, .form = SMLM_FORM_FILL,
	    .units = 1 },					/* send */
	{ .units = 0 },						/* stringEqual */
	{ .results = 1, .form = SMLM_FORM_TAKE, .units = 1 },	/* take */
	{ .arguments = 2, .results = 2, .units = 1 } };		/* wide */

/* The order of a pixel's bytes and the count of pixels. */
enum { STRIP_PARAMETERS = 2 };
static const smlm_parameter_t strip_parameters[STRIP_PARAMETERS] = {
	{ .least = 0, .greatest = 3 }, { .least = 1, .greatest = 65535 } };

/* The pull, a word of three. */
enum { INPUT_PARAMETERS = 1 };
static const smlm_parameter_t input_parameters[INPUT_PARAMETERS] = {
	{ .least = 0, .greatest = 2 } };

static const smlm_kind_t runner_kinds[RUNNER_KINDS] = {
	[ANALOG_INPUT] = { .operations = analog_operations,
	    .operation_count = 2, .end_count = 1,
	    .identification = ANALOG_INPUT_ID },
	[COLOR_LED_STRIP] = { .operations = strip_operations,
	    .operation_count = 3, .parameters = strip_parameters,
	    .parameter_count = STRIP_PARAMETERS, .end_count = 2,
	    .identification = COLOR_LED_STRIP_ID },
	[PIN_INPUT] = { .operations = input_operations, .operation_count = 1,
	    .parameters = input_parameters,
	    .parameter_count = INPUT_PARAMETERS, .end_count = 1,
	    .identification = PIN_INPUT_ID },
	[PIN_OUTPUT] = { .operations = pin_operations, .operation_count = 1,
	    .end_count = 4, .identification = PIN_OUTPUT_ID },
	[PWM_OUTPUT] = { .operations = pwm_operations, .operation_count = 1,
	    .end_count = 4, .identification = PWM_OUTPUT_ID },
	[PROBE] = { .operations = probe_operations, .operation_count = 8,
	    .end_count = 1, .identification = PROBE_ID } };

static uint64_t
words(uint32_t first, uint32_t second)
{
	return ((uint64_t)second << 32 | first);
}

static void
print_call(void *state, uint32_t operation)
{
	const runner_device_state_t *device = state;

	printf("%" PRIu32 " 0 called %" PRIu32 " %" PRIu32, device->slot,
	    device->place, operation);
}

/*
 * A strip of one LED.  A frame that was shown is on the wire until a call asks for
 * it, which is refused: the wire then has it whole, and the strip signals.  It is
 * over too when the program asks the length, so a program can see one end unasked.
 */
static uint64_t
strip_length(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	runner_device_state_t *device = state;

	(void)a;
	(void)b;
	(void)c;
	device->out = false;
	print_call(state, 0);
	puts(" = 1");
	return (1);
}

static bool
strip_refuses(runner_device_state_t *device)
{
	if (!device->out)
		return (false);
	device->out = false;
	smlm_device_ready(device->ready);
	return (true);
}

static uint64_t
strip_set(void *state, uint32_t index, uint32_t color, uint32_t c)
{
	const uint32_t status = strip_refuses(state) ? 1 : index == 0 ? 0 : 2;

	(void)c;
	print_call(state, 1);
	printf(" %" PRId32 " %" PRIu32 " = %" PRIu32 "\n", (int32_t)index,
	    color, status);
	return (status);
}

static uint64_t
strip_show(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	runner_device_state_t *device = state;
	const uint32_t status = strip_refuses(device) ? 1 : 0;

	(void)a;
	(void)b;
	(void)c;
	if (status == 0)
		device->out = true;
	print_call(state, 2);
	printf(" = %" PRIu32 "\n", status);
	return (status);
}

static uint64_t
pin_set(void *state, uint32_t on, uint32_t b, uint32_t c)
{
	(void)b;
	(void)c;
	print_call(state, 0);
	printf(" %" PRIu32 " =\n", on);
	return (0);
}

/*
 * A button that joins its pin to ground, pulled up: pressed behind the first read,
 * let go behind the second, and so on for five changes, each of which signals.
 */
static uint64_t
input_read(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	runner_device_state_t *device = state;
	const uint32_t high = device->serial % 2 == 0;

	(void)a;
	(void)b;
	(void)c;
	print_call(state, 0);
	printf(" = %" PRIu32 "\n", high);
	if (device->serial < 5) {
		device->serial++;
		smlm_device_ready(device->ready);
	}
	return (high);
}

/*
 * A knob on a supply of 3.3 V, from one end of its way to the other in six steps
 * and back to the start, each place being held for two conversions.
 */
static uint64_t
analog_answer(void *state, uint32_t operation, uint32_t full)
{
	runner_device_state_t *device = state;
	const uint32_t place = device->serial++ / 2 % 7;
	const uint32_t answer = (uint32_t)((uint64_t)full * place / 6);

	print_call(state, operation);
	printf(" = %" PRIu32 "\n", answer);
	return (answer);
}

static uint64_t
analog_microvolts(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	(void)a;
	(void)b;
	(void)c;
	return (analog_answer(state, 0, 3300000));
}

static uint64_t
analog_read(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	(void)a;
	(void)b;
	(void)c;
	return (analog_answer(state, 1, UINT16_MAX));
}

/* As a counter of 8 ns to a count that makes periods up to a second. */
static uint64_t
pwm_set(void *state, uint32_t first, uint32_t second, uint32_t c)
{
	const int32_t period = (int32_t)first, high = (int32_t)second;
	const uint32_t status = period < 1000 || period > 1000000000 ||
	    high < 0 || high > period ? 1 : 0;

	(void)c;
	print_call(state, 0);
	printf(" %" PRId32 " %" PRId32 " = %" PRIu32 "\n", period, high, status);
	return (status);
}

/* The probe signals. */
static uint64_t
probe_drop(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	const runner_device_state_t *device = state;

	(void)a;
	(void)b;
	(void)c;
	print_call(state, 0);
	puts(" =");
	smlm_device_ready(device->ready);
	return (0);
}

static uint64_t
probe_named(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	(void)a;
	(void)b;
	(void)c;
	print_call(state, 5);
	puts(" =");
	return (0);
}

/*
 * Channel 7 has a reading and 8 is busy; another has lost some.  The words that
 * carry a narrow scalar have bits above it, which the program must not see.
 */
static uint64_t
probe_read(void *state, uint32_t channel, uint32_t fresh, uint32_t c)
{
	const uint32_t status = channel == 7 ? 0 : channel == 8 ? 1 : 2;
	const uint32_t carried = status == 0 ? 0x7f9 : 0x105;

	(void)c;
	print_call(state, 2);
	printf(" %" PRIu32 " %" PRIu32 " = %" PRIu32 " %" PRIu32 "\n", channel,
	    fresh, status, carried);
	return (words(status, carried));
}

static uint64_t
probe_ready(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	(void)a;
	(void)b;
	(void)c;
	print_call(state, 3);
	puts(" = 2 65539");
	return (words(2, 65539));
}

static uint64_t
probe_wide(void *state, uint32_t low, uint32_t high, uint32_t c)
{
	const uint64_t value = words(low, high);

	(void)c;
	print_call(state, 7);
	printf(" %" PRIu64 " = %" PRIu64 "\n", value, value + 1);
	return (value + 1);
}

/* No image that is admitted calls it. */
static uint64_t
never(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	(void)a;
	(void)b;
	(void)c;
	print_call(state, UINT32_MAX);
	puts(" = a scoped operation was called");
	return (0);
}

/* The functions of the probe's scoped operations, which lend nothing. */
static uint64_t
open_never(void *state, uint32_t a, uint32_t b, uint32_t c, smlm_lent_t *lent)
{
	(void)lent;
	(void)never(state, a, b, c);
	return (1);
}

static void
close_never(void *state, uint32_t count)
{
	(void)never(state, count, 0, 0);
}

static void
discard_never(void *state)
{
	(void)never(state, 0, 0, 0);
}

static void
reset(void *state)
{
	(void)state;
}

static void
configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	(void)strings;
	(void)state;
	(void)parameters;
	(void)end;
}

/* What every entry here admits: the first end policy of its kind. */
static const uint8_t first_end[] = { 1 };
static const smlm_unit_t one_unit;
/* A strip here: green, red, blue, and one pixel. */
static const int64_t strip_values[STRIP_PARAMETERS] = { 0, 1 };
static const smlm_range_t strip_admits[STRIP_PARAMETERS] = { { 0, 0 },
	{ 1, 1 } };

/* A button here: pulled up. */
static const int64_t input_values[INPUT_PARAMETERS] = { 2 };
static const smlm_range_t input_admits[INPUT_PARAMETERS] = { { 2, 2 } };

/* What the binding of a kind states, and what an entry of it admits. */
static const struct {
	const int64_t		*values;
	const smlm_range_t	*admits;
} runner_parameters[RUNNER_KINDS] = {
	[COLOR_LED_STRIP] = { strip_values, strip_admits },
	[PIN_INPUT] = { input_values, input_admits },
};

static smlm_device_call_t *const analog_calls[] = { analog_microvolts,
    analog_read };
static smlm_device_call_t *const strip_calls[] = { strip_length, strip_set,
	strip_show };
static smlm_device_call_t *const input_calls[] = { input_read };
static smlm_device_call_t *const pin_calls[] = { pin_set };
static smlm_device_call_t *const pwm_calls[] = { pwm_set };
static smlm_device_call_t *const probe_calls[] = { probe_drop, never,
	probe_read, probe_ready, never, probe_named, never, probe_wide };
#define	NEVER_LENDS							\
	{ .open = open_never, .close = close_never, .discard = discard_never }
static const smlm_scope_t probe_scopes[] = { [1] = NEVER_LENDS,
	[4] = NEVER_LENDS, [6] = NEVER_LENDS, [7] = { .open = NULL } };
static smlm_device_call_t *const *const runner_calls[RUNNER_KINDS] = {
	[ANALOG_INPUT] = analog_calls, [COLOR_LED_STRIP] = strip_calls,
	[PIN_INPUT] = input_calls, [PIN_OUTPUT] = pin_calls,
	[PWM_OUTPUT] = pwm_calls,
	[PROBE] = probe_calls };

static uint32_t
class_needs(const smlm_sections_t *sections, uint32_t index)
{
	return (smlm_class_at(sections, index).needs);
}

/* The figures of the image that say where its needs stand. */
static smlm_app_figures_t
figures_of(const smlm_sections_t *sections)
{
	smlm_app_figures_t app = { .names_bytes = UINT32_MAX };

	app.restart_count = smlm_load_le(sections->quotas +
	    SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_OFFSET,
	    SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_SIZE);
	for (uint32_t i = 0; i < sections->class_count; i++)
		app.need_count += class_needs(sections, i);
	return (app);
}

bool
runner_devices_of(const smlm_sections_t *sections, runner_devices_t *d,
    smlm_config_t *cfg)
{
	const smlm_app_figures_t app = figures_of(sections);
	uint32_t slot = 0, at = 0;

	/* A setting has no driver here. */
	if (sections->settings || app.need_count > RUNNER_DEVICES)
		return (false);
	for (uint32_t c = 0; c < sections->class_count; c++) {
		for (uint32_t place = 0; place < class_needs(sections, c);
		    place++, at++) {
			const smlm_need_t need =
			    smlm_need_at(sections, &app, at);
			const smlm_kind_t *kind = smlm_kind_identified(
			    runner_kinds, RUNNER_KINDS, need.kind);
			uint32_t of;

			if (kind == NULL ||
			    need.name_bytes >= sizeof(d->fields[at]))
				return (false);
			of = (uint32_t)(kind - runner_kinds);
			memset(d->fields[at], 0, sizeof(d->fields[at]));
			memcpy(d->fields[at], need.name, need.name_bytes);
			d->ready[at] = (smlm_ready_t){ 0 };
			d->states[at] = (runner_device_state_t){ .slot = slot,
			    .place = place, .ready = &d->ready[at] };
			d->devices[at] = (smlm_device_t){ .kind = kind,
			    .calls = runner_calls[of],
			    .scopes = of == PROBE ? probe_scopes : NULL,
			    .reset = reset, .configure = configure,
			    .state = &d->states[at], .ready = &d->ready[at],
			    .name = d->names[at],
			    .admits = runner_parameters[of].admits,
			    .ends = first_end, .end_count = 1, .places = 1 };
			(void)snprintf(d->names[at], sizeof(d->names[at]),
			    "D%" PRIu32, at);
			d->bindings[at] = (smlm_binding_t){
			    .field = d->fields[at], .owner = c,
			    .parameters = runner_parameters[of].values,
			    .parameter_count = kind->parameter_count,
			    .device = at, .end = 1 };
		}
		if (smlm_class_at(sections, c).start > 0)
			slot += smlm_class_at(sections, c).slots;
	}
	if (at == 0)
		return (true);
	cfg->kinds = runner_kinds;
	cfg->kind_count = RUNNER_KINDS;
	d->board = (smlm_board_t){ .devices = d->devices, .units = &one_unit,
	    .device_count = at, .unit_count = 1 };
	cfg->board = &d->board;
	d->policy = (smlm_policy_t){ .bindings = d->bindings,
	    .binding_count = at };
	return (true);
}
