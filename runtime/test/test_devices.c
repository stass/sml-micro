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
#include "container.h"
#include "container_samples.h"
#include "defs.h"
#include "devices.h"
#include "engine.h"
#include "peers.h"
#include "period.h"
#include "process_block.h"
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
	uint32_t	calls;
	uint32_t	operation;
	uint32_t	given[3];
	uint64_t	answer;
} driver_t;

static uint64_t
asked(void *state, uint32_t operation, uint32_t first, uint32_t second,
    uint32_t third)
{
	driver_t *d = state;

	d->calls++;
	d->operation = operation;
	d->given[0] = first;
	d->given[1] = second;
	d->given[2] = third;
	return (d->busy ? BUSY : d->answer);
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
	d->busy = d->stays_busy;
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
    operation_1, operation_2, operation_2 };

/* The devices of the tests: two pins, a bus and one of the dear kind. */
enum { LED, RELAY, SENSOR, HEATER, DEVICES };

static driver_t drivers[DEVICES];

static const smlm_device_t devices[DEVICES] = {
	[LED] = { &sample_kinds[PIN], calls, reset, &drivers[LED] },
	[RELAY] = { &sample_kinds[PIN], calls, reset, &drivers[RELAY] },
	[SENSOR] = { &sample_kinds[BUS], calls, reset, &drivers[SENSOR] },
	[HEATER] = { &sample_kinds[SLOW], calls, reset, &drivers[HEATER] } };

/* -------------------------------------------------------------- engine */

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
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
	    .devices = devices, .device_count = DEVICES });
}

static void
host_open_as(smlm_unit_t *unit, host_t *h, const smlm_config_t *cfg,
    const smlm_port_t *on)
{
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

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
	    smlm_sample_devices_app(a->code.bytes, smlm_asm_finish(&a->code),
	    table, 4 * a->functions, a->classes, a->functions, a->needs,
	    a->image);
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
	*a = (app_t){ .needs = { { PIN_BYTES, "led" }, { BUS_BYTES, "rx" } } };
	enter(a, 2);
}

static const smlm_binding_t led_and_rx[] = { { "led", 0, LED },
    { "rx", 0, SENSOR } };

/* -------------------------------------------------------------- tables */

/* Every part that a table of kinds or of devices can lack is asked for. */
static void
test_tables_whole(smlm_unit_t *unit)
{
	static smlm_device_call_t *const one_missing[] = { operation_0, NULL,
	    operation_2, operation_2 };
	enum { SAMPLES = 22 };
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

		memcpy(kinds, sample_kinds, sizeof(kinds));
		for (uint32_t d = 0; d < DEVICES; d++) {
			table[d] = devices[d];
			table[d].kind = &kinds[devices[d].kind - sample_kinds];
		}
		cfg.kinds = kinds;
		cfg.devices = table;
		kinds[PIN].operations = &operation;
		kinds[PIN].parameters = &parameter;
		kinds[PIN].parameter_count = 1;
		switch (i) {
		case 0: cfg.kinds = NULL; break;
		case 1: cfg.devices = NULL; break;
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
		case 21: kinds[BUS].end_count = SMLM_ISA_OPERAND_VALUES + 1; break;
		default:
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
	for (uint32_t i = 0; i < 7; i++) {
		smlm_config_t cfg = config();
		smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
		smlm_kind_t kind = sample_kinds[PIN];
		smlm_device_t device = devices[LED];
		smlm_engine_t *e = NULL;
		uint8_t *last;

		cfg.kinds = &kind;
		cfg.devices = &device;
		cfg.kind_count = cfg.device_count = 1;
		device.kind = &kind;
		SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
		arena.base = smlm_unit_alloc(arena.bytes);
		last = (uint8_t *)arena.base + arena.bytes - 64;
		if (i == 1) {
			cfg.kinds = memcpy(last, &kind, sizeof(kind));
			device.kind = cfg.kinds;
		} else if (i == 2) {
			kind.operations = memcpy(last, pin_operations,
			    sizeof(pin_operations));
		} else if (i == 3) {
			cfg.devices = memcpy(last, &device, sizeof(device));
		} else if (i == 4) {
			device.calls = memcpy(last, calls, sizeof(calls));
		} else if (i == 5) {
			device.state = last;
		} else if (i == 6) {
			kind.parameters = memcpy(last, bus_parameters,
			    sizeof(bus_parameters));
			kind.parameter_count = 2;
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
	static const struct {
		uint32_t	count;
		smlm_binding_t	bindings[3];
	} refused[] = {
		{ 0, { { NULL, 0, 0 } } },
		{ 1, { { "led", 0, LED } } },
		{ 3, { { "led", 0, LED }, { "rx", 0, SENSOR },
		    { "tx", 0, RELAY } } },
		{ 2, { { "led", 0, LED }, { "tx", 0, SENSOR } } },
		{ 2, { { "led", 0, LED }, { "r", 0, SENSOR } } },
		{ 2, { { "led", 0, LED }, { "rxd", 0, SENSOR } } },
		{ 2, { { "led", 0, LED }, { "rx", 1, SENSOR } } },
		{ 2, { { "led", 0, LED }, { "rx", 0, RELAY } } },
		{ 2, { { "led", 0, HEATER }, { "rx", 0, SENSOR } } },
		{ 2, { { "led", 0, LED }, { "rx", 0, DEVICES } } },
		{ 2, { { "led", 0, LED }, { "rx", 0, LED } } },
		{ 2, { { "led", 0, LED }, { NULL, 0, SENSOR } } },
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
	both.needs[2] = (smlm_sample_need_t){ PIN_BYTES, "led" };
	smlm_op_ret(&both.code, 0, 0);
	finish(unit, &both);
	SMLM_CHECK_EQ(unit, load(&h, &both, (const smlm_binding_t[]){
	    { "led", 0, LED }, { "rx", 0, SENSOR }, { "led", 1, LED } }, 3),
	    SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, smlm_engine_app(h.e, 0) == NULL);
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_OK);
	/* The app that holds them is another's obstacle, and no other's is. */
	SMLM_CHECK_EQ(unit, load(&h, &a, led_and_rx, 2), SMLM_ERR_CATALOG);
	a.needs[1] = (smlm_sample_need_t){ SLOW_BYTES, "rx" };
	finish(unit, &a);
	SMLM_CHECK_EQ(unit, load(&h, &a, (const smlm_binding_t[]){
	    { "rx", 0, HEATER }, { "led", 0, RELAY } }, 2), SMLM_OK);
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
	smlm_sample_need_t needs[NEEDS];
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
	static const smlm_binding_t bindings[] = { { "led", 1, RELAY },
	    { "rx", 0, SENSOR }, { "led", 0, LED } };
	const uint32_t *frame;
	smlm_result_t r;
	host_t h;
	app_t a;

	pin_and_bus(&a);
	a.needs[2] = (smlm_sample_need_t){ PIN_BYTES, "led" };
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
	    5 + RETURN + 7 + CONSTANT + CROSSING + 1 + RETURN + 2 + 3 * START);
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
		    2 * START);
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
	    slot_of(&h, 0)->holding->count == 2 &&
	    slot_of(&h, 0)->holding->devices[1] == &devices[SENSOR]);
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

/*
 * Starts the next process in the slot of app's first class, whose block is at
 * base, as a restart does: in the slot's memory and with the slot's devices.
 */
static void
restart(smlm_unit_t *unit, const host_t *h, const app_t *a, void *base)
{
	const smlm_peers_t *peers = smlm_engine_peers(h->e, 0);
	smlm_process_block_t block;

	SMLM_CHECK(unit, smlm_process_block(&a->classes[0],
	    SMLM_IMAGE_LEAST_MESSAGE_LIMIT, &block));
	SMLM_CHECK(unit, smlm_process_block_start(&block, base, &a->classes[0],
	    smlm_engine_app(h->e, 0), peers, 0).started);
	(void)smlm_sched_wake(peers->sched, 0, 0);
}

/*
 * A holder faults at the step that spends the last of its app's turn and of the
 * grant.  Both of its resets stay owed across the returns, wait for the host's
 * fuel alone, and run before any other process, one for each tranche paid.
 */
static void
test_end_without_fuel(smlm_unit_t *unit)
{
	static const smlm_binding_t bindings[] = { { "hot", 0, HEATER },
	    { "led", 0, LED } };
	const smlm_sched_t *s;
	host_t h;
	app_t a, other;

	a = (app_t){ .needs = { { SLOW_BYTES, "hot" }, { PIN_BYTES, "led" } } };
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
	    2 * (CONSTANT + RETURN));
	SMLM_CHECK_EQ(unit, reset_count, 2);
	free(h.normal);
}

/*
 * The resets take nothing from the turn in flight, whose app's next process
 * goes on with it, and a process without devices owes none.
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
	    CONSTANT));
	SMLM_CHECK_EQ(unit, s->turn.credit, credit);
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).spent,
	    CONSTANT + RETURN);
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
	static const smlm_binding_t bindings[] = { { "a", 0, RELAY },
	    { "b", 0, HEATER }, { "c", 0, LED }, { "d", 0, SENSOR } };
	static const uint32_t words[] = { 0, 1, 2, 3 }, in_order[] = { RELAY,
	    HEATER, LED, SENSOR, RELAY, HEATER, LED, SENSOR, RELAY, HEATER, LED,
	    SENSOR };
	const uint32_t life = CONSTANT + CROSSING + 1 + RETURN;
	smlm_result_t r;
	void *base;
	host_t h;
	app_t a;

	a = (app_t){ .needs = { { PIN_BYTES, "a" }, { SLOW_BYTES, "b" },
	    { PIN_BYTES, "c" }, { BUS_BYTES, "d" } } };
	enter(&a, 4);
	smlm_op_li(&a.code, 0, 9);
	smlm_op_device(&a.code, 4, 2, 2, 0);
	smlm_op_ret(&a.code, 0, 0);
	finish(unit, &a);
	host_open(unit, &h);
	SMLM_CHECK_EQ(unit, load(&h, &a, bindings, 4), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	base = slot_of(&h, 0)->process;
	for (uint32_t i = 1; i <= 3; i++) {
		r = smlm_run(h.e, GRANT, SMLM_NEVER);
		SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE &&
		    r.spent == life + 4 * START);
		SMLM_CHECK_EQ(unit, resets(in_order, 4 * i), 4 * i);
		restart(unit, &h, &a, base);
		SMLM_CHECK(unit, slot_of(&h, 0)->generation == i &&
		    memcmp(slot_of(&h, 0)->stack, words, sizeof(words)) == 0);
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
	const uint32_t life = CROSSING + RETURN;
	uint32_t others = 40 * CONSTANT + RETURN;
	void *base;
	host_t h;
	app_t a, other;

	pin_and_bus(&a);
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
	base = slot_of(&h, 0)->process;
	for (uint32_t i = 0; i < COUNT(answers); i++) {
		smlm_result_t r = smlm_run(h.e, GRANT, SMLM_NEVER);

		SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE &&
		    r.wake == SMLM_NEVER);
		SMLM_CHECK_EQ(unit, r.spent, life + 2 * START + others);
		SMLM_CHECK_EQ(unit, slot_of(&h, 0)->stack[2], answers[i]);
		SMLM_CHECK(unit, drivers[SENSOR].resets == i + 1 &&
		    drivers[SENSOR].busy);
		others = 0;
		/* The device's old work ends while the second one's is owed. */
		if (i == 1)
			drivers[SENSOR].busy = false;
		restart(unit, &h, &a, base);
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
		a->needs[i] = (smlm_sample_need_t){ PIN_BYTES, names[i] };
		bindings[i] = (smlm_binding_t){ names[i], 0, i };
		m->states[i] = (driver_t){ .number = i };
		m->table[i] = (smlm_device_t){ &sample_kinds[PIN], calls, reset,
		    &m->states[i] };
	}
	enter(a, MANY);
	smlm_op_ret(&a->code, 0, 0);
	finish(unit, a);
	cfg.devices = m->table;
	cfg.device_count = MANY;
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
		    MANY * START);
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
	SMLM_CHECK_EQ(unit, r.spent, (MANY - window) * START);
	SMLM_CHECK_EQ(unit, reset_count, MANY);
	free(m.h.normal);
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

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_tables_whole),
	SMLM_UNIT_CASE(test_tables_apart),
	SMLM_UNIT_CASE(test_bindings),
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
	SMLM_UNIT_CASE(test_time_ends),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
