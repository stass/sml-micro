/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Calls on devices: the two tables that an engine is handed, the binding of an
 * image's needs, the rules on the instruction, and the step, in programs
 * written by hand over drivers that write down what they are asked.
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
#include "process_block.h"
#include "sample_devices.h"
#include "smlm_admission_vectors.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
#define	GRANT		1000u
#define	CROSSING	3u
#define	CONSTANT	1u
#define	RETURN		3u

/* ------------------------------------------------------------- drivers */

/* What a driver was last asked, and how often: each device has its own. */
typedef struct {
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
	return (d->answer);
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

/* The devices of the tests: two pins, a bus and one of the dear kind. */
enum { LED, RELAY, SENSOR, HEATER, DEVICES };

static driver_t drivers[DEVICES];

static const smlm_device_t devices[DEVICES] = {
	[LED] = { &sample_kinds[PIN], calls, &drivers[LED] },
	[RELAY] = { &sample_kinds[PIN], calls, &drivers[RELAY] },
	[SENSOR] = { &sample_kinds[BUS], calls, &drivers[SENSOR] },
	[HEATER] = { &sample_kinds[SLOW], calls, &drivers[HEATER] } };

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
host_open(smlm_unit_t *unit, host_t *h)
{
	const smlm_config_t cfg = config();
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

	memset(drivers, 0, sizeof(drivers));
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	arena.base = h->normal = smlm_unit_alloc(arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
}

/* The class of one process that enters function entry and holds needs. */
static smlm_class_t
class_of(uint32_t entry, uint32_t needs)
{
	return ((smlm_class_t){ .entry = entry, .stack_bytes = 64,
	    .heap_space_bytes = 64, SMLM_STARTS(1), .needs = needs });
}

/*
 * An app: the code of its functions, each of eight slots, one entered by each
 * class, and its needs, class by class.
 */
typedef struct {
	smlm_asm_t		code;
	uint32_t		entries[2];
	uint32_t		functions;
	smlm_class_t		classes[2];
	smlm_sample_need_t	needs[4];
	uint8_t			image[SMLM_SAMPLE_MAX];
	size_t			size;
} app_t;

#define	LAST_SLOT	7u

/* Begins the next function, which a class of needs needs enters. */
static void
enter(app_t *a, uint32_t needs)
{
	a->entries[a->functions] = smlm_asm_next_pc(&a->code);
	a->classes[a->functions] = class_of(a->functions, needs);
	a->functions++;
}

/* Lays out the image of the app. */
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
	a->size = smlm_sample_devices_app(a->code.bytes,
	    smlm_asm_finish(&a->code), table, 4 * a->functions, a->classes,
	    a->functions, a->needs, a->image);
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
	    operation_2 };
	enum { SAMPLES = 14 };

	for (uint32_t i = 0; i <= SAMPLES; i++) {
		smlm_config_t cfg = config();
		smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
		smlm_kind_t kinds[SAMPLE_KINDS];
		smlm_operation_t operation = bus_operations[0];
		smlm_device_t table[DEVICES];

		memcpy(kinds, sample_kinds, sizeof(kinds));
		for (uint32_t d = 0; d < DEVICES; d++) {
			table[d] = devices[d];
			table[d].kind = &kinds[devices[d].kind - sample_kinds];
		}
		cfg.kinds = kinds;
		cfg.devices = table;
		kinds[PIN].operations = &operation;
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
		default: break;
		}
		SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg),
		    i < SAMPLES ? SMLM_ERR_CONFIG : SMLM_OK);
	}
}

/* No arena holds a table, what an entry names or a device's state. */
static void
test_tables_apart(smlm_unit_t *unit)
{
	for (uint32_t i = 0; i < 6; i++) {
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
	    5 + RETURN + 7 + CONSTANT + CROSSING + 1 + RETURN + 2);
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
		/* The fault is paid like the call. */
		SMLM_CHECK_EQ(unit, r.spent, (holds ? 0 : RETURN) + CONSTANT +
		    (holds && samples[i].word == UINT32_MAX ? CONSTANT : 0) +
		    CROSSING + (holds && samples[i].need == 1 ? 5 : 1));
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
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
