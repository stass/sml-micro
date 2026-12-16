/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The start of a process against its oracle: every process of
 * smlm_process_vectors.h, which tools/gen/vectors.rb writes from the
 * processes of spec/isa with the state the model derives for their start,
 * starts in that state here.  The start's two rules, which no
 * specification states (G1 note, "The start of a process in M1"), are
 * tested on the vectors' programs directly.
 *
 * Every stack is an allocation of exactly its words, so a write past it is
 * a sanitizer report, and is filled with a pattern before the start, so a
 * word the start fails to clear shows.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "interp.h"
#include "smlm_admission_vectors.h"
#include "smlm_process_vectors.h"
#include "unit.h"
#include "units.h"

#define	VECTOR_COUNT	(sizeof(smlm_vectors) / sizeof(smlm_vectors[0]))
#define	PROCESS_COUNT \
	(sizeof(smlm_process_vectors) / sizeof(smlm_process_vectors[0]))

/* What a start that writes nothing leaves in a byte of its storage. */
#define	PATTERN		0xA5
#define	PATTERN_WORD	0xA5A5A5A5u

/*
 * A process and the storage lent to it: the admitted code with its storage,
 * the process storage, and a stack of stack_words words.
 */
typedef struct lent lent_t;

struct lent {
	smlm_code_storage_t	 code_storage;
	smlm_process_storage_t	 storage;
	const smlm_code_t	*code;
	smlm_process_t		*process;
	uint32_t		*stack;
	uint32_t		 stack_words;
};

static void
out_of_memory(void)
{
	fprintf(stderr, "test_process: out of memory\n");
	exit(1);
}

static const smlm_vector_t *
vector_named(const char *name)
{
	size_t i;

	for (i = 0; i < VECTOR_COUNT; i++)
		if (strcmp(smlm_vectors[i].name, name) == 0)
			return (&smlm_vectors[i]);
	fprintf(stderr, "test_process: no vector %s\n", name);
	exit(1);
}

/*
 * Admits the program of a vector, which must be admitted, and lends a
 * stack of stack_words words and process storage, all filled with the
 * pattern.  The program's bytes are the vector's, which nothing writes.
 */
static void
lend(const smlm_vector_t *v, uint32_t stack_words, lent_t *out)
{
	smlm_admission_outcome_t outcome;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	uint8_t *scratch;
	size_t scratch_bytes;

	sections = (smlm_sections_t){
		.table = v->table,
		.code = v->code,
		.table_bytes = v->table_bytes,
		.code_bytes = v->code_bytes,
	};
	scratch_bytes = smlm_admission_scratch_bytes(v->code_bytes);
	scratch = malloc(scratch_bytes + (scratch_bytes == 0));
	if (scratch == NULL)
		out_of_memory();
	outcome = smlm_admit(v->role, &sections, scratch, scratch_bytes,
	    &out->code_storage, &out->code, &refusal);
	free(scratch);
	if (outcome != SMLM_ADMITTED) {
		fprintf(stderr, "test_process: %s is not admitted\n", v->name);
		exit(1);
	}

	out->stack = malloc(stack_words * sizeof(uint32_t) +
	    (stack_words == 0));
	if (out->stack == NULL)
		out_of_memory();
	memset(out->stack, PATTERN, stack_words * sizeof(uint32_t));
	out->stack_words = stack_words;
	memset(&out->storage, PATTERN, sizeof(out->storage));
	out->process = NULL;
}

static void
release(lent_t *l)
{
	free(l->stack);
}

static smlm_start_outcome_t
start(lent_t *l, uint32_t entry, uint32_t scratch_bytes,
    const smlm_test_object_t *object)
{
	smlm_start_t request;

	request = (smlm_start_t){
		.code = l->code,
		.object = object,
		.stack = l->stack,
		.entry = smlm_function_id(entry),
		.stack_words = smlm_words(l->stack_words),
		.scratch_bytes = scratch_bytes,
	};
	return (smlm_process_start(&request, &l->storage, &l->process));
}

/*
 * Whether a start wrote nothing: no process is returned, and the stack and
 * the process storage still hold only the pattern.
 */
static bool
untouched(const lent_t *l)
{
	const uint8_t *bytes;
	size_t i;

	if (l->process != NULL)
		return (false);
	for (i = 0; i < l->stack_words; i++)
		if (l->stack[i] != PATTERN_WORD)
			return (false);
	bytes = l->storage.interpreter_only;
	for (i = 0; i < sizeof(l->storage.interpreter_only); i++)
		if (bytes[i] != PATTERN)
			return (false);
	return (true);
}

/*
 * Whether a started process is in the state of a point: the PC, the status,
 * the frame's slots, the depth, the region state (a bump offset of zero)
 * and no mark beyond the depth.  Every stack word above the frame is zero
 * too: the start clears the whole stack.
 */
static bool
state_is(const lent_t *l, const smlm_vector_point_t *want)
{
	smlm_region_state_t region, saved;
	size_t i;

	if (smlm_process_pc(l->process).raw != want->pc ||
	    smlm_process_status(l->process) != want->status ||
	    smlm_process_depth(l->process) != want->depth)
		return (false);
	region = smlm_process_region(l->process);
	if (region.bump != 0 || region.ceiling != want->ceiling)
		return (false);
	if (smlm_process_mark(l->process, want->depth + 1, &saved))
		return (false);
	for (i = 0; i < l->stack_words; i++)
		if (l->stack[i] != (i < want->slot_count ? want->slots[i] : 0))
			return (false);
	return (true);
}

/*
 * Every process of spec/isa starts in the state its model derives, on a
 * stack of exactly its frame and on one with words to spare.
 */
static void
test_vectors(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p;
	smlm_test_object_t object;
	lent_t l;
	uint32_t spare, words;
	size_t i;

	for (i = 0; i < PROCESS_COUNT; i++) {
		p = &smlm_process_vectors[i];
		object = (smlm_test_object_t){
			.bytes = p->bytes,
			.count = (uint32_t)p->byte_count,
			.owner = p->owner,
		};
		for (spare = 0; spare <= 3; spare += 3) {
			words = (uint32_t)p->start.slot_count + spare;
			lend(p->program, words, &l);
			if (start(&l, p->entry, p->scratch, &object) !=
			    SMLM_STARTED || !state_is(&l, &p->start)) {
				fprintf(stderr, "test_process: %s, stack of "
				    "%u words\n", p->name, words);
				SMLM_CHECK(unit, false);
			}
			release(&l);
		}
	}
}

/*
 * The entry must be a function of the code.  Code with no function is
 * admitted, and every start from it is refused.  The rule is judged before
 * the frame's, so with neither a function nor a stack the entry is named.
 */
static void
test_entry_function_missing(smlm_unit_t *unit)
{
	lent_t l;

	lend(vector_named("isa/golden/golden"), 3, &l);
	SMLM_CHECK_EQ(unit, start(&l, 1, 0, NULL),
	    SMLM_ENTRY_FUNCTION_MISSING);
	SMLM_CHECK(unit, untouched(&l));
	SMLM_CHECK_EQ(unit, start(&l, UINT32_MAX, 0, NULL),
	    SMLM_ENTRY_FUNCTION_MISSING);
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(vector_named("isa/two/two"), 0, &l);
	SMLM_CHECK_EQ(unit, start(&l, 2, 0, NULL),
	    SMLM_ENTRY_FUNCTION_MISSING);
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(vector_named("image/no_function_no_code"), 4, &l);
	SMLM_CHECK_EQ(unit, start(&l, 0, 0, NULL),
	    SMLM_ENTRY_FUNCTION_MISSING);
	SMLM_CHECK(unit, untouched(&l));
	release(&l);
}

/*
 * The frame of the entry function, slots 0 to its last slot, must fit the
 * stack: one word fewer is refused and writes nothing, the exact count
 * starts.  The frame of 256 slots is the largest a function can declare.
 */
static void
test_entry_frame_exceeds_stack(smlm_unit_t *unit)
{
	lent_t l;

	lend(vector_named("isa/golden/golden"), 0, &l);
	SMLM_CHECK_EQ(unit, start(&l, 0, 0, NULL),
	    SMLM_ENTRY_FRAME_EXCEEDS_STACK);
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(vector_named("isa/golden/golden"), 2, &l);
	SMLM_CHECK_EQ(unit, start(&l, 0, 0, NULL),
	    SMLM_ENTRY_FRAME_EXCEEDS_STACK);
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(vector_named("isa/golden/golden"), 3, &l);
	SMLM_CHECK_EQ(unit, start(&l, 0, 0, NULL), SMLM_STARTED);
	release(&l);

	lend(vector_named("isa/wide_frame/wide_frame"), 255, &l);
	SMLM_CHECK_EQ(unit, start(&l, 0, 0, NULL),
	    SMLM_ENTRY_FRAME_EXCEEDS_STACK);
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(vector_named("isa/wide_frame/wide_frame"), 256, &l);
	SMLM_CHECK_EQ(unit, start(&l, 0, 0, NULL), SMLM_STARTED);
	release(&l);
}

/*
 * The scratch size is a number with no memory behind it: any value is the
 * ceiling, the largest included.  No mark is in use, so none can be read.
 */
static void
test_region_state(smlm_unit_t *unit)
{
	smlm_region_state_t region, saved;
	lent_t l;

	lend(vector_named("isa/golden/golden"), 3, &l);
	SMLM_CHECK_EQ(unit, start(&l, 0, UINT32_MAX, NULL), SMLM_STARTED);
	region = smlm_process_region(l.process);
	SMLM_CHECK_EQ(unit, region.bump, 0);
	SMLM_CHECK_EQ(unit, region.ceiling, UINT32_MAX);
	SMLM_CHECK_EQ(unit, smlm_process_depth(l.process), 0);
	SMLM_CHECK(unit, !smlm_process_mark(l.process, 0, &saved));
	SMLM_CHECK(unit, !smlm_process_mark(l.process, 1, &saved));
	SMLM_CHECK(unit, !smlm_process_mark(l.process, SMLM_ISA_REGION_MARKS,
	    &saved));
	release(&l);
}

/*
 * A start writes whole state: started again in the same storage, with
 * another entry, the process is the new start's, whatever the old one
 * left.
 */
static void
test_start_again(smlm_unit_t *unit)
{
	lent_t l;

	lend(vector_named("isa/two/two"), 4, &l);
	SMLM_CHECK_EQ(unit, start(&l, 1, 16, NULL), SMLM_STARTED);
	l.stack[0] = PATTERN_WORD;
	SMLM_CHECK_EQ(unit, start(&l, 0, 0, NULL), SMLM_STARTED);
	SMLM_CHECK_EQ(unit, smlm_process_pc(l.process).raw, 0);
	SMLM_CHECK_EQ(unit, smlm_process_region(l.process).ceiling, 0);
	SMLM_CHECK_EQ(unit, l.stack[0], 0);
	release(&l);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_entry_function_missing),
	SMLM_UNIT_CASE(test_entry_frame_exceeds_stack),
	SMLM_UNIT_CASE(test_region_state),
	SMLM_UNIT_CASE(test_start_again),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
