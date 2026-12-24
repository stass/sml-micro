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

#define	PIN_OUTPUT_ID	{ 0x0e, 0xff, 0x75, 0x3d, 0xb2, 0x15, 0xf5, 0x22 }
#define	PROBE_ID	{ 0x71, 0xcb, 0x84, 0x6b, 0x72, 0xfb, 0x54, 0x9f }

enum { PIN_OUTPUT, PROBE, RUNNER_KINDS };

/* Each table is in the order of the operations' names. */
static const smlm_operation_t pin_operations[] = {
	{ .arguments = 1, .units = 1 } };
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

static const smlm_kind_t runner_kinds[RUNNER_KINDS] = {
	[PIN_OUTPUT] = { .operations = pin_operations, .operation_count = 1,
	    .end_count = 4, .identification = PIN_OUTPUT_ID },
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

static uint64_t
pin_set(void *state, uint32_t on, uint32_t b, uint32_t c)
{
	(void)b;
	(void)c;
	print_call(state, 0);
	printf(" %" PRIu32 " =\n", on);
	return (0);
}

static uint64_t
probe_drop(void *state, uint32_t a, uint32_t b, uint32_t c)
{
	(void)a;
	(void)b;
	(void)c;
	print_call(state, 0);
	puts(" =");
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

static void
reset(void *state)
{
	(void)state;
}

static void
configure(void *state, const int64_t parameters[], uint32_t end)
{
	(void)state;
	(void)parameters;
	(void)end;
}

/* What every entry here admits: the first end policy of its kind. */
static const uint8_t first_end[] = { 1 };
static const smlm_unit_t one_unit;

static smlm_device_call_t *const pin_calls[] = { pin_set };
static smlm_device_call_t *const probe_calls[] = { probe_drop, never,
	probe_read, probe_ready, never, probe_named, never, probe_wide };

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

	if (app.need_count > RUNNER_DEVICES)
		return (false);
	for (uint32_t c = 0; c < sections->class_count; c++) {
		for (uint32_t place = 0; place < class_needs(sections, c);
		    place++, at++) {
			const smlm_need_t need =
			    smlm_need_at(sections, &app, at);
			const smlm_kind_t *kind = smlm_kind_identified(
			    runner_kinds, RUNNER_KINDS, need.kind);

			if (kind == NULL ||
			    need.name_bytes >= sizeof(d->fields[at]))
				return (false);
			memset(d->fields[at], 0, sizeof(d->fields[at]));
			memcpy(d->fields[at], need.name, need.name_bytes);
			d->states[at] = (runner_device_state_t){ .slot = slot,
			    .place = place };
			d->devices[at] = (smlm_device_t){ .kind = kind,
			    .calls = kind == &runner_kinds[PROBE] ?
			    probe_calls : pin_calls,
			    .reset = reset, .configure = configure,
			    .state = &d->states[at], .name = d->names[at],
			    .ends = first_end, .end_count = 1, .places = 1 };
			(void)snprintf(d->names[at], sizeof(d->names[at]),
			    "D%" PRIu32, at);
			d->bindings[at] = (smlm_binding_t){
			    .field = d->fields[at], .class_index = c,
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
