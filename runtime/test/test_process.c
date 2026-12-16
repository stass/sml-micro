/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The start of a process and the interpreter against their oracle: every
 * process of smlm_process_vectors.h, which tools/gen/vectors.rb writes from
 * the processes of spec/isa with every point the model derives for their run
 * and their calls under every schedule it states, starts in the state of its
 * first point here, and under each schedule returns the calls the model
 * derives, each leaving the saved state of the point at the fuel spent
 * (design section 9, "Execution contract").  The start's two rules, which no
 * specification states (design section 9, "A slot machine"), and GET8's
 * bounds are tested on the vectors' programs, edited; so is a seeded failure
 * of the specification runs.
 *
 * Every stack is an allocation of exactly its words, so a write past it is
 * a sanitizer report, and is filled with a pattern before the start, so a
 * word the start fails to clear shows.
 *
 * The tests that interpret code run in each mode, each dispatch strategy
 * with block fuel charging off and on (modes.h; design section 9, "The off
 * switch"): lend() admits the code with advances when the mode has block
 * charging on, and the model's calls are the same in every mode.  The
 * start's rules, which interpret no code, and the seeded failure run once.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "interp.h"
#include "modes.h"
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
 * A process and the storage lent to it: the admitted code with its storage
 * and its advances (NULL when block charging is off), the process storage,
 * and a stack of stack_words words; watch holds the mode it was lent in
 * and names its calls for the watchdog (support.h).
 */
typedef struct lent lent_t;

struct lent {
	smlm_code_storage_t	 code_storage;
	smlm_process_storage_t	 storage;
	const smlm_code_t	*code;
	smlm_advance_t		*advances;
	smlm_process_t		*process;
	uint32_t		*stack;
	uint32_t		 stack_words;
	smlm_watch_t		 watch;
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
	size_t count, scratch_bytes;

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
	count = smlm_admission_advance_count(v->code_bytes);
	out->watch = (smlm_watch_t){ .what = v->name, .mode = smlm_mode() };
	out->advances = NULL;
	if (out->watch.mode.block_charging) {
		out->advances = malloc(count * sizeof(*out->advances) +
		    (count == 0));
		if (out->advances == NULL)
			out_of_memory();
	}
	outcome = smlm_admit(v->role, &sections, scratch, scratch_bytes,
	    out->advances, count, &out->code_storage, &out->code, &refusal);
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
	free(l->advances);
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
 * the frame's slots, the depth, the region state (a bump offset of zero),
 * what each live mark saved (a bump offset of zero and the point's
 * ceiling) and no mark beyond the depth.  Every stack word above the frame
 * is zero too: the start clears the whole stack, and no step of the slice
 * writes outside the frame.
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
	for (i = 0; i < want->depth; i++)
		if (!smlm_process_mark(l->process, (uint32_t)i + 1, &saved) ||
		    saved.bump != 0 || saved.ceiling != want->marks[i])
			return (false);
	if (smlm_process_mark(l->process, want->depth + 1, &saved))
		return (false);
	for (i = 0; i < l->stack_words; i++)
		if (l->stack[i] != (i < want->slot_count ? want->slots[i] : 0))
			return (false);
	return (true);
}

/*
 * Every process of spec/isa starts in the state of its first point, on a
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
			words = (uint32_t)p->points[0].slot_count + spare;
			lend(p->program, words, &l);
			if (start(&l, p->entry, p->scratch, &object) !=
			    SMLM_STARTED || !state_is(&l, &p->points[0])) {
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

/* The point of a process at a fuel count, or NULL if its run has none. */
static const smlm_vector_point_t *
point_at(const smlm_process_vector_t *p, uint32_t spent)
{
	size_t i;

	for (i = 0; i < p->point_count; i++)
		if (p->points[i].spent == spent)
			return (&p->points[i]);
	return (NULL);
}

/*
 * Whether a call returned what the model's row says: its result, the fuel
 * it left, and the result's payload: the fuel needed, or the payload of the
 * process's end.
 */
static bool
call_is(const smlm_call_t *got, const smlm_vector_call_t *want,
    const smlm_process_vector_t *p)
{
	if (got->result != want->result || got->left.raw != want->left)
		return (false);
	switch (want->result) {
	case SMLM_ISA_RESULT_OUT_OF_FUEL:
		return (got->needed.raw == want->needed);
	case SMLM_ISA_RESULT_HALTED:
		return (got->value == p->value);
	case SMLM_ISA_RESULT_FAULTED:
		return (got->fault == p->fault);
	case SMLM_ISA_RESULT_YIELDED:
		return (true);
	}
	return (false);
}

/*
 * Runs process p under the schedule of run r, one call for each quantum,
 * and returns whether every call and the state after it are the model's,
 * and the count of calls and the fuel spent after the last are the run's
 * final ones.  *calls is the count of calls that matched.  The fuel spent
 * is what the calls were given and did not leave.  The caller's storage of
 * the admitted code is overwritten after the start, so the calls run on
 * the process's own copy of it.
 */
static bool
run_matches(const smlm_process_vector_t *p, const smlm_vector_run_t *r,
    size_t *calls)
{
	const smlm_vector_point_t *after;
	const smlm_vector_schedule_t *schedule;
	smlm_call_t got;
	smlm_test_object_t object;
	lent_t l;
	uint32_t quantum, spent;
	size_t i;

	object = (smlm_test_object_t){
		.bytes = p->bytes,
		.count = (uint32_t)p->byte_count,
		.owner = p->owner,
	};
	schedule = r->schedule;
	*calls = 0;
	lend(p->program, (uint32_t)p->points[0].slot_count, &l);
	if (start(&l, p->entry, p->scratch, &object) != SMLM_STARTED) {
		release(&l);
		return (false);
	}
	memset(&l.code_storage, PATTERN, sizeof(l.code_storage));

	spent = 0;
	for (i = 0; i < schedule->count && i < r->call_count; i++) {
		quantum = schedule->quanta[i];
		l.watch.call = (uint32_t)i;
		got = smlm_watched_interpret(&l.watch, l.process,
		    smlm_fuel(quantum));
		if (got.left.raw > quantum)
			break;
		spent += quantum - got.left.raw;
		after = point_at(p, r->calls[i].spent);
		if (!call_is(&got, &r->calls[i], p) ||
		    spent != r->calls[i].spent || after == NULL ||
		    !state_is(&l, after))
			break;
	}
	release(&l);
	*calls = i;
	return (i == schedule->count && i == r->call_count &&
	    i == r->final_calls && spent == r->final_spent);
}

/*
 * Specification runs: every process of spec/isa under every schedule the
 * specification states returns the model's call for each quantum, and the
 * saved state after each call is the model's point at the fuel spent.
 */
static void
test_runs(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p;
	const smlm_vector_run_t *r;
	size_t calls, i, j;

	for (i = 0; i < PROCESS_COUNT; i++) {
		p = &smlm_process_vectors[i];
		for (j = 0; j < p->run_count; j++) {
			r = &p->runs[j];
			if (!run_matches(p, r, &calls)) {
				fprintf(stderr, "test_process: %s under %s, "
				    "after %zu matching calls\n", p->name,
				    r->schedule->name, calls);
				SMLM_CHECK(unit, false);
			}
		}
	}
}

/*
 * The program of a vector with the low byte of one code unit changed, in
 * code, which must hold the vector's code; *edited is the vector with that
 * code.  The byte edited must hold was before the edit.
 */
static void
edit_unit(smlm_unit_t *unit, const smlm_vector_t *v, uint32_t at,
    uint8_t was, uint8_t now, uint8_t *code, size_t code_bytes,
    smlm_vector_t *edited)
{
	SMLM_CHECK(unit, v->code_bytes <= code_bytes && 2 * at < v->code_bytes);
	if (v->code_bytes > code_bytes || 2 * at >= v->code_bytes)
		exit(1);
	memcpy(code, v->code, v->code_bytes);
	/* Code units are little-endian: the low byte comes first. */
	SMLM_CHECK_EQ(unit, code[2 * at], was);
	code[2 * at] = now;
	*edited = *v;
	edited->code = code;
}

/*
 * A seeded failure of the specification runs: the regions process with
 * its second ENTER opening 17 bytes in place of 16, run under the
 * schedule u2, matches the model's first call (ENTER 64) and differs at
 * the second, the edited ENTER, so the comparison can fail.
 */
static void
test_runs_seed(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p;
	smlm_process_vector_t seeded;
	smlm_vector_t edited;
	uint8_t code[64];
	size_t calls, i;

	p = NULL;
	for (i = 0; i < PROCESS_COUNT; i++)
		if (strcmp(smlm_process_vectors[i].name,
		    "isa/regions/regions") == 0)
			p = &smlm_process_vectors[i];
	SMLM_CHECK(unit, p != NULL);
	if (p == NULL)
		return;
	/* The trailing unit of ENTER 16 at PC 2. */
	edit_unit(unit, p->program, 3, 0x10, 0x11, code, sizeof(code),
	    &edited);
	seeded = *p;
	seeded.program = &edited;
	for (i = 0; i < seeded.run_count; i++) {
		if (strcmp(seeded.runs[i].schedule->name, "u2") != 0)
			continue;
		SMLM_CHECK(unit, !run_matches(&seeded, &seeded.runs[i],
		    &calls));
		SMLM_CHECK(unit, calls == 1);
		return;
	}
	SMLM_CHECK(unit, false);
}

/*
 * GET8's bounds: each of its three tests and its owner lookup, on the get8
 * program, with one edit each.  The program is LI r1,7 (owner); LI r2,0
 * (bit offset); LI r3,32 (bit length); GET8 r0,r1,0 at PC 6; GET8 r4,r1,3
 * at PC 8; ADD r0,r4; HALT r0 at PC 11.  Each of these faults with Bounds
 * at its GET8, paid for: a bit offset of 4, not a multiple of eight; byte 3
 * of an object of three bytes, inside the view's 32 bits; and the owner
 * word 0, null even for an object given under it.  Unedited, over four
 * bytes, the program reads bytes 0 and 3 and halts with 0x55, so the
 * object is read.
 */
static void
test_get8_bounds(smlm_unit_t *unit)
{
	static const uint8_t bytes[] = { 0x11, 0x22, 0x33, 0x44 };
	static const struct {
		const char		*what;
		uint32_t		 at;	/* the code unit edited */
		uint8_t			 was;
		uint8_t			 now;
		uint32_t		 owner;
		uint32_t		 count;	/* of the object's bytes */
		uint32_t		 pc;	/* after the call */
		uint32_t		 left;	/* of a quantum of 64 */
		smlm_isa_result_t	 result;
	} edits[] = {
		{ "unedited", 1, 0x07, 0x07, 7, 4, 11, 55,
		    SMLM_ISA_RESULT_HALTED },
		{ "offset 4", 3, 0x00, 0x04, 7, 4, 6, 59,
		    SMLM_ISA_RESULT_FAULTED },
		{ "byte 3 of 3", 1, 0x07, 0x07, 7, 3, 8, 57,
		    SMLM_ISA_RESULT_FAULTED },
		{ "owner word 0", 1, 0x07, 0x00, 0, 4, 6, 59,
		    SMLM_ISA_RESULT_FAULTED },
	};
	smlm_call_t got;
	smlm_test_object_t object;
	smlm_vector_t edited;
	lent_t l;
	uint8_t code[64];
	size_t i;

	for (i = 0; i < sizeof(edits) / sizeof(edits[0]); i++) {
		edit_unit(unit, vector_named("isa/get8/get8"), edits[i].at,
		    edits[i].was, edits[i].now, code, sizeof(code), &edited);
		object = (smlm_test_object_t){
			.bytes = bytes,
			.count = edits[i].count,
			.owner = edits[i].owner,
		};
		/* A stack of the frame's five slots, r0 to r4. */
		lend(&edited, 5, &l);
		SMLM_CHECK_EQ(unit, start(&l, 0, 0, &object), SMLM_STARTED);
		got = smlm_watched_interpret(&l.watch, l.process,
		    smlm_fuel(64));
		if (got.result != edits[i].result || got.left.raw !=
		    edits[i].left || smlm_process_pc(l.process).raw !=
		    edits[i].pc || (got.result == SMLM_ISA_RESULT_HALTED ?
		    got.value != 0x55 : got.fault != SMLM_ISA_FAULT_BOUNDS)) {
			fprintf(stderr, "test_process: get8, %s\n",
			    edits[i].what);
			SMLM_CHECK(unit, false);
		}
		release(&l);
	}
}

/* The cases that interpret code, run in each mode. */
static const smlm_unit_case_t each_mode[] = {
	SMLM_UNIT_CASE(test_runs),
	SMLM_UNIT_CASE(test_get8_bounds),
};

/* The start's rules and the seeded failure, run once. */
static const smlm_unit_case_t once[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_runs_seed),
	SMLM_UNIT_CASE(test_entry_function_missing),
	SMLM_UNIT_CASE(test_entry_frame_exceeds_stack),
	SMLM_UNIT_CASE(test_region_state),
	SMLM_UNIT_CASE(test_start_again),
};

int
main(int argc, char *argv[])
{
	return (smlm_modes_main(each_mode, sizeof(each_mode) /
	    sizeof(each_mode[0]), once, sizeof(once) / sizeof(once[0]), argc,
	    argv));
}
