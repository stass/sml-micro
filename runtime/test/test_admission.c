/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Admission against its oracle: every vector of smlm_admission_vectors.h,
 * which tools/gen/vectors.rb writes from the programs of spec/isa and the
 * images of spec/image with the verdict each specification derives, gives
 * that verdict here.  The tests that need inputs no specification case
 * states (sections at an odd address, the bounds of 2^24 units and 65,536
 * functions, too little scratch) build them from the vectors or directly.
 *
 * Every input is copied into an allocation of exactly its size, so a read
 * past a section is a sanitizer report.
 *
 * Every admission here is made twice, without and with the advances of
 * block fuel charging (design section 9, "Admission derives the
 * advances"): both must give the same verdict, a refusal must leave the
 * storage of the advances as it was, and the advances of admitted code must
 * be those that summing the table's prices forward over each run gives.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "smlm_admission_vectors.h"
#include "unit.h"
#include "units.h"

#define	VECTOR_COUNT	(sizeof(smlm_vectors) / sizeof(smlm_vectors[0]))

/* The byte the storage of the advances holds before admission. */
#define	PATTERN		0xa5

/*
 * The outcome of one admission and what it wrote, with the copies of the
 * sections that admitted code borrows until release().
 */
typedef struct admission admission_t;

struct admission {
	smlm_code_storage_t		 storage;
	smlm_refusal_t			 refusal;
	const smlm_code_t		*code;
	uint8_t				*table;
	uint8_t				*code_bytes;
	smlm_admission_outcome_t	 outcome;
	/*
	 * The admission without advances is the one above.  The one with
	 * them gave the same verdict, and either wrote the advances the
	 * sections hold (admitted) or left the pattern (refused).
	 */
	bool				 modes_agree;
	/* The advances, when admitted and v is given; else NULL. */
	smlm_advance_t			*advances;
};

/* A copy of n bytes at offset bytes into an allocation of offset + n. */
static uint8_t *
copy_at(const uint8_t *bytes, size_t n, size_t offset)
{
	uint8_t *buffer;

	buffer = calloc(1, offset + n + (offset + n == 0));
	if (buffer == NULL) {
		fprintf(stderr, "test_admission: out of memory\n");
		exit(1);
	}
	if (n > 0)
		memcpy(buffer + offset, bytes, n);
	return (buffer);
}

static bool	refusal_is(const smlm_refusal_t *got,
    const smlm_refusal_t *want);

/* Whether every byte of the count entries at advances holds the pattern. */
static bool
untouched(const smlm_advance_t *advances, size_t count)
{
	const uint8_t *bytes = (const uint8_t *)advances;
	size_t i;

	for (i = 0; i < count * sizeof(*advances); i++)
		if (bytes[i] != PATTERN)
			return (false);
	return (true);
}

/*
 * Admits the sections, each in an allocation of its own placed offset bytes
 * in, with exactly the scratch they need, without advances and then with
 * them in an allocation of exactly their count.  The advances are kept in
 * out->advances for the caller to free, or freed when the code is refused.
 */
static void
admit_at(smlm_isa_role_t role, const uint8_t *table, size_t table_bytes,
    const uint8_t *code, size_t code_bytes, size_t offset,
    admission_t *out)
{
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	const smlm_code_t *with;
	uint8_t *code_copy, *scratch, *table_copy;
	size_t count, scratch_bytes;

	table_copy = copy_at(table, table_bytes, offset);
	code_copy = copy_at(code, code_bytes, offset);
	scratch_bytes = smlm_admission_scratch_bytes(code_bytes);
	/* An exact allocation: a write past the map is a sanitizer report. */
	scratch = malloc(scratch_bytes + (scratch_bytes == 0));
	if (scratch == NULL) {
		fprintf(stderr, "test_admission: out of memory\n");
		exit(1);
	}
	sections = (smlm_sections_t){
		.table = table_copy + offset,
		.code = code_copy + offset,
		.table_bytes = table_bytes,
		.code_bytes = code_bytes,
	};
	out->code = NULL;
	out->table = table_copy;
	out->code_bytes = code_copy;
	out->outcome = smlm_admit(role, &sections, scratch, scratch_bytes,
	    NULL, 0, &out->storage, &out->code, &out->refusal);

	count = smlm_admission_advance_count(code_bytes);
	out->advances = malloc(count * sizeof(*out->advances) + (count == 0));
	if (out->advances == NULL) {
		fprintf(stderr, "test_admission: out of memory\n");
		exit(1);
	}
	memset(out->advances, PATTERN, count * sizeof(*out->advances));
	with = NULL;
	refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_FORM };
	outcome = smlm_admit(role, &sections, scratch, scratch_bytes,
	    out->advances, count, &storage, &with, &refusal);
	free(scratch);
	out->modes_agree = outcome == out->outcome;
	if (outcome == SMLM_ADMITTED)
		out->modes_agree = out->modes_agree &&
		    smlm_code_advances(with) == out->advances &&
		    smlm_code_advances(out->code) == NULL;
	else {
		out->modes_agree = out->modes_agree &&
		    untouched(out->advances, count) &&
		    (outcome != SMLM_REFUSED ||
		    refusal_is(&refusal, &out->refusal));
		free(out->advances);
		out->advances = NULL;
	}
}

/* Ends the loan of the sections: the admitted code is not used again. */
static void
release(admission_t *a)
{
	free(a->advances);
	free(a->code_bytes);
	free(a->table);
}

/*
 * The price of op from the generated tables, and whether it is plain.  The
 * slice prices every step by its table cost, so every step can end a run.
 */
static uint32_t
price(smlm_isa_opcode_t op, bool *plain)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	*plain = smlm_plain(op);
	return ((uint32_t)info.cost);
}

/*
 * Whether the advances of admitted code are those of the vector's
 * instructions: at each start, the prices of the steps from there up to and
 * including the first that is not plain, summed forward, or zero when the
 * sum is past what an entry holds; zero at every other unit.  The forward
 * sum is a second derivation, independent of admission's backward pass.
 */
static bool
advances_are(const smlm_advance_t *advances, const smlm_vector_t *v)
{
	uint32_t pc, sum, want;
	size_t m, n;
	bool plain;

	n = 0;
	for (pc = 0; pc < v->code_bytes / SMLM_ISA_CODE_UNIT_BYTES; pc++) {
		want = 0;
		if (n < v->instr_count && v->instrs[n].pc == pc) {
			sum = 0;
			plain = true;
			for (m = n; m < v->instr_count && plain; m++)
				sum += price(v->instrs[m].instr.op, &plain);
			want = sum <= SMLM_ADVANCE_MAX ? sum : 0;
			n++;
		}
		if (advances[pc] != want)
			return (false);
	}
	return (true);
}

static void
admit_vector(const smlm_vector_t *v, size_t offset, admission_t *out)
{
	admit_at(v->role, v->table, v->table_bytes, v->code, v->code_bytes,
	    offset, out);
}

static const smlm_vector_t *
vector_named(const char *name)
{
	size_t i;

	for (i = 0; i < VECTOR_COUNT; i++)
		if (strcmp(smlm_vectors[i].name, name) == 0)
			return (&smlm_vectors[i]);
	fprintf(stderr, "test_admission: no vector %s\n", name);
	exit(1);
}

static bool
refusal_is(const smlm_refusal_t *got, const smlm_refusal_t *want)
{
	if (got->kind != want->kind)
		return (false);
	switch (want->kind) {
	case SMLM_REFUSAL_FORM:
		return (got->form.rule == want->form.rule &&
		    got->form.names_function ==
		    want->form.names_function &&
		    got->form.function.raw == want->form.function.raw);
	case SMLM_REFUSAL_INSTRUCTION:
		return (got->instruction.rule ==
		    want->instruction.rule &&
		    got->instruction.function.raw ==
		    want->instruction.function.raw &&
		    got->instruction.pc.raw == want->instruction.pc.raw);
	default:
		return (false);
	}
}

/*
 * Whether the instructions of admitted code, walked from each function's
 * entry by their lengths, are the vector's: the same starts and the same
 * normal forms.  The walk stops at each function's end.
 */
static bool
instrs_are(const smlm_code_t *code, const smlm_vector_t *v)
{
	smlm_function_t function;
	smlm_instr_t instr;
	const smlm_vector_instr_t *want;
	uint32_t id, pc;
	size_t n;

	n = 0;
	for (id = 0; smlm_code_function(code, smlm_function_id(id), &function);
	    id++) {
		for (pc = function.entry.raw; pc < function.end.raw;
		    pc += instr.units.raw) {
			if (n == v->instr_count ||
			    !smlm_code_instr(code, smlm_code_units(pc), &instr))
				return (false);
			want = &v->instrs[n++];
			if (want->pc != pc || want->instr.op != instr.op ||
			    want->instr.a != instr.a ||
			    want->instr.b != instr.b ||
			    want->instr.imm != instr.imm ||
			    want->instr.units.raw != instr.units.raw)
				return (false);
		}
	}
	return (n == v->instr_count);
}

/* Whether admission of v at offset gives the verdict of its specification. */
static bool
verdict_holds(const smlm_vector_t *v, size_t offset)
{
	admission_t a;
	bool holds;

	admit_vector(v, offset, &a);
	switch (v->verdict) {
	case SMLM_VECTOR_ADMITTED:
		holds = a.outcome == SMLM_ADMITTED &&
		    smlm_code_role(a.code) == v->role &&
		    smlm_code_length(a.code).raw * SMLM_ISA_CODE_UNIT_BYTES ==
		    v->code_bytes && instrs_are(a.code, v) &&
		    advances_are(a.advances, v);
		break;
	case SMLM_VECTOR_REFUSED:
		holds = a.outcome == SMLM_REFUSED &&
		    refusal_is(&a.refusal, &v->refusal);
		break;
	case SMLM_VECTOR_WELL_FORMED:
		holds = a.outcome == SMLM_ADMITTED ||
		    (a.outcome == SMLM_REFUSED &&
		    a.refusal.kind == SMLM_REFUSAL_INSTRUCTION);
		break;
	default:
		holds = false;
		break;
	}
	holds = holds && a.modes_agree;
	release(&a);
	return (holds);
}

/*
 * Every program and image of the specifications: valid cases admitted with
 * the specification's instruction starts, refused ones with exactly its
 * first refusal, function and PC.
 */
static void
test_vectors(smlm_unit_t *unit)
{
	size_t i;

	for (i = 0; i < VECTOR_COUNT; i++)
		if (!verdict_holds(&smlm_vectors[i], 0))
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    smlm_vectors[i].name);
}

/*
 * Every rule of spec/isa's reason and of spec/image's form_rule refuses at
 * least one vector, so each has a forbidden sample; each sample is one edit
 * of a case that test_vectors admits.
 */
static void
test_every_rule_has_a_sample(smlm_unit_t *unit)
{
	bool form[SMLM_IMAGE_FORM_RULE_COUNT + 1] = { false };
	bool instruction[SMLM_ISA_REASON_COUNT + 1] = { false };
	const smlm_refusal_t *r;
	size_t i;

	for (i = 0; i < VECTOR_COUNT; i++) {
		if (smlm_vectors[i].verdict != SMLM_VECTOR_REFUSED)
			continue;
		r = &smlm_vectors[i].refusal;
		if (r->kind == SMLM_REFUSAL_FORM &&
		    r->form.rule <= SMLM_IMAGE_FORM_RULE_COUNT)
			form[r->form.rule] = true;
		if (r->kind == SMLM_REFUSAL_INSTRUCTION &&
		    r->instruction.rule <= SMLM_ISA_REASON_COUNT)
			instruction[r->instruction.rule] = true;
	}
	for (i = 1; i <= SMLM_IMAGE_FORM_RULE_COUNT; i++)
		SMLM_CHECK(unit, form[i]);
	for (i = 1; i <= SMLM_ISA_REASON_COUNT; i++)
		SMLM_CHECK(unit, instruction[i]);
}

/*
 * The sections need no alignment: the golden program at an odd address is
 * admitted as at an even one.  Seed: the same bytes with unit 0's two bytes
 * swapped are refused at PC 0, so the bytes were read where they lie.
 */
static void
test_sections_at_any_address(smlm_unit_t *unit)
{
	SMLM_CHECK(unit, verdict_holds(vector_named("isa/golden/golden"), 1));
	SMLM_CHECK(unit, verdict_holds(vector_named("isa/golden/golden"), 3));
	SMLM_CHECK(unit, verdict_holds(
	    vector_named("isa/sample/golden_unit_0_swapped"), 1));
}

/*
 * One byte of scratch less than the map needs is an error, not a verdict,
 * even for code that breaks a rule; exactly enough gives the verdict.
 */
static void
test_scratch_too_small(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = vector_named("isa/golden/golden");
	const smlm_vector_t *alone = vector_named("isa/refusals/add_alone");
	smlm_refusal_t untouched = { .kind = SMLM_REFUSAL_FORM };
	smlm_code_storage_t storage;
	smlm_sections_t sections;
	const smlm_code_t *code = NULL;
	uint8_t scratch[2];
	size_t need;

	need = smlm_admission_scratch_bytes(golden->code_bytes);
	SMLM_CHECK(unit, need == 2);
	sections = (smlm_sections_t){
		.table = golden->table, .table_bytes = golden->table_bytes,
		.code = golden->code, .code_bytes = golden->code_bytes,
	};
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    need - 1, NULL, 0, &storage, &code, &untouched),
	    SMLM_SCRATCH_TOO_SMALL);
	SMLM_CHECK(unit, code == NULL);
	SMLM_CHECK_EQ(unit, untouched.kind, SMLM_REFUSAL_FORM);
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    need, NULL, 0, &storage, &code, &untouched), SMLM_ADMITTED);

	/* 0310 alone, with no scratch: the error, not runs_off_end. */
	sections = (smlm_sections_t){
		.table = alone->table, .table_bytes = alone->table_bytes,
		.code = alone->code, .code_bytes = alone->code_bytes,
	};
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, NULL, 0,
	    NULL, 0, &storage, &code, &untouched), SMLM_SCRATCH_TOO_SMALL);
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    1, NULL, 0, &storage, &code, &untouched), SMLM_REFUSED);
	SMLM_CHECK(unit, refusal_is(&untouched, &alone->refusal));
}

/*
 * Storage for the advances one entry short of a unit for each code unit is
 * an error of the call, not a verdict, even for code that breaks a rule,
 * and writes nothing; enough gives the verdict.  Too little scratch is
 * reported first.
 */
static void
test_advances_too_small(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = vector_named("isa/golden/golden");
	const smlm_vector_t *alone = vector_named("isa/refusals/add_alone");
	smlm_refusal_t refusal = { .kind = SMLM_REFUSAL_FORM };
	smlm_code_storage_t storage;
	smlm_sections_t sections;
	const smlm_code_t *code = NULL;
	smlm_advance_t advances[11];
	uint8_t scratch[2];
	size_t need;

	need = smlm_admission_advance_count(golden->code_bytes);
	SMLM_CHECK(unit, need == 11);
	sections = (smlm_sections_t){
		.table = golden->table, .table_bytes = golden->table_bytes,
		.code = golden->code, .code_bytes = golden->code_bytes,
	};
	memset(advances, PATTERN, sizeof(advances));
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    sizeof(scratch), advances, need - 1, &storage, &code, &refusal),
	    SMLM_ADVANCES_TOO_SMALL);
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    1, advances, need - 1, &storage, &code, &refusal),
	    SMLM_SCRATCH_TOO_SMALL);
	SMLM_CHECK(unit, code == NULL && refusal.kind == SMLM_REFUSAL_FORM &&
	    untouched(advances, need));
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    sizeof(scratch), advances, need, &storage, &code, &refusal),
	    SMLM_ADMITTED);

	sections = (smlm_sections_t){
		.table = alone->table, .table_bytes = alone->table_bytes,
		.code = alone->code, .code_bytes = alone->code_bytes,
	};
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    sizeof(scratch), NULL, 0, &storage, &code, &refusal),
	    SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    sizeof(scratch), advances, 0, &storage, &code, &refusal),
	    SMLM_ADVANCES_TOO_SMALL);
}

/*
 * The advances of the golden program (design section 9, "Runs and
 * advances"): 6, 5, 4, 3, 2, 1 and 1 at PCs 0, 2, 4, 6, 7, 8 and 10, and
 * zero at the trailing units.
 */
static void
test_golden_advances(smlm_unit_t *unit)
{
	static const smlm_advance_t want[11] = {
		6, 0, 5, 0, 4, 0, 3, 2, 1, 0, 1,
	};
	admission_t a;
	size_t pc;

	admit_vector(vector_named("isa/golden/golden"), 0, &a);
	SMLM_CHECK(unit, a.outcome == SMLM_ADMITTED && a.modes_agree);
	for (pc = 0; pc < 11; pc++)
		if (a.advances[pc] != want[pc])
			break;
	release(&a);
	SMLM_CHECK(unit, pc == 11);
}

/*
 * Code refused at its last function leaves the storage of the advances as
 * it was (design section 9, "Tests"): function 0 is HALT 0, admitted, and
 * function 1 is ADD alone, which runs off its end.  Advances derived for
 * each function as it is admitted would have written function 0's.
 */
static void
test_refusal_writes_no_advances(smlm_unit_t *unit)
{
	smlm_image_word_field_info_t entry = { .width = 0 };
	smlm_isa_word_field_info_t op = { .width = 0 };
	admission_t a;
	uint8_t code[4], table[8];
	uint32_t units[2], word;
	size_t i;

	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_ENTRY,
	    &entry);
	(void)smlm_isa_word_field_lookup(SMLM_ISA_WORD_FIELD_OP, &op);
	units[0] = (uint32_t)SMLM_ISA_OPCODE_HALT << op.shift;
	units[1] = (uint32_t)SMLM_ISA_OPCODE_ADD << op.shift;
	for (i = 0; i < 2; i++) {
		code[2 * i] = (uint8_t)units[i];
		code[2 * i + 1] = (uint8_t)(units[i] >> 8);
		word = (uint32_t)i << entry.shift;
		table[4 * i] = (uint8_t)word;
		table[4 * i + 1] = (uint8_t)(word >> 8);
		table[4 * i + 2] = (uint8_t)(word >> 16);
		table[4 * i + 3] = (uint8_t)(word >> 24);
	}
	admit_at(SMLM_ISA_ROLE_TEST, table, sizeof(table), code, sizeof(code),
	    0, &a);
	SMLM_CHECK(unit, a.outcome == SMLM_REFUSED &&
	    a.refusal.kind == SMLM_REFUSAL_INSTRUCTION &&
	    a.refusal.instruction.rule == SMLM_ISA_REASON_RUNS_OFF_END &&
	    a.refusal.instruction.function.raw == 1);
	SMLM_CHECK(unit, a.modes_agree);
	release(&a);
}

/*
 * A branch whose target lies below unit 0 is refused (design section 9,
 * "Execution contract"; load.h): the golden program's JNZ at PC 8 ends at
 * 10, and a delta of -11 (unit FFF5) gives -1, which the target's sum
 * modulo 2^32 wraps beyond every function's end, where the bound refuses
 * it before the map of starts is read.
 */
static void
test_branch_below_zero(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = vector_named("isa/golden/golden");
	admission_t a;
	uint8_t code[64];

	SMLM_CHECK(unit, golden->code_bytes <= sizeof(code) &&
	    golden->code_bytes >= 20);
	if (golden->code_bytes > sizeof(code) || golden->code_bytes < 20)
		return;
	memcpy(code, golden->code, golden->code_bytes);
	code[18] = 0xF5;
	code[19] = 0xFF;
	admit_at(SMLM_ISA_ROLE_TEST, golden->table, golden->table_bytes, code,
	    golden->code_bytes, 0, &a);
	release(&a);
	SMLM_CHECK(unit, a.outcome == SMLM_REFUSED &&
	    a.refusal.kind == SMLM_REFUSAL_INSTRUCTION &&
	    a.refusal.instruction.rule ==
	    SMLM_ISA_REASON_BRANCH_TARGET_NOT_START &&
	    a.refusal.instruction.pc.raw == 8);
}

/*
 * A function table of the given entries over zeroed code of the given
 * count of units, every last slot 0, admitted in the test role.
 */
static void
admit_entries(uint32_t functions, uint32_t step, size_t units,
    admission_t *out)
{
	smlm_image_word_field_info_t entry = { .width = 0 };
	smlm_image_word_info_t word = { .bytes = 0 };
	uint8_t *code, *table;
	uint32_t f, i, value;

	if (!smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word) ||
	    !smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_ENTRY,
	    &entry)) {
		fprintf(stderr, "test_admission: no function word\n");
		exit(1);
	}
	table = calloc((size_t)functions + 1, word.bytes);
	code = calloc(units + 1, SMLM_ISA_CODE_UNIT_BYTES);
	if (table == NULL || code == NULL) {
		fprintf(stderr, "test_admission: out of memory\n");
		exit(1);
	}
	for (f = 0; f < functions; f++) {
		value = f * step << entry.shift;
		for (i = 0; i < word.bytes; i++)
			table[(size_t)f * word.bytes + i] =
			    (uint8_t)(value >> 8 * i);
	}
	admit_at(SMLM_ISA_ROLE_TEST, table, (size_t)functions * word.bytes,
	    code, units * SMLM_ISA_CODE_UNIT_BYTES, 0, out);
	release(out);
	free(code);
	free(table);
}

/*
 * The bounds on the two sections, which need inputs larger than any case.
 * 2^24 units of NOPs in one function: the form admits them, and the last
 * NOP falls through.  One unit more: code_section_size.  65,536 functions
 * of one NOP each: function 0 is the first refused, at PC 0.  One word
 * more, whose count does not fit 16 bits: function_table_size.
 */
static void
test_bounds(smlm_unit_t *unit)
{
	admission_t a;

	admit_entries(1, 0, SMLM_IMAGE_MAX_CODE_UNITS, &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_INSTRUCTION);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.rule,
	    SMLM_ISA_REASON_RUNS_OFF_END);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.pc.raw,
	    SMLM_IMAGE_MAX_CODE_UNITS - 1);

	/* Refused by its size alone, it needs no scratch for its map. */
	SMLM_CHECK(unit, smlm_admission_scratch_bytes(
	    (SMLM_IMAGE_MAX_CODE_UNITS + 1) * SMLM_ISA_CODE_UNIT_BYTES) == 0);
	admit_entries(1, 0, SMLM_IMAGE_MAX_CODE_UNITS + 1, &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_FORM);
	SMLM_CHECK_EQ(unit, a.refusal.form.rule,
	    SMLM_IMAGE_FORM_RULE_CODE_SECTION_SIZE);

	admit_entries(SMLM_IMAGE_MAX_FUNCTIONS, 1, SMLM_IMAGE_MAX_FUNCTIONS,
	    &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_INSTRUCTION);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.function.raw, 0);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.pc.raw, 0);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.rule,
	    SMLM_ISA_REASON_RUNS_OFF_END);

	admit_entries(SMLM_IMAGE_MAX_FUNCTIONS + 1, 1,
	    SMLM_IMAGE_MAX_FUNCTIONS + 1, &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_FORM);
	SMLM_CHECK_EQ(unit, a.refusal.form.rule,
	    SMLM_IMAGE_FORM_RULE_FUNCTION_TABLE_SIZE);
}

/*
 * Test-only instructions are admitted in the test role alone: a role that
 * names neither role is the app role, which is refused them, and admitted
 * code without them holds the app role.
 */
static void
test_role_fails_closed(smlm_unit_t *unit)
{
	const smlm_vector_t *halt = vector_named("isa/refusals/add_halt");
	const smlm_vector_t *jumps = vector_named("isa/sample/jmps_app");
	smlm_isa_role_t role;
	admission_t a;

	admit_at((smlm_isa_role_t)0, halt->table, halt->table_bytes, halt->code,
	    halt->code_bytes, 0, &a);
	release(&a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_INSTRUCTION);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.rule,
	    SMLM_ISA_REASON_TEST_ONLY_IN_APP);

	admit_at((smlm_isa_role_t)0, jumps->table, jumps->table_bytes,
	    jumps->code, jumps->code_bytes, 0, &a);
	role = a.outcome == SMLM_ADMITTED ? smlm_code_role(a.code) :
	    SMLM_ISA_ROLE_TEST;
	release(&a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_ADMITTED);
	SMLM_CHECK_EQ(unit, role, SMLM_ISA_ROLE_APP);
}

/* What admitted code answers about itself, and where it says no. */
static void
test_code_queries(smlm_unit_t *unit)
{
	const smlm_vector_t *v = vector_named("isa/two/two");
	smlm_function_t function;
	smlm_instr_t instr;
	admission_t a;

	admit_vector(v, 0, &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_ADMITTED);
	SMLM_CHECK_EQ(unit, smlm_code_role(a.code), SMLM_ISA_ROLE_TEST);
	SMLM_CHECK_EQ(unit, smlm_code_length(a.code).raw, 6);
	SMLM_CHECK_EQ(unit, smlm_code_function_count(a.code), 2);
	SMLM_CHECK(unit, smlm_code_function(a.code, smlm_function_id(1),
	    &function));
	SMLM_CHECK_EQ(unit, function.entry.raw, 3);
	SMLM_CHECK_EQ(unit, function.end.raw, 6);
	SMLM_CHECK_EQ(unit, function.last_slot.raw, 1);
	SMLM_CHECK(unit, !smlm_code_function(a.code, smlm_function_id(2),
	    &function));
	SMLM_CHECK(unit, smlm_code_instr(a.code, smlm_code_units(4), &instr));
	SMLM_CHECK_EQ(unit, instr.op, SMLM_ISA_OPCODE_JMP);
	SMLM_CHECK_EQ(unit, instr.imm, -3);
	/*
	 * Unit 5, the JMP's trailing unit FFFD, read as an instruction is a
	 * prefix at the end of the code; past the code there is none.
	 */
	SMLM_CHECK(unit, !smlm_code_instr(a.code, smlm_code_units(5), &instr));
	SMLM_CHECK(unit, !smlm_code_instr(a.code, smlm_code_units(6), &instr));
	release(&a);
}

/*
 * A copy of admitted code is the same code: the same answers to every
 * query, wherever it is written.  Its storage may be the original's, and
 * the original's storage may be cleared once the copy is made.
 */
static void
test_code_copy(smlm_unit_t *unit)
{
	const smlm_code_t *copy;
	smlm_code_storage_t storage;
	smlm_function_t function;
	smlm_instr_t instr;
	admission_t a;

	admit_vector(vector_named("isa/two/two"), 0, &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_ADMITTED);
	copy = smlm_code_copy(a.code, &storage);
	memset(&a.storage, 0, sizeof(a.storage));
	SMLM_CHECK_EQ(unit, smlm_code_role(copy), SMLM_ISA_ROLE_TEST);
	SMLM_CHECK_EQ(unit, smlm_code_length(copy).raw, 6);
	SMLM_CHECK_EQ(unit, smlm_code_function_count(copy), 2);
	SMLM_CHECK(unit, smlm_code_function(copy, smlm_function_id(1),
	    &function));
	SMLM_CHECK_EQ(unit, function.entry.raw, 3);
	SMLM_CHECK_EQ(unit, function.last_slot.raw, 1);
	SMLM_CHECK(unit, smlm_code_instr(copy, smlm_code_units(4), &instr));
	SMLM_CHECK_EQ(unit, instr.op, SMLM_ISA_OPCODE_JMP);

	copy = smlm_code_copy(copy, &storage);
	SMLM_CHECK_EQ(unit, smlm_code_length(copy).raw, 6);
	SMLM_CHECK_EQ(unit, smlm_code_function_count(copy), 2);
	release(&a);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_every_rule_has_a_sample),
	SMLM_UNIT_CASE(test_sections_at_any_address),
	SMLM_UNIT_CASE(test_scratch_too_small),
	SMLM_UNIT_CASE(test_advances_too_small),
	SMLM_UNIT_CASE(test_golden_advances),
	SMLM_UNIT_CASE(test_refusal_writes_no_advances),
	SMLM_UNIT_CASE(test_branch_below_zero),
	SMLM_UNIT_CASE(test_bounds),
	SMLM_UNIT_CASE(test_role_fails_closed),
	SMLM_UNIT_CASE(test_code_queries),
	SMLM_UNIT_CASE(test_code_copy),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
