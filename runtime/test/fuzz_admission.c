/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The fuzz target of admission; the input format is in fuzz_admission.h. */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "fuzz_admission.h"
#include "units.h"

static bool	 branches_land(const smlm_code_t *code,
    const smlm_function_t *function, const bool *starts);
static uint8_t	*copy(const uint8_t *bytes, size_t n);
static bool	 instructions_hold(const smlm_code_t *code,
    const smlm_function_t *function, bool *starts);
static bool	 walk_admitted(const smlm_code_t *code);

smlm_admission_outcome_t
smlm_fuzz_admission(const uint8_t *data, size_t size,
    smlm_refusal_t *refusal)
{
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	smlm_sections_t sections;
	smlm_role_t role;
	const smlm_code_t *code;
	uint8_t *code_copy, *scratch, *table_copy;
	size_t code_bytes, header, scratch_bytes, table_bytes;

	if (size > SMLM_FUZZ_MAX_INPUT)
		size = SMLM_FUZZ_MAX_INPUT;
	role = size > 0 && (data[0] & 1) != 0 ? SMLM_ROLE_TEST :
	    SMLM_ROLE_APP;
	table_bytes = size > 1 ? data[1] : 0;
	if (table_bytes > SMLM_FUZZ_MAX_TABLE)
		table_bytes = SMLM_FUZZ_MAX_TABLE;
	header = size < 2 ? size : 2;
	if (table_bytes > size - header)
		table_bytes = size - header;

	code_bytes = size - header - table_bytes;
	/* data may be NULL when size is 0: no offset is applied to it then. */
	table_copy = copy(table_bytes > 0 ? data + header : NULL,
	    table_bytes);
	code_copy = copy(code_bytes > 0 ? data + header + table_bytes : NULL,
	    code_bytes);
	sections = (smlm_sections_t){
		.table = table_copy,
		.table_bytes = table_bytes,
		.code = code_copy,
		.code_bytes = code_bytes,
	};
	scratch_bytes = smlm_admission_scratch_bytes(code_bytes);
	scratch = copy(NULL, scratch_bytes);

	outcome = smlm_admit(role, &sections, scratch, scratch_bytes,
	    &storage, &code, refusal);
	if (outcome == SMLM_SCRATCH_TOO_SMALL ||
	    (outcome == SMLM_ADMITTED && !walk_admitted(code))) {
		fprintf(stderr, "fuzz_admission: admission broke its "
		    "contract\n");
		abort();
	}

	free(scratch);
	free(code_copy);
	free(table_copy);
	return (outcome);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_refusal_t refusal;

	(void)smlm_fuzz_admission(data, size, &refusal);
	return (0);
}

/* n bytes in an allocation of exactly n; zero bytes when bytes is NULL. */
static uint8_t *
copy(const uint8_t *bytes, size_t n)
{
	uint8_t *buffer;

	buffer = malloc(n == 0 ? 1 : n);
	if (buffer == NULL) {
		fprintf(stderr, "fuzz_admission: out of memory\n");
		abort();
	}
	if (bytes != NULL && n > 0)
		memcpy(buffer, bytes, n);
	else if (n > 0)
		memset(buffer, 0, n);
	return (buffer);
}

/*
 * What the interpreter will rely on, checked again on admitted code apart
 * from admission's own passes: every instruction start of a function
 * decodes, its instruction ends inside the function, every slot it names is
 * in the frame, a test-only instruction appears only in test code, the last
 * instruction cannot fall through, and every branch lands on a start of the
 * same function.
 */
static bool
walk_admitted(const smlm_code_t *code)
{
	smlm_function_t function;
	bool *starts;
	uint32_t id;
	bool ok;

	starts = calloc((size_t)smlm_code_length(code).raw + 1,
	    sizeof(*starts));
	if (starts == NULL) {
		fprintf(stderr, "fuzz_admission: out of memory\n");
		abort();
	}
	ok = true;
	for (id = 0; ok &&
	    smlm_code_function(code, smlm_function_id(id), &function); id++)
		ok = instructions_hold(code, &function, starts) &&
		    branches_land(code, &function, starts);
	free(starts);
	return (ok);
}

/* Every instruction of the function, marking its start in starts. */
static bool
instructions_hold(const smlm_code_t *code, const smlm_function_t *function,
    bool *starts)
{
	smlm_isa_opcode_info_t opcode;
	smlm_isa_flow_info_t flow;
	smlm_isa_form_info_t form;
	smlm_instr_t instr;
	uint32_t pc;

	for (pc = function->entry.raw; pc < function->end.raw;
	    pc += instr.units.raw) {
		if (!smlm_code_instr(code, smlm_code_units(pc), &instr) ||
		    instr.units.raw > function->end.raw - pc ||
		    !smlm_isa_opcode_lookup((uint8_t)instr.op, &opcode) ||
		    !smlm_isa_form_lookup(opcode.form, &form) ||
		    !smlm_isa_flow_lookup(opcode.flow, &flow))
			return (false);
		if ((form.slots_a > 0 &&
		    instr.a + form.slots_a - 1 > function->last_slot.raw) ||
		    (form.slots_b > 0 &&
		    instr.b + form.slots_b - 1 > function->last_slot.raw))
			return (false);
		if (opcode.test_only &&
		    smlm_code_role(code) != SMLM_ROLE_TEST)
			return (false);
		if (pc + instr.units.raw == function->end.raw &&
		    flow.falls_through)
			return (false);
		starts[pc] = true;
	}
	return (true);
}

/* Every branch of the function lands on one of its starts. */
static bool
branches_land(const smlm_code_t *code, const smlm_function_t *function,
    const bool *starts)
{
	smlm_isa_opcode_info_t opcode;
	smlm_isa_form_info_t form;
	smlm_instr_t instr;
	int64_t target;
	uint32_t pc;

	for (pc = function->entry.raw; pc < function->end.raw;
	    pc += instr.units.raw) {
		if (!smlm_code_instr(code, smlm_code_units(pc), &instr) ||
		    !smlm_isa_opcode_lookup((uint8_t)instr.op, &opcode) ||
		    !smlm_isa_form_lookup(opcode.form, &form))
			return (false);
		if (form.trailing != SMLM_ISA_TRAILING_S)
			continue;
		target = (int64_t)pc + instr.units.raw + instr.imm;
		if (target < function->entry.raw ||
		    target >= function->end.raw ||
		    !starts[target])
			return (false);
	}
	return (true);
}
