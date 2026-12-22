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
 * block fuel charging: both must give the same verdict, a refusal must leave
 * the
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
#include "instr.h"
#include "unit.h"
#include "units.h"
#include "vectors.h"

#define	VECTOR_COUNT	(sizeof(smlm_vectors) / sizeof(smlm_vectors[0]))
#define	SHAPED_PROGRAM_COUNT \
	(sizeof(smlm_shaped_programs) / sizeof(smlm_shaped_programs[0]))
#define	SHAPE_VECTOR_COUNT \
	(sizeof(smlm_shape_vectors) / sizeof(smlm_shape_vectors[0]))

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
	uint8_t				*shapes;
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

	buffer = smlm_unit_alloc(offset + n);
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
    const uint8_t *code, size_t code_bytes, const uint8_t *shapes,
    size_t shapes_bytes, size_t offset, admission_t *out)
{
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	const smlm_code_t *with;
	uint8_t *code_copy, *scratch, *shapes_copy, *table_copy;
	size_t count, scratch_bytes;

	table_copy = copy_at(table, table_bytes, offset);
	code_copy = copy_at(code, code_bytes, offset);
	shapes_copy = copy_at(shapes, shapes_bytes, offset);
	scratch_bytes = smlm_admission_scratch_bytes(code_bytes);
	/*
	 * An exact allocation: an access past the map is a sanitizer report.
	 * Every bit set before each admission marks every unit a start, so a
	 * map admission did not clear admits a branch into an instruction.
	 */
	scratch = smlm_unit_alloc(scratch_bytes);
	memset(scratch, 0xFF, scratch_bytes);
	sections = (smlm_sections_t){
		.table = table_copy + offset,
		.code = code_copy + offset,
		.table_bytes = table_bytes,
		.code_bytes = code_bytes,
		.shapes = shapes_copy + offset,
		.shapes_bytes = shapes_bytes,
	};
	out->code = NULL;
	out->shapes = shapes_copy;
	out->table = table_copy;
	out->code_bytes = code_copy;
	out->outcome = smlm_admit(role, &sections, scratch, scratch_bytes,
	    NULL, 0, &out->storage, &out->code, &out->refusal);

	count = smlm_admission_advance_count(code_bytes);
	out->advances = smlm_unit_alloc(count * sizeof(*out->advances));
	memset(out->advances, PATTERN, count * sizeof(*out->advances));
	with = NULL;
	refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_FORM };
	memset(scratch, 0xFF, scratch_bytes);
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
	free(a->shapes);
	free(a->table);
}

/*
 * The price of a step of op whose B is b and whose trailing unit is imm,
 * from the generated tables and the shape table of code, and whether it is
 * plain: the row's cost, plus b where the price counts it, plus the words
 * of a created object with its header up to the creation chunk, or the
 * whole chunk for an array, whose length a slot gives, or one element's
 * slots for an element row, a packed element one, computed here apart from
 * smlm_price().  code is
 * NULL for a row priced without a shape.
 */
static uint32_t
price(const smlm_code_t *code, smlm_isa_opcode_t op, uint32_t b,
    int32_t imm, bool *plain)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };
	smlm_shape_t shape = { .slots = 0 };
	uint32_t words;

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	*plain = smlm_plain(op);
	if (info.pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT)
		return ((uint32_t)info.cost + b);
	if (info.pricing == SMLM_ISA_PRICING_CREATION) {
		if (code == NULL || !smlm_code_shape(code,
		    smlm_shape_id((uint32_t)imm), &shape))
			return (UINT32_MAX);
		words = shape.slots + 1;
		if (words > SMLM_ISA_CREATION_CHUNK ||
		    shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY)
			words = SMLM_ISA_CREATION_CHUNK;
		return ((uint32_t)info.cost + words);
	}
	if (info.pricing == SMLM_ISA_PRICING_ELEMENT) {
		if (code == NULL || !smlm_code_shape(code,
		    smlm_shape_id((uint32_t)imm), &shape) ||
		    (shape.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR &&
		    !smlm_code_shape(code, smlm_shape_id(shape.link), &shape)))
			return (UINT32_MAX);
		return ((uint32_t)info.cost + (shape.width > 0 ? 1 : shape.slots));
	}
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
advances_are(const smlm_code_t *code, const smlm_advance_t *advances,
    const smlm_vector_t *v)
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
				sum += price(code, v->instrs[m].op,
				    v->instrs[m].b, v->instrs[m].imm, &plain);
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
	    v->shapes, v->shapes_bytes, offset, out);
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
	case SMLM_REFUSAL_CONSTANT:
		return (got->constant.rule == want->constant.rule &&
		    got->constant.names_constant ==
		    want->constant.names_constant &&
		    got->constant.offset == want->constant.offset);
	case SMLM_REFUSAL_ROOT_MAP:
		return (got->root_map.rule == want->root_map.rule &&
		    got->root_map.names_entry == want->root_map.names_entry &&
		    got->root_map.entry == want->root_map.entry);
	case SMLM_REFUSAL_CLASS_TABLE:
		return (got->class_table.rule == want->class_table.rule &&
		    got->class_table.names_class ==
		    want->class_table.names_class &&
		    got->class_table.class_index ==
		    want->class_table.class_index);
	case SMLM_REFUSAL_CLASS:
		return (got->class.rule == want->class.rule &&
		    got->class.class_index == want->class.class_index);
	case SMLM_REFUSAL_SHAPE:
		return (got->shape.rule == want->shape.rule &&
		    got->shape.names_shape == want->shape.names_shape &&
		    got->shape.shape.raw == want->shape.shape.raw);
	default:
		return (false);
	}
}

/*
 * Whether the instructions of admitted code, read as the runtime reads them
 * (instr.h) and walked from each function's entry by their lengths, are
 * the vector's: the same starts and the same normal forms.  The walk stops
 * at each function's end.
 */
static bool
instrs_are(const smlm_code_t *code, const smlm_vector_t *v)
{
	smlm_function_t function;
	smlm_test_instr_t instr;
	const smlm_vector_instr_t *want;
	uint32_t id, pc;
	size_t n;

	n = 0;
	for (id = 0; smlm_code_function(code, smlm_function_id(id), &function);
	    id++) {
		for (pc = function.entry.raw; pc < function.end.raw;
		    pc += instr.units) {
			if (n == v->instr_count ||
			    !smlm_test_instr_at(code, pc, &instr))
				return (false);
			want = &v->instrs[n++];
			if (want->pc != pc ||
			    want->op != instr.opcode.number ||
			    want->a != instr.a || want->b != instr.b ||
			    want->imm != instr.imm ||
			    want->units != instr.units)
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
		    advances_are(a.code, a.advances, v);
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
 * first refusal, function and PC.  test_fuzz_admission runs the same
 * vectors through the fuzz target and checks that their refusals reach
 * every rule, so each rule has a forbidden sample.
 *
 * The sample g3_halt is refused at function 1, its last, after function 0
 * passed: it shows that code refused at its last function leaves the
 * advances as they were (admit_at()), and the
 * test checks it is still refused there.  The sample wide_past_code
 * branches to unit 8 of eight, just past the bits of a one-byte map: with
 * the bound on a function's end dropped from admission's branch check, the
 * map is read a byte past its allocation, which the sanitizer build
 * reports.  The scratch is lent with every bit set (admit_at()), so a map
 * that admission did not clear admits golden_into_li's branch into LI.
 */
static void
test_vectors(smlm_unit_t *unit)
{
	const smlm_vector_t *g3 = smlm_vector_named("isa/sample/g3_halt");
	smlm_image_word_info_t word = { .bytes = 0 };
	size_t i;

	for (i = 0; i < VECTOR_COUNT; i++)
		if (!verdict_holds(&smlm_vectors[i], 0))
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    smlm_vectors[i].name);
	/* With a shape section, at an even and at an odd address. */
	for (i = 0; i < SHAPED_PROGRAM_COUNT; i++)
		if (!verdict_holds(&smlm_shaped_programs[i], 0) ||
		    !verdict_holds(&smlm_shaped_programs[i], 1))
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    smlm_shaped_programs[i].name);
	/* Two function words: function 1 is the last. */
	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word);
	SMLM_CHECK(unit, g3->table_bytes == 2 * (size_t)word.bytes);
	SMLM_CHECK(unit, g3->verdict == SMLM_VECTOR_REFUSED &&
	    g3->refusal.kind == SMLM_REFUSAL_INSTRUCTION &&
	    g3->refusal.instruction.function.raw == 1);
}

/*
 * The sections need no alignment: the golden program at an odd address is
 * admitted as at an even one.  Seed: the same bytes with unit 0's two bytes
 * swapped are refused at PC 0, so the bytes were read where they lie.
 */
static void
test_sections_at_any_address(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = smlm_vector_named("isa/golden/golden");

	SMLM_CHECK(unit, verdict_holds(golden, 1));
	SMLM_CHECK(unit, verdict_holds(golden, 3));
	SMLM_CHECK(unit, verdict_holds(
	    smlm_vector_named("isa/sample/golden_unit_0_swapped"), 1));
}

/*
 * One byte of scratch less than the map needs is an error, not a verdict,
 * even for code that breaks a rule; exactly enough gives the verdict.
 */
static void
test_scratch_too_small(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = smlm_vector_named("isa/golden/golden");
	const smlm_vector_t *alone =
	    smlm_vector_named("isa/refusals/add_alone");
	smlm_refusal_t untouched = { .kind = SMLM_REFUSAL_FORM };
	smlm_code_storage_t storage;
	smlm_sections_t sections;
	const smlm_code_t *code = NULL;
	uint8_t scratch[2] = { 0xFF, 0xFF };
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
	const smlm_vector_t *golden = smlm_vector_named("isa/golden/golden");
	const smlm_vector_t *alone =
	    smlm_vector_named("isa/refusals/add_alone");
	smlm_refusal_t refusal = { .kind = SMLM_REFUSAL_FORM };
	smlm_code_storage_t storage;
	smlm_sections_t sections;
	const smlm_code_t *code = NULL;
	smlm_advance_t advances[11];
	uint8_t scratch[2] = { 0xFF, 0xFF };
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
 * The advances of the golden program: 6, 5, 4, 3, 2, 1 and 1 at PCs 0, 2, 4,
 * 6, 7, 8 and 10, and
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

	admit_vector(smlm_vector_named("isa/golden/golden"), 0, &a);
	SMLM_CHECK(unit, a.outcome == SMLM_ADMITTED && a.modes_agree);
	for (pc = 0; pc < 11; pc++)
		if (a.advances[pc] != want[pc])
			break;
	release(&a);
	SMLM_CHECK(unit, pc == 11);
}

/*
 * The units admit_run() places ahead of its long run: two NOPs and a YIELD,
 * which is not plain and goes on to the next instruction, so it ends a
 * short run of its own and the long run begins after it.
 */
#define	RUN_LEAD	3

/* Writes one code unit holding the opcode op at pc. */
static void
put_op(uint8_t *code, size_t pc, smlm_isa_opcode_t op, uint32_t shift)
{
	uint32_t unit = (uint32_t)op << shift;

	code[pc * SMLM_ISA_CODE_UNIT_BYTES] = (uint8_t)unit;
	code[pc * SMLM_ISA_CODE_UNIT_BYTES + 1] = (uint8_t)(unit >> 8);
}

/*
 * One function of the given count of units, every last slot 0, admitted in
 * the test role: NOP, NOP and YIELD, then NOPs up to a HALT in its last
 * unit.  Two runs: one of RUN_LEAD units and one of the rest.
 */
static void
admit_run(size_t units, admission_t *out)
{
	smlm_isa_word_field_info_t op = { .width = 0 };
	smlm_image_word_info_t word = { .bytes = 0 };
	uint8_t *code, *table;

	if (!smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word) ||
	    !smlm_isa_word_field_lookup(SMLM_ISA_WORD_FIELD_OP, &op)) {
		fprintf(stderr, "test_admission: no function word or opcode\n");
		exit(1);
	}
	/* Zeroed: entry 0 and last slot 0; a code unit of zero is a NOP. */
	table = smlm_unit_alloc(word.bytes);
	code = smlm_unit_alloc(units * SMLM_ISA_CODE_UNIT_BYTES);
	put_op(code, RUN_LEAD - 1, SMLM_ISA_OPCODE_YIELD, op.shift);
	put_op(code, units - 1, SMLM_ISA_OPCODE_HALT, op.shift);
	admit_at(SMLM_ISA_ROLE_TEST, table, word.bytes, code,
	    units * SMLM_ISA_CODE_UNIT_BYTES, NULL, 0, 0, out);
	free(code);
	free(table);
}

/*
 * The price of a step of op with B 0 from the generated tables; plainness
 * is not asked.
 */
static uint64_t
price_of(smlm_isa_opcode_t op)
{
	bool plain;

	return (price(NULL, op, 0, 0, &plain));
}

/*
 * Whether the advances of admit_run()'s code of the given count of units
 * are the sums of the prices from each unit to the end of its run, where
 * an entry holds them, and zero at every unit whose sum it does not hold:
 * the sum at a unit contains the
 * sum at every later unit of its run, and no entry is cut down.  Each sum
 * is counted from the run's shape, apart from admission's backward walk.
 */
static bool
run_advances_are(const smlm_advance_t *advances, size_t units)
{
	uint64_t sum;
	size_t pc;

	for (pc = 0; pc < units; pc++) {
		if (pc < RUN_LEAD)
			sum = (RUN_LEAD - 1 - pc) * price_of(SMLM_ISA_OPCODE_NOP) +
			    price_of(SMLM_ISA_OPCODE_YIELD);
		else
			sum = (units - 1 - pc) * price_of(SMLM_ISA_OPCODE_NOP) +
			    price_of(SMLM_ISA_OPCODE_HALT);
		if (advances[pc] != (sum <= SMLM_ADVANCE_MAX ? sum : 0))
			return (false);
	}
	return (true);
}

/*
 * A run longer than an entry holds: its advance is not kept at the units
 * whose sum is past SMLM_ADVANCE_MAX, and is kept from the first that fits.
 * The short run ahead of it is kept whole: a step that is not plain starts
 * a new sum however large the one after it.  The code of 2^24 units, the
 * most a code section holds, gives the largest sum admission makes from the
 * cheapest steps; it is admitted in the plain build alone, for the reason
 * test_bounds gives.
 */
static void
test_long_run(smlm_unit_t *unit)
{
	admission_t a;
	size_t units;

	units = RUN_LEAD + (size_t)SMLM_ADVANCE_MAX + 2;
	admit_run(units, &a);
	SMLM_CHECK(unit, a.outcome == SMLM_ADMITTED && a.modes_agree &&
	    run_advances_are(a.advances, units));
	release(&a);

#ifndef SMLM_SANITIZED
	admit_run(SMLM_IMAGE_MAX_CODE_UNITS, &a);
	SMLM_CHECK(unit, a.outcome == SMLM_ADMITTED && a.modes_agree &&
	    run_advances_are(a.advances, SMLM_IMAGE_MAX_CODE_UNITS));
	release(&a);
#endif
}

/*
 * A branch whose target lies below unit 0 is refused (load.h): the golden
 * program's JNZ at PC 8 ends at 10, and a delta of -11 (unit FFF5 in place of
 * FFFC) gives -1, which the target's sum modulo 2^32 wraps beyond every
 * function's end, where the bound refuses it before the map of starts is read.
 */
static void
test_branch_below_zero(smlm_unit_t *unit)
{
	static const smlm_vector_edit_t edit = { 9, 0xFFFC, 0xFFF5 };
	smlm_vector_t edited;
	admission_t a;
	uint8_t code[64];

	edited = smlm_vector_edited(smlm_vector_named("isa/golden/golden"),
	    code, sizeof(code), &edit, 1);
	admit_vector(&edited, 0, &a);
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
	table = smlm_unit_alloc((size_t)functions * word.bytes);
	code = smlm_unit_alloc(units * SMLM_ISA_CODE_UNIT_BYTES);
	for (f = 0; f < functions; f++) {
		value = f * step << entry.shift;
		for (i = 0; i < word.bytes; i++)
			table[(size_t)f * word.bytes + i] =
			    (uint8_t)(value >> 8 * i);
	}
	admit_at(SMLM_ISA_ROLE_TEST, table, (size_t)functions * word.bytes,
	    code, units * SMLM_ISA_CODE_UNIT_BYTES, NULL, 0, 0, out);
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
 *
 * The section of 2^24 units is admitted in the plain build alone: it takes
 * about a second there and about fifty under the sanitizers, which find no
 * more in it than in a small section, since they report a read past a
 * section of any length and no count admission keeps nears 2^32.
 */
static void
test_bounds(smlm_unit_t *unit)
{
	admission_t a;

#ifndef SMLM_SANITIZED
	admit_entries(1, 0, SMLM_IMAGE_MAX_CODE_UNITS, &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_INSTRUCTION);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.rule,
	    SMLM_ISA_REASON_RUNS_OFF_END);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.pc.raw,
	    SMLM_IMAGE_MAX_CODE_UNITS - 1);
#endif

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
	const smlm_vector_t *halt = smlm_vector_named("isa/refusals/add_halt");
	const smlm_vector_t *jumps = smlm_vector_named("isa/sample/jmps_app");
	smlm_isa_role_t role;
	admission_t a;

	admit_at((smlm_isa_role_t)0, halt->table, halt->table_bytes, halt->code,
	    halt->code_bytes, NULL, 0, 0, &a);
	release(&a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_INSTRUCTION);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.rule,
	    SMLM_ISA_REASON_TEST_ONLY_IN_APP);

	admit_at((smlm_isa_role_t)0, jumps->table, jumps->table_bytes,
	    jumps->code, jumps->code_bytes, NULL, 0, 0, &a);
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
	const smlm_vector_t *v = smlm_vector_named("isa/two/two");
	smlm_function_t function;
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
	SMLM_CHECK(unit, smlm_code_bytes(a.code) == a.code_bytes);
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
	admission_t a;

	admit_vector(smlm_vector_named("isa/two/two"), 0, &a);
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
	SMLM_CHECK(unit, smlm_code_bytes(copy) == a.code_bytes);

	copy = smlm_code_copy(copy, &storage);
	SMLM_CHECK_EQ(unit, smlm_code_length(copy).raw, 6);
	SMLM_CHECK_EQ(unit, smlm_code_function_count(copy), 2);
	release(&a);
}

/*
 * Every sample of spec/image's shape rules, at an even and at an odd
 * address: refused with exactly the first shape rule by rank and the least
 * shape that breaks it, or, well formed, passed on to the functions.  The
 * refused samples reach every shape rule, so each has a forbidden sample.
 * The sample every_kind, with the golden program's functions, is admitted
 * and each of its shapes reads back as the sample states it.
 */
static void
test_shape_vectors(smlm_unit_t *unit)
{
	const smlm_vector_t *golden = smlm_vector_named("isa/golden/golden");
	bool reached[SMLM_IMAGE_SHAPE_RULE_COUNT + 1] = { false };
	const smlm_vector_t *v, *every = NULL;
	smlm_shape_t shape;
	admission_t a;
	size_t i;

	for (i = 0; i < SHAPE_VECTOR_COUNT; i++) {
		v = &smlm_shape_vectors[i];
		if (!verdict_holds(v, 0) || !verdict_holds(v, 1))
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
		if (v->verdict == SMLM_VECTOR_REFUSED &&
		    v->refusal.kind == SMLM_REFUSAL_SHAPE)
			reached[v->refusal.shape.rule] = true;
		if (strcmp(v->name, "image/shape/every_kind") == 0)
			every = v;
	}
	for (i = 1; i <= SMLM_IMAGE_SHAPE_RULE_COUNT; i++)
		SMLM_CHECK(unit, reached[i]);

	SMLM_CHECK(unit, every != NULL);
	admit_at(golden->role, golden->table, golden->table_bytes, golden->code,
	    golden->code_bytes, every->shapes, every->shapes_bytes, 0, &a);
	SMLM_CHECK(unit, a.outcome == SMLM_ADMITTED);
	for (i = 0; i < SMLM_IMAGE_BUILTIN_SHAPES; i++)
		SMLM_CHECK(unit, !smlm_code_shape(a.code,
		    smlm_shape_id((uint32_t)i), &shape));
	SMLM_CHECK(unit, smlm_code_shape(a.code, smlm_shape_id(4), &shape) &&
	    shape.kind == SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR && shape.slots == 3 &&
	    shape.link == 1 &&
	    smlm_code_shape_bitmap(a.code, smlm_shape_id(4), 0) == 0 &&
	    smlm_code_shape_bitmap(a.code, smlm_shape_id(4), 1) == 0);
	SMLM_CHECK(unit, smlm_code_shape(a.code, smlm_shape_id(6), &shape) &&
	    shape.kind == SMLM_IMAGE_SHAPE_KIND_CLOSURE && shape.slots == 2 &&
	    shape.bitmap_index == 1 && shape.link == 0);
	SMLM_CHECK(unit, smlm_code_shape(a.code, smlm_shape_id(9), &shape) &&
	    shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY && shape.width == 2);
	SMLM_CHECK(unit, smlm_code_shape(a.code, smlm_shape_id(11), &shape) &&
	    shape.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR && shape.link == 8);
	SMLM_CHECK(unit, !smlm_code_shape(a.code, smlm_shape_id(12), &shape));
	release(&a);
}

/*
 * Admits the constant sample v with each section in an exact allocation of
 * its own, so a read past the constant section is a sanitizer report, and
 * a start map of exactly the words admission asks for, set to PATTERN.
 * Whether the verdict is the sample's: its refusal with the map untouched,
 * or admitted with the map marking exactly its starts; and too small a map
 * refused before anything is read.
 */
static bool
constant_verdict_holds(const smlm_vector_t *v)
{
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	smlm_constants_t k;
	const smlm_code_t *code;
	uint8_t *constants, *scratch;
	uint32_t *starts, want;
	size_t i, scratch_bytes, words;
	bool holds;

	constants = smlm_unit_alloc(v->constants_bytes);
	if (v->constants_bytes > 0)
		memcpy(constants, v->constants, v->constants_bytes);
	words = smlm_admission_start_words(v->constants_bytes);
	starts = smlm_unit_alloc(words * sizeof(*starts));
	memset(starts, PATTERN, words * sizeof(*starts));
	scratch_bytes = smlm_admission_scratch_bytes(v->code_bytes);
	scratch = smlm_unit_alloc(scratch_bytes);
	sections = (smlm_sections_t){ .table = v->table, .code = v->code,
	    .shapes = v->shapes, .constants = constants,
	    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
	    .shapes_bytes = v->shapes_bytes,
	    .constants_bytes = v->constants_bytes, .starts = starts,
	    .start_words = words };
	holds = true;
	if (words > 0) {
		sections.start_words = words - 1;
		holds = smlm_admit(v->role, &sections, scratch, scratch_bytes,
		    NULL, 0, &storage, &code, &refusal) == SMLM_STARTS_TOO_SMALL;
		sections.start_words = words;
	}
	outcome = smlm_admit(v->role, &sections, scratch, scratch_bytes, NULL,
	    0, &storage, &code, &refusal);
	if (v->verdict == SMLM_VECTOR_REFUSED)
		holds = holds && outcome == SMLM_REFUSED &&
		    refusal_is(&refusal, &v->refusal) &&
		    untouched((const smlm_advance_t *)(void *)starts,
		    words * sizeof(*starts));
	else {
		holds = holds && outcome == SMLM_ADMITTED;
		k = smlm_code_constants(code);
		holds = holds && k.words * 4 == v->constants_bytes &&
		    k.bytes == constants && (words == 0 || k.starts == starts);
		for (i = 0; holds && i < k.words; i++) {
			want = 0;
			for (size_t j = 0; j < v->start_count; j++)
				want |= v->starts[j] == i;
			holds = (starts[i / 32] >> i % 32 & 1) == want;
		}
	}
	free(scratch);
	free(starts);
	free(constants);
	return (holds);
}

/*
 * Every sample of the constant rules: the first refusal by rank at the
 * least offset, every admission rule reached, and the start map of each
 * admitted section.  The seeded fault extent_one_past admits an object
 * whose payload runs one word past the section.
 */
static void
test_constant_vectors(smlm_unit_t *unit)
{
	bool reached[SMLM_IMAGE_CONSTANT_RULE_COUNT + 1] = { false };
	const smlm_vector_t *v;
	size_t i;

	for (i = 0; i < sizeof(smlm_constant_vectors) /
	    sizeof(smlm_constant_vectors[0]); i++) {
		v = &smlm_constant_vectors[i];
		if (!constant_verdict_holds(v))
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
		if (v->verdict == SMLM_VECTOR_REFUSED &&
		    v->refusal.kind == SMLM_REFUSAL_CONSTANT)
			reached[v->refusal.constant.rule] = true;
	}
	for (i = 1; i < SMLM_IMAGE_CONSTANT_RULE_COUNT; i++)
		SMLM_CHECK(unit, reached[i]);
}

/*
 * Each sample of the root-map rules, its table in an allocation of exactly
 * its size: the first refusal by rank at the least entry, every rule
 * reached; for an admitted table, each window of a map that the
 * specification's reader finds, found by the lookup under a frame of 256
 * slots and cut to the window's first slot under a bound one past it,
 * nothing at a bound at the window's start, at a window past every frame
 * or at PC 1, which no sample maps.
 */
static void
test_root_map_vectors(smlm_unit_t *unit)
{
	bool reached[SMLM_IMAGE_ROOT_MAP_RULE_COUNT + 1] = { false };
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	const smlm_code_t *code;
	const smlm_vector_t *v;
	const smlm_vector_map_t *m;
	uint8_t *root_maps, *scratch;
	uint32_t *starts;
	size_t i, j, scratch_bytes, words;
	bool holds;

	for (i = 0; i < sizeof(smlm_root_map_vectors) /
	    sizeof(smlm_root_map_vectors[0]); i++) {
		v = &smlm_root_map_vectors[i];
		root_maps = smlm_unit_alloc(v->root_maps_bytes);
		if (v->root_maps_bytes > 0)
			memcpy(root_maps, v->root_maps, v->root_maps_bytes);
		words = smlm_admission_start_words(v->constants_bytes);
		starts = smlm_unit_alloc(words * sizeof(*starts));
		scratch_bytes = smlm_admission_scratch_bytes(v->code_bytes);
		scratch = smlm_unit_alloc(scratch_bytes);
		sections = (smlm_sections_t){ .table = v->table,
		    .code = v->code, .shapes = v->shapes,
		    .constants = v->constants, .root_maps = root_maps,
		    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
		    .shapes_bytes = v->shapes_bytes,
		    .constants_bytes = v->constants_bytes,
		    .root_maps_bytes = v->root_maps_bytes, .starts = starts,
		    .start_words = words };
		outcome = smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, NULL, 0, &storage, &code, &refusal);
		if (v->verdict == SMLM_VECTOR_REFUSED) {
			holds = outcome == SMLM_REFUSED &&
			    refusal_is(&refusal, &v->refusal);
			if (v->refusal.kind == SMLM_REFUSAL_ROOT_MAP)
				reached[v->refusal.root_map.rule] = true;
		} else {
			holds = outcome == SMLM_ADMITTED;
			for (j = 0; holds && j < v->map_count; j++) {
				m = &v->maps[j];
				holds = smlm_code_root_bits(code,
				    smlm_code_units(m->pc), m->window, 256) ==
				    m->bits && smlm_code_root_bits(code,
				    smlm_code_units(m->pc), 8, 288) == 0 &&
				    smlm_code_root_bits(code,
				    smlm_code_units(m->pc), m->window,
				    m->window * 32 + 1) == (m->bits & 1) &&
				    smlm_code_root_bits(code,
				    smlm_code_units(m->pc), m->window,
				    m->window * 32) == 0;
			}
			holds = holds && smlm_code_root_bits(code,
			    smlm_code_units(1), 0, 256) == 0;
		}
		if (!holds)
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
		free(scratch);
		free(starts);
		free(root_maps);
	}
	for (i = 1; i <= SMLM_IMAGE_ROOT_MAP_RULE_COUNT; i++)
		SMLM_CHECK(unit, reached[i]);
}

/*
 * A constant section one word past its bound is refused by its size alone,
 * with no start map lent and none of its bytes read: the section given is
 * one word long, so a read past it is a sanitizer report.  The vectors
 * leave this sample out, since its section would be gigabytes.
 */
static void
test_constant_section_past_bound(smlm_unit_t *unit)
{
	const smlm_vector_t *v = NULL;
	const smlm_code_t *code;
	smlm_code_storage_t storage;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	uint8_t *constants, *scratch;
	size_t i, scratch_bytes;

	for (i = 0; v == NULL && i < sizeof(smlm_constant_vectors) /
	    sizeof(smlm_constant_vectors[0]); i++)
		if (smlm_constant_vectors[i].verdict == SMLM_VECTOR_ADMITTED)
			v = &smlm_constant_vectors[i];
	SMLM_CHECK(unit, v != NULL);
	if (v == NULL)
		return;
	constants = smlm_unit_alloc(SMLM_IMAGE_WORD_BYTES);
	memset(constants, 0, SMLM_IMAGE_WORD_BYTES);
	scratch_bytes = smlm_admission_scratch_bytes(v->code_bytes);
	scratch = smlm_unit_alloc(scratch_bytes);
	sections = (smlm_sections_t){ .table = v->table, .code = v->code,
	    .shapes = v->shapes, .constants = constants,
	    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
	    .shapes_bytes = v->shapes_bytes,
	    .constants_bytes = (size_t)SMLM_IMAGE_MAX_CONSTANT_BYTES +
	    SMLM_IMAGE_WORD_BYTES };
	SMLM_CHECK(unit,
	    smlm_admission_start_words(sections.constants_bytes) == 0);
	SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
	    scratch_bytes, NULL, 0, &storage, &code, &refusal), SMLM_REFUSED);
	SMLM_CHECK(unit, refusal.kind == SMLM_REFUSAL_CONSTANT &&
	    refusal.constant.rule ==
	    SMLM_IMAGE_CONSTANT_RULE_CONSTANT_SECTION_SIZE &&
	    !refusal.constant.names_constant);
	free(scratch);
	free(constants);
}

/*
 * The rules on process classes, judged with the program of a vector whose
 * one function has a frame of more than one slot: the table's before
 * every other rule, even on code that is refused, and the classes' after
 * the code, class by class.
 */
static void
test_class_rules(smlm_unit_t *unit)
{
#define	TABLE(r, named, at)						\
	{ .kind = SMLM_REFUSAL_CLASS_TABLE, .class_table = { .rule =	\
	    SMLM_IMAGE_CLASS_TABLE_RULE_##r, .names_class = (named),	\
	    .class_index = (at) } }
#define	CLASS(r, at)							\
	{ .kind = SMLM_REFUSAL_CLASS, .class = { .rule =		\
	    SMLM_ISA_CLASS_RULE_##r, .class_index = (at) } }
	const struct {
		uint32_t	 words[8];
		uint32_t	 count;
		size_t		 bytes;
		smlm_refusal_t	 want;
	} samples[] = {
		{ { 0, 1024, 4, 0 }, 0, 16, TABLE(CLASS_TABLE_SIZE, false, 0) },
		{ { 0, 1024, 4, 0 }, 2, 16, TABLE(CLASS_TABLE_SIZE, false, 0) },
		{ { 0, 1024, 4, 0 }, 1, 15, TABLE(CLASS_TABLE_SIZE, false, 0) },
		{ { 0, 0, 4, 0, 0, 1024, 6, 0 }, 2, 32,
		    TABLE(CLASS_SIZE_MISALIGNED, true, 1) },
		{ { 0, 1024, 4, 0, 0, 1024, 0, 0 }, 2, 32,
		    TABLE(CLASS_SIZE_ZERO, true, 1) },
		{ { 0, 1024, 4, 0, UINT32_MAX, 4, 4, 0 }, 2, 32,
		    CLASS(ENTRY_FUNCTION_MISSING, 1) },
		{ { 0, 4, 4, 0 }, 1, 16, CLASS(ENTRY_FRAME_EXCEEDS_STACK, 0) },
	};
#undef CLASS
#undef TABLE
	const smlm_vector_t *v = smlm_vector_named("isa/golden/golden");
	smlm_code_storage_t storage;
	const smlm_code_t *code;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	uint8_t rows[32], bad_table[4] = { 1, 0, 0, 0 };
	uint8_t *scratch;
	size_t scratch_bytes;

	scratch_bytes = smlm_admission_scratch_bytes(v->code_bytes);
	scratch = smlm_unit_alloc(scratch_bytes);
	for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
		for (size_t b = 0; b < sizeof(rows); b++)
			rows[b] = (uint8_t)(samples[i].words[b / 4] >>
			    8 * (b % 4));
		sections = (smlm_sections_t){ .table = v->table,
		    .table_bytes = v->table_bytes, .code = v->code,
		    .code_bytes = v->code_bytes, .classes = rows,
		    .classes_bytes = samples[i].bytes,
		    .class_count = samples[i].count };
		SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, NULL, 0, &storage, &code, &refusal),
		    SMLM_REFUSED);
		SMLM_CHECK(unit, refusal_is(&refusal, &samples[i].want));
		/* On code refused too, the table's rules come first. */
		sections.table = bad_table;
		sections.table_bytes = sizeof(bad_table);
		SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, NULL, 0, &storage, &code, &refusal),
		    SMLM_REFUSED);
		SMLM_CHECK(unit, (refusal.kind == SMLM_REFUSAL_FORM) ==
		    (samples[i].want.kind == SMLM_REFUSAL_CLASS));
	}
	free(scratch);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_shape_vectors),
	SMLM_UNIT_CASE(test_constant_vectors),
	SMLM_UNIT_CASE(test_root_map_vectors),
	SMLM_UNIT_CASE(test_constant_section_past_bound),
	SMLM_UNIT_CASE(test_class_rules),
	SMLM_UNIT_CASE(test_sections_at_any_address),
	SMLM_UNIT_CASE(test_scratch_too_small),
	SMLM_UNIT_CASE(test_advances_too_small),
	SMLM_UNIT_CASE(test_golden_advances),
	SMLM_UNIT_CASE(test_long_run),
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
