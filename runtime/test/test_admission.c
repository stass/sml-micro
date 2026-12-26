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
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "least_quotas.h"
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

/* The byte the start map of the constants holds before admission. */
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

/*
 * The scratch memory that admission of the program of v needs, beside a schema
 * section of schemas_bytes bytes.
 */
static size_t
vector_scratch(const smlm_vector_t *v, size_t schemas_bytes)
{
	const smlm_sections_t sections = { .table = v->table,
	    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
	    .schemas_bytes = schemas_bytes };

	return (smlm_admission_scratch_bytes(&sections));
}

/* Whether every one of the size bytes at storage holds the pattern. */
static bool
untouched(const void *storage, size_t size)
{
	const uint8_t *bytes = storage;
	size_t i;

	for (i = 0; i < size; i++)
		if (bytes[i] != PATTERN)
			return (false);
	return (true);
}

/*
 * Admits the sections, each in an allocation of its own placed offset bytes
 * in, with exactly the scratch they need.
 */
static void
admit_at(smlm_isa_role_t role, const uint8_t *table, size_t table_bytes,
    const uint8_t *code, size_t code_bytes, const uint8_t *shapes,
    size_t shapes_bytes, size_t offset, admission_t *out)
{
	smlm_sections_t sections;
	uint8_t *code_copy, *scratch, *shapes_copy, *table_copy;
	size_t scratch_bytes;

	table_copy = copy_at(table, table_bytes, offset);
	code_copy = copy_at(code, code_bytes, offset);
	shapes_copy = copy_at(shapes, shapes_bytes, offset);
	sections = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = table_copy + offset,
		.code = code_copy + offset,
		.table_bytes = table_bytes,
		.code_bytes = code_bytes,
		.shapes = shapes_copy + offset,
		.shapes_bytes = shapes_bytes,
	};
	scratch_bytes = smlm_admission_scratch_bytes(&sections);
	/*
	 * An exact allocation: an access past the map is a sanitizer report.
	 * Every bit set before the admission marks every unit a start, so a
	 * map admission did not clear admits a branch into an instruction.
	 */
	scratch = smlm_unit_alloc(scratch_bytes);
	memset(scratch, 0xFF, scratch_bytes);
	out->code = NULL;
	out->shapes = shapes_copy;
	out->table = table_copy;
	out->code_bytes = code_copy;
	out->outcome = smlm_admit(role, &sections, scratch, scratch_bytes,
	    &out->storage, &out->code, &out->refusal);
	free(scratch);
}

/* Ends the loan of the sections: the admitted code is not used again. */
static void
release(admission_t *a)
{
	free(a->code_bytes);
	free(a->shapes);
	free(a->table);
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
	case SMLM_REFUSAL_QUOTA:
		return (got->quota.rule == want->quota.rule &&
		    got->quota.names_class == want->quota.names_class &&
		    got->quota.class_index == want->quota.class_index &&
		    got->quota.names_restart == want->quota.names_restart &&
		    got->quota.restart_index == want->quota.restart_index &&
		    got->quota.names_need == want->quota.names_need &&
		    got->quota.need_index == want->quota.need_index);
	case SMLM_REFUSAL_CLASS:
		return (got->class.rule == want->class.rule &&
		    got->class.class_index == want->class.class_index);
	case SMLM_REFUSAL_ENDPOINT:
		return (got->endpoint.rule == want->endpoint.rule &&
		    got->endpoint.class_index == want->endpoint.class_index);
	case SMLM_REFUSAL_SCHEMA:
		return (got->schema.rule == want->schema.rule &&
		    got->schema.descriptor == want->schema.descriptor &&
		    got->schema.word == want->schema.word);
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
			    want->bytes != instr.units)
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
		    smlm_code_length(a.code).raw ==
		    v->code_bytes && instrs_are(a.code, v);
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
 * The sample wide_past_code
 * branches to unit 8 of eight, just past the bits of a one-byte map: with
 * the bound on a function's end dropped from admission's branch check, the
 * map is read a byte past its allocation, which the sanitizer build
 * reports.  The scratch is lent with every bit set (admit_at()), so a map
 * that admission did not clear admits golden_into_li's branch into LI.
 */
static void
test_vectors(smlm_unit_t *unit)
{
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
	    smlm_vector_named("isa/sample/golden_into_li"), 1));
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
	uint8_t scratch[3] = { 0xFF, 0xFF, 0xFF };
	size_t need;

	sections = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = golden->table, .table_bytes = golden->table_bytes,
		.code = golden->code, .code_bytes = golden->code_bytes,
	};
	need = smlm_admission_scratch_bytes(&sections);
	SMLM_CHECK(unit, need == 3);
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    need - 1, &storage, &code, &untouched),
	    SMLM_SCRATCH_TOO_SMALL);
	SMLM_CHECK(unit, code == NULL);
	SMLM_CHECK_EQ(unit, untouched.kind, SMLM_REFUSAL_FORM);
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    need, &storage, &code, &untouched), SMLM_ADMITTED);

	/* An ADD alone, with no scratch: the error, not runs_off_end. */
	sections = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = alone->table, .table_bytes = alone->table_bytes,
		.code = alone->code, .code_bytes = alone->code_bytes,
	};
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, NULL, 0,
	    &storage, &code, &untouched), SMLM_SCRATCH_TOO_SMALL);
	SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    1, &storage, &code, &untouched), SMLM_REFUSED);
	SMLM_CHECK(unit, refusal_is(&untouched, &alone->refusal));
}

/* A function word of the given entry, its last slot 0. */
static void
write_entry(uint8_t *table, uint32_t id, uint32_t entry)
{
	uint32_t i;

	for (i = 0; i < SMLM_IMAGE_WORD_BYTES; i++)
		table[id * SMLM_IMAGE_WORD_BYTES + i] =
		    (uint8_t)(entry >> 8 * i);
}

/* Bytes past the map, which admission leaves alone. */
#ifdef SMLM_SANITIZED
#define	BEYOND	0
#else
#define	BEYOND	16
#endif

/*
 * The map holds one function at a time: three functions, whose longest, the
 * second, gives the need.  Admitted with exactly the need, which the sanitizers
 * hold it to, and answered too small with a byte less, no refusal written.  The
 * first function is all starts, so a bit it leaves in the map would let the
 * third branch into its LI; a branch from the third to the first lands on a
 * start of another function.  Both are refused.
 */
static void
test_map_of_one_function(smlm_unit_t *unit)
{
	uint8_t table[3 * SMLM_IMAGE_WORD_BYTES], *scratch;
	smlm_code_storage_t storage;
	smlm_sections_t sections;
	const smlm_code_t *code;
	const uint32_t need = 3;
	uint32_t i, target;

	/* The target in the third function: its start, then the two refused. */
	for (target = 0; target < 3; target++) {
		smlm_refusal_t refusal = { .kind = SMLM_REFUSAL_FORM };
		smlm_asm_t p = { .size = 0 };
		smlm_label_t first, inside, own, self;

		write_entry(table, 0, smlm_asm_next_pc(&p));
		first = smlm_asm_here(&p);
		for (i = 0; i < 8; i++)
			smlm_op_nop(&p);
		smlm_op_halt(&p, 0);
		write_entry(table, 1, smlm_asm_next_pc(&p));
		own = smlm_asm_here(&p);
		for (i = 0; i < 14; i++)
			smlm_op_nop(&p);
		smlm_op_jmp(&p, own);
		write_entry(table, 2, smlm_asm_next_pc(&p));
		self = smlm_asm_here(&p);
		smlm_op_nop(&p);
		smlm_op_nop(&p);
		inside = smlm_asm_label(&p);
		smlm_op_jmp(&p, target == 0 ? self :
		    target == 1 ? inside : first);
		/* An LI by its bytes, with a label at the second. */
		smlm_asm_put(&p, SMLM_ISA_OPCODE_LI, 1);
		smlm_asm_place(&p, inside);
		smlm_asm_put(&p, 0, 3);
		smlm_op_halt(&p, 0);
		sections = (smlm_sections_t){
			.quotas = smlm_least_quotas,
			.quotas_bytes = sizeof(smlm_least_quotas),
			.table = table, .table_bytes = sizeof(table),
			.code = p.bytes, .code_bytes = smlm_asm_finish(&p),
		};
		SMLM_CHECK(unit, smlm_admission_scratch_bytes(&sections) ==
		    need);
		scratch = smlm_unit_alloc(need + BEYOND);
		memset(scratch, PATTERN, need + BEYOND);
		SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections,
		    scratch, need - 1, &storage, &code, &refusal),
		    SMLM_SCRATCH_TOO_SMALL);
		SMLM_CHECK(unit, untouched(scratch, need));
		SMLM_CHECK_EQ(unit, refusal.kind, SMLM_REFUSAL_FORM);
		SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections,
		    scratch, need, &storage, &code, &refusal),
		    target == 0 ? SMLM_ADMITTED : SMLM_REFUSED);
		SMLM_CHECK(unit, untouched(scratch + need, BEYOND));
		free(scratch);
		SMLM_CHECK(unit, target == 0 || (refusal.kind ==
		    SMLM_REFUSAL_INSTRUCTION && refusal.instruction.rule ==
		    SMLM_ISA_REASON_BRANCH_TARGET_NOT_START &&
		    refusal.instruction.function.raw == 2));
	}
}

/*
 * A branch at each end of the range of a delta, in code of NOPs: a JMP at byte 0
 * of 32,767 and one at byte 32,768 of -32,768 are admitted.  The first is
 * refused when its target is the last byte of an LI, and admitted when an LI
 * ends just before it.
 */
static void
test_ends_of_the_range(smlm_unit_t *unit)
{
	enum { FAR = 32767, LAST = FAR + 1 };
	static uint8_t code[LAST + 3];
	static const uint8_t table[SMLM_IMAGE_WORD_BYTES];
	static const uint8_t up[] = { 0x06, 0xFF, 0x7F };
	static const uint8_t down[] = { 0x06, 0x00, 0x80 };
	uint32_t li;
	admission_t a;

	for (li = 0; li < 3; li++) {
		memset(code, SMLM_ISA_OPCODE_NOP, sizeof(code));
		memcpy(code, up, sizeof(up));
		memcpy(code + LAST, down, sizeof(down));
		/* An LI of four bytes over FAR, and one that ends before it. */
		if (li > 0)
			code[FAR - (li == 1 ? 3 : 4)] = SMLM_ISA_OPCODE_LI;
		admit_at(SMLM_ISA_ROLE_TEST, table, sizeof(table), code,
		    sizeof(code), NULL, 0, 0, &a);
		release(&a);
		SMLM_CHECK_EQ(unit, a.outcome, li == 1 ? SMLM_REFUSED :
		    SMLM_ADMITTED);
		SMLM_CHECK(unit, li != 1 || (a.refusal.kind ==
		    SMLM_REFUSAL_INSTRUCTION && a.refusal.instruction.rule ==
		    SMLM_ISA_REASON_BRANCH_TARGET_NOT_START &&
		    a.refusal.instruction.pc.raw == 0));
	}
}

/*
 * The last byte of the map is cleared too: a function of nine bytes, whose JMP
 * lands on its last, the operand of the HALT, in scratch memory whose every bit
 * is set.
 */
static void
test_last_byte_of_the_map(smlm_unit_t *unit)
{
	static const uint8_t table[SMLM_IMAGE_WORD_BYTES];
	smlm_asm_t p = { .size = 0 };
	const smlm_label_t operand = smlm_asm_label(&p);
	admission_t a;

	smlm_op_jmp(&p, operand);
	smlm_op_li(&p, 0, 0);
	/* A HALT by its bytes, with a label at the second. */
	smlm_asm_put(&p, SMLM_ISA_OPCODE_HALT, 1);
	smlm_asm_place(&p, operand);
	smlm_asm_put(&p, 0, 1);
	SMLM_CHECK_EQ(unit, smlm_asm_finish(&p), 9);
	admit_at(SMLM_ISA_ROLE_TEST, table, sizeof(table), p.bytes, p.size,
	    NULL, 0, 0, &a);
	release(&a);
	SMLM_CHECK(unit, a.outcome == SMLM_REFUSED &&
	    a.refusal.kind == SMLM_REFUSAL_INSTRUCTION &&
	    a.refusal.instruction.rule ==
	    SMLM_ISA_REASON_BRANCH_TARGET_NOT_START &&
	    a.refusal.instruction.pc.raw == 0);
}

/*
 * A function table that changes inside a call, after the working memory was
 * measured by it, writes nothing past that memory.  The start map of the
 * constants is lent over the second word of the table, so that admission's own
 * write of the map moves the second entry past the end of the code.
 */
static void
test_table_changed_inside(smlm_unit_t *unit)
{
	enum { CODE = 4 };
	const size_t count = sizeof(smlm_constant_vectors) /
	    sizeof(smlm_constant_vectors[0]);
	uint8_t *code = smlm_unit_alloc(CODE), *scratch;
	uint32_t *table = smlm_unit_alloc(2 * sizeof(*table));
	size_t i, scratch_bytes;
	uint32_t tried = 0;

	memset(code, SMLM_ISA_OPCODE_NOP, CODE);
	for (i = 0; i < count; i++) {
		const smlm_vector_t *v = &smlm_constant_vectors[i];
		smlm_code_storage_t storage;
		smlm_refusal_t refusal;
		const smlm_code_t *admitted;
		smlm_sections_t sections = {
		    .quotas = smlm_least_quotas,
		    .quotas_bytes = sizeof(smlm_least_quotas),
		    .table = (const uint8_t *)table,
		    .table_bytes = 2 * sizeof(*table),
		    .code = code, .code_bytes = CODE,
		    .shapes = v->shapes, .shapes_bytes = v->shapes_bytes,
		    .constants = v->constants,
		    .constants_bytes = v->constants_bytes,
		    .starts = &table[1], .start_words = 1 };

		if (v->verdict != SMLM_VECTOR_ADMITTED ||
		    smlm_admission_start_words(v->constants_bytes) != 1)
			continue;
		table[0] = 0;
		table[1] = CODE / 2;
		scratch_bytes = smlm_admission_scratch_bytes(&sections);
		scratch = smlm_unit_alloc(scratch_bytes);
		SMLM_CHECK_EQ(unit, smlm_admit(SMLM_ISA_ROLE_TEST, &sections,
		    scratch, scratch_bytes, &storage, &admitted, &refusal),
		    table[1] > CODE ? SMLM_SCRATCH_TOO_SMALL : SMLM_REFUSED);
		tried += table[1] > CODE;
		free(scratch);
	}
	SMLM_CHECK(unit, tried > 0);
	free(table);
	free(code);
}

/* The golden program, its JNZ to below, or its own where that is NULL. */
static smlm_label_t
write_golden(smlm_asm_t *p, const smlm_label_t *below)
{
	smlm_label_t jump, loop;

	smlm_op_li(p, 0, 3);
	smlm_op_li(p, 1, 0);
	smlm_op_li(p, 2, 1);
	loop = smlm_asm_here(p);
	smlm_op_add(p, 1, 0);
	smlm_op_sub(p, 0, 2);
	jump = smlm_asm_here(p);
	smlm_op_jnz(p, 0, below != NULL ? *below : loop);
	smlm_op_halt(p, 1);
	return (jump);
}

/*
 * A branch whose target lies below byte 0 is refused (load.h): the golden
 * program with its JNZ to the byte before its first, whose number the
 * target's sum modulo 2^32 wraps beyond every function's end, where the bound
 * refuses it before the map of starts is read.
 */
static void
test_branch_below_zero(smlm_unit_t *unit)
{
	smlm_vector_t edited = *smlm_vector_named("isa/golden/golden");
	smlm_asm_t own = { .size = 0 }, p = { .size = 0 };
	const smlm_label_t below = smlm_asm_label(&p);
	smlm_label_t jump;
	admission_t a;

	(void)write_golden(&own, NULL);
	SMLM_CHECK(unit, smlm_vector_is("isa/golden/golden", &own));
	jump = write_golden(&p, &below);
	smlm_asm_malformed_place(&p, below, 1);
	edited.code = p.bytes;
	edited.code_bytes = smlm_asm_finish(&p);
	admit_vector(&edited, 0, &a);
	release(&a);
	SMLM_CHECK(unit, a.outcome == SMLM_REFUSED &&
	    a.refusal.kind == SMLM_REFUSAL_INSTRUCTION &&
	    a.refusal.instruction.rule ==
	    SMLM_ISA_REASON_BRANCH_TARGET_NOT_START &&
	    a.refusal.instruction.pc.raw == smlm_asm_pc(&p, jump));
}

/*
 * A function table of the given entries over zeroed code of the given
 * count of bytes, every last slot 0, admitted in the test role.
 */
static void
admit_entries(uint32_t functions, uint32_t step, size_t bytes,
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
	code = smlm_unit_alloc(bytes);
	for (f = 0; f < functions; f++) {
		value = f * step << entry.shift;
		for (i = 0; i < word.bytes; i++)
			table[(size_t)f * word.bytes + i] =
			    (uint8_t)(value >> 8 * i);
	}
	admit_at(SMLM_ISA_ROLE_TEST, table, (size_t)functions * word.bytes,
	    code, bytes, NULL, 0, 0, out);
	release(out);
	free(code);
	free(table);
}

/*
 * The bounds on the two sections, which need inputs larger than any case.
 * 2^24 bytes of NOPs in one function: the form admits them, and the last
 * NOP falls through.  One byte more: code_section_size.  65,536 functions
 * of one NOP each: function 0 is the first refused, at PC 0.  One word
 * more, whose count does not fit 16 bits: function_table_size.
 *
 * The section of 2^24 bytes is admitted in the plain build alone: it takes
 * about a second there and about fifty under the sanitizers, which find no
 * more in it than in a small section, since they report a read past a
 * section of any length and no count admission keeps nears 2^32.
 */
static void
test_bounds(smlm_unit_t *unit)
{
	smlm_sections_t past;
	admission_t a;

#ifndef SMLM_SANITIZED
	admit_entries(1, 0, SMLM_IMAGE_MAX_CODE_BYTES, &a);
	SMLM_CHECK_EQ(unit, a.outcome, SMLM_REFUSED);
	SMLM_CHECK_EQ(unit, a.refusal.kind, SMLM_REFUSAL_INSTRUCTION);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.rule,
	    SMLM_ISA_REASON_RUNS_OFF_END);
	SMLM_CHECK_EQ(unit, a.refusal.instruction.pc.raw,
	    SMLM_IMAGE_MAX_CODE_BYTES - 1);
#endif

	/*
	 * Refused by its size alone: before the table's rules, one of which its
	 * table breaks, and with no scratch for a map.
	 */
	past = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table_bytes = 1,
		.code_bytes = SMLM_IMAGE_MAX_CODE_BYTES + 1,
	};
	SMLM_CHECK(unit, smlm_admission_scratch_bytes(&past) == 0);
	a.outcome = smlm_admit(SMLM_ISA_ROLE_TEST, &past, NULL, 0,
	    &a.storage, &a.code, &a.refusal);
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
	SMLM_CHECK_EQ(unit, smlm_code_length(a.code).raw, 12);
	SMLM_CHECK_EQ(unit, smlm_code_function_count(a.code), 2);
	SMLM_CHECK(unit, smlm_code_function(a.code, smlm_function_id(1),
	    &function));
	SMLM_CHECK_EQ(unit, function.entry.raw, 6);
	SMLM_CHECK_EQ(unit, function.end.raw, 12);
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
	SMLM_CHECK_EQ(unit, smlm_code_length(copy).raw, 12);
	SMLM_CHECK_EQ(unit, smlm_code_function_count(copy), 2);
	SMLM_CHECK(unit, smlm_code_function(copy, smlm_function_id(1),
	    &function));
	SMLM_CHECK_EQ(unit, function.entry.raw, 6);
	SMLM_CHECK_EQ(unit, function.last_slot.raw, 1);
	SMLM_CHECK(unit, smlm_code_bytes(copy) == a.code_bytes);

	copy = smlm_code_copy(copy, &storage);
	SMLM_CHECK_EQ(unit, smlm_code_length(copy).raw, 12);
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
	scratch_bytes = vector_scratch(v, 0);
	scratch = smlm_unit_alloc(scratch_bytes);
	sections = (smlm_sections_t){
	    .quotas = smlm_least_quotas,
	    .quotas_bytes = sizeof(smlm_least_quotas),
	    .table = v->table, .code = v->code,
	    .shapes = v->shapes, .constants = constants,
	    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
	    .shapes_bytes = v->shapes_bytes,
	    .constants_bytes = v->constants_bytes, .starts = starts,
	    .start_words = words };
	holds = true;
	if (words > 0) {
		sections.start_words = words - 1;
		holds = smlm_admit(v->role, &sections, scratch, scratch_bytes,
		    &storage, &code, &refusal) == SMLM_STARTS_TOO_SMALL;
		sections.start_words = words;
	}
	outcome = smlm_admit(v->role, &sections, scratch, scratch_bytes,
	    &storage, &code, &refusal);
	if (v->verdict == SMLM_VECTOR_REFUSED)
		holds = holds && outcome == SMLM_REFUSED &&
		    refusal_is(&refusal, &v->refusal) &&
		    untouched(starts, words * sizeof(*starts));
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
		scratch_bytes = vector_scratch(v, 0);
		scratch = smlm_unit_alloc(scratch_bytes);
		sections = (smlm_sections_t){
		    .quotas = smlm_least_quotas,
		    .quotas_bytes = sizeof(smlm_least_quotas),
		    .table = v->table,
		    .code = v->code, .shapes = v->shapes,
		    .constants = v->constants, .root_maps = root_maps,
		    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
		    .shapes_bytes = v->shapes_bytes,
		    .constants_bytes = v->constants_bytes,
		    .root_maps_bytes = v->root_maps_bytes, .starts = starts,
		    .start_words = words };
		outcome = smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, &storage, &code, &refusal);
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
	scratch_bytes = vector_scratch(v, 0);
	scratch = smlm_unit_alloc(scratch_bytes);
	sections = (smlm_sections_t){
	    .quotas = smlm_least_quotas,
	    .quotas_bytes = sizeof(smlm_least_quotas),
	    .table = v->table, .code = v->code,
	    .shapes = v->shapes, .constants = constants,
	    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
	    .shapes_bytes = v->shapes_bytes,
	    .constants_bytes = (size_t)SMLM_IMAGE_MAX_CONSTANT_BYTES +
	    SMLM_IMAGE_WORD_BYTES };
	SMLM_CHECK(unit,
	    smlm_admission_start_words(sections.constants_bytes) == 0);
	SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
	    scratch_bytes, &storage, &code, &refusal), SMLM_REFUSED);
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
	{ .kind = SMLM_REFUSAL_QUOTA, .quota = { .rule =	\
	    SMLM_IMAGE_QUOTA_RULE_##r, .names_class = (named),	\
	    .class_index = (at) } }
#define	CLASS(r, at)							\
	{ .kind = SMLM_REFUSAL_CLASS, .class = { .rule =		\
	    SMLM_ISA_CLASS_RULE_##r, .class_index = (at) } }
/* The word of an entry's start and slots. */
#define	SLOTS(start, slots)	((start) | UINT32_C(slots) << 16)
#define	ONE			SLOTS(1, 1)
	const struct {
		/* Six words a class; the two of its mailbox are zero. */
		uint32_t	 words[12];
		uint32_t	 count;
		size_t		 bytes;
		smlm_refusal_t	 want;
	} samples[] = {
		{ { 0, 1024, 4, 0, ONE, 2 }, 0, 32,
		    TABLE(QUOTA_SECTION_SIZE, false, 0) },
		{ { 0, 1024, 4, 0, ONE, 2 }, 2, 32,
		    TABLE(QUOTA_SECTION_SIZE, false, 0) },
		{ { 0, 1024, 4, 0, ONE, 2 }, 1, 31,
		    TABLE(QUOTA_SECTION_SIZE, false, 0) },
		{ { 0, 0, 4, 0, ONE, 2, 0, 1024, 6, 0, ONE, 2 }, 2, 64,
		    TABLE(CLASS_SIZE_MISALIGNED, true, 1) },
		{ { 0, 1024, 4, 0, 0, 2, 0, 1024, 0, 0, ONE, 2 }, 2, 64,
		    TABLE(CLASS_SIZE_ZERO, true, 1) },
		{ { 0, 1024, 4, 0, SLOTS(1, 2), 2, 0, 1024, 4, 0, 0, 2 }, 2, 64,
		    TABLE(CLASS_SLOTS_ZERO, true, 1) },
		{ { 0, 1024, 4, 0, ONE, 3, 0, 1024, 4, 0, SLOTS(1, 2), 2 }, 2,
		    64, TABLE(CLASS_STARTED_AND_SPAWNED, true, 1) },
		{ { 0, 1024, 4, 0, SLOTS(0, 65535), 1, 0, 1024, 4, 0, ONE, 3 },
		    2, 64, TABLE(CLASS_MEMORY_UNKNOWN, true, 1) },
		{ { 0, 1024, 4, 0, ONE, 0 }, 1, 32,
		    TABLE(CLASS_MEMORY_UNKNOWN, true, 0) },
		/* The class rules hold for a spawned class too. */
		{ { 0, 1024, 4, 0, ONE, 2, UINT32_MAX, 4, 4, 0, SLOTS(0, 1), 1 },
		    2, 64, CLASS(ENTRY_FUNCTION_MISSING, 1) },
		{ { 0, 4, 4, 0, ONE, 2 }, 1, 32,
		    CLASS(ENTRY_FRAME_EXCEEDS_STACK, 0) },
	};
#undef ONE
#undef SLOTS
#undef CLASS
#undef TABLE
	const smlm_vector_t *v = smlm_vector_named("isa/golden/golden");
	smlm_code_storage_t storage;
	const smlm_code_t *code;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	uint8_t quotas[SMLM_IMAGE_APP_QUOTA_SIZE +
	    2 * SMLM_IMAGE_PROCESS_CLASS_SIZE], bad_table[4] = { 1, 0, 0, 0 };
	uint8_t *scratch;
	size_t scratch_bytes;

	scratch_bytes = vector_scratch(v, 0);
	scratch = smlm_unit_alloc(scratch_bytes);
	for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
		memset(quotas, 0, sizeof(quotas));
		memcpy(quotas, smlm_least_quotas, sizeof(smlm_least_quotas));
		for (size_t b = 0; b < sizeof(samples[i].words); b++)
			quotas[SMLM_IMAGE_APP_QUOTA_SIZE + b / 24 *
			    SMLM_IMAGE_PROCESS_CLASS_SIZE + b % 24] =
			    (uint8_t)(samples[i].words[b / 4] >> 8 * (b % 4));
		sections = (smlm_sections_t){ .table = v->table,
		    .table_bytes = v->table_bytes, .code = v->code,
		    .code_bytes = v->code_bytes, .quotas = quotas,
		    .quotas_bytes = SMLM_IMAGE_APP_QUOTA_SIZE +
		    samples[i].bytes,
		    .class_count = samples[i].count };
		SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, &storage, &code, &refusal),
		    SMLM_REFUSED);
		SMLM_CHECK(unit, refusal_is(&refusal, &samples[i].want));
		/* On code refused too, the table's rules come first. */
		sections.table = bad_table;
		sections.table_bytes = sizeof(bad_table);
		SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, &storage, &code, &refusal),
		    SMLM_REFUSED);
		SMLM_CHECK(unit, (refusal.kind == SMLM_REFUSAL_FORM) ==
		    (samples[i].want.kind == SMLM_REFUSAL_CLASS));
	}
	free(scratch);
}

/*
 * The message limit, at each end of its range and past it, a limit whose low
 * byte alone is in the range among them; it is refused before a class is.
 */
static void
test_message_limit(smlm_unit_t *unit)
{
	const struct {
		uint32_t	limit;
		smlm_admission_outcome_t want;
	} samples[] = {
		{ 0, SMLM_REFUSED },
		{ 1, SMLM_ADMITTED },
		{ 256, SMLM_ADMITTED },
		{ 257, SMLM_REFUSED },
		{ 0xFF40, SMLM_REFUSED },
		{ UINT16_MAX, SMLM_REFUSED },
	};
	const smlm_vector_t *v = smlm_vector_named("isa/golden/golden");
	/* The limit, then a class of zeros, which breaks a class's rules. */
	uint8_t quotas[SMLM_IMAGE_APP_QUOTA_SIZE +
	    SMLM_IMAGE_PROCESS_CLASS_SIZE] = { 0 };
	smlm_code_storage_t storage;
	const smlm_code_t *code;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	smlm_app_figures_t app;
	uint8_t *scratch;
	size_t scratch_bytes;

	scratch_bytes = vector_scratch(v, 0);
	scratch = smlm_unit_alloc(scratch_bytes);
	for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
		for (int b = 0; b < SMLM_IMAGE_APP_QUOTA_SIZE; b++)
			quotas[b] = (uint8_t)(samples[i].limit >> 8 * b);
		sections = (smlm_sections_t){ .table = v->table,
		    .table_bytes = v->table_bytes, .code = v->code,
		    .code_bytes = v->code_bytes, .quotas = quotas,
		    .quotas_bytes = SMLM_IMAGE_APP_QUOTA_SIZE };
		SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, &storage, &code, &refusal),
		    samples[i].want);
		if (samples[i].want == SMLM_ADMITTED) {
			SMLM_CHECK(unit, smlm_quotas_stated(&sections, &app,
			    &refusal) && app.message_limit == samples[i].limit);
			continue;
		}
		SMLM_CHECK(unit, refusal_is(&refusal, &(smlm_refusal_t){
		    .kind = SMLM_REFUSAL_QUOTA, .quota = { .rule =
		    SMLM_IMAGE_QUOTA_RULE_MESSAGE_LIMIT_OUT_OF_RANGE } }));
		sections.quotas_bytes = sizeof(quotas);
		sections.class_count = 1;
		SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, &storage, &code, &refusal), SMLM_REFUSED);
		SMLM_CHECK(unit, refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_MESSAGE_LIMIT_OUT_OF_RANGE);
	}
	free(scratch);
}

/*
 * A class's mailbox: whole or absent, of a descriptor that the image has, and
 * with room for the largest record that a send lets through beside a marker
 * for each of the class's registrations, which no class without a mailbox has.
 * The section holds the descriptor of a u32, whose record is 16 bytes, and that
 * of a byte string, of up to 508 bytes, of which the message limit lets 64
 * through.
 */
static void
test_mailboxes(smlm_unit_t *unit)
{
	const uint32_t good = SMLM_IMAGE_ENDPOINT_RULE_COUNT + 1;
	const struct {
		uint32_t mailbox, bytes, registrations;
		smlm_refusal_kind_t kind;
		uint32_t rule;
	} samples[] = {
		{ 0, 0, 0, 0, good },
		{ 1, 16, 0, 0, good },
		{ 1, 20, 1, 0, good },
		{ 1, 262156, 65535, 0, good },
		{ 1, 12, 0, SMLM_REFUSAL_ENDPOINT,
		    SMLM_IMAGE_ENDPOINT_RULE_RECORD_EXCEEDS_MAILBOX },
		{ 2, 76, 0, 0, good },
		{ 2, 72, 0, SMLM_REFUSAL_ENDPOINT,
		    SMLM_IMAGE_ENDPOINT_RULE_RECORD_EXCEEDS_MAILBOX },
		{ 1, 16, 1, SMLM_REFUSAL_ENDPOINT,
		    SMLM_IMAGE_ENDPOINT_RULE_RECORD_EXCEEDS_MAILBOX },
		{ 1, 20, 2, SMLM_REFUSAL_ENDPOINT,
		    SMLM_IMAGE_ENDPOINT_RULE_RECORD_EXCEEDS_MAILBOX },
		{ 1, 262152, 65535, SMLM_REFUSAL_ENDPOINT,
		    SMLM_IMAGE_ENDPOINT_RULE_RECORD_EXCEEDS_MAILBOX },
		{ 3, 16, 0, SMLM_REFUSAL_ENDPOINT,
		    SMLM_IMAGE_ENDPOINT_RULE_MAILBOX_DESCRIPTOR_UNKNOWN },
		{ UINT32_MAX, 16, 0, SMLM_REFUSAL_ENDPOINT,
		    SMLM_IMAGE_ENDPOINT_RULE_MAILBOX_DESCRIPTOR_UNKNOWN },
		{ 1, 0, 0, SMLM_REFUSAL_QUOTA,
		    SMLM_IMAGE_QUOTA_RULE_CLASS_MAILBOX_INCOMPLETE },
		{ 0, 16, 0, SMLM_REFUSAL_QUOTA,
		    SMLM_IMAGE_QUOTA_RULE_CLASS_MAILBOX_INCOMPLETE },
		{ 1, 18, 0, SMLM_REFUSAL_QUOTA,
		    SMLM_IMAGE_QUOTA_RULE_CLASS_SIZE_MISALIGNED },
		{ 0, 0, 1, SMLM_REFUSAL_QUOTA,
		    SMLM_IMAGE_QUOTA_RULE_CLASS_REGISTRATIONS_WITHOUT_MAILBOX },
	};
	/* The head, the two records, and their tables of one leaf each. */
	const uint32_t schemas[] = { 2, 7, 1, 4 | 4 << 16,
	    8, 3 | 1 << 8 | 18 << 16, 4 | 508 << 16,
	    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_U32 << 16,
	    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_BYTES << 16 };
	const smlm_vector_t *v = smlm_vector_named("isa/golden/golden");
	uint32_t quotas[] = { 64, 0, 1024, 4096, 0, 1 | 1 << 16,
	    SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 0, 0 };
	smlm_code_storage_t storage;
	const smlm_code_t *code;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	uint8_t *scratch;
	size_t scratch_bytes;

	scratch_bytes = vector_scratch(v, sizeof(schemas));
	scratch = smlm_unit_alloc(scratch_bytes);
	for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
		quotas[7] = samples[i].mailbox;
		quotas[8] = samples[i].bytes;
		quotas[6] = SMLM_IMAGE_PROCESS_MEMORY_NORMAL |
		    samples[i].registrations << 16;
		sections = (smlm_sections_t){ .table = v->table,
		    .table_bytes = v->table_bytes, .code = v->code,
		    .code_bytes = v->code_bytes,
		    .schemas = (const uint8_t *)schemas,
		    .schemas_bytes = sizeof(schemas),
		    .quotas = (const uint8_t *)quotas,
		    .quotas_bytes = sizeof(quotas), .class_count = 1 };
		SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections, scratch,
		    scratch_bytes, &storage, &code, &refusal),
		    samples[i].rule == good ? SMLM_ADMITTED : SMLM_REFUSED);
		if (samples[i].rule == good)
			continue;
		SMLM_CHECK_EQ(unit, refusal.kind, samples[i].kind);
		SMLM_CHECK_EQ(unit, samples[i].kind == SMLM_REFUSAL_ENDPOINT ?
		    (uint32_t)refusal.endpoint.rule :
		    (uint32_t)refusal.quota.rule, samples[i].rule);
	}
	free(scratch);
}

/*
 * One word tells the registration slots of an app's processes apart, each
 * process with as many numbers as the class of the most registrations has,
 * wherever that class stands.  131,072 slots of 32,768 are 2^32, the most, and
 * one registration or one slot more is refused for the section.
 */
static void
test_slot_identities(smlm_unit_t *unit)
{
	const struct {
		uint32_t slots;
		uint32_t registrations[3];
		bool stated;
	} samples[] = {
		{ 2, { 32768, 0, 0 }, true },
		{ 2, { 0, 0, 32768 }, true },
		{ 2, { 32769, 0, 0 }, false },
		{ 2, { 1, 32769, 1 }, false },
		{ 2, { 0, 0, 32769 }, false },
		{ 3, { 0, 32768, 0 }, false },
		{ 65535, { 65535, 65535, 65535 }, false },
	};

	for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
		const uint32_t *registrations = samples[i].registrations;
#define	SPAWNED(slots, registrations)					\
	0, 64, 64, 0, (uint32_t)(slots) << 16,				\
	SMLM_IMAGE_PROCESS_MEMORY_NORMAL | (registrations) << 16, 1, 1 << 20
		const uint32_t quotas[] = { 64,
		    SPAWNED(65535, registrations[0]),
		    SPAWNED(samples[i].slots, registrations[1]),
		    SPAWNED(65535, registrations[2]) };
#undef	SPAWNED
		const smlm_sections_t sections = {
		    .quotas = (const uint8_t *)quotas,
		    .quotas_bytes = sizeof(quotas), .class_count = 3 };
		smlm_refusal_t refusal;
		smlm_app_figures_t app;

		SMLM_CHECK_EQ(unit, smlm_quotas_stated(&sections, &app,
		    &refusal), samples[i].stated);
		if (samples[i].stated)
			continue;
		SMLM_CHECK(unit, refusal.kind == SMLM_REFUSAL_QUOTA &&
		    !refusal.quota.names_class && refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_SLOT_IDENTITIES_EXCEED_WORD);
	}
}

/*
 * The table of restarts, after the classes: three that start with the app and
 * a spawned one.  The second of two entries breaks each rule in turn and is
 * named by its place in the table.
 */
static void
test_restarts(smlm_unit_t *unit)
{
#define	ENDS(c, fault, exit)	((c) | (fault) << 16 | (uint32_t)(exit) << 24)
	const uint32_t good = 0;
	const struct {
		uint32_t ends, limit, window_ms, rule;
	} samples[] = {
		{ ENDS(1, 2, 1), 1, 1, good },
		{ ENDS(2, 1, 2), 16, UINT32_MAX, good },
		{ ENDS(1, 3, 2), 3, 1000, good },
		{ ENDS(4, 2, 1), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_CLASS_UNKNOWN },
		{ ENDS(65535, 2, 1), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_CLASS_UNKNOWN },
		{ ENDS(0, 2, 1), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_CLASSES_NOT_ASCENDING },
		{ ENDS(1, 0, 2), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_POLICY_UNKNOWN },
		{ ENDS(1, 4, 2), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_POLICY_UNKNOWN },
		{ ENDS(1, 2, 0), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_POLICY_UNKNOWN },
		{ ENDS(1, 2, 3), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_POLICY_UNKNOWN },
		{ ENDS(1, 1, 1), 1, 1, SMLM_IMAGE_QUOTA_RULE_RESTART_NEVER },
		{ ENDS(3, 2, 1), 1, 1,
		    SMLM_IMAGE_QUOTA_RULE_SPAWNED_CLASS_RESTARTS },
		{ ENDS(1, 2, 1), 0, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_LIMIT_OUT_OF_RANGE },
		{ ENDS(1, 2, 1), 17, 1,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_LIMIT_OUT_OF_RANGE },
		{ ENDS(1, 2, 1), 1, 0,
		    SMLM_IMAGE_QUOTA_RULE_RESTART_WINDOW_ZERO },
	};
#define	CLASS(start) 0, 64, 64, 0, (start) | 1 << 16,			\
	SMLM_IMAGE_PROCESS_MEMORY_NORMAL, 0, 0
	uint32_t quotas[] = { 64 | 2 << 16, CLASS(1), CLASS(1), CLASS(1),
	    CLASS(0), ENDS(0, 2, 2), 2, 3, 0, 0, 0 };
#undef	CLASS
	const size_t words = sizeof(quotas) / sizeof(quotas[0]);
	smlm_sections_t sections = { .quotas = (const uint8_t *)quotas,
	    .quotas_bytes = sizeof(quotas), .class_count = 4 };
	smlm_refusal_t refusal;
	smlm_restart_t r;
	smlm_app_figures_t app;

	for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
		quotas[words - 3] = samples[i].ends;
		quotas[words - 2] = samples[i].limit;
		quotas[words - 1] = samples[i].window_ms;
		SMLM_CHECK_EQ(unit, smlm_quotas_stated(&sections, &app,
		    &refusal), samples[i].rule == good);
		if (samples[i].rule != good) {
			SMLM_CHECK(unit, refusal.kind == SMLM_REFUSAL_QUOTA &&
			    refusal.quota.rule == samples[i].rule &&
			    refusal.quota.names_restart &&
			    refusal.quota.restart_index == 1);
			continue;
		}
		SMLM_CHECK(unit, app.message_limit == 64 &&
		    app.restart_count == 2);
		r = smlm_restart_at(&sections, 1);
		SMLM_CHECK(unit, ENDS(r.class_index, r.on_fault, r.on_exit) ==
		    samples[i].ends && r.limit == samples[i].limit &&
		    r.window_ms == samples[i].window_ms);
	}
#undef	ENDS

	/* The section holds the entries it counts and nothing else. */
	for (size_t bytes = 0; bytes < sizeof(quotas); bytes += 2) {
		sections.quotas_bytes = bytes;
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_QUOTA_SECTION_SIZE);
	}
}

/*
 * The table of needs, after the classes and the restarts, the names behind it
 * and the requests behind them: a class of one need and a class of two, the last
 * with a request of one value, then one rule broken at a time.
 * This runtime knows no kind of device, so the rule on that is always the last
 * one broken, by the first need.
 */
static void
test_needs(smlm_unit_t *unit)
{
	enum { TWO = 57, NEEDS = 80, NAMES = 128, REQUEST = 138, SIZE = 152 };
#define	CLASS(needs)							\
	0, 0, 0, 0, 64, 0, 0, 0, 64, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0,	\
	SMLM_IMAGE_PROCESS_MEMORY_NORMAL, (needs), 0, 0,		\
	0, 0, 0, 0, 0, 0, 0, 0
#define	NEED(end, asked)						\
	1, 2, 3, 4, 5, 6, 7, 8, (end), 0, 0, 0, (asked), 0, 0, 0
	static const uint8_t good[SIZE] = { 64, 0, 1, 0, CLASS(1), CLASS(2),
	    0, 0, 2, 2, 1, 0, 0, 0, 1, 0, 0, 0, NEED(3, 0),
	    NEED(6, 0), NEED(10, 14),
	    'l', 'e', 'd', 'l', 'e', 'd', 'l', 'i', 'n', 'e',
	    1, 0, 4, 2, 0xfe, 255, 255, 255, 255, 255, 255, 255, 'D', '7' };
#undef	NEED
#undef	CLASS
	const struct {
		size_t at;
		uint8_t value;
		uint32_t rule, need;
	} samples[] = {
		{ 0, 64, SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN, 0 },
		{ NEEDS + 8, 0, SMLM_IMAGE_QUOTA_RULE_NEED_NAME_EMPTY, 0 },
		{ NEEDS + 8, 6, SMLM_IMAGE_QUOTA_RULE_NEED_NAME_EMPTY, 1 },
		{ NEEDS + 8, 7, SMLM_IMAGE_QUOTA_RULE_NEED_NAME_EMPTY, 1 },
		{ NEEDS + 24, 255, SMLM_IMAGE_QUOTA_RULE_NEED_NAME_EMPTY, 1 },
		/* Requests that end too late and too early for what they hold. */
		{ NEEDS + 16 + 12, 13, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 1 },
		{ NEEDS + 16 + 12, 4, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 1 },
		{ NEEDS + 16 + 12, 15, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 1 },
		{ NEEDS + 12, 1, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 0 },
		{ REQUEST, 0, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 2 },
		{ REQUEST, 2, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 2 },
		{ REQUEST + 1, 255, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 2 },
		{ REQUEST + 3, 0, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 2 },
		{ REQUEST + 3, 32, SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE, 2 },
		{ REQUEST + 12, ' ', SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_CHARACTER,
		    2 },
		{ REQUEST + 13, 0x7f,
		    SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_CHARACTER, 2 },
	};
	uint8_t quotas[SIZE];
	smlm_sections_t sections = { .quotas = quotas,
	    .quotas_bytes = SIZE, .class_count = 2 };
	smlm_app_figures_t app;
	smlm_refusal_t refusal;
	smlm_need_t need;
	smlm_request_t request;

	for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
		memcpy(quotas, good, SIZE);
		quotas[samples[i].at] = samples[i].value;
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.rule == samples[i].rule &&
		    refusal.quota.names_need &&
		    refusal.quota.need_index == samples[i].need);
	}
	/* One name in two classes is no repetition; one in a class is. */
	memcpy(quotas, good, SIZE);
	quotas[NEEDS + 40] = 9;
	quotas[NEEDS + 44] = 0;
	memcpy(quotas + NAMES + 6, "led", 3);
	sections.quotas_bytes = REQUEST - 1;
	SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app, &refusal) &&
	    refusal.quota.rule == SMLM_IMAGE_QUOTA_RULE_NEED_NAME_REPEATED &&
	    refusal.quota.need_index == 2);

	/* A request that asks for no name, and for one longer than any. */
	for (uint8_t asked = 0; asked <= 32; asked += 32) {
		uint8_t longer[SIZE + 32];

		memset(longer, 'x', sizeof(longer));
		memcpy(longer, good, SIZE);
		longer[NEEDS + 44] = (uint8_t)(12 + asked);
		longer[REQUEST + 3] = asked;
		sections.quotas = longer;
		sections.quotas_bytes = REQUEST + 12u + asked;
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_LENGTH &&
		    refusal.quota.need_index == 2);
	}
	/*
	 * Two values that are strings, of the five bytes behind the name: of as many,
	 * of fewer and of more, and of lengths whose sum is five in 32 bits.
	 */
	for (uint32_t i = 0; i < 4; i++) {
		static const uint32_t lengths[][2] = { { 2, 3 }, { 2, 2 }, { 3, 3 },
		    { UINT32_MAX, 6 } };
		uint8_t longer[SIZE + 8 + 5] = { 0 };
		uint8_t *const values = longer + REQUEST + 4;

		memcpy(longer, good, SIZE);
		longer[NEEDS + 44] = sizeof(longer) - REQUEST;
		longer[REQUEST] = 2;
		memset(values, 0, 16);
		for (uint32_t v = 0; v < 2; v++) {
			for (uint32_t b = 0; b < 4; b++)
				values[8 * v + b] =
				    (uint8_t)(lengths[i][v] >> 8 * b);
			values[8 * v + 4] = SMLM_IMAGE_STRING_VALUE;
		}
		memcpy(values + 16, "D7", 2);
		sections.quotas = longer;
		sections.quotas_bytes = sizeof(longer);
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.rule == (i == 0 ?
		    SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN :
		    SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE) &&
		    refusal.quota.need_index == (i == 0 ? 0 : 2));
	}
	sections.quotas = quotas;

	/* The rules on a class: two processes, none, and too many needs. */
	sections.quotas_bytes = SIZE;
	for (uint8_t start = 0; start <= 2; start += 2) {
		memcpy(quotas, good, SIZE);
		quotas[4 + 32 + 16] = start;
		quotas[4 + 32 + 18] = 2;
		/* The restart goes to class 0, which starts one process. */
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.names_class &&
		    refusal.quota.class_index == 1 && refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_CLASS_NEEDS_WITHOUT_ONE_PROCESS);
	}

	/* Every shorter section, each count of needs, and a longer section. */
	memcpy(quotas, good, SIZE);
	for (size_t bytes = 0; bytes < SIZE; bytes++) {
		sections.quotas_bytes = bytes;
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.rule !=
		    SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN);
	}
	sections.quotas_bytes = SIZE;
	for (uint32_t needs = 0; needs <= UINT8_MAX; needs++) {
		quotas[TWO] = (uint8_t)needs;
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && (refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_QUOTA_SECTION_SIZE) == (needs != 2));
	}

	/*
	 * The same needs behind a count of settings: the last is one, or the
	 * last two, and with none or more than the table holds the section is
	 * refused.
	 */
	for (uint32_t settings = 0; settings <= 13; settings++) {
		uint8_t counted[SIZE + 4 + 10 * 16 + 10 * 4] = { 0 };
		uint8_t *at = counted + NEEDS;
		const uint32_t extra = settings > 3 ? settings - 3 : 0;

		memcpy(counted, good, NEEDS);
		/*
		 * The first class counts what the settings leave of its one
		 * need.
		 */
		counted[4 + 21] = settings < 3 ? 1 : 0;
		counted[TWO] = settings < 3 ? (uint8_t)(2 - settings) : 0;
		*at = (uint8_t)settings;
		at += 4;
		memcpy(at, good + NEEDS, NAMES - NEEDS);
		at += NAMES - NEEDS;
		/*
		 * Each more is as the last, of a name of four bytes and no
		 * request.
		 */
		for (uint32_t i = 0; i < extra; i++, at += 16) {
			memcpy(at, good + NAMES - 16, 16);
			at[8] = (uint8_t)(10 + 4 * (i + 1));
		}
		memcpy(at, good + NAMES, 10);
		at += 10;
		for (uint32_t i = 0; i < extra; i++, at += 4)
			memcpy(at, (const uint8_t[]){ 'k', 'e', 'y',
			    (uint8_t)('a' + i) }, 4);
		memcpy(at, good + REQUEST, SIZE - REQUEST);
		at += SIZE - REQUEST;
		sections.quotas = counted;
		sections.quotas_bytes = (size_t)(at - counted);
		sections.settings = true;
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal));
		SMLM_CHECK_EQ(unit, refusal.quota.rule,
		    settings == 0 || settings > SMLM_IMAGE_GREATEST_NEEDS ?
		    SMLM_IMAGE_QUOTA_RULE_SETTINGS_OUT_OF_RANGE :
		    /* The first two needs have one name. */
		    settings >= 3 ?
		    SMLM_IMAGE_QUOTA_RULE_NEED_NAME_REPEATED :
		    SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN);
		for (size_t bytes = 0; bytes < sections.quotas_bytes; bytes++) {
			smlm_sections_t less = sections;

			less.quotas_bytes = bytes;
			SMLM_CHECK(unit, !smlm_quotas_stated(&less, &app,
			    &refusal) && refusal.quota.rule !=
			    SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN);
		}
		/*
		 * A count that wraps with the entries' size, and one that fits
		 * not.
		 */
		memset(counted + NEEDS, 0xff, 4);
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_QUOTA_SECTION_SIZE);
	}
	sections.settings = false;
	sections.quotas = quotas;
	sections.quotas_bytes = SIZE;

	/* A need read by figures judged before the bytes changed. */
	memcpy(quotas, good, SIZE);
	app = (smlm_app_figures_t){ .restart_count = 1, .need_count = 3,
	    .names_bytes = REQUEST - NAMES, .requests_bytes = SIZE - REQUEST };
	need = smlm_need_at(&sections, &app, 2);
	SMLM_CHECK(unit, need.name_bytes == 4 &&
	    memcmp(need.name, "line", 4) == 0 && need.kind[7] == 8);
	SMLM_CHECK(unit, smlm_request_of(&need, &request) &&
	    request.value_count == 1 && request.end_policy == 4 &&
	    request.asked_bytes == 2 &&
	    memcmp(request.asked, "D7", 2) == 0 && request.values[0] == 0xfe);
	quotas[REQUEST]++;
	SMLM_CHECK(unit, !smlm_request_of(&need, &request));
	quotas[NEEDS + 40] = 11;
	SMLM_CHECK_EQ(unit, smlm_need_at(&sections, &app, 2).name_bytes, 0);

	/*
	 * Classes that count fewer needs than were judged: the needs left over
	 * are refused, none goes unjudged.
	 */
	for (uint8_t left = 0; left <= 1; left++) {
		memcpy(quotas, good, SIZE);
		quotas[4 + 21] = left;
		quotas[TWO] = 0;
		SMLM_CHECK(unit, !smlm_needs_stated(&sections, &app,
		    &refusal) && refusal.quota.rule ==
		    SMLM_IMAGE_QUOTA_RULE_NEED_NAME_REPEATED &&
		    refusal.quota.need_index == left);
	}
}

/*
 * The most needs a class states, and one more.
 */
static void
test_most_needs(smlm_unit_t *unit)
{
	enum { MOST = SMLM_IMAGE_GREATEST_NEEDS, HEAD = 36 };
	uint8_t quotas[HEAD + (MOST + 1) * 17] = { 64, 0, 0, 0,
	    [4 + 4] = 64, [4 + 8] = 64, [4 + 16] = 1, [4 + 18] = 1,
	    [4 + 20] = SMLM_IMAGE_PROCESS_MEMORY_NORMAL };
	smlm_app_figures_t app;
	smlm_refusal_t refusal;

	for (uint8_t needs = MOST; needs <= MOST + 1; needs++) {
		smlm_sections_t sections = { .quotas = quotas,
		    .quotas_bytes = HEAD + needs * 17u, .class_count = 1 };

		memset(quotas + HEAD, 0, sizeof(quotas) - HEAD);
		quotas[4 + 21] = needs;
		for (uint8_t i = 0; i < needs; i++) {
			quotas[HEAD + i * 16 + 8] = (uint8_t)(i + 1);
			quotas[HEAD + needs * 16 + i] = (uint8_t)('a' + i);
		}
		SMLM_CHECK(unit, !smlm_quotas_stated(&sections, &app,
		    &refusal) && refusal.quota.rule == (needs == MOST ?
		    SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN :
		    SMLM_IMAGE_QUOTA_RULE_CLASS_NEEDS_TOO_MANY));
	}
}

/*
 * Every program that names message descriptors, under the schema section that
 * states them: admission answers as the specification, and the rules of a
 * descriptor operand are each reached.
 */
static void
test_message_vectors(smlm_unit_t *unit)
{
	bool range = false, frame = false, unused = false, admitted = false;
	smlm_code_storage_t storage;
	const smlm_code_t *code;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	const smlm_vector_t *v;
	size_t scratch_bytes;
	uint8_t *scratch;

	for (size_t i = 0; i < sizeof(smlm_message_vectors) /
	    sizeof(smlm_message_vectors[0]); i++) {
		v = &smlm_message_vectors[i];
		scratch_bytes = vector_scratch(v, v->schemas_bytes);
		scratch = smlm_unit_alloc(scratch_bytes);
		sections = (smlm_sections_t){ .table = v->table,
		    .table_bytes = v->table_bytes, .code = v->code,
		    .code_bytes = v->code_bytes, .schemas = v->schemas,
		    .schemas_bytes = v->schemas_bytes,
		    .quotas = smlm_least_quotas,
		    .quotas_bytes = sizeof(smlm_least_quotas) };
		if (v->verdict == SMLM_VECTOR_REFUSED) {
			SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections,
			    scratch, scratch_bytes, &storage, &code, &refusal),
			    SMLM_REFUSED);
			SMLM_CHECK(unit, refusal_is(&refusal, &v->refusal));
			range |= refusal.instruction.rule ==
			    SMLM_ISA_REASON_DESCRIPTOR_OUT_OF_RANGE;
			frame |= refusal.instruction.rule ==
			    SMLM_ISA_REASON_SLOT_OUT_OF_FRAME;
			unused |= refusal.instruction.rule ==
			    SMLM_ISA_REASON_UNUSED_FIELD_NONZERO;
		} else {
			SMLM_CHECK_EQ(unit, smlm_admit(v->role, &sections,
			    scratch, scratch_bytes, &storage, &code, &refusal),
			    SMLM_ADMITTED);
			admitted = true;
		}
		free(scratch);
	}
	SMLM_CHECK(unit, range && frame && unused && admitted);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_message_vectors),
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_shape_vectors),
	SMLM_UNIT_CASE(test_constant_vectors),
	SMLM_UNIT_CASE(test_root_map_vectors),
	SMLM_UNIT_CASE(test_constant_section_past_bound),
	SMLM_UNIT_CASE(test_class_rules),
	SMLM_UNIT_CASE(test_message_limit),
	SMLM_UNIT_CASE(test_mailboxes),
	SMLM_UNIT_CASE(test_slot_identities),
	SMLM_UNIT_CASE(test_restarts),
	SMLM_UNIT_CASE(test_needs),
	SMLM_UNIT_CASE(test_most_needs),
	SMLM_UNIT_CASE(test_sections_at_any_address),
	SMLM_UNIT_CASE(test_scratch_too_small),
	SMLM_UNIT_CASE(test_table_changed_inside),
	SMLM_UNIT_CASE(test_map_of_one_function),
	SMLM_UNIT_CASE(test_last_byte_of_the_map),
	SMLM_UNIT_CASE(test_ends_of_the_range),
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
