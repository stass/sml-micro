/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "assembly.h"
#include "fuzz_seeds.h"
#include "sample_devices.h"

/*
 * The schedule of every seed: quanta of 2, 1, 0 and MAXSTEP in turn, then
 * one of several windows that its first poll stops, so
 * that a step of price 2 runs out of fuel under 1 and every step under 0,
 * a step of any price runs under the last (a RET's is 3 or more), and every
 * process of spec/isa still ends or yields within the calls the target
 * makes.
 */
static const uint8_t schedule[] = { 2, 1, 0, SMLM_ISA_MAXSTEP,
    SMLM_FUZZ_STOPPED };

/*
 * The calls on devices: each operation of the target's table that is a call,
 * then a need and an operation that it lacks and an operation of another form;
 * and a scoped call of each form that has one, then one that a branch enters and
 * one without its closing.
 */
static smlm_vector_t device_vectors[SMLM_FUZZ_DEVICE_SEEDS];

static const smlm_vector_t *
device_vector(size_t i)
{
	static const char *const names[] = { "devices/calls",
	    "devices/need", "devices/operation", "devices/form",
	    "devices/scopes", "devices/entered", "devices/apart" };
	/* A frame at PC 0 of four slots, and of the five of a scoped call. */
	static const uint8_t table[] = { 0, 0, 0, 3 };
	static const uint8_t scope_table[] = { 0, 0, 0, 4 };
	static const smlm_isa_reason_t refusals[] = { 0,
	    SMLM_ISA_REASON_NEED_OUT_OF_RANGE,
	    SMLM_ISA_REASON_OPERATION_OUT_OF_RANGE,
	    SMLM_ISA_REASON_OPERATION_OF_OTHER_FORM, 0,
	    SMLM_ISA_REASON_BRANCH_TARGET_NOT_START,
	    SMLM_ISA_REASON_SCOPED_CALL_APART };
	const bool scoped = i >= 4, admitted = i == 0 || i == 4;
	static smlm_asm_t code[SMLM_FUZZ_DEVICE_SEEDS];
	smlm_vector_t *v = &device_vectors[i];
	uint32_t branch = 0;

	if (v->name != NULL)
		return (v);
	if (i == 0) {
		smlm_op_device(&code[i], 1, 0, PIN, 0);
		smlm_op_device(&code[i], 1, 0, BUS, BUS_ALL);
		smlm_op_device(&code[i], 2, 0, BUS, BUS_READ);
		smlm_op_device(&code[i], 0, 3, BUS, BUS_POKE);
		smlm_op_device(&code[i], 3, 2, SLOW, 0);
	} else if (i == 1) {
		smlm_op_device(&code[i], 1, 0, SAMPLE_KINDS, 0);
	} else if (i == 6) {
		smlm_op_open(&code[i], 0, 0, BUS, BUS_TAKE);
		smlm_op_callc(&code[i], 0);
	} else if (scoped) {
		smlm_label_t entered = smlm_asm_here(&code[i]);

		for (uint32_t k = BUS_TAKE; k <= BUS_PREFIX; k++) {
			smlm_op_open(&code[i], 0, 0, BUS, k);
			if (!admitted)
				entered = smlm_asm_here(&code[i]);
			smlm_op_callc(&code[i], 0);
			smlm_op_close(&code[i], 0, BUS, k);
		}
		branch = smlm_asm_next_pc(&code[i]);
		smlm_op_jnz(&code[i], 0, entered);
	} else {
		smlm_op_device(&code[i], 1, 0, BUS,
		    i == 2 ? BUS_OPERATIONS : BUS_TAKE);
	}
	smlm_op_ret(&code[i], 0, 0);
	*v = (smlm_vector_t){ .name = names[i], .role = SMLM_ISA_ROLE_APP,
	    .verdict = admitted ? SMLM_VECTOR_ADMITTED : SMLM_VECTOR_REFUSED,
	    .table = scoped ? scope_table : table,
	    .table_bytes = sizeof(table),
	    .code = code[i].bytes, .code_bytes = smlm_asm_finish(&code[i]) };
	if (!admitted)
		v->refusal = (smlm_refusal_t){
		    .kind = SMLM_REFUSAL_INSTRUCTION,
		    .instruction.rule = refusals[i],
		    .instruction.pc.raw = branch };
	return (v);
}

const smlm_vector_t *
smlm_fuzz_seed_vector(size_t i)
{
	const size_t plain = sizeof(smlm_vectors) / sizeof(smlm_vectors[0]);
	const size_t shaped = plain +
	    sizeof(smlm_shaped_programs) / sizeof(smlm_shaped_programs[0]);

	if (i < plain)
		return (&smlm_vectors[i]);
	return (i < shaped ? &smlm_shaped_programs[i - plain] :
	    device_vector(i - shaped));
}

bool
smlm_fuzz_seed(const smlm_vector_t *v, uint8_t input[SMLM_FUZZ_MAX_INPUT],
    size_t *size)
{
	size_t at;

	if (v->table_bytes > SMLM_FUZZ_MAX_TABLE ||
	    v->shapes_bytes > UINT8_MAX ||
	    v->code_bytes > SMLM_FUZZ_MAX_INPUT - SMLM_FUZZ_HEADER -
	    v->table_bytes - sizeof(schedule) - v->shapes_bytes)
		return (false);
	input[0] = v->role == SMLM_ISA_ROLE_TEST ? SMLM_FUZZ_TEST_ROLE : 0;
	for (size_t i = 0; i < SMLM_FUZZ_DEVICE_SEEDS; i++)
		if (v == &device_vectors[i])
			input[0] |= SMLM_FUZZ_NEEDS;
	input[1] = (uint8_t)v->table_bytes;
	input[2] = sizeof(schedule);
	input[3] = (uint8_t)v->shapes_bytes;
	at = SMLM_FUZZ_HEADER;
	if (v->table_bytes > 0)
		memcpy(input + at, v->table, v->table_bytes);
	at += v->table_bytes;
	memcpy(input + at, schedule, sizeof(schedule));
	at += sizeof(schedule);
	if (v->shapes_bytes > 0)
		memcpy(input + at, v->shapes, v->shapes_bytes);
	at += v->shapes_bytes;
	if (v->code_bytes > 0)
		memcpy(input + at, v->code, v->code_bytes);
	*size = at + v->code_bytes;
	return (true);
}
