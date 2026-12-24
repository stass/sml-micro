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
 * derives, each leaving the saved state of the point at the fuel spent.
 * The start's two rules, which no
 * specification states, are tested on
 * the vectors' programs, and a seeded failure of the specification runs on
 * one of them, edited.  The window load's bounds are test_schedules.c's.
 *
 * Every stack is an allocation of exactly its words, so a write past it is
 * a sanitizer report, and is filled with a pattern before the start, so a
 * word the start fails to clear shows.
 *
 * The tests that interpret code run under each dispatch strategy
 * (strategies.h), and the model's calls are the same under every one.  The
 * start's rules, which interpret no code, and the seeded failure run once.
 *
 * On the 32-bit x86 build the float vectors run with the x87 precision
 * control set to SMLM_TEST_X87_PRECISION bits (runtime/test/CMakeLists.txt):
 * the runtime computes with SSE2 and its own conversion routine, so no result
 * depends on it, and each seeded build that uses the x87 fails at the precision
 * that exposes it.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "interp.h"
#include "least_quotas.h"
#include "memory.h"
#include "smlm_admission_vectors.h"
#include "smlm_process_vectors.h"
#include "strategies.h"
#include "unit.h"
#include "units.h"
#include "vectors.h"

#define	PROCESS_COUNT \
	(sizeof(smlm_process_vectors) / sizeof(smlm_process_vectors[0]))
#define	START_COUNT \
	(sizeof(smlm_start_vectors) / sizeof(smlm_start_vectors[0]))

/* What a start that writes nothing leaves in a byte of its storage. */
#define	PATTERN		0xA5
#define	PATTERN_WORD	0xA5A5A5A5u

/*
 * A process and the storage lent to it: the admitted code with its
 * storage, the process storage, and a stack of stack_words words; watch
 * holds the strategy its calls run under and names them for the watchdog
 * (support.h).
 */
typedef struct lent lent_t;

struct lent {
	smlm_code_storage_t	 code_storage;
	smlm_process_storage_t	 storage;
	const smlm_code_t	*code;
	/* The object memory of a program with byte strings (memory.h). */
	smlm_memory_t		*memory;
	smlm_process_t		*process;
	uint32_t		*stack;
	uint32_t		 stack_words;
	smlm_watch_t		 watch;
};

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
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = v->table,
		.code = v->code,
		.table_bytes = v->table_bytes,
		.code_bytes = v->code_bytes,
		.constants = v->constants,
		.constants_bytes = v->constants_bytes,
	};
	out->memory = smlm_unit_alloc(sizeof(*out->memory));
	scratch_bytes = smlm_admission_scratch_bytes(&(smlm_sections_t){
	    .table = v->table, .table_bytes = v->table_bytes,
	    .code_bytes = v->code_bytes });
	scratch = smlm_unit_alloc(scratch_bytes);
	/* Every bit set: admission must clear the map it is lent. */
	memset(scratch, 0xFF, scratch_bytes);
	out->watch = (smlm_watch_t){ .what = v->name,
	    .strategy = smlm_strategy() };
	outcome = smlm_memory_lend(out->memory, &sections) ?
	    smlm_admit(v->role, &sections, scratch, scratch_bytes,
	    &out->code_storage, &out->code, &refusal) :
	    SMLM_REFUSED;
	free(scratch);
	if (outcome != SMLM_ADMITTED ||
	    !smlm_memory_open(out->memory, out->code)) {
		fprintf(stderr, "test_process: %s is not admitted\n", v->name);
		exit(1);
	}

	out->stack = smlm_unit_alloc(stack_words * sizeof(uint32_t));
	memset(out->stack, PATTERN, stack_words * sizeof(uint32_t));
	out->stack_words = stack_words;
	memset(&out->storage, PATTERN, sizeof(out->storage));
	out->process = NULL;
}

static void
release(lent_t *l)
{
	free(l->memory);
	free(l->stack);
}

static smlm_start_outcome_t
start(lent_t *l, uint32_t entry, uint32_t scratch_bytes)
{
	smlm_start_t request;

	request = (smlm_start_t){
		.code = l->code,
		.objects = l->memory->objects,
		.stack = l->stack,
		.entry = smlm_function_id(entry),
		.stack_words = smlm_words(l->stack_words),
		.scratch_bytes = scratch_bytes,
	};
	return (smlm_process_start(&request, &l->storage, &l->process));
}

/* Whether a start was refused, and by the class rule given. */
static bool
refused_by(smlm_start_outcome_t outcome, smlm_isa_class_rule_t rule)
{
	return (!outcome.started && outcome.refused == rule);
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
	    smlm_process_base(l->process).raw != want->base ||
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
		if (l->stack[i] != (i < want->word_count ? want->words[i] : 0))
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
	lent_t l;
	uint32_t spare, words;
	size_t i;

	for (i = 0; i < PROCESS_COUNT; i++) {
		p = &smlm_process_vectors[i];
		for (spare = 0; spare <= 3; spare += 3) {
			words = p->stack_words + spare;
			lend(p->program, words, &l);
			if (!start(&l, p->entry, p->scratch).started ||
			    !state_is(&l, &p->points[0])) {
				fprintf(stderr, "test_process: %s, stack of "
				    "%u words\n", p->name, words);
				SMLM_CHECK(unit, false);
			}
			release(&l);
		}
	}
}

/*
 * Every start of spec/isa whose class has no argument words, on a stack of
 * the class's words: the start reports the class rule the specification
 * reports first, or starts when it reports none, and a refused start
 * writes nothing.
 */
static void
test_start_vectors(smlm_unit_t *unit)
{
	const smlm_start_vector_t *s;
	smlm_start_outcome_t outcome;
	lent_t l;
	size_t i;

	for (i = 0; i < START_COUNT; i++) {
		s = &smlm_start_vectors[i];
		lend(s->program, s->stack_words, &l);
		outcome = start(&l, s->entry, 0);
		if (outcome.started != s->starts ||
		    (!s->starts && (outcome.refused != s->refused ||
		    !untouched(&l)))) {
			fprintf(stderr, "test_process: start of %s\n",
			    s->name);
			SMLM_CHECK(unit, false);
		}
		release(&l);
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

	lend(smlm_vector_named("isa/golden/golden"), 3, &l);
	SMLM_CHECK(unit, refused_by(start(&l, 1, 0),
	    SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING));
	SMLM_CHECK(unit, untouched(&l));
	SMLM_CHECK(unit, refused_by(start(&l, UINT32_MAX, 0),
	    SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING));
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(smlm_vector_named("isa/two/two"), 0, &l);
	SMLM_CHECK(unit, refused_by(start(&l, 2, 0),
	    SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING));
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(smlm_vector_named("image/no_function_no_code"), 4, &l);
	SMLM_CHECK(unit, refused_by(start(&l, 0, 0),
	    SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING));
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

	lend(smlm_vector_named("isa/golden/golden"), 0, &l);
	SMLM_CHECK(unit, refused_by(start(&l, 0, 0),
	    SMLM_ISA_CLASS_RULE_ENTRY_FRAME_EXCEEDS_STACK));
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(smlm_vector_named("isa/golden/golden"), 2, &l);
	SMLM_CHECK(unit, refused_by(start(&l, 0, 0),
	    SMLM_ISA_CLASS_RULE_ENTRY_FRAME_EXCEEDS_STACK));
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(smlm_vector_named("isa/golden/golden"), 3, &l);
	SMLM_CHECK(unit, start(&l, 0, 0).started);
	release(&l);

	lend(smlm_vector_named("isa/wide_frame/wide_frame"), 255, &l);
	SMLM_CHECK(unit, refused_by(start(&l, 0, 0),
	    SMLM_ISA_CLASS_RULE_ENTRY_FRAME_EXCEEDS_STACK));
	SMLM_CHECK(unit, untouched(&l));
	release(&l);

	lend(smlm_vector_named("isa/wide_frame/wide_frame"), 256, &l);
	SMLM_CHECK(unit, start(&l, 0, 0).started);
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

	lend(smlm_vector_named("isa/golden/golden"), 3, &l);
	SMLM_CHECK(unit, start(&l, 0, UINT32_MAX).started);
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

	lend(smlm_vector_named("isa/two/two"), 4, &l);
	SMLM_CHECK(unit, start(&l, 1, 16).started);
	l.stack[0] = PATTERN_WORD;
	SMLM_CHECK(unit, start(&l, 0, 0).started);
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
	case SMLM_ISA_RESULT_RETURNED:
		return (got->words == p->value);
	case SMLM_ISA_RESULT_FAULTED:
		return (got->fault == p->fault);
	case SMLM_ISA_RESULT_YIELDED:
	case SMLM_ISA_RESULT_WAITING:
	case SMLM_ISA_RESULT_STOPPED:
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
	smlm_call_work_t ignored;
	lent_t l;
	uint32_t quantum, spent;
	size_t i;

	schedule = r->schedule;
	*calls = 0;
	lend(p->program, p->stack_words, &l);
	if (!start(&l, p->entry, p->scratch).started) {
		release(&l);
		return (false);
	}
	memset(&l.code_storage, PATTERN, sizeof(l.code_storage));

	spent = 0;
	for (i = 0; i < schedule->count && i < r->call_count; i++) {
		quantum = schedule->quanta[i];
		l.watch.call = (uint32_t)i;
		got = smlm_watched_interpret(&l.watch, l.process,
		    smlm_fuel(quantum), &ignored, NULL);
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
 * Whether the build runs a schedule.  The sanitizers find nothing more in
 * the other schedules, which move the preemptions in code already admitted,
 * and slow every run, which admits its process again: they run the two
 * named here, the plain build all.
 */
static bool
schedule_runs(const smlm_vector_schedule_t *schedule)
{
#ifdef SMLM_SANITIZED
	static const char *const named[] = { "whole", "u1" };
	size_t i;

	for (i = 0; i < sizeof(named) / sizeof(named[0]); i++)
		if (strcmp(schedule->name, named[i]) == 0)
			return (true);
	return (false);
#else
	(void)schedule;
	return (true);
#endif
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
			if (!schedule_runs(r->schedule))
				continue;
			if (!run_matches(p, r, &calls)) {
				fprintf(stderr, "test_process: %s under %s, "
				    "after %zu matching calls\n", p->name,
				    r->schedule->name, calls);
				SMLM_CHECK(unit, false);
			}
		}
	}
}

/* The regions program, its second region of limit bytes. */
static void
write_regions(smlm_asm_t *p, uint32_t limit)
{
	smlm_op_li(p, 0, 0x1170);
	smlm_op_lih(p, 0, 1);
	smlm_op_enter(p, 0);
	smlm_op_li(p, 0, limit);
	smlm_op_enter(p, 0);
	smlm_op_li(p, 0, 128);
	smlm_op_enter(p, 0);
	smlm_op_leave(p);
	smlm_op_leave(p);
	smlm_op_leave(p);
	smlm_op_halt(p, 0);
}

/*
 * A seeded failure of the specification runs: the regions process with
 * the limit of its second region loaded as 17 bytes in place of 16, run
 * under the schedule u2, matches the model's first two calls (LI and LIH,
 * then the first ENTER) and differs at the third, whose edited LI leaves
 * 17 in r0 before the second ENTER waits for fuel, so the comparison can
 * fail.
 */
static void
test_runs_seed(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p;
	smlm_asm_t code = { .size = 0 }, own = { .size = 0 };
	smlm_process_vector_t seeded;
	smlm_vector_t edited;
	size_t calls, i;

	p = smlm_process_vector_named("isa/regions/regions");
	write_regions(&own, 16);
	SMLM_CHECK(unit, smlm_vector_is("isa/regions/regions", &own));
	write_regions(&code, 17);
	edited = *p->program;
	edited.code = code.bytes;
	edited.code_bytes = smlm_asm_finish(&code);
	seeded = *p;
	seeded.program = &edited;
	for (i = 0; i < seeded.run_count; i++) {
		if (strcmp(seeded.runs[i].schedule->name, "u2") != 0)
			continue;
		SMLM_CHECK(unit, !run_matches(&seeded, &seeded.runs[i],
		    &calls));
		SMLM_CHECK(unit, calls == 2);
		return;
	}
	SMLM_CHECK(unit, false);
}

/* The cases that interpret code, run under each strategy. */
static const smlm_unit_case_t each_strategy[] = {
	SMLM_UNIT_CASE(test_runs),
};

/* The start's rules and the seeded failure, run once. */
static const smlm_unit_case_t once[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_start_vectors),
	SMLM_UNIT_CASE(test_runs_seed),
	SMLM_UNIT_CASE(test_entry_function_missing),
	SMLM_UNIT_CASE(test_entry_frame_exceeds_stack),
	SMLM_UNIT_CASE(test_region_state),
	SMLM_UNIT_CASE(test_start_again),
};

#if defined(SMLM_TEST_X87_PRECISION)
/*
 * Sets the precision control of the x87, bits 8 and 9 of its control word:
 * 10 rounds each result to a 53-bit significand, 11 to a 64-bit one (Intel
 * SDM volume 1, section 8.1.5.2 (doc-reference-ok), from memory, not checked against a pinned
 * copy; on Linux, whose default is 64 bits, the cast seed fails only if the
 * setting takes effect).  C has no way to set it.
 */
static void
set_x87_precision(void)
{
	static_assert(SMLM_TEST_X87_PRECISION == 53 ||
	    SMLM_TEST_X87_PRECISION == 64, "x87 precision: 53 or 64 bits");
	uint16_t control;

	__asm__ volatile ("fnstcw %0" : "=m" (control));
	control = (uint16_t)((control & ~0x0300u) |
	    (SMLM_TEST_X87_PRECISION == 53 ? 0x0200u : 0x0300u));
	__asm__ volatile ("fldcw %0" : : "m" (control));
}
#endif

int
main(int argc, char *argv[])
{
#if defined(SMLM_TEST_X87_PRECISION)
	set_x87_precision();
#endif
	return (smlm_strategies_main(each_strategy, sizeof(each_strategy) /
	    sizeof(each_strategy[0]), once, sizeof(once) / sizeof(once[0]),
	    argc, argv));
}
