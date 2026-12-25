/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of admission and of the interpreter; the input format is
 * in fuzz_admission.h.  Besides the sanitizers' reports, the target aborts
 * where admission or the interpreter breaks one of these promises:
 *
 * - admission: it answers for any input, and the instructions of admitted
 *   code hold what the interpreter relies on (walk_admitted);
 * - the verifier (verifier.h): it answers for any admitted code, whatever
 *   its scratch held, and a breach names an instruction start of a
 *   function of the code (verify_admitted);
 * - admission and the interpreter: neither writes the bytes of the sections;
 * - the start: it starts function 0 on a stack of exactly its frame, and
 *   refuses code with no function 0 with entry_function_missing;
 * - every call: it leaves at most its quantum; its result agrees with the
 *   status; the readers of the region marks agree with the depth; the PC is
 *   an instruction start of a function of the code (the entry function or
 *   one reached from it by CALL or TAILCALL); out of fuel names the cost of
 *   the pending step, which is more than the fuel left;
 * - the dispatch strategies: the code runs under the schedule once for each,
 *   side by side, and every call gives the same answer and fuel work under
 *   each, polls at the same fuel, never more than POLL apart, and leaves the
 *   same saved state, slots included;
 * - an ended process: a call returns the same end and spends nothing;
 * - the fuel the scheduled runs spend, each call's quantum less the fuel
 *   it left: one more process under the reference strategy of support.h,
 *   given that fuel in as few calls as its yields allow, spends exactly that
 *   and stops in the same state, slots included, and at the same end.
 *
 * Each process lives in allocations of exactly its size, so a read or write
 * outside its stack or storage is a sanitizer report, and it is started from
 * a copy of the admitted code in storage freed right after the start, so a
 * process that kept a pointer to it reads freed memory.  Every call of the
 * interpreter is watched (support.h).
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include "admission.h"
#include "fuzz_admission.h"
#include "instr.h"
#include "interp.h"
#include "least_quotas.h"
#include "sample_devices.h"
#include "support.h"
#include "units.h"
#include "verifier.h"

/* A process with the stack and the storage the target lends it. */
typedef struct fuzz_process fuzz_process_t;

struct fuzz_process {
	smlm_process_storage_t	*storage;
	smlm_process_t		*process;
	uint32_t		*stack;
};

/* The schedule's bytes and their count. */
typedef struct fuzz_schedule fuzz_schedule_t;

struct fuzz_schedule {
	const uint8_t	*bytes;
	size_t		 count;
};

static void	*allocate(size_t n);
static bool	 branches_land(const smlm_code_t *code,
    const smlm_function_t *function, const bool *starts);
static void	 check_call(const smlm_code_t *code, const bool *starts,
    const smlm_process_t *process, smlm_fuel_t given,
    const smlm_call_t *call);
static uint8_t	*copy(const uint8_t *bytes, size_t n);
static bool	 scopes_whole(const smlm_code_t *code,
    const smlm_function_t *function, uint32_t target);
static bool	 instructions_hold(const smlm_code_t *code,
    const smlm_function_t *function, bool *starts);
static smlm_start_outcome_t lend(fuzz_process_t *p, const smlm_code_t *code,
    uint32_t words);
static smlm_fuel_t quantum(const fuzz_schedule_t *schedule, uint32_t call);
static void	 release(fuzz_process_t *p);
static void	 require(bool holds, const char *broken);
static void	 run_entry_function(const smlm_code_t *code,
    const bool *starts, const fuzz_schedule_t *schedule,
    smlm_fuzz_report_t *report);
static uint32_t	 run_reference(smlm_process_t *process, uint32_t fuel,
    smlm_call_t *last);
static uint32_t	 run_scheduled(const smlm_code_t *code, const bool *starts,
    fuzz_process_t *scheduled, uint32_t words,
    const fuzz_schedule_t *schedule, smlm_fuzz_report_t *report,
    smlm_call_t *last);
static smlm_watch_t scheduled_watch(size_t i, uint32_t call,
    smlm_polls_t *polls);
static bool stopped(const fuzz_schedule_t *schedule, uint32_t call);
static void	 verify_admitted(const smlm_code_t *code, const bool *starts);
static bool	 walk_admitted(const smlm_code_t *code, bool *starts);

/* The scratch size of every process, a number with no memory behind it. */
#define	SCRATCH_BYTES	64

/* The quota section of a class with a need of each kind, of one-byte names. */
#define	QUOTAS_WITH_NEEDS						\
	(SMLM_IMAGE_APP_QUOTA_SIZE + SMLM_IMAGE_PROCESS_CLASS_SIZE +	\
	    SAMPLE_KINDS * (SMLM_IMAGE_PROCESS_NEED_SIZE + 1))

/*
 * Writes that section to out and returns its size.  The stack of the class
 * holds any frame, and its process no more than the figures admission reads.
 */
static size_t
quotas_with_needs(uint8_t out[QUOTAS_WITH_NEEDS])
{
	uint8_t *class = out + SMLM_IMAGE_APP_QUOTA_SIZE;
	uint8_t *need = class + SMLM_IMAGE_PROCESS_CLASS_SIZE;

	memset(out, 0, QUOTAS_WITH_NEEDS);
	memcpy(out, smlm_least_quotas, sizeof(smlm_least_quotas));
	class[SMLM_IMAGE_PROCESS_CLASS_STACK_BYTES_OFFSET + 2] = 0x10;
	class[SMLM_IMAGE_PROCESS_CLASS_HEAP_SPACE_BYTES_OFFSET] = 64;
	class[SMLM_IMAGE_PROCESS_CLASS_START_OFFSET] = 1;
	class[SMLM_IMAGE_PROCESS_CLASS_SLOTS_OFFSET] = 1;
	class[SMLM_IMAGE_PROCESS_CLASS_MEMORY_OFFSET] =
	    SMLM_IMAGE_PROCESS_MEMORY_NORMAL;
	class[SMLM_IMAGE_PROCESS_CLASS_NEEDS_OFFSET] = SAMPLE_KINDS;
	for (uint8_t i = 0; i < SAMPLE_KINDS; i++) {
		memcpy(need + SMLM_IMAGE_PROCESS_NEED_KIND_OFFSET,
		    sample_kinds[i].identification, SMLM_KIND_IDENTIFICATION);
		need[SMLM_IMAGE_PROCESS_NEED_NAME_END_OFFSET] = i + 1;
		need += SMLM_IMAGE_PROCESS_NEED_SIZE;
	}
	for (uint8_t i = 0; i < SAMPLE_KINDS; i++)
		need[i] = 'a' + i;
	return (QUOTAS_WITH_NEEDS);
}

smlm_admission_outcome_t
smlm_fuzz_admission(const uint8_t *data, size_t size,
    smlm_fuzz_report_t *report)
{
	smlm_code_storage_t storage;
	smlm_admission_outcome_t outcome;
	fuzz_schedule_t schedule;
	smlm_sections_t sections;
	smlm_isa_role_t role;
	uint8_t quotas[QUOTAS_WITH_NEEDS];
	const smlm_kind_t *needs[SAMPLE_KINDS];
	const smlm_code_t *code;
	const uint8_t *code_at, *schedule_at, *shapes_at, *table_at;
	uint8_t *code_copy, *schedule_copy, *scratch, *shapes_copy;
	uint8_t *table_copy;
	size_t code_bytes, header, scratch_bytes, shapes_bytes, starts_bytes;
	size_t table_bytes;
	bool *starts;

	bzero(report, sizeof(*report));
	if (size > SMLM_FUZZ_MAX_INPUT)
		size = SMLM_FUZZ_MAX_INPUT;
	role = size > 0 && (data[0] & SMLM_FUZZ_TEST_ROLE) != 0 ?
	    SMLM_ISA_ROLE_TEST :
	    SMLM_ISA_ROLE_APP;
	table_bytes = size > 1 ? data[1] : 0;
	if (table_bytes > SMLM_FUZZ_MAX_TABLE)
		table_bytes = SMLM_FUZZ_MAX_TABLE;
	schedule.count = size > 2 ? data[2] : 0;
	shapes_bytes = size > 3 ? data[3] : 0;
	header = size < SMLM_FUZZ_HEADER ? size : SMLM_FUZZ_HEADER;
	if (table_bytes > size - header)
		table_bytes = size - header;
	if (schedule.count > size - header - table_bytes)
		schedule.count = size - header - table_bytes;
	if (shapes_bytes > size - header - table_bytes - schedule.count)
		shapes_bytes = size - header - table_bytes - schedule.count;

	code_bytes = size - header - table_bytes - schedule.count -
	    shapes_bytes;
	/*
	 * data may be NULL when size is 0: no offset is applied to it then,
	 * and a section of no bytes is not read.
	 */
	table_at = size > 0 ? data + header : NULL;
	schedule_at = size > 0 ? table_at + table_bytes : NULL;
	shapes_at = size > 0 ? schedule_at + schedule.count : NULL;
	code_at = size > 0 ? shapes_at + shapes_bytes : NULL;
	table_copy = copy(table_at, table_bytes);
	schedule_copy = copy(schedule_at, schedule.count);
	schedule.bytes = schedule_copy;
	shapes_copy = copy(shapes_at, shapes_bytes);
	code_copy = copy(code_at, code_bytes);
	sections = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = table_copy,
		.table_bytes = table_bytes,
		.code = code_copy,
		.code_bytes = code_bytes,
		.shapes = shapes_copy,
		.shapes_bytes = shapes_bytes,
	};
	if (size > 0 && (data[0] & SMLM_FUZZ_NEEDS) != 0) {
		sections.quotas_bytes = quotas_with_needs(quotas);
		sections.quotas = quotas;
		sections.class_count = 1;
		sections.kinds = sample_kinds;
		sections.kind_count = SAMPLE_KINDS;
		sections.needs = needs;
		sections.need_room = SAMPLE_KINDS;
	}
	scratch_bytes = smlm_admission_scratch_bytes(&sections);
	/* Every bit set: admission must clear its map. */
	scratch = allocate(scratch_bytes);
	memset(scratch, 0xFF, scratch_bytes);

	outcome = smlm_admit(role, &sections, scratch, scratch_bytes,
	    &storage, &code, &report->refusal);
	require(outcome == SMLM_ADMITTED || outcome == SMLM_REFUSED,
	    "admission gave no verdict");

	if (outcome == SMLM_ADMITTED) {
		starts_bytes = ((size_t)smlm_code_length(code).raw + 1) *
		    sizeof(*starts);
		starts = allocate(starts_bytes);
		bzero(starts, starts_bytes);
		require(walk_admitted(code, starts),
		    "admission admitted what the interpreter cannot run");
		verify_admitted(code, starts);
		run_entry_function(code, starts, &schedule, report);
		free(starts);
	}
	require((table_bytes == 0 ||
	    bcmp(table_copy, table_at, table_bytes) == 0) &&
	    (shapes_bytes == 0 ||
	    bcmp(shapes_copy, shapes_at, shapes_bytes) == 0) &&
	    (code_bytes == 0 || bcmp(code_copy, code_at, code_bytes) == 0),
	    "a byte of the sections was written");

	free(scratch);
	free(code_copy);
	free(shapes_copy);
	free(schedule_copy);
	free(table_copy);
	return (outcome);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_fuzz_report_t report;

	(void)smlm_fuzz_admission(data, size, &report);
	return (0);
}

/* Aborts, naming the promise, unless it holds. */
static void
require(bool holds, const char *broken)
{
	if (!holds) {
		fprintf(stderr, "fuzz_admission: %s\n", broken);
		abort();
	}
}

/* An allocation of exactly n bytes (one when n is 0), never NULL. */
static void *
allocate(size_t n)
{
	void *buffer;

	buffer = malloc(n == 0 ? 1 : n);
	require(buffer != NULL, "out of memory");
	return (buffer);
}

/* n bytes in an allocation of exactly n; zero bytes when bytes is NULL. */
static uint8_t *
copy(const uint8_t *bytes, size_t n)
{
	uint8_t *buffer;

	buffer = allocate(n);
	if (bytes != NULL && n > 0)
		memcpy(buffer, bytes, n);
	else if (n > 0)
		bzero(buffer, n);
	return (buffer);
}

/*
 * The verifier over admitted code, twice: with scratch of exactly its size
 * holding every bit set and then none, so a map it did not clear changes
 * the verdict.  It verifies or names a breach at an instruction start
 * (starts, from walk_admitted) of a function of the code, the same both
 * times.
 */
static void
verify_admitted(const smlm_code_t *code, const bool *starts)
{
	smlm_verifier_outcome_t first, second;
	smlm_breach_t a = { .kind = SMLM_BREACH_INSTRUCTION },
	    b = { .kind = SMLM_BREACH_INSTRUCTION };
	uint8_t *scratch;
	size_t bytes;

	bytes = smlm_verifier_scratch_bytes(code);
	scratch = allocate(bytes);
	memset(scratch, 0xFF, bytes);
	first = smlm_verify_code(code, scratch, bytes, &a);
	memset(scratch, 0, bytes);
	second = smlm_verify_code(code, scratch, bytes, &b);
	free(scratch);
	require(first == SMLM_VERIFIED || first == SMLM_BREACHED,
	    "the verifier gave no verdict on admitted code");
	require(second == first && (first == SMLM_VERIFIED ||
	    (a.kind == b.kind &&
	    a.instruction.rule == b.instruction.rule &&
	    a.instruction.function.raw == b.instruction.function.raw &&
	    a.instruction.pc.raw == b.instruction.pc.raw)),
	    "the verifier's verdict depends on its scratch");
	/* The sections hold no constant, so a breach is an instruction's. */
	require(first == SMLM_VERIFIED || (a.kind == SMLM_BREACH_INSTRUCTION &&
	    a.instruction.function.raw < smlm_code_function_count(code) &&
	    a.instruction.pc.raw < smlm_code_length(code).raw &&
	    starts[a.instruction.pc.raw]),
	    "the verifier named a place that is no instruction start");
}

/*
 * What the interpreter will rely on, checked again on admitted code apart
 * from admission's own passes: every instruction start of a function
 * decodes, its instruction ends inside the function, every slot it names is
 * in the frame, a test-only instruction appears only in test code, the last
 * instruction cannot fall through, and every branch lands on a start of the
 * same function.  The starts are marked in starts, which has an entry for
 * every PC of the code and one past it, all false.
 */
static bool
walk_admitted(const smlm_code_t *code, bool *starts)
{
	smlm_function_t function;
	uint32_t id;
	bool ok;

	ok = true;
	for (id = 0; ok &&
	    smlm_code_function(code, smlm_function_id(id), &function); id++)
		ok = instructions_hold(code, &function, starts) &&
		    scopes_whole(code, &function, UINT32_MAX) &&
		    branches_land(code, &function, starts);
	return (ok);
}

/*
 * Whether the operation that instr names is of its need's kind and of a form that
 * the instruction runs: for a call one with its arguments and its results in the
 * frame that ends at slot last, and for either end of a scoped call a take.
 */
static bool
operation_fits(const smlm_test_instr_t *instr, uint32_t last)
{
	const smlm_operation_t *operation;
	const uint32_t need = (uint32_t)instr->imm;

	if (need >= SAMPLE_KINDS ||
	    instr->field >= sample_kinds[need].operation_count)
		return (false);
	operation = &sample_kinds[need].operations[instr->field];
	if (instr->opcode.number != SMLM_ISA_OPCODE_DEVICE)
		return (operation->form == SMLM_FORM_TAKE ||
		    operation->form == SMLM_FORM_TAKE_PREFIX);
	return (operation->form == SMLM_FORM_CALL &&
	    instr->a + operation->arguments <= last + 1 &&
	    instr->a + operation->results <= last + 1);
}

/*
 * The payload words that the field row of the number moves, by its description.
 * A row that this list leaves out aborts the fuzzer.
 */
static uint32_t
fields_moved(uint32_t number)
{
	switch (number) {
	case SMLM_ISA_OPCODE_LDF:
	case SMLM_ISA_OPCODE_STF:
	case SMLM_ISA_OPCODE_ADDOF:
		return (1);
	case SMLM_ISA_OPCODE_LDF2:
	case SMLM_ISA_OPCODE_STF2:
		return (2);
	case SMLM_ISA_OPCODE_LDF3:
	case SMLM_ISA_OPCODE_STF3:
		return (3);
	default:
		abort();
	}
}

/*
 * Whether the row of the number, one that names an index, takes the elements of
 * one form alone, by its description: *bits an element, 0 for one that is not
 * packed, whose words are then *slots.  A row that this list leaves out ends the
 * run.
 */
static bool
stated_form(uint32_t number, uint32_t *bits, uint32_t *slots)
{
	switch (number) {
	case SMLM_ISA_OPCODE_LDEW:
	case SMLM_ISA_OPCODE_STEW:
		return (*bits = 0, *slots = 1, true);
	case SMLM_ISA_OPCODE_LDED:
	case SMLM_ISA_OPCODE_STED:
		return (*bits = 0, *slots = 2, true);
	case SMLM_ISA_OPCODE_LDEB:
	case SMLM_ISA_OPCODE_STEB:
		return (*bits = 8, *slots = 0, true);
	case SMLM_ISA_OPCODE_LDEH:
	case SMLM_ISA_OPCODE_LDEHS:
	case SMLM_ISA_OPCODE_STEH:
		return (*bits = 16, *slots = 0, true);
	case SMLM_ISA_OPCODE_LDE:
	case SMLM_ISA_OPCODE_STE:
		return (false);
	default:
		abort();
	}
}

/* Whether a trailing kind names a shape and the slot of an element's index. */
static bool
names_index(smlm_isa_trailing_t trailing)
{
	return (trailing == SMLM_ISA_TRAILING_INDEXED ||
	    trailing == SMLM_ISA_TRAILING_INDEXED_ADDEND);
}

/* Every instruction of the function, marking its start in starts. */
static bool
instructions_hold(const smlm_code_t *code, const smlm_function_t *function,
    bool *starts)
{
	smlm_isa_flow_info_t flow;
	smlm_test_instr_t instr;
	smlm_shape_t shape;
	smlm_description_t described;
	uint32_t bits, last, pc, slots;

	for (pc = function->entry.raw; pc < function->end.raw;
	    pc += instr.units) {
		if (!smlm_test_instr_at(code, pc, &instr) ||
		    instr.units > function->end.raw - pc ||
		    !smlm_isa_flow_lookup(instr.opcode.flow, &flow))
			return (false);
		last = function->last_slot.raw;
		if (!smlm_test_operands_fit(&instr, last))
			return (false);
		if (instr.opcode.trailing == SMLM_ISA_TRAILING_FN &&
		    (uint32_t)instr.imm >= smlm_code_function_count(code))
			return (false);
		/*
		 * A shape operand names a shape of the table of a kind the row
		 * accepts, and the words of a field step lie inside its
		 * payload.
		 */
		if (instr.opcode.accepts != 0 && (!smlm_code_shape(code,
		    smlm_shape_id((uint32_t)instr.imm), &shape) ||
		    (instr.opcode.accepts >> shape.kind & 1) == 0 ||
		    ((instr.opcode.trailing == SMLM_ISA_TRAILING_FIELD ||
		    instr.opcode.trailing == SMLM_ISA_TRAILING_FIELD_ADDEND) &&
		    instr.field + fields_moved(instr.opcode.number) >
		    shape.slots)))
			return (false);
		/* The slot of an element's index lies in the frame. */
		if ((names_index(instr.opcode.trailing) ||
		    instr.opcode.trailing == SMLM_ISA_TRAILING_BYTE_AT) &&
		    instr.field > last)
			return (false);
		/* A call on a device names an operation of the target's needs. */
		if (instr.opcode.trailing == SMLM_ISA_TRAILING_OPERATION &&
		    !operation_fits(&instr, last))
			return (false);
		/* A row of one form takes no element of another. */
		if (names_index(instr.opcode.trailing) &&
		    stated_form(instr.opcode.number, &bits, &slots) &&
		    (!smlm_code_describe(code, smlm_shape_id((uint32_t)instr.imm),
		    &described) || described.element_bits != bits ||
		    (bits == 0 && described.slots != slots)))
			return (false);
		if (instr.opcode.test_only &&
		    smlm_code_role(code) != SMLM_ISA_ROLE_TEST)
			return (false);
		if (pc + instr.units == function->end.raw &&
		    flow.falls_through)
			return (false);
		starts[pc] = true;
	}
	return (true);
}

/*
 * The instructions of each scoped call of the function stand together, and none
 * but the first is at target: a walk of what each instruction asks of the next.
 */
static bool
scopes_whole(const smlm_code_t *code, const smlm_function_t *function,
    uint32_t target)
{
	smlm_test_instr_t instr, opening = { .units = 0 };
	uint32_t asked = 0, pc;

	for (pc = function->entry.raw; pc < function->end.raw;
	    pc += instr.units) {
		if (!smlm_test_instr_at(code, pc, &instr))
			return (false);
		if (asked == 2 && (instr.opcode.number !=
		    SMLM_ISA_OPCODE_CALLC || instr.a != opening.a))
			return (false);
		if ((asked == 1) != (instr.opcode.number ==
		    SMLM_ISA_OPCODE_CLOSE))
			return (false);
		if (asked == 1 && (instr.a != opening.a ||
		    instr.imm != opening.imm || instr.field != opening.field))
			return (false);
		if (asked > 0 && pc == target)
			return (false);
		asked -= asked > 0 ? 1 : 0;
		if (instr.opcode.number == SMLM_ISA_OPCODE_OPEN) {
			opening = instr;
			asked = 2;
		}
	}
	return (asked == 0);
}

/* Every branch of the function lands on one of its starts. */
static bool
branches_land(const smlm_code_t *code, const smlm_function_t *function,
    const bool *starts)
{
	smlm_test_instr_t instr;
	uint32_t pc;

	for (pc = function->entry.raw; pc < function->end.raw;
	    pc += instr.units) {
		if (!smlm_test_instr_at(code, pc, &instr))
			return (false);
		if (instr.opcode.trailing != SMLM_ISA_TRAILING_S)
			continue;
		if (instr.target < function->entry.raw ||
		    instr.target >= function->end.raw ||
		    !starts[instr.target] ||
		    !scopes_whole(code, function, instr.target))
			return (false);
	}
	return (true);
}

/*
 * Starts function 0 of the admitted code once for each dispatch strategy and
 * runs those processes side by side under the schedule (run_scheduled); then
 * starts it once more as the reference that checks the fuel they spent.
 * None has object memory, so a window load faults with Bounds in each.
 */
static void
run_entry_function(const smlm_code_t *code, const bool *starts,
    const fuzz_schedule_t *schedule, smlm_fuzz_report_t *report)
{
	smlm_call_t last, reference_last;
	smlm_function_t entry;
	fuzz_process_t reference, scheduled[SMLM_STRATEGIES];
	uint32_t spent, words;
	size_t i, started;
	bool has_entry;

	has_entry = smlm_code_function(code, smlm_function_id(0), &entry);
	/* With no function 0 the start refuses before it looks at the stack. */
	words = has_entry ? entry.last_slot.raw + 1 : 1;
	for (started = 0; started < SMLM_STRATEGIES; started++) {
		report->start = lend(&scheduled[started], code, words);
		require(has_entry ? report->start.started :
		    !report->start.started && report->start.refused ==
		    SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING,
		    "the start broke its rules");
		if (!report->start.started) {
			release(&scheduled[started]);
			break;
		}
	}
	if (started == SMLM_STRATEGIES) {
		require(lend(&reference, code, words).started,
		    "a second start of the same code was refused");
		spent = run_scheduled(code, starts, scheduled, words, schedule,
		    report, &last);
		require(run_reference(reference.process, spent,
		    &reference_last) == spent,
		    "the reference spent other fuel than the scheduled runs");
		require(smlm_same_state(scheduled[0].process,
		    scheduled[0].stack, reference.process, reference.stack,
		    words),
		    "the reference stopped in another state than the scheduled "
		    "runs");
		require(!smlm_is_end(last.result) ||
		    smlm_same_end(&last, &reference_last),
		    "the reference ended otherwise than the scheduled runs");
		release(&reference);
	}
	for (i = 0; i < started; i++)
		release(&scheduled[i]);
}

/*
 * Lends a process a stack of words words and storage, each an allocation of
 * its own, and starts it from a copy of the code that is freed once the
 * start returns.
 */
static smlm_start_outcome_t
lend(fuzz_process_t *p, const smlm_code_t *code, uint32_t words)
{
	smlm_code_storage_t *lent;
	smlm_start_outcome_t outcome;

	p->stack = allocate(words * sizeof(*p->stack));
	/* Defined bytes, so that a run never depends on what malloc left. */
	memset(p->stack, 0xa5, words * sizeof(*p->stack));
	p->storage = allocate(sizeof(*p->storage));
	p->process = NULL;
	lent = allocate(sizeof(*lent));
	outcome = smlm_process_start(&(smlm_start_t){
		.code = smlm_code_copy(code, lent),
		.stack = p->stack,
		.entry = smlm_function_id(0),
		.stack_words = smlm_words(words),
		.scratch_bytes = SCRATCH_BYTES,
	}, p->storage, &p->process);
	free(lent);
	return (outcome);
}

static void
release(fuzz_process_t *p)
{
	free(p->storage);
	free(p->stack);
}

/*
 * Runs the processes of scheduled, one for each strategy in the order of
 * smlm_strategies, side by side under the schedule until a call ends them
 * or the calls run out: each call is made on each process with the same
 * quantum and checked, and every process must give the first one's answer
 * and fuel work and be in its saved state, words slots included.  After an
 * end, a call more on each must return that end and spend nothing.  Returns
 * the fuel spent, with the first process's last call before the extra one
 * in *last.
 */
static uint32_t
run_scheduled(const smlm_code_t *code, const bool *starts,
    fuzz_process_t *scheduled, uint32_t words,
    const fuzz_schedule_t *schedule, smlm_fuzz_report_t *report,
    smlm_call_t *last)
{
	smlm_call_t again, got[SMLM_STRATEGIES];
	smlm_call_work_t work[SMLM_STRATEGIES], ignored;
	smlm_polls_t polls[SMLM_STRATEGIES];
	smlm_watch_t watch;
	smlm_fuel_t q;
	uint32_t call, spent;
	size_t i;

	spent = 0;
	for (call = 0; call < SMLM_FUZZ_MAX_CALLS; call++) {
		q = quantum(schedule, call);
		for (i = 0; i < SMLM_STRATEGIES; i++) {
			polls[i] = (smlm_polls_t){
			    .stops = stopped(schedule, call) };
			watch = scheduled_watch(i, call, &polls[i]);
			got[i] = smlm_watched_interpret(&watch,
			    scheduled[i].process, q, &work[i], NULL);
			check_call(code, starts, scheduled[i].process, q,
			    &got[i]);
			require(smlm_same_answer(&got[i], &got[0]) &&
			    smlm_same_work(&work[i], &work[0]),
			    "the strategies answer differently");
			require(smlm_same_polls(&polls[i], &polls[0]) &&
			    smlm_polls_apart(&polls[i],
			    q.raw - got[i].left.raw),
			    "the strategies poll differently, or too far "
			    "apart");
			require((got[i].result == SMLM_ISA_RESULT_STOPPED) ==
			    (polls[i].stops && polls[i].count > 0),
			    "a call is stopped without a poll that found the "
			    "flag, or goes on after one");
			require(smlm_same_state(scheduled[i].process,
			    scheduled[i].stack, scheduled[0].process,
			    scheduled[0].stack, words),
			    "the strategies leave different saved states");
		}
		*last = got[0];
		report->results[last->result] = true;
		spent += q.raw - last->left.raw;
		if (smlm_is_end(last->result)) {
			q = quantum(schedule, call + 1);
			for (i = 0; i < SMLM_STRATEGIES; i++) {
				watch = scheduled_watch(i, call + 1, NULL);
				again = smlm_watched_interpret(&watch,
				    scheduled[i].process, q, &ignored, NULL);
				require(smlm_same_end(&again, last) &&
				    again.left.raw == q.raw,
				    "a call on an ended process did not return "
				    "its end or spent fuel");
			}
			break;
		}
	}
	return (spent);
}

/* What call number call of the scheduled process of strategy i is for. */
static smlm_watch_t
scheduled_watch(size_t i, uint32_t call, smlm_polls_t *polls)
{
	return ((smlm_watch_t){
		.what = "a fuzz input under its schedule",
		.call = call,
		.strategy = smlm_strategies[i],
		.polls = polls,
	});
}

/*
 * The price of a step of instr in code, from spec/isa's row apart from
 * smlm_price(): the cost, plus B for a count,
 * plus the created object's words with its header, up to the creation
 * chunk, for a creation, or the whole chunk for an array, whose length a
 * slot gives; plus one element's slots for an element row, one for a
 * packed element and a vector's through its array.  A creation's shape
 * is of the table: admission checked it.
 */
static uint32_t
step_price(const smlm_code_t *code, const smlm_test_instr_t *instr)
{
	smlm_shape_t shape = { .slots = 0 };
	uint32_t words;

	switch (instr->opcode.pricing) {
	case SMLM_ISA_PRICING_TABLE:
	case SMLM_ISA_PRICING_MESSAGE:
		break;
	case SMLM_ISA_PRICING_RECORD:
		require(false, "a row priced by a record has no step");
		break;
	case SMLM_ISA_PRICING_OPERATION:
		return ((uint32_t)instr->opcode.cost + sample_kinds[instr->imm]
		    .operations[instr->field].units);
	case SMLM_ISA_PRICING_TABLE_PLUS_COUNT:
		return ((uint32_t)instr->opcode.cost + instr->b);
	case SMLM_ISA_PRICING_CREATION:
		require(smlm_code_shape(code, smlm_shape_id((uint32_t)instr->imm),
		    &shape), "a creation names no shape of the table");
		words = shape.slots + 1;
		if (words > SMLM_ISA_CREATION_CHUNK ||
		    shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY)
			words = SMLM_ISA_CREATION_CHUNK;
		return ((uint32_t)instr->opcode.cost + words);
	case SMLM_ISA_PRICING_ELEMENT:
		require(smlm_code_shape(code, smlm_shape_id((uint32_t)instr->imm),
		    &shape), "an element row names no shape of the table");
		if (shape.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR)
			require(smlm_code_shape(code, smlm_shape_id(shape.link),
			    &shape), "a vector names no shape of the table");
		return ((uint32_t)instr->opcode.cost +
		    (shape.width > 0 ? 1 : shape.slots));
	}
	return ((uint32_t)instr->opcode.cost);
}

/*
 * The promises of one call on a process of the entry function, made with
 * the quantum given.  The call may end in any function reached from the
 * entry function by CALL or TAILCALL,
 * so the PC is an instruction start of any function of the code:
 * walk_admitted marked every function's starts.
 */
static void
check_call(const smlm_code_t *code, const bool *starts,
    const smlm_process_t *process, smlm_fuel_t given,
    const smlm_call_t *call)
{
	smlm_isa_status_t status, want;
	smlm_saved_t saved;
	smlm_test_instr_t instr;
	uint32_t pc;

	require(call->left.raw <= given.raw,
	    "a call left more fuel than its quantum");
	switch (call->result) {
	case SMLM_ISA_RESULT_HALTED:
		want = SMLM_ISA_STATUS_HALTED;
		break;
	case SMLM_ISA_RESULT_FAULTED:
		want = SMLM_ISA_STATUS_FAULTED;
		break;
	case SMLM_ISA_RESULT_RETURNED:
		want = SMLM_ISA_STATUS_RETURNED;
		break;
	case SMLM_ISA_RESULT_OUT_OF_FUEL:
	case SMLM_ISA_RESULT_YIELDED:
	case SMLM_ISA_RESULT_WAITING:
	case SMLM_ISA_RESULT_STOPPED:
		want = SMLM_ISA_STATUS_READY;
		break;
	default:
		require(false, "a call returned no result");
		return;
	}
	status = smlm_process_status(process);
	require(status == want, "a call's result disagrees with the status");
	require(smlm_read_saved(process, &saved),
	    "the region marks read otherwise than the depth says");
	pc = smlm_process_pc(process).raw;
	require(pc < smlm_code_length(code).raw && starts[pc],
	    "the PC is not an instruction start of the code");
	if (call->result != SMLM_ISA_RESULT_OUT_OF_FUEL)
		return;
	require(call->needed.raw > call->left.raw,
	    "out of fuel with the pending step's cost in the fuel left");
	require(smlm_test_instr_at(code, pc, &instr) &&
	    call->needed.raw == step_price(code, &instr),
	    "out of fuel names other than the pending step's price");
}

/*
 * Runs the process on fuel, in one call or more where it yields, under the
 * reference strategy (support.h), and returns the fuel it spent, with the last
 * call in *last.  The fuel is what a run under some schedule spent, so the
 * process stops where that run did: the saved state is a function of the
 * fuel spent alone, whatever the quanta (spec/isa, relations call and
 * point), because every step costs
 * at least one, is paid whole before it commits, and no call keeps fuel.
 */
static uint32_t
run_reference(smlm_process_t *process, uint32_t fuel, smlm_call_t *last)
{
	smlm_call_work_t ignored;
	smlm_watch_t watch;
	smlm_fuel_t q;
	uint32_t spent;

	watch = (smlm_watch_t){
		.what = "the reference of a fuzz input",
		.strategy = SMLM_REFERENCE_STRATEGY,
	};
	spent = 0;
	do {
		q = smlm_fuel(fuel - spent);
		*last = smlm_watched_interpret(&watch, process, q, &ignored,
		    NULL);
		watch.call++;
		require(last->left.raw <= q.raw,
		    "a call left more fuel than its quantum");
		spent += q.raw - last->left.raw;
		/* A yield that spends nothing cannot repeat forever. */
	} while (last->result == SMLM_ISA_RESULT_YIELDED &&
	    last->left.raw < q.raw);
	return (spent);
}

/*
 * The quantum of call number call: the schedule's byte for it, modulo the
 * maximum plus one, or the maximum when the schedule is empty.
 */
static smlm_fuel_t
quantum(const fuzz_schedule_t *schedule, uint32_t call)
{
	if (schedule->count == 0)
		return (smlm_fuel(SMLM_FUZZ_MAX_QUANTUM));
	return (smlm_fuel(schedule->bytes[call % schedule->count] %
	    (SMLM_FUZZ_MAX_QUANTUM + 1)));
}

/* Whether the first poll of call number call finds the stop flag set. */
static bool
stopped(const fuzz_schedule_t *schedule, uint32_t call)
{
	return (schedule->count != 0 &&
	    schedule->bytes[call % schedule->count] >= SMLM_FUZZ_STOPPED);
}
