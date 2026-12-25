/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Calls on devices: the two tables that an engine is handed, the binding of an
 * image's needs, the rules on the instruction, the step, and the resets that
 * the end of a holder starts, in programs written by hand over drivers that
 * write down what they are asked.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "cleanup_fuel.h"
#include "container.h"
#include "container_samples.h"
#include "defs.h"
#include "devices.h"
#include "engine.h"
#include "peers.h"
#include "period.h"
#include "process_block.h"
/* The functions of the scoped operations, below. */
static smlm_scope_open_t	lend;
static smlm_scope_close_t	take_back;
#define	SAMPLE_SCOPES	{ .open = lend, .close = take_back }

#include "sample_devices.h"
#include "scheduler.h"
#include "smlm_admission_vectors.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_sched.h"
#include "smlm_trace.h"
#include "smlmicro.h"
#include "trace_reader.h"
#include "unit.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
#define	GRANT		1000u
#define	CROSSING	3u
#define	CONSTANT	1u
#define	RETURN		3u
/* A reset's start. */
#define	START		SMLM_SCHED_RESET_TRANCHE
#define	VISIT		SMLM_SCHED_HALT_TRANCHE

/* The most devices that a process holds here: more than one window resets. */
#define	MANY		9u

static_assert(MANY * SMLM_SCHED_RESET_TRANCHE > SMLM_ISA_POLL,
    "the resets of one process take more than one call");

/* ------------------------------------------------------------- drivers */

/* What a busy device answers, whatever it is asked. */
#define	BUSY		UINT32_MAX

/*
 * What a driver was last asked, and how often: each device has its own, with
 * its number in the table.  A device that stays busy is so from a reset on,
 * until the test lets it be quiet.
 */
typedef struct {
	uint32_t	number;
	uint32_t	resets;
	bool		stays_busy;
	bool		busy;
	uint32_t	configured;
	uint32_t	end;
	int64_t		first_value;	/* of its parameters, or 0 */
	uint32_t	calls;
	uint32_t	operation;
	uint32_t	given[3];
	uint64_t	answer;
	uint32_t	lends;		/* bytes, where answer is 0 */
	bool		lent;
	uint32_t	closed;
	uint32_t	taken;
} driver_t;

static uint64_t
asked(void *state, uint32_t operation, uint32_t first, uint32_t second,
    uint32_t third)
{
	driver_t *d = state;

	if (d->configured != 1)
		abort();
	d->calls++;
	d->operation = operation;
	d->given[0] = first;
	d->given[1] = second;
	d->given[2] = third;
	return (d->busy ? BUSY : d->answer);
}

/* Lends, or refuses with answer; it lends nothing beside what it has lent. */
static uint64_t
lend(void *state, uint32_t first, uint32_t second, uint32_t third,
    smlm_lent_t *lent)
{
	static const uint8_t bytes[] = { 1, 2, 3, 4, 5 };
	driver_t *d = state;
	const uint64_t answer = asked(state, 0, first, second, third);

	if (d->lent || d->lends > sizeof(bytes))
		abort();
	if (answer != 0)
		return (answer);
	d->lent = true;
	*lent = (smlm_lent_t){ .bytes = bytes, .length = d->lends };
	return (0);
}

static void
take_back(void *state, uint32_t taken)
{
	driver_t *d = state;

	if (!d->lent)
		abort();
	d->lent = false;
	d->closed++;
	d->taken = taken;
}

/* The numbers of the devices reset since the host was opened, in order. */
static uint32_t reset_order[16];
static uint32_t reset_count;

static void
reset(void *state)
{
	driver_t *d = state;

	if (reset_count == COUNT(reset_order))
		abort();
	reset_order[reset_count++] = d->number;
	d->resets++;
	d->lent = false;
	d->busy = d->stays_busy;
}

static void
configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	driver_t *d = state;

	(void)strings;
	if (d->calls != 0 || d->resets != 0)
		abort();
	d->configured++;
	d->end = end;
	d->first_value = parameters != NULL ? parameters[0] : 0;
}

#define	OPERATION(n)							\
static uint64_t								\
operation_##n(void *state, uint32_t first, uint32_t second, uint32_t third) \
{									\
	return (asked(state, (n), first, second, third));		\
}
OPERATION(0)
OPERATION(1)
OPERATION(2)

static smlm_device_call_t *const calls[BUS_OPERATIONS] = { operation_0,
    operation_1, operation_2 };

/*
 * The devices of the tests: two pins, a bus, one of the dear kind, a pin that
 * the firmware uses, and one of a unit of its own on a pin of the firmware's.  The
 * heater's name begins with the relay's.
 */
enum { LED, RELAY, SENSOR, HEATER, CONSOLE, BESIDE, DEVICES };

enum { PINS = 5, UNITS = DEVICES };

static driver_t drivers[DEVICES];

#define	DEVICE(at, row, printed, admitted)				\
	SAMPLE_DEVICE(row, printed, calls, configure, reset, &drivers[at], \
	    admitted), .places = 1, .unit = (at)

static const smlm_device_t devices[DEVICES] = {
	[LED] = { DEVICE(LED, PIN, "LED", 3) },
	[RELAY] = { DEVICE(RELAY, PIN, "D1", 4) },
	[SENSOR] = { DEVICE(SENSOR, BUS, "D1", 1), .admits = bus_admits },
	[HEATER] = { DEVICE(HEATER, SLOW, "D10", 1) },
	[CONSOLE] = { DEVICE(CONSOLE, PIN, "D10", 4) },
	[BESIDE] = { DEVICE(BESIDE, PIN, "D3", 4) } };

static const uint16_t led_pin[] = { 0 }, relay_pin[] = { 1 },
    bus_pin[] = { 4 },
    console_pins[] = { 2, 3 }, beside_pin[] = { 3 };
static const smlm_unit_t units[UNITS] = {
	[LED] = { .pins = led_pin, .pin_count = 1 },
	[RELAY] = { .pins = relay_pin, .pin_count = 1 },
	[SENSOR] = { .pins = bus_pin, .pin_count = 1 },
	[CONSOLE] = { .pins = console_pins, .pin_count = 2, .firmware = 1 },
	[BESIDE] = { .pins = beside_pin, .pin_count = 1 } };
static const smlm_board_t board = { .devices = devices, .units = units,
    .device_count = DEVICES, .unit_count = UNITS, .pin_count = PINS };

/* -------------------------------------------------------------- engine */

/* What the port reads; a host that opens sets it to 0. */
static uint64_t the_clock;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (the_clock);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/*
 * A host that keeps its trace, counts the settings of its alarm, has a clock,
 * and asks for a stop at the first poll of a run that has spent stop_at.
 */
typedef struct {
	smlm_engine_t	*e;
	uint8_t		 bytes[1u << 13];
	size_t		 size;
	uint32_t	 alarms;
	uint64_t	 clock;
	uint32_t	 stop_at;
} sink_t;

static bool
keep_trace(void *ctx, const void *bytes, size_t count)
{
	sink_t *s = ctx;

	if (count > sizeof(s->bytes) - s->size)
		abort();
	memcpy(s->bytes + s->size, bytes, count);
	s->size += count;
	return (true);
}

static void
record_alarm(void *ctx, uint64_t at SMLM_UNUSED)
{
	((sink_t *)ctx)->alarms++;
}

static uint64_t
sink_now(void *ctx)
{
	return (((const sink_t *)ctx)->clock);
}

static void
stop_when_spent(void *ctx, uint32_t spent)
{
	const sink_t *s = ctx;

	if (spent >= s->stop_at)
		smlm_request_stop(s->e);
}

static uint64_t
required(void *ctx SMLM_UNUSED, const uint8_t *init SMLM_UNUSED)
{
	return (0);
}

static const smlm_port_t port = { .now = now, .alarm = alarm,
    .tick_hz = 1000000 };

/* An engine for two apps, and what it lies in. */
typedef struct {
	smlm_engine_t	*e;
	void		*normal;
} host_t;

static smlm_config_t
config(void)
{
	return ((smlm_config_t){ .apps = 2, .normal_bytes = 1u << 15,
	    .kinds = sample_kinds, .kind_count = SAMPLE_KINDS,
	    .board = &board });
}

static void
host_open_as(smlm_unit_t *unit, host_t *h, const smlm_config_t *cfg,
    const smlm_port_t *on)
{
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

	the_clock = 0;
	reset_count = 0;
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, cfg), SMLM_OK);
	arena.base = h->normal = smlm_unit_alloc(arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, cfg, on), SMLM_OK);
}

static void
host_open(smlm_unit_t *unit, host_t *h)
{
	const smlm_config_t cfg = config();

	for (uint32_t i = 0; i < DEVICES; i++)
		drivers[i] = (driver_t){ .number = i };
	host_open_as(unit, h, &cfg, &port);
}

/* The class of one process that enters function entry and holds needs. */
static smlm_class_t
class_of(uint32_t entry, uint32_t needs)
{
	return ((smlm_class_t){ .entry = entry, .stack_bytes = 64,
	    .heap_space_bytes = 64, SMLM_STARTS(1), .needs = needs });
}

/*
 * An app: the code of its functions, each of twelve slots, one entered by each
 * class, and its needs, class by class.
 */
typedef struct {
	smlm_asm_t		code;
	uint32_t		entries[2];
	uint32_t		functions;
	smlm_class_t		classes[2];
	smlm_sample_need_t	needs[MANY];
	uint8_t			image[SMLM_SAMPLE_MAX];
	size_t			size;
	uint32_t		restart_limit;	/* of the first class */
} app_t;

#define	LAST_SLOT	11u

/* Begins the next function, which a class of needs needs enters. */
static void
enter(app_t *a, uint32_t needs)
{
	a->entries[a->functions] = smlm_asm_next_pc(&a->code);
	a->classes[a->functions] = class_of(a->functions, needs);
	a->functions++;
}

/* Lays out the image of the app, whose first class has needs if any has. */
static void
finish(smlm_unit_t *unit, app_t *a)
{
	smlm_image_word_field_info_t last = { .shift = 0 };
	uint8_t table[8];
	uint32_t word;

	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_LAST_SLOT,
	    &last);
	for (uint32_t f = 0; f < a->functions; f++) {
		word = a->entries[f] | LAST_SLOT << last.shift;
		for (uint32_t i = 0; i < 4; i++)
			table[4 * f + i] = (uint8_t)(word >> 8 * i);
	}
	a->size = a->classes[0].needs == 0 ?
	    smlm_sample_app(a->code.bytes, smlm_asm_finish(&a->code), table,
	    4 * a->functions, a->classes, a->functions, a->image) :
	    smlm_sample_restarting_app(a->code.bytes,
	    smlm_asm_finish(&a->code), table, 4 * a->functions, a->classes,
	    a->functions, a->needs, a->restart_limit, a->image);
	SMLM_CHECK(unit, a->size != 0);
}

static smlm_err
load(host_t *h, const app_t *a, const smlm_binding_t *bindings, uint32_t count)
{
	return (smlm_load(h->e, &(smlm_image_t){ .bytes = a->image,
	    .size = a->size }, &(smlm_policy_t){ .bindings = bindings,
	    .binding_count = count }, NULL));
}

static const smlm_process_slot_t *
slot_of(const host_t *h, uint32_t process)
{
	return (&smlm_engine_peers(h->e, 0)->slots[process]);
}

/* An app of one class with a pin and a bus, whose code the caller writes. */
static void
pin_and_bus(app_t *a)
{
	*a = (app_t){ .needs = { { .kind = PIN_BYTES, .field = "led" },
	    { .kind = BUS_BYTES, .field = "rx" } } };
	enter(a, 2);
}

static const smlm_binding_t led_and_rx[] = { BIND("led", 0, LED),
    BIND_BUS("rx", 0, SENSOR) };

/* -------------------------------------------------------------- tables */

static uint32_t
passes(const smlm_unit_bindings_t *bindings SMLM_UNUSED,
    uint32_t *index SMLM_UNUSED)
{
	return (0);
}

/* Every part that a table of kinds or of devices can lack is asked for. */
static void
test_tables_whole(smlm_unit_t *unit)
{
	static smlm_device_call_t *const one_missing[BUS_OPERATIONS] = {
	    operation_0, NULL, operation_2 };
	static const smlm_scope_t none_opens[BUS_OPERATIONS] = {
	    [BUS_TAKE] = { .close = take_back },
	    [BUS_PREFIX] = SAMPLE_SCOPES,
	    [BUS_FILL] = SAMPLE_FILL };
	static const smlm_scope_t none_closes[BUS_OPERATIONS] = {
	    [BUS_TAKE] = SAMPLE_SCOPES,
	    [BUS_PREFIX] = { .open = lend },
	    [BUS_FILL] = SAMPLE_FILL };
	static const char *const names[] = { NULL, "", "a b", "D\x7f",
	    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef" };
	static const uint16_t beyond[] = { 0, PINS };
	static const uint8_t high_end[] = { 5 };
	enum { SAMPLES = 57 };
	/* One operation more than an instruction can name, which the last
	 * sample leaves out. */
	static const smlm_operation_t many[SMLM_ISA_OPERAND_VALUES + 1];
	static smlm_device_call_t *many_calls[SMLM_ISA_OPERAND_VALUES + 1];
	static const smlm_parameter_t many_parameters[SMLM_ISA_OPERAND_VALUES + 1];

	for (uint32_t i = 0; i <= SMLM_ISA_OPERAND_VALUES; i++)
		many_calls[i] = operation_0;
	for (uint32_t i = 0; i <= SAMPLES; i++) {
		smlm_config_t cfg = config();
		smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
		smlm_kind_t kinds[SAMPLE_KINDS];
		smlm_operation_t operation = bus_operations[0];
		smlm_parameter_t parameter = bus_parameters[0];
		smlm_device_t table[DEVICES];
		smlm_unit_t own_units[UNITS];
		smlm_board_t own = board;
		smlm_range_t admits[] = { bus_admits[0], bus_admits[1] };

		memcpy(own_units, units, sizeof(units));
		memcpy(kinds, sample_kinds, sizeof(kinds));
		for (uint32_t d = 0; d < DEVICES; d++) {
			table[d] = devices[d];
			table[d].kind = &kinds[devices[d].kind - sample_kinds];
		}
		cfg.kinds = kinds;
		own.devices = table;
		own.units = own_units;
		cfg.board = &own;
		table[SENSOR].admits = admits;
		kinds[PIN].operations = &operation;
		kinds[PIN].parameters = &parameter;
		kinds[PIN].parameter_count = 1;
		table[LED].admits = table[RELAY].admits =
		    table[CONSOLE].admits = table[BESIDE].admits = bus_admits;
		switch (i) {
		case 0: cfg.kinds = NULL; break;
		case 1: own.devices = NULL; break;
		case 2: kinds[BUS].operations = NULL; break;
		case 3: kinds[BUS].operation_count = 0; break;
		case 4: operation.arguments = 4; break;
		case 5: operation.results = 3; break;
		case 6: operation.units = SMLM_ISA_DEVICE_UNITS_MAX + 1; break;
		case 7: kinds[SLOW].identification[7] = 4; break;
		case 8: table[HEATER].kind = NULL; break;
		case 9: table[HEATER].kind = &sample_kinds[SLOW]; break;
		case 10: table[LED].calls = NULL; break;
		case 11: table[SENSOR].calls = one_missing; break;
		case 12: cfg.kind_count = 2; break;
		case 13: cfg.kind_count = 0; break;
		case 14: table[RELAY].reset = NULL; break;
		case 15:
			kinds[SLOW].operations = many;
			kinds[SLOW].operation_count = SMLM_ISA_OPERAND_VALUES + 1;
			table[HEATER].calls = many_calls;
			break;
		case 16: operation.form = SMLM_FORM_COUNT; break;
		case 17: kinds[BUS].parameters = NULL; break;
		case 18:
			kinds[BUS].parameters = many_parameters;
			kinds[BUS].parameter_count = SMLM_ISA_OPERAND_VALUES + 1;
			break;
		case 19: parameter.greatest = parameter.least - 1; break;
		case 20: kinds[BUS].end_count = 0; break;
		case 21: kinds[BUS].end_count = SMLM_ISA_OPERAND_VALUES; break;
		case 22: table[LED].configure = NULL; break;
		case 23: case 24: case 25: case 26: case 27:
			table[LED].name = names[i - 23];
			break;
		/* Names of one kind that are one, neighbors or not. */
		case 28: table[RELAY].name = "LED"; break;
		case 29: table[CONSOLE].name = "LED"; break;
		case 30: table[LED].ends = NULL; break;
		case 31: table[LED].end_count = 0; break;
		case 32: table[LED].ends = high_end; break;
		case 33:
			table[LED].end_count = SMLM_ISA_OPERAND_VALUES;
			break;
		case 34: table[LED].places = 0; break;
		case 35: table[LED].unit = UNITS; break;
		case 36: table[SENSOR].admits = NULL; break;
		case 37: admits[0].least = 7; break;
		case 38: admits[0].greatest = 120; break;
		case 39:
			admits[0].least = 100;
			admits[0].greatest = 99;
			break;
		case 40: own.units = NULL; break;
		case 41: own.unit_count = 1; break;
		case 42: own.unit_count = 0; break;
		case 43:
			own_units[HEATER].pins = beyond;
			own_units[HEATER].pin_count = 2;
			break;
		case 44: own_units[LED].pins = NULL; break;
		case 45: own_units[LED].firmware = 2; break;
		case 46: own.pin_count = PINS - 1; break;
		case 47: table[SENSOR].scopes = NULL; break;
		case 48: table[SENSOR].scopes = none_opens; break;
		case 49: table[SENSOR].scopes = none_closes; break;
		case 50:
			/* A take in which its driver has no way to refuse. */
			operation.form = SMLM_FORM_TAKE;
			operation.results = 0;
			break;
		/* A string, a form past the last, and numbers of 33 bits. */
		case 51: parameter.sort = SMLM_SORT_STRING; break;
		case 52: parameter.sort = SMLM_SORT_COUNT; break;
		case 53: parameter.greatest = INT64_C(1) << 32; break;
		case 54: parameter.least = INT64_C(-1) - INT32_MAX - 1; break;
		case 55: kinds[BUS].setting = 1; break;
		case 56: own_units[LED].check = passes; break;
		default:
			/* The longest name, and the narrowest range. */
			table[LED].name = names[4] + 1;
			admits[0].least = admits[0].greatest = 119;
			kinds[SLOW].operations = many;
			kinds[SLOW].operation_count = SMLM_ISA_OPERAND_VALUES;
			table[HEATER].calls = many_calls;
			break;
		}
		SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg),
		    i < SAMPLES ? SMLM_ERR_CONFIG : SMLM_OK);
	}
}

/* No arena holds a table, what an entry names or a device's state. */
static void
test_tables_apart(smlm_unit_t *unit)
{
	/* Room at the arena's end for the largest table that is put there. */
	enum { LAST_BYTES = 256 };

	for (uint32_t i = 0; i < 13; i++) {
		smlm_config_t cfg = config();
		smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
		smlm_kind_t kind = sample_kinds[PIN];
		smlm_device_t device = devices[LED];
		smlm_unit_t one = units[LED];
		smlm_board_t own = { .devices = &device, .units = &one,
		    .device_count = 1, .unit_count = 1, .pin_count = PINS };
		smlm_engine_t *e = NULL;
		uint8_t *last;

		cfg.kinds = &kind;
		cfg.board = &own;
		cfg.kind_count = 1;
		device.kind = &kind;
		SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
		arena.base = smlm_unit_alloc(arena.bytes);
		last = (uint8_t *)arena.base + arena.bytes - LAST_BYTES;
		if (i == 1) {
			cfg.kinds = memcpy(last, &kind, sizeof(kind));
			device.kind = cfg.kinds;
		} else if (i == 2) {
			kind.operations = memcpy(last, pin_operations,
			    sizeof(pin_operations));
		} else if (i == 3) {
			own.devices = memcpy(last, &device, sizeof(device));
		} else if (i == 4) {
			device.calls = memcpy(last, calls, sizeof(calls));
		} else if (i == 5) {
			device.state = last;
		} else if (i == 6) {
			kind.parameters = memcpy(last, bus_parameters,
			    sizeof(bus_parameters));
			kind.parameter_count = 2;
			device.admits = bus_admits;
		} else if (i == 7) {
			cfg.board = memcpy(last, &own, sizeof(own));
		} else if (i == 8) {
			own.units = memcpy(last, &one, sizeof(one));
		} else if (i == 9) {
			one.pins = memcpy(last, led_pin, sizeof(led_pin));
		} else if (i == 10) {
			device.name = memcpy(last, "LED", 4);
		} else if (i == 11) {
			device.ends = memcpy(last, sample_ends,
			    sizeof(sample_ends));
		} else if (i == 12) {
			device.scopes = memcpy(last, sample_scopes,
			    sizeof(sample_scopes));
		}
		SMLM_CHECK_EQ(unit, smlm_init(&e, &arena, 1, &cfg, &port),
		    i == 0 ? SMLM_OK : SMLM_ERR_ARENA_OVERLAP);
		free(arena.base);
	}
}

/* ------------------------------------------------------------ bindings */

/* Policy and image agree exactly, or the load leaves the engine as it was. */
static void
test_bindings(smlm_unit_t *unit)
{
	static const int64_t above_last[] = { 8, 0 }, above_first[] = { 120, -1 };
	static const struct {
		uint32_t	count;
		smlm_binding_t	bindings[3];
	} refused[] = {
		{ 0, { BIND(NULL, 0, 0) } },
		{ 1, { BIND("led", 0, LED) } },
		{ 3, { BIND("led", 0, LED), BIND_BUS("rx", 0, SENSOR),
		    BIND("tx", 0, RELAY) } },
		{ 2, { BIND("led", 0, LED), BIND_BUS("tx", 0, SENSOR) } },
		{ 2, { BIND("led", 0, LED), BIND_BUS("r", 0, SENSOR) } },
		{ 2, { BIND("led", 0, LED), BIND_BUS("rxd", 0, SENSOR) } },
		{ 2, { BIND("led", 0, LED), BIND_BUS("rx", 1, SENSOR) } },
		{ 2, { BIND("led", 0, LED), BIND("rx", 0, RELAY) } },
		{ 2, { BIND("led", 0, HEATER), BIND_BUS("rx", 0, SENSOR) } },
		{ 2, { BIND("led", 0, LED), BIND("rx", 0, DEVICES) } },
		{ 2, { BIND("led", 0, LED), BIND("rx", 0, LED) } },
		{ 2, { BIND("led", 0, LED), BIND_BUS(NULL, 0, SENSOR) } },
		/* What the firmware uses, and what an entry does not admit. */
		{ 2, { BIND("led", 0, CONSOLE), BIND_BUS("rx", 0, SENSOR) } },
		{ 2, { BIND("led", 0, BESIDE), BIND_BUS("rx", 0, SENSOR) } },
		{ 2, { { .field = "led", .device = LED, .end = 4 },
		    BIND_BUS("rx", 0, SENSOR) } },
		{ 2, { { .field = "led", .device = LED },
		    BIND_BUS("rx", 0, SENSOR) } },
		{ 2, { { .field = "led", .device = LED, .end = 1,
		    .parameters = bus_values, .parameter_count = 1 },
		    BIND_BUS("rx", 0, SENSOR) } },
		{ 2, { BIND("led", 0, LED), BIND("rx", 0, SENSOR) } },
		{ 2, { BIND("led", 0, LED), { .field = "rx", .device = SENSOR,
		    .end = 1, .parameter_count = 2 } } },
		{ 2, { BIND("led", 0, LED), { .field = "rx", .device = SENSOR,
		    .end = 1, .parameters = above_last,
		    .parameter_count = 2 } } },
		{ 2, { BIND("led", 0, LED), { .field = "rx", .device = SENSOR,
		    .end = 1, .parameters = above_first,
		    .parameter_count = 2 } } },
	};
	host_t h;
	app_t a, both;

	pin_and_bus(&a);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	for (uint32_t i = 0; i < COUNT(refused); i++)
		SMLM_CHECK_EQ(unit, load(&h, &a, refused[i].bindings,
		    refused[i].count), SMLM_ERR_CATALOG);
	SMLM_CHECK_EQ(unit, load(&h, &a, NULL, 2), SMLM_ERR_CATALOG);
	/* Two classes that would hold one pin. */
	pin_and_bus(&both);
	smlm_op_ret(&both.code, 0, 0);
	enter(&both, 1);
	both.needs[2] = (smlm_sample_need_t){ .kind = PIN_BYTES, .field = "led" };
	smlm_op_ret(&both.code, 0, 0);
	finish(unit, &both);
	SMLM_CHECK_EQ(unit, load(&h, &both, (const smlm_binding_t[]){
	    BIND("led", 0, LED), BIND_BUS("rx", 0, SENSOR), BIND("led", 1, LED) }, 3),
	    SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, smlm_engine_app(h.e, 0) == NULL);
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_OK);
	/* The app that holds them is another's obstacle, and no other's is. */
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_ERR_CATALOG);
	a.needs[1] = (smlm_sample_need_t){ .kind = SLOW_BYTES, .field = "rx" };
	finish(unit, &a);
	SMLM_CHECK_EQ(unit, load(&h, &a, (const smlm_binding_t[]){
	    BIND("rx", 0, HEATER), BIND("led", 0, RELAY) }, 2), SMLM_OK);
	free(h.normal);
}

/*
 * A device is configured once, when the apps start, with what its binding
 * states, and a host that gives the engine up resets those devices alone, and
 * none where the apps never started.
 */
static void
test_held_alone(smlm_unit_t *unit)
{
	static const int64_t values[] = { 42, -1 };
	static const smlm_binding_t bindings[] = {
		{ .field = "led", .device = LED, .end = 2 },
		{ .field = "rx", .device = SENSOR, .parameters = values,
		    .parameter_count = 2, .end = 1 } };
	host_t h;
	app_t a;

	pin_and_bus(&a);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	reset_count = 0;
	SMLM_CHECK_EQ(unit, load(&h, &a, bindings, 2), SMLM_OK);
	smlm_reset_devices(h.e);
	SMLM_CHECK_EQ(unit, reset_count, 0);
	SMLM_CHECK_EQ(unit, drivers[LED].configured, 0);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	for (uint32_t i = 0; i < DEVICES; i++)
		SMLM_CHECK_EQ(unit, drivers[i].configured,
		    i == LED || i == SENSOR ? 1 : 0);
	SMLM_CHECK_EQ(unit, drivers[LED].end, 2);
	SMLM_CHECK(unit, drivers[SENSOR].first_value == 42);
	smlm_reset_devices(h.e);
	SMLM_CHECK_EQ(unit, reset_count, 2);
	SMLM_CHECK_EQ(unit, reset_order[0], LED);
	SMLM_CHECK_EQ(unit, reset_order[1], SENSOR);
	free(h.normal);
}

/* The table of one function, whose frame is one slot. */
static const uint8_t frame_of_one[] = { 0, 0, 0, 0 };

/* A kind that the table lacks, and an entry frame too short for its words. */
static void
test_needs_refused(smlm_unit_t *unit)
{
	host_t h;
	app_t a;

	pin_and_bus(&a);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	a.size = smlm_sample_devices_app(a.code.bytes, smlm_asm_finish(&a.code),
	    frame_of_one, sizeof(frame_of_one), a.classes, 1, a.needs, a.image);
	SMLM_CHECK(unit, a.size != 0);
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_ERR_IMAGE);
	a.needs[1].kind[7]++;
	finish(unit, &a);
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_ERR_IMAGE);
	free(h.normal);
}

/* ------------------------------------------------------------- the rules */

/*
 * What admission says of the code of image, of role, under the kinds of the
 * vectors and with room for those of room needs.
 */
static smlm_admission_outcome_t
judge(const uint8_t *image, size_t size, smlm_isa_role_t role, uint32_t room,
    smlm_refusal_t *refusal)
{
	const smlm_kind_t *needs[SMLM_SAMPLE_NEEDS];
	smlm_code_storage_t storage;
	smlm_container_t container;
	smlm_sections_t sections;
	const smlm_code_t *code;
	uint8_t scratch[64];

	if (smlm_container_read(image, size, &container) !=
	    SMLM_CONTAINER_ACCEPTED)
		abort();
	sections = smlm_image_sections(&container);
	sections.kinds = smlm_vector_kinds;
	sections.kind_count = COUNT(smlm_vector_kinds);
	sections.needs = needs;
	sections.need_room = room;
	return (smlm_admit(role, &sections, scratch, sizeof(scratch),
	    &storage, &code, refusal));
}

/* Admission gives each specified program of calls its specified verdict. */
static void
test_specified(smlm_unit_t *unit)
{
	enum { NEEDS = COUNT(smlm_vector_needs) };
	const smlm_class_t class = class_of(0, NEEDS);
	smlm_sample_need_t needs[NEEDS] = { 0 };
	static char names[NEEDS][2];
	uint8_t image[SMLM_SAMPLE_MAX];
	smlm_asm_t ret = { .size = 0 };
	const smlm_vector_t *v;
	smlm_refusal_t refusal;
	size_t size;

	for (uint32_t i = 0; i < NEEDS; i++) {
		names[i][0] = (char)('a' + i);
		needs[i].field = names[i];
		memcpy(needs[i].kind, smlm_vector_kinds[smlm_vector_needs[i]]
		    .identification, sizeof(needs[i].kind));
	}
	for (uint32_t i = 0; i < COUNT(smlm_device_vectors); i++) {
		v = &smlm_device_vectors[i];
		size = smlm_sample_devices_app(v->code, v->code_bytes, v->table,
		    v->table_bytes, &class, 1, needs, image);
		SMLM_CHECK(unit, size != 0);
		SMLM_CHECK_EQ(unit, judge(image, size, v->role, NEEDS - 1,
		    &refusal), SMLM_NEEDS_TOO_SMALL);
		if (judge(image, size, v->role, NEEDS, &refusal) !=
		    (v->verdict == SMLM_VECTOR_REFUSED ? SMLM_REFUSED :
		    SMLM_ADMITTED) || (v->verdict == SMLM_VECTOR_REFUSED &&
		    (refusal.kind != SMLM_REFUSAL_INSTRUCTION ||
		    refusal.instruction.rule != v->refusal.instruction.rule ||
		    refusal.instruction.function.raw !=
		    v->refusal.instruction.function.raw ||
		    refusal.instruction.pc.raw !=
		    v->refusal.instruction.pc.raw)))
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
	}

	/* Admission itself holds the devices' words to the entry frame. */
	smlm_op_ret(&ret, 0, 0);
	size = smlm_sample_devices_app(ret.bytes, smlm_asm_finish(&ret),
	    frame_of_one, sizeof(frame_of_one), &class, 1, needs, image);
	SMLM_CHECK(unit, size != 0);
	SMLM_CHECK_EQ(unit, judge(image, size, SMLM_ISA_ROLE_APP, NEEDS,
	    &refusal), SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, refusal.kind, SMLM_REFUSAL_CLASS);
	SMLM_CHECK_EQ(unit, refusal.class.rule,
	    SMLM_ISA_CLASS_RULE_ENTRY_ARGUMENTS_EXCEED_FRAME);
}

/* ------------------------------------------------------------- the step */

/*
 * Two processes, the first with a pin and a bus and the second with a pin: each
 * word reaches the device in its place among its process's own, with the
 * arguments that the operation has and no other word, and what the operation
 * does not return is dropped.
 */
static void
test_calls(smlm_unit_t *unit)
{
	static const smlm_binding_t bindings[] = { BIND("led", 1, RELAY),
	    BIND_BUS("rx", 0, SENSOR), BIND("led", 0, LED) };
	const uint32_t *frame;
	smlm_result_t r;
	host_t h;
	app_t a;

	pin_and_bus(&a);
	a.needs[2] = (smlm_sample_need_t){ .kind = PIN_BYTES, .field = "led" };
	for (uint32_t i = 2; i < 6; i++)
		smlm_op_li(&a.code, i, 10 + i);
	smlm_op_device(&a.code, 2, 0, 0, 0);
	smlm_op_device(&a.code, 3, 1, 1, BUS_ALL);
	smlm_op_ret(&a.code, 0, 7);
	enter(&a, 1);
	smlm_op_li(&a.code, 1, 9);
	smlm_op_device(&a.code, 1, 0, 2, 0);
	smlm_op_ret(&a.code, 0, 2);
	finish(unit, &a);
	host_open(unit, &h);
	drivers[LED].answer = UINT64_MAX;
	drivers[SENSOR].answer = UINT64_C(0x8899AABBCCDDEEFF);
	SMLM_CHECK_EQ(unit, load(&h, &a, bindings, 3), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, 4 * CONSTANT + CROSSING + 1 + CROSSING +
	    5 + RETURN + 7 + CONSTANT + CROSSING + 1 + RETURN + 2 + 3 * START +
	    2 * CLEANUP_ALONE);
	SMLM_CHECK(unit, drivers[LED].calls == 1 &&
	    drivers[LED].operation == 0 && drivers[LED].given[0] == 12 &&
	    drivers[LED].given[1] == 0 && drivers[LED].given[2] == 0);
	SMLM_CHECK(unit, drivers[SENSOR].calls == 1 &&
	    drivers[SENSOR].operation == BUS_ALL &&
	    drivers[SENSOR].given[0] == 13 && drivers[SENSOR].given[1] == 14 &&
	    drivers[SENSOR].given[2] == 15);
	SMLM_CHECK(unit, drivers[RELAY].calls == 1 &&
	    drivers[RELAY].given[0] == 9);
	frame = slot_of(&h, 0)->stack;
	SMLM_CHECK(unit, memcmp(frame, (const uint32_t[]){ 0, 1, 12, 0xCCDDEEFF,
	    0x8899AABB, 15, 0, 0 }, 32) == 0);
	free(h.normal);
}

/*
 * A word past the devices, one of another kind, and any word without a device.
 */
static void
test_bad_words(smlm_unit_t *unit)
{
	static const struct {
		uint32_t word, need;
	} samples[] = { { 2, 0 }, { 1, 0 }, { 0, 1 }, { UINT32_MAX, 1 } };

	for (uint32_t i = 0; i <= COUNT(samples); i++) {
		const bool holds = i < COUNT(samples);
		const smlm_process_slot_t *s;
		smlm_result_t r;
		host_t h;
		app_t a;

		pin_and_bus(&a);
		if (!holds) {
			smlm_op_ret(&a.code, 0, 0);
			enter(&a, 0);
		}
		smlm_op_li(&a.code, 2,
		    holds ? samples[i].word & UINT16_MAX : 0);
		if (holds && samples[i].word == UINT32_MAX)
			smlm_op_lih(&a.code, 2, UINT16_MAX);
		smlm_op_device(&a.code, 3, 2, holds ? samples[i].need : 0, 0);
		smlm_op_ret(&a.code, 0, 0);
		finish(unit, &a);
		host_open(unit, &h);
		SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
		r = smlm_run(h.e, GRANT, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
		s = slot_of(&h, holds ? 0 : 1);
		SMLM_CHECK(unit, s->process == NULL &&
		    s->end.result == SMLM_ISA_RESULT_FAULTED &&
		    s->end.fault == SMLM_ISA_FAULT_BOUNDS);
		/* The fault is paid like the call, and the end resets. */
		SMLM_CHECK_EQ(unit, r.spent, (holds ? 0 : RETURN) + CONSTANT +
		    (holds && samples[i].word == UINT32_MAX ? CONSTANT : 0) +
		    CROSSING + (holds && samples[i].need == 1 ? 5 : 1) +
		    2 * START + (holds ? 1 : 2) * CLEANUP_ALONE);
		SMLM_CHECK(unit, drivers[LED].calls == 0 &&
		    drivers[SENSOR].calls == 0);
		free(h.normal);
	}
}

/*
 * The whole price is charged before the driver is asked: short of it by one
 * unit, the driver is not asked.  And a call writes its results and nothing
 * else of the process: not its objects, its devices, nor the rest of its stack.
 */
static void
test_price_and_copies(smlm_unit_t *unit)
{
	const uint32_t price = CROSSING + 5;
	const size_t from = sizeof(smlm_process_storage_t);
	smlm_process_block_t block;
	uint8_t *before, *at;
	uint32_t *results;
	smlm_result_t r;
	host_t h;
	app_t a;

	pin_and_bus(&a);
	smlm_op_li(&a.code, 3, 77);
	smlm_op_device(&a.code, 3, 1, 1, BUS_ALL);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	drivers[SENSOR].answer = UINT64_C(0x0000000200000001);
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK(unit, smlm_process_block(&a.classes[0],
	    SMLM_IMAGE_LEAST_MESSAGE_LIMIT, &block));
	r = smlm_run(h.e, CONSTANT + price - 1, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT && r.needed == price &&
	    r.spent == CONSTANT && drivers[SENSOR].calls == 0);

	at = (uint8_t *)slot_of(&h, 0)->process;
	before = smlm_unit_alloc(block.bytes);
	memcpy(before, at, block.bytes);
	results = (void *)(before + block.stack_at + 3 * sizeof(uint32_t));
	SMLM_CHECK_EQ(unit, results[0], 77);
	r = smlm_run(h.e, price, SMLM_NEVER);
	SMLM_CHECK(unit, r.spent == price && drivers[SENSOR].calls == 1);
	results[0] = 1;
	results[1] = 2;
	SMLM_CHECK(unit, memcmp(before + from, at + from,
	    block.bytes - from) == 0);
	free(before);
	free(h.normal);
}

/* A slot's devices stay with it, and each process that starts finds them. */
static void
test_first_frame(smlm_unit_t *unit)
{
	static const uint32_t words[LAST_SLOT + 1] = { 0, 1 };
	host_t h;
	app_t a;

	pin_and_bus(&a);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_OK);
	SMLM_CHECK(unit, memcmp(slot_of(&h, 0)->stack, words,
	    sizeof(words)) == 0);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).reason,
	    SMLM_RUN_IDLE);
	SMLM_CHECK(unit, slot_of(&h, 0)->process == NULL &&
	    slot_of(&h, 0)->held->devices == 2 &&
	    slot_of(&h, 0)->held[1].entry == &devices[SENSOR]);
	free(h.normal);
}

/* -------------------------------------------------- the end of a holder */

/* The devices that were reset, in order, from the host's opening on. */
static uint32_t
resets(const uint32_t *in_order, uint32_t count)
{
	for (uint32_t i = 0; i < count && i < reset_count; i++)
		if (reset_order[i] != in_order[i])
			return (UINT32_MAX);
	return (reset_count);
}

/* An app without a need, whose one process spends work and then returns. */
static void
bystander(smlm_unit_t *unit, app_t *a, uint32_t work)
{
	*a = (app_t){ .functions = 0 };
	enter(a, 0);
	for (uint32_t i = 0; i < work; i++)
		smlm_op_li(&a->code, 0, i);
	smlm_op_ret(&a->code, 0, 0);
	finish(unit, a);
}

static bool
wants(smlm_result_t r, uint32_t spent, uint32_t needed)
{
	return (r.reason == SMLM_RUN_GRANT && r.spent == spent &&
	    r.needed == needed && r.wake == 0);
}

/* What a process of the app's first class costs before its first instruction. */
#define	BEGINNING(a)							\
	(SMLM_SCHED_TIMER_TRANCHE + SMLM_SCHED_CLEARING_STEP *		\
	    (((a)->classes[0].stack_bytes / 4 + SMLM_SCHED_CLEARING_WORDS - 1) / \
	    SMLM_SCHED_CLEARING_WORDS))

/*
 * The run in which the wait of the first slot's restart ends, which costs fuel:
 * the due time, the clearing of the stack and whatever follows.
 */
static smlm_result_t
restarted(smlm_unit_t *unit, const host_t *h, uint64_t wake, uint32_t fuel)
{
	if (wake <= the_clock || wake == SMLM_NEVER)
		smlm_unit_fail(unit, __FILE__, __LINE__, "no wait for a restart");
	the_clock = wake;
	return (smlm_run(h->e, fuel, SMLM_NEVER));
}

/*
 * A holder faults at the step that spends the last of its app's turn and of the
 * grant.  Both of its resets stay owed across the returns, wait for the host's
 * fuel alone, and run before any other process, one for each tranche paid.
 */
static void
test_end_without_fuel(smlm_unit_t *unit)
{
	static const smlm_binding_t bindings[] = { BIND("hot", 0, HEATER),
	    BIND("led", 0, LED) };
	const smlm_sched_t *s;
	host_t h;
	app_t a, other;

	a = (app_t){ .needs = { { .kind = SLOW_BYTES, .field = "hot" },
	    { .kind = PIN_BYTES, .field = "led" } } };
	enter(&a, 2);
	for (uint32_t i = 1; i < SMLM_ISA_TURN_SIZE / SMLM_ISA_MAXSTEP; i++)
		smlm_op_device(&a.code, 2, 0, 0, 0);
	smlm_op_device(&a.code, 2, 1, 0, 0);
	smlm_op_ret(&a.code, 0, 0);
	enter(&a, 0);
	smlm_op_li(&a.code, 0, 0);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	bystander(unit, &other, 1);
	host_open(unit, &h);
	SMLM_CHECK_EQ(unit, load(&h, &a, bindings, 2), SMLM_OK);
	SMLM_CHECK_EQ(unit, load(&h, &other, NULL, 0), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	s = smlm_engine_scheduler(h.e);

	SMLM_CHECK(unit, wants(smlm_run(h.e, SMLM_ISA_TURN_SIZE, SMLM_NEVER),
	    SMLM_ISA_TURN_SIZE, START));
	SMLM_CHECK(unit, slot_of(&h, 0)->process == NULL &&
	    slot_of(&h, 0)->end.result == SMLM_ISA_RESULT_FAULTED &&
	    s->turn.credit == 0 && reset_count == 0);
	SMLM_CHECK(unit, wants(smlm_run(h.e, START - 1, SMLM_NEVER), 0, START));
	SMLM_CHECK_EQ(unit, reset_count, 0);
	SMLM_CHECK(unit, wants(smlm_run(h.e, START, SMLM_NEVER), START, START));
	SMLM_CHECK_EQ(unit, resets((const uint32_t[]){ HEATER }, 1), 1);
	SMLM_CHECK(unit, wants(smlm_run(h.e, START, SMLM_NEVER), START,
	    CONSTANT));
	SMLM_CHECK_EQ(unit, resets((const uint32_t[]){ HEATER, LED }, 2), 2);
	SMLM_CHECK(unit, slot_of(&h, 1)->process != NULL &&
	    smlm_engine_peers(h.e, 1)->slots->process != NULL);
	SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 0) == 2 * START &&
	    smlm_engine_mandatory(h.e, 1) == 0 &&
	    smlm_engine_mandatory(h.e, 2) == 0 &&
	    smlm_engine_served(h.e, 0) == 0);

	/* The others have what they would have had, and nothing is owed. */
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).spent,
	    2 * (CONSTANT + RETURN) + 3 * CLEANUP_ALONE);
	SMLM_CHECK_EQ(unit, reset_count, 2);
	free(h.normal);
}

/*
 * The resets take nothing from the turn in flight, which the cleanup goes on
 * with and then the app's next process, and a process without devices owes none.
 */
static void
test_books_unmoved(smlm_unit_t *unit)
{
	const smlm_sched_t *s;
	uint32_t credit;
	host_t h;
	app_t a;

	pin_and_bus(&a);
	smlm_op_ret(&a.code, 0, 0);
	enter(&a, 0);
	smlm_op_li(&a.code, 0, 0);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	s = smlm_engine_scheduler(h.e);
	SMLM_CHECK(unit, wants(smlm_run(h.e, RETURN, SMLM_NEVER), RETURN,
	    START));
	credit = s->turn.credit;
	SMLM_CHECK_EQ(unit, credit, SMLM_ISA_TURN_SIZE - RETURN);
	SMLM_CHECK(unit, wants(smlm_run(h.e, 2 * START, SMLM_NEVER), 2 * START,
	    CLEANUP_ALONE));
	SMLM_CHECK_EQ(unit, s->turn.credit, credit);
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).spent,
	    CONSTANT + RETURN + 2 * CLEANUP_ALONE);
	SMLM_CHECK_EQ(unit, reset_count, 2);
	free(h.normal);
}

/*
 * A process of four devices restarted three times: each end resets each of
 * them once, in the order of the process's words, and each start finds them.
 */
static void
test_restarts(smlm_unit_t *unit)
{
	static const smlm_binding_t bindings[] = { BIND("a", 0, RELAY),
	    BIND("b", 0, HEATER), BIND("c", 0, LED), BIND_BUS("d", 0, SENSOR) };
	static const uint32_t words[] = { 0, 1, 2, 3 }, in_order[] = { RELAY,
	    HEATER, LED, SENSOR, RELAY, HEATER, LED, SENSOR, RELAY, HEATER, LED,
	    SENSOR };
	const uint32_t life = CONSTANT + CROSSING + 1 + RETURN;
	smlm_result_t r;
	host_t h;
	app_t a;

	a = (app_t){ .needs = { { .kind = PIN_BYTES, .field = "a" },
	    { .kind = SLOW_BYTES, .field = "b" },
	    { .kind = PIN_BYTES, .field = "c" },
	    { .kind = BUS_BYTES, .field = "d" } } };
	a.restart_limit = 3;
	enter(&a, 4);
	smlm_op_li(&a.code, 0, 9);
	smlm_op_device(&a.code, 4, 2, 2, 0);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	SMLM_CHECK_EQ(unit, load(&h, &a, bindings, 4), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	for (uint32_t i = 1; i <= 3; i++) {
		SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.spent == life +
		    4 * START + CLEANUP_ALONE + (i > 1 ? BEGINNING(&a) : 0));
		SMLM_CHECK_EQ(unit, resets(in_order, 4 * i), 4 * i);
		/* The process finds its devices before its first instruction. */
		r = restarted(unit, &h, r.wake, BEGINNING(&a));
		SMLM_CHECK(unit, r.spent == BEGINNING(&a) &&
		    slot_of(&h, 0)->generation == i &&
		    memcmp(slot_of(&h, 0)->stack, words, sizeof(words)) == 0);
		if (i < 3) {
			r = smlm_run(h.e, GRANT, SMLM_NEVER);
			r.spent += BEGINNING(&a);
		}
	}
	/* The last of the four processes lives, and owes nothing. */
	SMLM_CHECK(unit, wants(smlm_run(h.e, life - RETURN, SMLM_NEVER),
	    life - RETURN, RETURN));
	SMLM_CHECK(unit, slot_of(&h, 0)->process != NULL &&
	    drivers[LED].calls == 4 && reset_count == 12 &&
	    smlm_engine_mandatory(h.e, 0) == 12 * START);
	free(h.normal);
}

/*
 * A device that stays busy after its reset holds up neither another app nor the
 * next process in its holder's slot, which is told so by the operation; the
 * end of that one resets it again, busy as it is.
 */
static void
test_busy_after_reset(smlm_unit_t *unit)
{
	static const uint32_t answers[] = { 5, BUSY, 5 };
	const uint32_t life = CROSSING + RETURN + CLEANUP_ALONE;
	uint32_t others = 40 * CONSTANT + RETURN + CLEANUP_ALONE;
	smlm_result_t r;
	host_t h;
	app_t a, other;

	pin_and_bus(&a);
	a.restart_limit = COUNT(answers);
	smlm_op_device(&a.code, 2, 1, 1, BUS_READ);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	bystander(unit, &other, 40);
	host_open(unit, &h);
	drivers[SENSOR].answer = 5;
	drivers[SENSOR].stays_busy = true;
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_OK);
	SMLM_CHECK_EQ(unit, load(&h, &other, NULL, 0), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	for (uint32_t i = 0; i < COUNT(answers); i++) {
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
		SMLM_CHECK_EQ(unit, r.spent, life + 2 * START + others);
		SMLM_CHECK_EQ(unit, slot_of(&h, 0)->stack[2], answers[i]);
		SMLM_CHECK(unit, drivers[SENSOR].resets == i + 1 &&
		    drivers[SENSOR].busy);
		others = BEGINNING(&a);
		/* The device's old work ends while the second one's is owed. */
		if (i == 1)
			drivers[SENSOR].busy = false;
		r = restarted(unit, &h, r.wake, GRANT);
	}
	free(h.normal);
}

/*
 * The trace that a host kept, whose tranches are all of the first app and name
 * the devices in turn: their count, or UINT32_MAX for a wrong one.
 */
static uint32_t
traced_resets(const uint8_t *bytes, size_t size)
{
	static const smlm_trace_limits_t limits = { .bytes = UINT64_MAX,
	    .records = UINT64_MAX, .memory = UINT64_MAX, .fuel = UINT64_MAX,
	    .loads = UINT64_MAX };
	static const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t), .required = required };
	smlm_trace_reader_t r;
	smlm_trace_record_t record;
	uint32_t n = 0;

	smlm_trace_reader_init(&r, SMLM_TRACE_MODE_TRACE, bytes, size, &limits,
	    &engine);
	while (smlm_trace_next(&r, &record) == SMLM_TRACE_STATUS_RECORD) {
		const uint8_t *p = record.payload;

		if (record.kind != SMLM_TRACE_KIND_TRANCHE)
			continue;
		if (p[SMLM_TRACE_TRANCHE_KIND_OFFSET] !=
		    SMLM_TRACE_TRANCHE_KIND_RESET ||
		    p[SMLM_TRACE_TRANCHE_ACCOUNT_OFFSET] != 0 ||
		    p[SMLM_TRACE_TRANCHE_COST_OFFSET] != START ||
		    p[SMLM_TRACE_TRANCHE_SUBJECT_OFFSET] != n)
			return (UINT32_MAX);
		n++;
	}
	return (n);
}

/*
 * A host with one process of nine devices, whose resets are more than one
 * window; the image and the drivers' table outlive the engine.
 */
typedef struct {
	host_t		h;
	sink_t		sink;
	app_t		app;
	driver_t	states[MANY];
	smlm_device_t	table[MANY];
	smlm_board_t	board;
} many_t;

static void
many_open(smlm_unit_t *unit, many_t *m, uint32_t options)
{
	static char names[MANY][2];
	smlm_binding_t bindings[MANY];
	smlm_config_t cfg = config();
	const smlm_port_t on = { .ctx = &m->sink, .now = sink_now,
	    .alarm = record_alarm, .trace = keep_trace,
	    .poll = stop_when_spent, .tick_hz = 1000000 };
	app_t *a = &m->app;

	*m = (many_t){ .sink = { .stop_at = UINT32_MAX } };
	for (uint32_t i = 0; i < MANY; i++) {
		names[i][0] = (char)('a' + i);
		a->needs[i] = (smlm_sample_need_t){ .kind = PIN_BYTES,
		    .field = names[i] };
		bindings[i] = (smlm_binding_t)BIND(names[i], 0, i);
		m->states[i] = (driver_t){ .number = i };
		m->table[i] = (smlm_device_t){ SAMPLE_DEVICE(PIN, names[i],
		    calls, configure, reset, &m->states[i], 4),
		    .places = 1 };
	}
	enter(a, MANY);
	smlm_op_ret(&a->code, 0, 0);
	finish(unit, a);
	m->board = (smlm_board_t){ .devices = m->table, .units = units,
	    .device_count = MANY, .unit_count = 1, .pin_count = PINS };
	cfg.board = &m->board;
	cfg.options = options;
	host_open_as(unit, &m->h, &cfg, &on);
	m->sink.e = m->h.e;
	SMLM_CHECK_EQ(unit, load(&m->h, a, bindings, MANY), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(m->h.e), SMLM_OK);
}

/*
 * One driver call and one tranche for each device, whether a hand-out is one
 * unit or many, with the alarm of the run armed before the first.
 */
static void
test_many_devices(smlm_unit_t *unit)
{
	static const uint32_t in_order[MANY] = { 0, 1, 2, 3, 4, 5, 6, 7, 8 };
	static many_t m;

	for (uint32_t single = 0; single < 2; single++) {
		many_open(unit, &m, single != 0 ? SMLM_OPTION_SINGLE_STEP : 0);
		SMLM_CHECK(unit, wants(smlm_run(m.h.e, RETURN, SMLM_NEVER),
		    RETURN, START));
		SMLM_CHECK_EQ(unit, m.sink.alarms, 0);
		SMLM_CHECK_EQ(unit, smlm_run(m.h.e, GRANT, 1).spent,
		    MANY * START + CLEANUP_ALONE);
		SMLM_CHECK_EQ(unit, resets(in_order, MANY), MANY);
		/* Armed for the run, then disarmed. */
		SMLM_CHECK_EQ(unit, m.sink.alarms, 2);
		SMLM_CHECK_EQ(unit, traced_resets(m.sink.bytes, m.sink.size),
		    MANY);
		free(m.h.normal);
	}
}

/*
 * A stop is found after one window of resets, and the rest stay owed: the next
 * run starts them.
 */
static void
test_stop_between_resets(smlm_unit_t *unit)
{
	const uint32_t window = SMLM_ISA_POLL / START;
	smlm_result_t r;
	static many_t m;

	many_open(unit, &m, 0);
	m.sink.stop_at = RETURN + 1;
	r = smlm_run(m.h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_STOP && r.wake == 0);
	SMLM_CHECK_EQ(unit, r.spent, RETURN + window * START);
	SMLM_CHECK_EQ(unit, reset_count, window);
	m.sink.stop_at = UINT32_MAX;
	r = smlm_run(m.h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, (MANY - window) * START + CLEANUP_ALONE);
	SMLM_CHECK_EQ(unit, reset_count, MANY);
	free(m.h.normal);
}

/*
 * An app is stopped while another's holder has ended and owes its reset: the
 * halt's visits come first, in the order of its processes, and then the resets,
 * each once, in the order of the ends across the apps, and in a process in that
 * of its words.  Each app pays for its own.
 */
static void
test_resets_of_a_halt(smlm_unit_t *unit)
{
	static const smlm_binding_t relay[] = { BIND("out", 0, RELAY) },
	    three[] = { BIND("led", 0, LED), BIND_BUS("rx", 0, SENSOR),
	    BIND("hot", 1, HEATER) };
	static const uint32_t in_order[] = { RELAY, LED, SENSOR, HEATER };
	const smlm_process_slot_t *s;
	host_t h;
	app_t first, a;

	first = (app_t){ .needs = { { .kind = PIN_BYTES, .field = "out" } } };
	enter(&first, 1);
	smlm_op_ret(&first.code, 0, 0);
	finish(unit, &first);
	pin_and_bus(&a);
	a.needs[2] = (smlm_sample_need_t){ .kind = SLOW_BYTES, .field = "hot" };
	smlm_op_ret(&a.code, 0, 0);
	enter(&a, 1);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	SMLM_CHECK_EQ(unit, load(&h, &first, relay, 1), SMLM_OK);
	SMLM_CHECK_EQ(unit, load(&h, &a, three, 3), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK(unit, wants(smlm_run(h.e, RETURN, SMLM_NEVER), RETURN,
	    START));
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, (smlm_app_id_t){ .number = 2 }),
	    SMLM_OK);
	s = smlm_engine_peers(h.e, 1)->slots;
	for (uint32_t i = 0; i < 2; i++) {
		SMLM_CHECK(unit, s[i].process != NULL);
		SMLM_CHECK_EQ(unit, smlm_run(h.e, VISIT, SMLM_NEVER).spent,
		    VISIT);
		SMLM_CHECK(unit, s[i].process == NULL && reset_count == 0);
	}
	for (uint32_t i = 1; i <= COUNT(in_order); i++) {
		SMLM_CHECK_EQ(unit, smlm_run(h.e, START, SMLM_NEVER).spent,
		    START);
		SMLM_CHECK_EQ(unit, resets(in_order, i), i);
	}
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).spent,
	    3 * CLEANUP_ALONE);
	SMLM_CHECK_EQ(unit, resets(in_order, 4), 4);
	SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 0) == START &&
	    smlm_engine_mandatory(h.e, 1) == 2 * VISIT + 3 * START);
	free(h.normal);
}

/* Once its time has ended the engine starts no reset: they are the host's. */
static void
test_time_ends(smlm_unit_t *unit)
{
	smlm_result_t r;
	static many_t m;

	many_open(unit, &m, 0);
	SMLM_CHECK(unit, wants(smlm_run(m.h.e, RETURN + START, SMLM_NEVER),
	    RETURN + START, START));
	m.sink.clock = SMLM_CLOCK_END;
	r = smlm_run(m.h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_ENDED && r.spent == 0 &&
	    r.wake == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, reset_count, 1);
	free(m.h.normal);
}

/* ------------------------------------------------------- scoped calls */

/* A callback's frame: its closure and the view of the lent bytes. */
enum { CALLBACK_CLOSURE, LENT_OWNER, LENT_OFFSET, LENT_BITS, CALLBACK_FREE };

#define	CALLBACK_SHAPE	SMLM_IMAGE_BUILTIN_SHAPES
#define	SCRATCH		32u
/* The slots of the outcome that the holder returns, from the scoped call's. */
#define	RETURNED	5u

/* One process that makes one scoped call, and what became of it. */
typedef struct {
	host_t		h;
	app_t		a;
	smlm_result_t	r;
	uint32_t	slots[RETURNED];
	smlm_call_t	end;
} scoped_t;

/* What stands before the scoped call or is the body of its callback. */
typedef void part_t(smlm_asm_t *code);

static void
nothing(smlm_asm_t *code)
{
	(void)code;
}

/*
 * Runs a process with scratch bytes of scratch that holds the bus and then a
 * pin: before, then the scoped call of operation, on the device whose word is in
 * the first slot, with a callback of body, which leaves its result in its first
 * slot, then after; and the end.  lends and answer are the bus's driver's.
 */
static void
scoped_run(smlm_unit_t *unit, scoped_t *s, uint32_t operation,
    uint32_t scratch, uint32_t lends, uint64_t answer, part_t *before,
    part_t *body, part_t *after)
{
	static const smlm_binding_t rx_and_led[] = {
	    BIND_BUS("rx", 0, SENSOR), BIND("led", 0, LED) };
	/* A table of one shape: a closure of function 1 without a payload. */
	uint8_t shapes[SMLM_IMAGE_SHAPE_HEAD_SIZE + 8] = { 1 };
	smlm_image_word_field_info_t kind = { .shift = 0 };
	smlm_image_word_field_info_t link = { .shift = 0 };
	smlm_image_word_field_info_t last = { .shift = 0 };
	smlm_class_t *class = &s->a.classes[0];
	uint8_t table[8];
	uint32_t words[4], callback;
	app_t *a = &s->a;

	*s = (scoped_t){ .a = { .needs = { { .kind = BUS_BYTES,
	    .field = "rx" }, { .kind = PIN_BYTES, .field = "led" } } } };
	*class = class_of(0, 2);
	class->scratch_bytes = scratch;
	smlm_op_alloc(&a->code, 3, 0, CALLBACK_SHAPE);
	for (uint32_t i = 0; i < 3; i++)
		smlm_op_li(&a->code, 4 + i, 21 + i);
	before(&a->code);
	smlm_op_open(&a->code, 2, 0, 0, operation);
	smlm_op_callc(&a->code, 2);
	smlm_op_close(&a->code, 2, 0, operation);
	after(&a->code);
	smlm_op_ret(&a->code, 2, RETURNED);
	callback = smlm_asm_next_pc(&a->code);
	body(&a->code);
	smlm_op_ret(&a->code, 0, 1);

	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_LAST_SLOT,
	    &last);
	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_KIND, &kind);
	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_LINK, &link);
	words[0] = LAST_SLOT << last.shift;
	words[1] = callback | LAST_SLOT << last.shift;
	words[2] = (uint32_t)SMLM_IMAGE_SHAPE_KIND_CLOSURE << kind.shift;
	words[3] = 1u << link.shift;
	memcpy(table, words, 8);
	memcpy(shapes + SMLM_IMAGE_SHAPE_HEAD_SIZE, words + 2, 8);
	a->size = smlm_sample_calling_app(a->code.bytes,
	    smlm_asm_finish(&a->code), table, sizeof(table), class, 1,
	    a->needs, shapes, sizeof(shapes), a->image);
	SMLM_CHECK(unit, a->size != 0);
	host_open(unit, &s->h);
	drivers[SENSOR].lends = lends;
	drivers[SENSOR].answer = answer;
	SMLM_CHECK_EQ(unit, load(&s->h, a, rx_and_led, 2), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(s->h.e), SMLM_OK);
	s->r = smlm_run(s->h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, s->r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK(unit, slot_of(&s->h, 0)->process == NULL);
	memcpy(s->slots, slot_of(&s->h, 0)->stack, sizeof(s->slots));
	s->end = slot_of(&s->h, 0)->end;
	/* However it ended, each of its devices is reset once. */
	SMLM_CHECK(unit, drivers[SENSOR].resets == 1 &&
	    drivers[LED].resets == 1 && reset_count == 2);
	SMLM_CHECK_EQ(unit, drivers[LED].calls, 0);
	free(s->h.normal);
}

/* The run faulted with fault, the driver opened times and never closed. */
static void
check_faulted(smlm_unit_t *unit, const scoped_t *s, smlm_isa_fault_t fault,
    uint32_t opened)
{
	SMLM_CHECK_EQ(unit, s->end.result, SMLM_ISA_RESULT_FAULTED);
	SMLM_CHECK_EQ(unit, s->end.fault, fault);
	SMLM_CHECK_EQ(unit, drivers[SENSOR].calls, opened);
	SMLM_CHECK_EQ(unit, drivers[SENSOR].closed, 0);
}

static void
answer_bits(smlm_asm_t *code)
{
	smlm_op_mov(code, 0, LENT_BITS);
}

static void
answer_owner(smlm_asm_t *code)
{
	smlm_op_mov(code, 0, LENT_OWNER);
}

/*
 * A take: the callback is handed the view of what was lent, its result stays
 * where its return left it, and the close takes everything.  Refused, the
 * callback does not run, the process goes on behind the close with the driver's
 * two words, and the driver was handed the arguments of a take_prefix.
 */
static void
test_scoped_outcomes(smlm_unit_t *unit)
{
	scoped_t s;

	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, nothing, answer_bits,
	    nothing);
	SMLM_CHECK_EQ(unit, s.end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, s.slots[0], 0);
	SMLM_CHECK_EQ(unit, s.slots[1], 40);
	SMLM_CHECK(unit, drivers[SENSOR].calls == 1 &&
	    drivers[SENSOR].closed == 1 && drivers[SENSOR].taken == 5);

	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, UINT64_C(0x4D00000002),
	    nothing, answer_bits, nothing);
	SMLM_CHECK_EQ(unit, s.end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK(unit, s.slots[0] == 2 && s.slots[1] == 0x4D &&
	    s.slots[2] == 21 && s.slots[3] == 22 && s.slots[4] == 23);
	SMLM_CHECK(unit, drivers[SENSOR].calls == 1 &&
	    drivers[SENSOR].closed == 0 && drivers[SENSOR].given[0] == 0);

	scoped_run(unit, &s, BUS_PREFIX, SCRATCH, 5, UINT64_C(0x4D00000002),
	    nothing, answer_bits, nothing);
	SMLM_CHECK(unit, s.slots[0] == 2 && s.slots[1] != 0x4D);
	SMLM_CHECK(unit, drivers[SENSOR].given[0] == 21 &&
	    drivers[SENSOR].given[1] == 22 && drivers[SENSOR].given[2] == 23);
}

static void
answer_none(smlm_asm_t *code)
{
	smlm_op_li(code, 0, 0);
}

static void
answer_all(smlm_asm_t *code)
{
	smlm_op_li(code, 0, 5);
}

static void
answer_more(smlm_asm_t *code)
{
	smlm_op_li(code, 0, 6);
}

static void
answer_below_zero(smlm_asm_t *code)
{
	smlm_op_li(code, 0, UINT16_MAX);
	smlm_op_lih(code, 0, UINT16_MAX);
}

/* The count of a take_prefix, from none to all of what was lent and no other. */
static void
test_scoped_counts(smlm_unit_t *unit)
{
	scoped_t s;

	scoped_run(unit, &s, BUS_PREFIX, SCRATCH, 5, 0, nothing, answer_none,
	    nothing);
	SMLM_CHECK(unit, s.slots[0] == 0 && s.slots[1] == 0 &&
	    drivers[SENSOR].closed == 1 && drivers[SENSOR].taken == 0);
	scoped_run(unit, &s, BUS_PREFIX, SCRATCH, 5, 0, nothing, answer_all,
	    nothing);
	SMLM_CHECK(unit, s.slots[0] == 0 && s.slots[1] == 5 &&
	    drivers[SENSOR].closed == 1 && drivers[SENSOR].taken == 5);
	scoped_run(unit, &s, BUS_PREFIX, SCRATCH, 5, 0, nothing, answer_more,
	    nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_BOUNDS, 1);
	scoped_run(unit, &s, BUS_PREFIX, SCRATCH, 5, 0, nothing,
	    answer_below_zero, nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_BOUNDS, 1);
}

static void
enter_region(smlm_asm_t *code)
{
	smlm_op_li(code, 7, 8);
	smlm_op_enter(code, 7);
}

static void
enter_every(smlm_asm_t *code)
{
	smlm_op_li(code, 7, SCRATCH);
	for (uint32_t i = 0; i < SMLM_ISA_REGION_MARKS; i++)
		smlm_op_enter(code, 7);
}

static void
leave_region(smlm_asm_t *code)
{
	smlm_op_leave(code);
}

/* What follows a LEAVE that a scope let through faults in another way. */
static void
leave_then_fault(smlm_asm_t *code)
{
	smlm_op_leave(code);
	smlm_op_fault(code, SMLM_ISA_FAULT_OVERFLOW);
}

static void
begin_build(smlm_asm_t *code)
{
	smlm_op_li(code, 7, 8);
	smlm_op_buildr(code, 7, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
}

/*
 * What stops an opening stops it before the driver is asked: no mark, no room
 * for the descriptor, an open build.  And a scope is closed by its own closing
 * alone, with no region or build left in it.
 */
static void
test_scoped_marks(smlm_unit_t *unit)
{
	scoped_t s;

	scoped_run(unit, &s, BUS_TAKE, 4, 5, 0, nothing, answer_bits, nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_REGION_LIMIT, 0);
	scoped_run(unit, &s, BUS_TAKE, 8, 5, 0, nothing, answer_bits, nothing);
	SMLM_CHECK_EQ(unit, s.end.result, SMLM_ISA_RESULT_RETURNED);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, enter_every, answer_bits,
	    nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_REGION_LIMIT, 0);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, nothing, enter_region,
	    nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_REGION_LIMIT, 1);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, enter_region,
	    leave_then_fault, nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_REGION_LIMIT, 1);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, enter_region,
	    answer_bits, leave_region);
	SMLM_CHECK_EQ(unit, s.end.result, SMLM_ISA_RESULT_RETURNED);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, begin_build,
	    answer_bits, nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_BOUNDS, 0);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, nothing, begin_build,
	    nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_BOUNDS, 1);
}

static void
name_pin(smlm_asm_t *code)
{
	smlm_op_li(code, 0, 1);
}

static void
name_none(smlm_asm_t *code)
{
	smlm_op_li(code, 0, 2);
}

/* No driver is asked for a scope by the word of a pin or of no device. */
static void
test_scoped_words(smlm_unit_t *unit)
{
	scoped_t s;

	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, name_pin, answer_bits,
	    nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_BOUNDS, 0);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, name_none, answer_bits,
	    nothing);
	check_faulted(unit, &s, SMLM_ISA_FAULT_BOUNDS, 0);
}

static void
read_lent(smlm_asm_t *code)
{
	smlm_op_ldw(code, 0, LENT_OWNER, 8, 0);
}

/* The slots of the callback's result and after hold the view of what it kept. */
static void
read_kept(smlm_asm_t *code)
{
	smlm_op_li(code, 4, 0);
	smlm_op_ldw(code, 3, 3, 8, 0);
}

/*
 * A byte is read through a descriptor while its scope is open, and none
 * through a reference that the callback returned, which names no object once
 * the region has gone.
 */
static void
test_scoped_reads(smlm_unit_t *unit)
{
	scoped_t s;

	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, nothing, read_lent,
	    nothing);
	SMLM_CHECK_EQ(unit, s.end.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, s.slots[1], 1);
	scoped_run(unit, &s, BUS_TAKE, SCRATCH, 5, 0, nothing, answer_owner,
	    read_kept);
	SMLM_CHECK_EQ(unit, s.end.result, SMLM_ISA_RESULT_FAULTED);
	SMLM_CHECK_EQ(unit, s.end.fault, SMLM_ISA_FAULT_BOUNDS);
	SMLM_CHECK_EQ(unit, drivers[SENSOR].closed, 1);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_tables_whole),
	SMLM_UNIT_CASE(test_tables_apart),
	SMLM_UNIT_CASE(test_bindings),
	SMLM_UNIT_CASE(test_held_alone),
	SMLM_UNIT_CASE(test_needs_refused),
	SMLM_UNIT_CASE(test_specified),
	SMLM_UNIT_CASE(test_calls),
	SMLM_UNIT_CASE(test_bad_words),
	SMLM_UNIT_CASE(test_price_and_copies),
	SMLM_UNIT_CASE(test_first_frame),
	SMLM_UNIT_CASE(test_end_without_fuel),
	SMLM_UNIT_CASE(test_books_unmoved),
	SMLM_UNIT_CASE(test_restarts),
	SMLM_UNIT_CASE(test_busy_after_reset),
	SMLM_UNIT_CASE(test_many_devices),
	SMLM_UNIT_CASE(test_stop_between_resets),
	SMLM_UNIT_CASE(test_resets_of_a_halt),
	SMLM_UNIT_CASE(test_time_ends),
	SMLM_UNIT_CASE(test_scoped_outcomes),
	SMLM_UNIT_CASE(test_scoped_counts),
	SMLM_UNIT_CASE(test_scoped_marks),
	SMLM_UNIT_CASE(test_scoped_words),
	SMLM_UNIT_CASE(test_scoped_reads),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
