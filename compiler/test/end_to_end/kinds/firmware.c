/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A firmware of the kinds that smlmc kinds wrote: the engine takes their table
 * with a board of a fake device of each kind, and a fake reached through the
 * table that a driver fills answers from its script and logs every call.
 */

#include <stdio.h>
#include <string.h>

#include "smlm_fake.h"
#include "smlm_kind_Bus_device.h"
#include "smlm_kind_Stream_reader.h"
#include "smlm_kinds.h"
#include "smlm_kinds_fake.h"

#define	REQUIRE(condition) do {						\
	if (!(condition)) {						\
		fprintf(stderr, "firmware.c:%d: %s\n", __LINE__, #condition); \
		return (1);						\
	}								\
} while (0)

/* The numbers are places in the order of the names. */
static_assert(SMLM_KINDS_OPERATION_Bus_device_drain == 0 &&
    SMLM_KINDS_OPERATION_Bus_device_some == 4 &&
    SMLM_KINDS_ERROR_Bus_device_read_Busy == 1 &&
    SMLM_KINDS_ERROR_Bus_device_read_Late == 2 &&
    SMLM_KINDS_END_Bus_device_low == 2 &&
    SMLM_KINDS_PARAMETER_Bus_device_on__edge == 2 &&
    SMLM_KINDS_WORD_Bus_device_pull_up == 2);

typedef struct {
	smlm_fake_event_t	events[4];
	uint32_t		count;
} seen_t;

static void
keep(void *ctx, const smlm_fake_event_t *event)
{
	seen_t *seen = ctx;

	if (seen->count < 4)
		seen->events[seen->count] = *event;
	seen->count++;
}

/*
 * An entry of the kind of a mangled name, which admits what its kind does of
 * each parameter and the first end policy.
 */
#define	DEVICE(of)							\
	.kind = &smlm_kinds_table[SMLM_KINDS_KIND_##of], .name = #of,	\
	    .calls = smlm_kinds_fake_##of, .reset = smlm_fake_reset,	\
	    .configure = smlm_fake_configure, .state = &fake,		\
	    .admits = admits[SMLM_KINDS_KIND_##of],			\
	    .ends = first_end, .end_count = 1,				\
	    .places = 1

static int
test_table(void)
{
	static const uint8_t first_end[] = { 1 };
	static const smlm_unit_t unit;
	/* No kind here has more parameters than the bus. */
	smlm_range_t admits[SMLM_KINDS_COUNT][SMLM_KINDS_PARAMETERS_Bus_device];
	static smlm_fake_t fake;
	const smlm_device_t devices[] = {
		{ DEVICE(A_b__c) },
		{ DEVICE(A__b_c) },
		{ DEVICE(Bus_device), .scopes = smlm_kinds_fakescopes_Bus_device },
		{ DEVICE(Analog_input) },
		{ DEVICE(Pin_input) },
		{ DEVICE(ColorLed_strip) },
		{ DEVICE(Pin_output) },
		{ DEVICE(Pwm_output) },
		{ DEVICE(Stream_reader),
		    .scopes = smlm_kinds_fakescopes_Stream_reader },
		{ DEVICE(Stream_writer),
		    .scopes = smlm_kinds_fakescopes_Stream_writer },
	};
	const smlm_board_t board = { .devices = devices, .units = &unit,
	    .device_count = sizeof(devices) / sizeof(devices[0]),
	    .unit_count = 1 };
	smlm_config_t cfg = { .fast_bytes = 0, .normal_bytes = 65536,
	    .apps = 1, .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .board = &board };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	const smlm_kind_t *kind;

	for (uint32_t k = 0; k < SMLM_KINDS_COUNT; k++) {
		kind = &smlm_kinds_table[k];
		REQUIRE(kind->parameter_count <=
		    SMLM_KINDS_PARAMETERS_Bus_device);
		for (uint32_t i = 0; i < kind->parameter_count; i++)
			admits[k][i] = (smlm_range_t){
			    kind->parameters[i].least,
			    kind->parameters[i].greatest };
	}

	REQUIRE(SMLM_KINDS_COUNT == board.device_count);
	REQUIRE(smlm_size_arenas(&arena, 1, &cfg) == SMLM_OK);
	cfg.kind_count--;
	REQUIRE(smlm_size_arenas(&arena, 1, &cfg) == SMLM_ERR_CONFIG);
	return (0);
}

static int
test_rows(void)
{
	const smlm_kind_t *bus = &smlm_kinds_table[SMLM_KINDS_KIND_Bus_device];
	const smlm_operation_t *fill =
	    &bus->operations[SMLM_KINDS_OPERATION_Bus_device_fill];
	const smlm_parameter_t *parameters = bus->parameters;

	REQUIRE(fill->arguments == 3 && fill->results == 1 &&
	    fill->form == SMLM_FORM_FILL && fill->units == 13);
	REQUIRE(bus->operations[SMLM_KINDS_OPERATION_Bus_device_some].form ==
	    SMLM_FORM_TAKE_PREFIX);
	REQUIRE(bus->operations[SMLM_KINDS_OPERATION_Bus_device_read].results ==
	    2);
	REQUIRE(bus->parameter_count == 5 && bus->end_count == 2);
	REQUIRE(parameters[SMLM_KINDS_PARAMETER_Bus_device_address].least == 8 &&
	    parameters[SMLM_KINDS_PARAMETER_Bus_device_address].greatest ==
	    0x77 &&
	    parameters[SMLM_KINDS_PARAMETER_Bus_device_address].identity == 1);
	REQUIRE(parameters[SMLM_KINDS_PARAMETER_Bus_device_offset].least ==
	    INT32_MIN &&
	    parameters[SMLM_KINDS_PARAMETER_Bus_device_offset].identity == 0);
	REQUIRE(parameters[SMLM_KINDS_PARAMETER_Bus_device_wide].greatest ==
	    UINT32_MAX);
	REQUIRE(parameters[SMLM_KINDS_PARAMETER_Bus_device_pull].greatest ==
	    SMLM_KINDS_WORD_Bus_device_pull_up);
	return (0);
}

static int
test_fake(void)
{
	const smlm_fake_answer_t script[] = {
		{ .operation = SMLM_KINDS_OPERATION_Bus_device_read,
		    .words = UINT64_C(0x500000001) },
		{ .operation = SMLM_KINDS_OPERATION_Bus_device_low } };
	seen_t seen = { .count = 0 };
	smlm_fake_t fake = { .script = script, .steps = 2, .log = keep,
	    .ctx = &seen };
	smlm_device_call_t *read =
	    smlm_kinds_fake_Bus_device[SMLM_KINDS_OPERATION_Bus_device_read];
	smlm_device_call_t *low =
	    smlm_kinds_fake_Bus_device[SMLM_KINDS_OPERATION_Bus_device_low];

	REQUIRE(low(&fake, 0, 0, 0) == 0 && fake.taken == 0);
	REQUIRE(read(&fake, 9, 8, 7) == UINT64_C(0x500000001));
	smlm_fake_reset(&fake);
	REQUIRE(low(&fake, 0, 0, 0) == 0 && fake.taken == 2);
	REQUIRE(fake.strays == 1 && seen.count == 4);
	REQUIRE(seen.events[0].stray == 1 && seen.events[1].stray == 0);
	REQUIRE(seen.events[1].operation ==
	    SMLM_KINDS_OPERATION_Bus_device_read &&
	    seen.events[1].arguments[0] == 9 &&
	    seen.events[1].arguments[1] == 8 &&
	    seen.events[1].arguments[2] == 7 &&
	    seen.events[1].answer == UINT64_C(0x500000001));
	REQUIRE(seen.events[2].operation == SMLM_FAKE_RESET &&
	    seen.events[2].fake == &fake);
	REQUIRE(read(&fake, 0, 0, 0) == 0 && fake.strays == 2);
	return (0);
}

/*
 * The fake lends what its script says until a close, a discard or a reset, and
 * declines an opening that its script did not foresee, or would lend twice.
 */
static int
test_fake_lends(void)
{
	static const uint8_t bytes[3] = { 1, 2, 3 };
	uint8_t room[2] = { 0 };
	const smlm_fake_answer_t script[] = {
		{ .operation = SMLM_KINDS_OPERATION_Bus_device_some,
		    .lent = { .bytes = bytes, .length = 3 } },
		{ .operation = SMLM_KINDS_OPERATION_Bus_device_fill,
		    .lent = { .room = room, .length = 2 } } };
	seen_t seen = { .count = 0 };
	smlm_fake_t fake = { .script = script, .steps = 2, .log = keep,
	    .ctx = &seen };
	const smlm_scope_t *some = &smlm_kinds_fakescopes_Bus_device[
	    SMLM_KINDS_OPERATION_Bus_device_some];
	const smlm_scope_t *fill = &smlm_kinds_fakescopes_Bus_device[
	    SMLM_KINDS_OPERATION_Bus_device_fill];
	smlm_lent_t lent = { .length = 0 };

	REQUIRE(fill->open(&fake, 0, 0, 0, &lent) == 1 && fake.strays == 1);
	REQUIRE(some->open(&fake, 0, 0, 0, &lent) == 0);
	REQUIRE(lent.bytes == bytes && lent.length == 3);
	REQUIRE(fill->open(&fake, 0, 0, 0, &lent) == 1 && fake.taken == 1);
	some->close(&fake, 2);
	REQUIRE(seen.count == 4);
	REQUIRE(seen.events[3].operation == SMLM_FAKE_CLOSE &&
	    seen.events[3].arguments[0] == 2 &&
	    seen.events[3].lent.bytes == bytes && seen.events[3].stray == 0);
	REQUIRE(fill->open(&fake, 7, 8, 9, &lent) == 0 && lent.room == room);
	fill->discard(&fake);
	REQUIRE(fake.lends == 0 && fake.strays == 2);
	fake.taken = 1;
	REQUIRE(fill->open(&fake, 0, 0, 0, &lent) == 0 && fake.lends == 1);
	smlm_fake_reset(&fake);
	fill->close(&fake, 1);
	REQUIRE(fake.lends == 0 && fake.strays == 3);
	/* A stray take finds nothing, and no end of the stream. */
	fake.taken = 2;
	REQUIRE(smlm_kinds_fakescopes_Stream_reader[
	    SMLM_KINDS_OPERATION_Stream_reader_take].open(&fake, 0, 0, 0,
	    &lent) == SMLM_KINDS_ERROR_Stream_reader_take_Empty);
	return (0);
}

int
main(void)
{
	return (test_table() + test_rows() + test_fake() + test_fake_lends());
}
