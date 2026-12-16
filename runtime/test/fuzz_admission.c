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
 * - admission with the advances of block fuel charging: it gives the same
 *   verdict as without them, and a refusal leaves their storage as it was;
 * - admission and the interpreter: neither writes the bytes of the sections;
 * - the start: it starts function 0 on a stack of exactly its frame, and
 *   refuses code with no function 0 with entry_function_missing;
 * - every call: it leaves at most its quantum; its result agrees with the
 *   status; the PC is an instruction start of the entry function; out of
 *   fuel names the cost of the pending step, which is more than the fuel
 *   left;
 * - an ended process: a call returns the same end and spends nothing;
 * - the fuel a call spends, its quantum less the fuel it left: a second
 *   process of the same code, given the fuel the first spent under the
 *   schedule in as few calls as its yields allow, spends exactly that and
 *   stops in the same state, slots included.  The scheduled process runs
 *   the code admitted with advances, so with block charging on, and the
 *   second the code admitted without them, so the per-step path alone: the two
 *   modes must agree.  The scheduled process runs under each dispatch
 *   strategy in turn (design section 9, "Dispatch strategies"), and each
 *   must agree with the reference.
 *
 * Each process lives in allocations of exactly its size, so a read or write
 * outside its stack or storage is a sanitizer report, and it is started from
 * a copy of the admitted code in storage freed right after the start, so a
 * process that kept a pointer to it reads freed memory.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include "admission.h"
#include "fuzz_admission.h"
#include "interp.h"
#include "units.h"

/* A process with the stack and the storage the target lends it. */
typedef struct fuzz_process fuzz_process_t;

struct fuzz_process {
	smlm_process_storage_t	*storage;
	smlm_process_t		*process;
	uint32_t		*stack;
};

/* The saved state of a process, as its readers give it. */
typedef struct fuzz_state fuzz_state_t;

struct fuzz_state {
	smlm_region_state_t	marks[SMLM_ISA_REGION_MARKS];
	smlm_region_state_t	region;
	smlm_code_units_t	pc;
	smlm_isa_status_t	status;
	uint32_t		depth;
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
static void	 check_call(const smlm_code_t *code,
    const smlm_function_t *entry, const bool *starts,
    const smlm_process_t *process, smlm_fuel_t given,
    const smlm_call_t *call);
static uint8_t	*copy(const uint8_t *bytes, size_t n);
static bool	 ended(const smlm_call_t *call);
static bool	 instructions_hold(const smlm_code_t *code,
    const smlm_function_t *function, bool *starts);
static smlm_start_outcome_t lend(fuzz_process_t *p, const smlm_code_t *code,
    const smlm_test_object_t *object, uint32_t words);
static void	 observe(const smlm_process_t *process, fuzz_state_t *state);
static smlm_fuel_t quantum(const fuzz_schedule_t *schedule, uint32_t call);
static void	 release(fuzz_process_t *p);
static void	 require(bool holds, const char *broken);
static void	 run(const smlm_code_t *charged, const smlm_code_t *per_step,
    const bool *starts, const fuzz_schedule_t *schedule,
    const smlm_test_object_t *object, smlm_fuzz_report_t *report);
static void	 run_under(smlm_dispatch_t dispatch, const smlm_code_t *charged,
    const smlm_code_t *per_step, const bool *starts,
    const fuzz_schedule_t *schedule, const smlm_test_object_t *object,
    smlm_fuzz_report_t *report);
static uint32_t	 run_reference(smlm_process_t *process, uint32_t fuel,
    smlm_call_t *last);
static uint32_t	 run_scheduled(smlm_dispatch_t dispatch,
    const smlm_code_t *code, const smlm_function_t *entry, const bool *starts,
    smlm_process_t *process, const fuzz_schedule_t *schedule,
    smlm_fuzz_report_t *report, smlm_call_t *last);
static bool	 same_end(const smlm_call_t *a, const smlm_call_t *b);
static bool	 same_refusal(const smlm_refusal_t *a, const smlm_refusal_t *b);
static bool	 same_state(const fuzz_state_t *a, const fuzz_state_t *b);
static bool	 walk_admitted(const smlm_code_t *code, bool *starts);

/* The scratch size of every process, a number with no memory behind it. */
#define	SCRATCH_BYTES	64

/* The byte the storage of the advances holds before admission. */
#define	PATTERN		0xa5

smlm_admission_outcome_t
smlm_fuzz_admission(const uint8_t *data, size_t size,
    smlm_fuzz_report_t *report)
{
	smlm_code_storage_t charged_storage, storage;
	smlm_admission_outcome_t charged_outcome, outcome;
	smlm_test_object_t object;
	fuzz_schedule_t schedule;
	smlm_sections_t sections;
	smlm_refusal_t charged_refusal;
	smlm_isa_role_t role;
	const smlm_code_t *charged, *code;
	const uint8_t *code_at, *schedule_at, *table_at;
	smlm_advance_t *advances;
	uint8_t *code_copy, *schedule_copy, *scratch, *table_copy;
	size_t code_bytes, count, header, i, scratch_bytes, starts_bytes;
	size_t table_bytes;
	bool *starts;

	bzero(report, sizeof(*report));
	if (size > SMLM_FUZZ_MAX_INPUT)
		size = SMLM_FUZZ_MAX_INPUT;
	role = size > 0 && (data[0] & 1) != 0 ? SMLM_ISA_ROLE_TEST :
	    SMLM_ISA_ROLE_APP;
	table_bytes = size > 1 ? data[1] : 0;
	if (table_bytes > SMLM_FUZZ_MAX_TABLE)
		table_bytes = SMLM_FUZZ_MAX_TABLE;
	schedule.count = size > 2 ? data[2] : 0;
	header = size < 3 ? size : 3;
	if (table_bytes > size - header)
		table_bytes = size - header;
	if (schedule.count > size - header - table_bytes)
		schedule.count = size - header - table_bytes;

	code_bytes = size - header - table_bytes - schedule.count;
	/*
	 * data may be NULL when size is 0: no offset is applied to it then,
	 * and a section of no bytes is not read.
	 */
	table_at = size > 0 ? data + header : NULL;
	schedule_at = size > 0 ? table_at + table_bytes : NULL;
	code_at = size > 0 ? schedule_at + schedule.count : NULL;
	table_copy = copy(table_at, table_bytes);
	schedule_copy = copy(schedule_at, schedule.count);
	schedule.bytes = schedule_copy;
	code_copy = copy(code_at, code_bytes);
	sections = (smlm_sections_t){
		.table = table_copy,
		.table_bytes = table_bytes,
		.code = code_copy,
		.code_bytes = code_bytes,
	};
	scratch_bytes = smlm_admission_scratch_bytes(code_bytes);
	scratch = copy(NULL, scratch_bytes);

	outcome = smlm_admit(role, &sections, scratch, scratch_bytes, NULL, 0,
	    &storage, &code, &report->refusal);
	require(outcome == SMLM_ADMITTED || outcome == SMLM_REFUSED,
	    "admission gave no verdict");

	/* The advances, in an allocation of exactly their count. */
	count = smlm_admission_advance_count(code_bytes);
	advances = allocate(count * sizeof(*advances));
	memset(advances, PATTERN, count * sizeof(*advances));
	charged_outcome = smlm_admit(role, &sections, scratch, scratch_bytes,
	    advances, count, &charged_storage, &charged, &charged_refusal);
	require(charged_outcome == outcome && (outcome == SMLM_ADMITTED ||
	    same_refusal(&charged_refusal, &report->refusal)),
	    "admission with advances gave another verdict");
	for (i = 0; outcome != SMLM_ADMITTED && i < count * sizeof(*advances);
	    i++)
		require(((const uint8_t *)advances)[i] == PATTERN,
		    "a refusal wrote the storage of the advances");

	if (outcome == SMLM_ADMITTED) {
		starts_bytes = ((size_t)smlm_code_length(code).raw + 1) *
		    sizeof(*starts);
		starts = allocate(starts_bytes);
		bzero(starts, starts_bytes);
		require(walk_admitted(code, starts),
		    "admission admitted what the interpreter cannot run");
		object = (smlm_test_object_t){
			.bytes = code_copy,
			.count = (uint32_t)code_bytes,
			.owner = SMLM_FUZZ_OWNER,
		};
		run(charged, code, starts, &schedule, &object, report);
		free(starts);
	}
	free(advances);
	require((table_bytes == 0 ||
	    bcmp(table_copy, table_at, table_bytes) == 0) &&
	    (code_bytes == 0 || bcmp(code_copy, code_at, code_bytes) == 0),
	    "a byte of the sections was written");

	free(scratch);
	free(code_copy);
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
		    branches_land(code, &function, starts);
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
		    smlm_code_role(code) != SMLM_ISA_ROLE_TEST)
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

/* Runs the admitted code under each dispatch strategy (run_under). */
static void
run(const smlm_code_t *charged, const smlm_code_t *per_step,
    const bool *starts, const fuzz_schedule_t *schedule,
    const smlm_test_object_t *object, smlm_fuzz_report_t *report)
{
	static const smlm_dispatch_t strategies[] = {
		SMLM_DISPATCH_SWITCH,
		SMLM_DISPATCH_GOTO,
		SMLM_DISPATCH_TAIL,
	};
	size_t i;

	for (i = 0; i < sizeof(strategies) / sizeof(strategies[0]); i++)
		run_under(strategies[i], charged, per_step, starts, schedule,
		    object, report);
}

/*
 * Starts function 0 of the admitted code twice: once to run under the
 * schedule with the dispatch strategy dispatch, and once as the reference
 * that checks the fuel the first spent.  Both are given the same test byte
 * object, whose bytes neither writes, so that GET8 reads the same in both.
 */
static void
run_under(smlm_dispatch_t dispatch, const smlm_code_t *charged,
    const smlm_code_t *per_step, const bool *starts,
    const fuzz_schedule_t *schedule, const smlm_test_object_t *object,
    smlm_fuzz_report_t *report)
{
	smlm_call_t last, reference_last;
	smlm_function_t entry;
	fuzz_state_t state, reference_state;
	fuzz_process_t reference, scheduled;
	uint32_t spent, words;
	bool has_entry;

	has_entry = smlm_code_function(per_step, smlm_function_id(0), &entry);
	/* With no function 0 the start refuses before it looks at the stack. */
	words = has_entry ? entry.last_slot.raw + 1 : 1;
	report->start = lend(&scheduled, charged, object, words);
	require(report->start == (has_entry ? SMLM_STARTED :
	    SMLM_ENTRY_FUNCTION_MISSING), "the start broke its rules");
	if (report->start != SMLM_STARTED) {
		release(&scheduled);
		return;
	}
	require(lend(&reference, per_step, object, words) == SMLM_STARTED,
	    "a second start of the same code was refused");

	spent = run_scheduled(dispatch, charged, &entry, starts,
	    scheduled.process, schedule, report, &last);
	require(run_reference(reference.process, spent, &reference_last) ==
	    spent, "the reference spent other fuel than the scheduled run");
	observe(scheduled.process, &state);
	observe(reference.process, &reference_state);
	require(same_state(&state, &reference_state) &&
	    bcmp(scheduled.stack, reference.stack,
	    words * sizeof(*scheduled.stack)) == 0,
	    "the reference stopped in another state than the scheduled run");
	require(!ended(&last) || same_end(&last, &reference_last),
	    "the reference ended otherwise than the scheduled run");

	release(&reference);
	release(&scheduled);
}

/*
 * Lends a process a stack of words words and storage, each an allocation of
 * its own, and starts it from a copy of the code that is freed once the
 * start returns.
 */
static smlm_start_outcome_t
lend(fuzz_process_t *p, const smlm_code_t *code,
    const smlm_test_object_t *object, uint32_t words)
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
		.object = object,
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
 * Runs the process under the schedule, with the dispatch strategy
 * dispatch, until a call ends it or the calls run out, checking each call,
 * and a call more on an ended process.  Returns the fuel spent, with the
 * last call before the extra one in *last.
 */
static uint32_t
run_scheduled(smlm_dispatch_t dispatch, const smlm_code_t *code,
    const smlm_function_t *entry, const bool *starts, smlm_process_t *process,
    const fuzz_schedule_t *schedule, smlm_fuzz_report_t *report,
    smlm_call_t *last)
{
	smlm_call_t again;
	smlm_fuel_t q;
	uint32_t call, spent;

	spent = 0;
	for (call = 0; call < SMLM_FUZZ_MAX_CALLS; call++) {
		q = quantum(schedule, call);
		*last = smlm_interpret_by(dispatch, process, q);
		check_call(code, entry, starts, process, q, last);
		report->results[last->result] = true;
		spent += q.raw - last->left.raw;
		if (ended(last)) {
			q = quantum(schedule, call + 1);
			again = smlm_interpret_by(dispatch, process, q);
			require(same_end(&again, last) &&
			    again.left.raw == q.raw,
			    "a call on an ended process did not return its "
			    "end or spent fuel");
			break;
		}
	}
	return (spent);
}

/*
 * The promises of one call on a process of the entry function, made with
 * the quantum given.
 */
static void
check_call(const smlm_code_t *code, const smlm_function_t *entry,
    const bool *starts, const smlm_process_t *process, smlm_fuel_t given,
    const smlm_call_t *call)
{
	smlm_isa_opcode_info_t opcode;
	smlm_isa_status_t status, want;
	smlm_instr_t instr;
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
	case SMLM_ISA_RESULT_OUT_OF_FUEL:
	case SMLM_ISA_RESULT_YIELDED:
		want = SMLM_ISA_STATUS_READY;
		break;
	default:
		require(false, "a call returned no result");
		return;
	}
	status = smlm_process_status(process);
	require(status == want, "a call's result disagrees with the status");
	pc = smlm_process_pc(process).raw;
	require(pc >= entry->entry.raw && pc < entry->end.raw && starts[pc],
	    "the PC is not an instruction start of the entry function");
	if (call->result != SMLM_ISA_RESULT_OUT_OF_FUEL)
		return;
	require(call->needed.raw > call->left.raw,
	    "out of fuel with the pending step's cost in the fuel left");
	require(smlm_code_instr(code, smlm_code_units(pc), &instr) &&
	    smlm_isa_opcode_lookup((uint8_t)instr.op, &opcode) &&
	    (int64_t)call->needed.raw == opcode.cost,
	    "out of fuel names other than the pending step's cost");
}

/*
 * Runs the process on fuel, in one call or more where it yields, and
 * returns the fuel it spent, with the last call in *last.  The fuel is
 * what a run under some schedule spent, so the process stops where that
 * run did: the saved state is a function of the fuel spent alone, whatever
 * the quanta (spec/isa, relations call and point; design section 9
 * "Execution contract"), because every step costs at least one, is paid
 * whole before it commits, and no call keeps fuel.
 */
static uint32_t
run_reference(smlm_process_t *process, uint32_t fuel, smlm_call_t *last)
{
	smlm_fuel_t q;
	uint32_t spent;

	spent = 0;
	do {
		q = smlm_fuel(fuel - spent);
		*last = smlm_interpret(process, q);
		require(last->left.raw <= q.raw,
		    "a call left more fuel than its quantum");
		spent += q.raw - last->left.raw;
		/* A yield that spends nothing cannot repeat forever. */
	} while (last->result == SMLM_ISA_RESULT_YIELDED &&
	    last->left.raw < q.raw);
	return (spent);
}

/* The saved state, every mark in use and none past the depth. */
static void
observe(const smlm_process_t *process, fuzz_state_t *state)
{
	uint32_t level;

	bzero(state, sizeof(*state));
	state->status = smlm_process_status(process);
	state->pc = smlm_process_pc(process);
	state->region = smlm_process_region(process);
	state->depth = smlm_process_depth(process);
	require(state->depth <= SMLM_ISA_REGION_MARKS,
	    "more region marks in use than there are");
	for (level = 1; level <= state->depth; level++)
		require(smlm_process_mark(process, level,
		    &state->marks[level - 1]), "a mark in use reads as none");
	require(!smlm_process_mark(process, state->depth + 1,
	    &(smlm_region_state_t){ 0 }), "a mark past the depth reads");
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

static bool
ended(const smlm_call_t *call)
{
	return (call->result == SMLM_ISA_RESULT_HALTED ||
	    call->result == SMLM_ISA_RESULT_FAULTED);
}

/* Both calls end with the same result and payload. */
static bool
same_end(const smlm_call_t *a, const smlm_call_t *b)
{
	if (a->result != b->result)
		return (false);
	if (a->result == SMLM_ISA_RESULT_HALTED)
		return (a->value == b->value);
	return (a->result == SMLM_ISA_RESULT_FAULTED && a->fault == b->fault);
}

/* The same rule and the same place. */
static bool
same_refusal(const smlm_refusal_t *a, const smlm_refusal_t *b)
{
	if (a->kind != b->kind)
		return (false);
	if (a->kind == SMLM_REFUSAL_FORM)
		return (a->form.rule == b->form.rule &&
		    a->form.names_function == b->form.names_function &&
		    a->form.function.raw == b->form.function.raw);
	return (a->instruction.rule == b->instruction.rule &&
	    a->instruction.function.raw == b->instruction.function.raw &&
	    a->instruction.pc.raw == b->instruction.pc.raw);
}

/* The same saved state, the marks in use included. */
static bool
same_state(const fuzz_state_t *a, const fuzz_state_t *b)
{
	uint32_t i;

	if (a->status != b->status || a->pc.raw != b->pc.raw ||
	    a->depth != b->depth || a->region.bump != b->region.bump ||
	    a->region.ceiling != b->region.ceiling)
		return (false);
	for (i = 0; i < a->depth; i++)
		if (a->marks[i].bump != b->marks[i].bump ||
		    a->marks[i].ceiling != b->marks[i].ceiling)
			return (false);
	return (true);
}
