/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A firmware of the kinds that smlmc kinds wrote: the engine takes their table
 * with a fake device of each kind, a fake reached through the table that a
 * driver fills answers from its script and logs every call, and the row of
 * Pin.output is the one that the boards' port has by hand.
 */

#include <stdio.h>
#include <string.h>

#include "pin_output.h"
#include "smlm_fake.h"
#include "smlm_kind_Bus_device.h"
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
    SMLM_KINDS_END_Bus_device_low == 1 &&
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

static int
test_table(void)
{
	static smlm_fake_t fake;
	const smlm_device_t devices[] = {
		{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_A_b__c],
		    .calls = smlm_kinds_fake_A_b__c, .reset = smlm_fake_reset,
		    .state = &fake },
		{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_A__b_c],
		    .calls = smlm_kinds_fake_A__b_c, .reset = smlm_fake_reset,
		    .state = &fake },
		{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_Bus_device],
		    .calls = smlm_kinds_fake_Bus_device,
		    .reset = smlm_fake_reset, .state = &fake },
		{ .kind = &smlm_kinds_table[SMLM_KINDS_KIND_Pin_output],
		    .calls = smlm_kinds_fake_Pin_output,
		    .reset = smlm_fake_reset, .state = &fake },
	};
	smlm_config_t cfg = { .fast_bytes = 0, .normal_bytes = 65536,
	    .apps = 1, .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .devices = devices,
	    .device_count = 4 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };

	REQUIRE(SMLM_KINDS_COUNT == 4);
	REQUIRE(smlm_size_arenas(&arena, 1, &cfg) == SMLM_OK);
	cfg.kind_count--;
	REQUIRE(smlm_size_arenas(&arena, 1, &cfg) == SMLM_ERR_CONFIG);
	return (0);
}

static int
test_rows(void)
{
	const smlm_kind_t *bus = &smlm_kinds_table[SMLM_KINDS_KIND_Bus_device];
	const smlm_kind_t *pin = &smlm_kinds_table[SMLM_KINDS_KIND_Pin_output];
	const smlm_kind_t *by_hand =
	    &smlm_board_kinds[SMLM_BOARD_KIND_PIN_OUTPUT];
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
	REQUIRE(pin->operation_count == by_hand->operation_count &&
	    memcmp(pin->operations, by_hand->operations,
	    by_hand->operation_count * sizeof(smlm_operation_t)) == 0);
	REQUIRE(pin->parameter_count == by_hand->parameter_count);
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

int
main(void)
{
	return (test_table() + test_rows() + test_fake());
}
