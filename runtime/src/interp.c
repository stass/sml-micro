/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter: the start of a process, the passing of control from one
 * step to the next, and the saved state.  What each instruction does, the
 * check point of block fuel charging and the decision after each step are
 * in steps.h, the interpreter's own header; the process type is complete
 * there and here alone.
 *
 * The start judges the request before it writes anything: the entry must
 * be a function of the code, and that function's frame must fit the
 * stack.  Admission has kept every operand of every instruction of that
 * function inside its frame, so a process that starts can name no word
 * outside its stack.  The start then clears the stack and writes the
 * saved state, with the admitted code copied in, so the process holds no
 * reference to a descriptor its caller could reuse.  The request is read
 * once, so what is checked is what is used.
 *
 * A call gives the answers of the listing of design section 9 "Execution
 * contract".  interpret() keeps the hot state of the call (smlm_hot_t) and
 * hands it to one dispatch strategy (design section 9, "Dispatch
 * strategies"), which runs the steps from the PC to the end of the call
 * and writes the hot state back.  A strategy adds only the passing of
 * control: it fetches the next opcode, reaches its step through the list
 * of opcodes generated from spec/isa, and after each step goes where
 * after() says, so it names no opcode and decides nothing about fuel.
 * Each strategy instantiates its dispatch once for each mode of
 * smlm_mode_t, with the mode a constant.
 *
 * - switch_call(): a loop that selects the step with a switch.
 * - goto_call(): each step ends by jumping through a table of label
 *   addresses indexed by the next opcode byte.
 * - tail_call(): each step is a function that ends with a call marked
 *   musttail to the function of the next opcode, from a table indexed by
 *   its byte; the call is a jump, so the native stack holds one step's
 *   frame at a time.
 *
 * The build compiles one strategy, which the build option SMLM_DISPATCH
 * names (runtime/cmake/dispatch.cmake), as smlm_interpret.  The host test
 * build compiles all three and adds smlm_interpret_by(), which names the
 * strategy per call, so that one test run compares them call by call.
 * Each table of the goto and tail-call strategies has an entry for every
 * value of the opcode byte, a trap for a byte that names no opcode, as the
 * switch traps after its cases: admission lets no such byte through, and
 * only a broken loan of the code or of the process storage reaches one.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The interpreter's own header, steps.h, refuses every other includer. */
#define	SMLM_INTERPRETER

#include "admission.h"
#include "interp.h"
#include "load.h"
#include "smlm_isa.h"
#include "steps.h"
#include "units.h"

#if defined(SMLM_EVERY_DISPATCH) || defined(SMLM_DISPATCH_IS_SWITCH)
#define	SMLM_BUILD_SWITCH
#endif
#if defined(SMLM_EVERY_DISPATCH) || defined(SMLM_DISPATCH_IS_GOTO)
#define	SMLM_BUILD_GOTO
#endif
#if defined(SMLM_EVERY_DISPATCH) || defined(SMLM_DISPATCH_IS_TAIL)
#define	SMLM_BUILD_TAIL
#endif

/*
 * A dispatch strategy's run of a call: from the PC of the hot state in
 * *home to the end of the call, in the mode its advances give, with the
 * hot state written back.  Returns how the call ended: out of fuel,
 * yielded or ended.
 */
typedef smlm_step_next_t smlm_strategy_t(smlm_hot_t *home);

static smlm_process_t *cleared(smlm_process_storage_t *storage);
static smlm_call_t ended(const smlm_process_t *process, smlm_fuel_t left);
static inline smlm_call_t interpret(smlm_strategy_t *strategy,
    smlm_process_t *process, smlm_fuel_t quantum);

smlm_start_outcome_t
smlm_process_start(const smlm_start_t *start, smlm_process_storage_t *storage,
    smlm_process_t **process)
{
	smlm_function_t entry;
	smlm_process_t *p;
	smlm_start_t request;
	uint32_t i;

	request = *start;
	if (!smlm_code_function(request.code, request.entry, &entry))
		return (SMLM_ENTRY_FUNCTION_MISSING);
	/* The frame is slots 0 to last_slot, and last_slot is below 256. */
	if (entry.last_slot.raw >= request.stack_words.raw)
		return (SMLM_ENTRY_FRAME_EXCEEDS_STACK);

	/* The stack holds no argument word, so all of it is zero. */
	for (i = 0; i < request.stack_words.raw; i++)
		request.stack[i] = 0;

	p = cleared(storage);
	p->code = smlm_code_copy(request.code, &p->code_storage);
	p->stack = request.stack;
	p->stack_words = request.stack_words;
	if (request.object != NULL)
		p->object = *request.object;
	p->region.ceiling = request.scratch_bytes;
	p->pc = entry.entry;
	p->status = SMLM_ISA_STATUS_READY;
	*process = p;
	return (SMLM_STARTED);
}

/* ---- The switch strategy ---------------------------------------------- */

#ifdef SMLM_BUILD_SWITCH

/* The step of opcode op: a case for each member of the generated list. */
#define	SWITCH_CASE(opcode, name)					\
	case opcode:							\
		return (step_##name(mode, r, o));

/*
 * The step of opcode op, run in mode.  No default: admission lets no other
 * opcode through, and -Wswitch-enum makes a missing case an error.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
switch_step(smlm_mode_t mode, smlm_isa_opcode_t op, smlm_hot_t *r,
    const smlm_operands_t *o)
{
	switch (op) {
	SMLM_ISA_OPCODE_LIST(SWITCH_CASE)
	}
	/* Not reached but by a broken loan (see the top of the file). */
	__builtin_trap();
}

#undef SWITCH_CASE

/* The steps from the PC in mode, up to the first that leaves the mode. */
[[gnu::always_inline]] static inline smlm_step_next_t
switch_steps(smlm_mode_t mode, smlm_hot_t *r)
{
	smlm_isa_opcode_t op;
	smlm_operands_t o;
	smlm_step_next_t next;

	do {
		op = decode(r->code, r->pc, &o);
		next = after(mode, op, switch_step(mode, op, r, &o), r);
	} while (next == SMLM_STEP_GO_ON);
	return (next);
}

static smlm_step_next_t
switch_call(smlm_hot_t *home)
{
	smlm_hot_t r;
	smlm_step_next_t next;

	r = *home;
	if (r.advances == NULL)
		next = switch_steps(SMLM_MODE_OFF, &r);
	else
		do {
			if (check_point(&r) == SMLM_MODE_PAID)
				next = switch_steps(SMLM_MODE_PAID, &r);
			else
				next = switch_steps(SMLM_MODE_LISTING, &r);
		} while (next == SMLM_STEP_CHECK_POINT);
	*home = r;
	return (next);
}

#endif /* SMLM_BUILD_SWITCH */

/* ---- The computed-goto strategy --------------------------------------- */

#ifdef SMLM_BUILD_GOTO

/*
 * One label per mode and opcode, mode_name, and a table of their addresses
 * per mode, named after the mode and indexed by the opcode byte.  Labels as
 * values and the indirect goto are clang extensions that -Wpedantic flags;
 * they are used in goto_call() alone.
 */
#define	GOTO_OFF_LABEL(opcode, name)		&&off_##name,
#define	GOTO_LISTING_LABEL(opcode, name)	&&listing_##name,
#define	GOTO_PAID_LABEL(opcode, name)		&&paid_##name,
#define	GOTO_NO_OPCODE(byte)			&&no_opcode,

/* Decodes the instruction at the PC and jumps to its label in table. */
#define	GOTO_NEXT(table) do {						\
	(void)decode(h.code, h.pc, &o);					\
	goto *table[(uint8_t)o.op];					\
} while (0)

/*
 * The block of opcode under mode: its step, then where after() sends
 * control.
 */
#define	GOTO_STEP(table, mode, opcode, name)				\
table##_##name:								\
	next = after(mode, opcode, step_##name(mode, &h, &o), &h);	\
	if (next == SMLM_STEP_GO_ON)					\
		GOTO_NEXT(table);					\
	if (next == SMLM_STEP_CHECK_POINT)				\
		goto at_check_point;					\
	goto out;

#define	GOTO_OFF(opcode, name)						\
	GOTO_STEP(off, SMLM_MODE_OFF, opcode, name)
#define	GOTO_LISTING(opcode, name)					\
	GOTO_STEP(listing, SMLM_MODE_LISTING, opcode, name)
#define	GOTO_PAID(opcode, name)						\
	GOTO_STEP(paid, SMLM_MODE_PAID, opcode, name)

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wgnu-label-as-value"

static smlm_step_next_t
goto_call(smlm_hot_t *home)
{
	static const void *const off[] = {
		SMLM_ISA_OPCODE_BY_NUMBER(GOTO_OFF_LABEL, GOTO_NO_OPCODE)
	};
	static const void *const listing[] = {
		SMLM_ISA_OPCODE_BY_NUMBER(GOTO_LISTING_LABEL, GOTO_NO_OPCODE)
	};
	static const void *const paid[] = {
		SMLM_ISA_OPCODE_BY_NUMBER(GOTO_PAID_LABEL, GOTO_NO_OPCODE)
	};
	static_assert(sizeof(off) == 256 * sizeof(off[0]) &&
	    sizeof(listing) == 256 * sizeof(listing[0]) &&
	    sizeof(paid) == 256 * sizeof(paid[0]),
	    "a label table has no entry for some opcode byte");
	smlm_hot_t h;
	smlm_operands_t o;
	smlm_step_next_t next;

	h = *home;
	if (h.advances == NULL)
		GOTO_NEXT(off);
at_check_point:
	if (check_point(&h) == SMLM_MODE_PAID)
		GOTO_NEXT(paid);
	GOTO_NEXT(listing);

	SMLM_ISA_OPCODE_LIST(GOTO_OFF)
	SMLM_ISA_OPCODE_LIST(GOTO_LISTING)
	SMLM_ISA_OPCODE_LIST(GOTO_PAID)

no_opcode:
	/* Not reached but by a broken loan (see the top of the file). */
	__builtin_trap();
out:
	*home = h;
	return (next);
}

#pragma clang diagnostic pop

#undef GOTO_OFF_LABEL
#undef GOTO_LISTING_LABEL
#undef GOTO_PAID_LABEL
#undef GOTO_NO_OPCODE
#undef GOTO_NEXT
#undef GOTO_STEP
#undef GOTO_OFF
#undef GOTO_LISTING
#undef GOTO_PAID

#endif /* SMLM_BUILD_GOTO */

/* ---- The tail-call strategy ------------------------------------------- */

#ifdef SMLM_BUILD_TAIL

/*
 * A step function of the tail-call strategy.  The hot state that every
 * step reads travels in arguments: the code bytes, the slot base, the PC
 * and the fuel left, which stay in registers where the calling convention
 * passes five arguments in registers (x86-64 and arm64 do; the Arm
 * convention of the M55 passes four, so there the fuel goes through the
 * stack, tracker idea tail_arguments_in_registers_on_m55).  The rest of
 * it, read by few steps or only at the end, is in *home, which the
 * function that ends the call writes back.
 */
typedef smlm_step_next_t smlm_tail_t(smlm_hot_t *home, const uint8_t *code,
    uint32_t *slots, uint32_t pc, uint32_t left);

#define	TAIL_PARAMS							\
	smlm_hot_t *home, const uint8_t *code, uint32_t *slots,		\
	uint32_t pc, uint32_t left

/* One step function per mode and opcode, tail_mode_name. */
#define	TAIL_DECLARE(opcode, name)					\
	static smlm_tail_t tail_off_##name;				\
	static smlm_tail_t tail_listing_##name;				\
	static smlm_tail_t tail_paid_##name;
#define	TAIL_OFF_ENTRY(opcode, name)		tail_off_##name,
#define	TAIL_LISTING_ENTRY(opcode, name)	tail_listing_##name,
#define	TAIL_PAID_ENTRY(opcode, name)		tail_paid_##name,
#define	TAIL_NO_OPCODE(byte)			tail_no_opcode,

SMLM_ISA_OPCODE_LIST(TAIL_DECLARE)
static smlm_tail_t tail_check_point;
static smlm_tail_t tail_no_opcode;

/* The step functions of each mode, indexed by the opcode byte. */
static smlm_tail_t *const tail_off[] = {
	SMLM_ISA_OPCODE_BY_NUMBER(TAIL_OFF_ENTRY, TAIL_NO_OPCODE)
};
static smlm_tail_t *const tail_listing[] = {
	SMLM_ISA_OPCODE_BY_NUMBER(TAIL_LISTING_ENTRY, TAIL_NO_OPCODE)
};
static smlm_tail_t *const tail_paid[] = {
	SMLM_ISA_OPCODE_BY_NUMBER(TAIL_PAID_ENTRY, TAIL_NO_OPCODE)
};
static_assert(sizeof(tail_off) == 256 * sizeof(tail_off[0]) &&
    sizeof(tail_listing) == 256 * sizeof(tail_listing[0]) &&
    sizeof(tail_paid) == 256 * sizeof(tail_paid[0]),
    "a step-function table has no entry for some opcode byte");

/* The hot state of a step function: its arguments over *home. */
static inline smlm_hot_t
tail_hot(TAIL_PARAMS)
{
	smlm_hot_t r;

	r = *home;
	r.code = code;
	r.slots = slots;
	r.pc = pc;
	r.left = left;
	return (r);
}

/*
 * Keeps the fuel work of r in *home before control passes on, in a build
 * that counts it; elsewhere it is nothing.
 */
static inline void
tail_keep_work(smlm_hot_t *home, const smlm_hot_t *r)
{
#ifdef SMLM_COUNT_FUEL_WORK
	home->work = r->work;
#else
	(void)home;
	(void)r;
#endif
}

/* Passes control to the step function of the instruction at r's PC. */
#define	TAIL_NEXT(table) do {						\
	tail_keep_work(home, &r);					\
	[[clang::musttail]] return (table[opcode_byte(r.code, r.pc)](	\
	    home, r.code, r.slots, r.pc, r.left));			\
} while (0)

/*
 * The step function of opcode under mode: its step, then where after()
 * sends control.
 */
#define	TAIL_STEP(table, mode, opcode, name)				\
static smlm_step_next_t							\
table##_##name(TAIL_PARAMS)						\
{									\
	smlm_hot_t r;							\
	smlm_operands_t o;						\
	smlm_step_next_t next;						\
									\
	r = tail_hot(home, code, slots, pc, left);			\
	(void)decode(code, pc, &o);					\
	next = after(mode, opcode, step_##name(mode, &r, &o), &r);	\
	if (next == SMLM_STEP_GO_ON)					\
		TAIL_NEXT(table);					\
	if (next == SMLM_STEP_CHECK_POINT) {				\
		tail_keep_work(home, &r);				\
		[[clang::musttail]] return (tail_check_point(home,	\
		    r.code, r.slots, r.pc, r.left));			\
	}								\
	*home = r;							\
	return (next);							\
}

#define	TAIL_OFF(opcode, name)						\
	TAIL_STEP(tail_off, SMLM_MODE_OFF, opcode, name)
#define	TAIL_LISTING(opcode, name)					\
	TAIL_STEP(tail_listing, SMLM_MODE_LISTING, opcode, name)
#define	TAIL_PAID(opcode, name)						\
	TAIL_STEP(tail_paid, SMLM_MODE_PAID, opcode, name)

SMLM_ISA_OPCODE_LIST(TAIL_OFF)
SMLM_ISA_OPCODE_LIST(TAIL_LISTING)
SMLM_ISA_OPCODE_LIST(TAIL_PAID)

/* A check point, then the step at the PC in the mode it chooses. */
static smlm_step_next_t
tail_check_point(TAIL_PARAMS)
{
	smlm_hot_t r;

	r = tail_hot(home, code, slots, pc, left);
	if (check_point(&r) == SMLM_MODE_PAID)
		TAIL_NEXT(tail_paid);
	TAIL_NEXT(tail_listing);
}

static smlm_step_next_t
tail_no_opcode(TAIL_PARAMS)
{
	/* Not reached but by a broken loan (see the top of the file). */
	(void)home;
	(void)code;
	(void)slots;
	(void)pc;
	(void)left;
	__builtin_trap();
}

static smlm_step_next_t
tail_call(smlm_hot_t *home)
{
	if (home->advances == NULL)
		return (tail_off[opcode_byte(home->code, home->pc)](home,
		    home->code, home->slots, home->pc, home->left));
	return (tail_check_point(home, home->code, home->slots, home->pc,
	    home->left));
}

#undef TAIL_PARAMS
#undef TAIL_DECLARE
#undef TAIL_OFF_ENTRY
#undef TAIL_LISTING_ENTRY
#undef TAIL_PAID_ENTRY
#undef TAIL_NO_OPCODE
#undef TAIL_NEXT
#undef TAIL_STEP
#undef TAIL_OFF
#undef TAIL_LISTING
#undef TAIL_PAID

#endif /* SMLM_BUILD_TAIL */

/* ---- The entries ------------------------------------------------------- */

smlm_call_t
smlm_interpret(smlm_process_t *process, smlm_fuel_t quantum)
{
#if defined(SMLM_DISPATCH_IS_SWITCH)
	return (interpret(switch_call, process, quantum));
#elif defined(SMLM_DISPATCH_IS_GOTO)
	return (interpret(goto_call, process, quantum));
#elif defined(SMLM_DISPATCH_IS_TAIL)
	return (interpret(tail_call, process, quantum));
#else
#error "the build names no dispatch strategy (runtime/cmake/dispatch.cmake)"
#endif
}

#ifdef SMLM_EVERY_DISPATCH
smlm_call_t
smlm_interpret_by(smlm_dispatch_t dispatch, smlm_process_t *process,
    smlm_fuel_t quantum)
{
	switch (dispatch) {
	case SMLM_DISPATCH_SWITCH:
		return (interpret(switch_call, process, quantum));
	case SMLM_DISPATCH_GOTO:
		return (interpret(goto_call, process, quantum));
	case SMLM_DISPATCH_TAIL:
		return (interpret(tail_call, process, quantum));
	}
	/* Not reached: the caller passes a member of smlm_dispatch_t. */
	__builtin_trap();
}
#endif

/*
 * A call of the interpreter under strategy, which is a constant where the
 * entries call it.
 */
[[gnu::always_inline]] static inline smlm_call_t
interpret(smlm_strategy_t *strategy, smlm_process_t *process,
    smlm_fuel_t quantum)
{
	smlm_call_t call;
	smlm_hot_t r;
	smlm_step_next_t next;

	if (process->status != SMLM_ISA_STATUS_READY)
		return (ended(process, quantum));

	r = (smlm_hot_t){
		.process = process,
		.code = smlm_code_bytes(process->code),
		.advances = smlm_code_advances(process->code),
		.slots = process->stack,
		.pc = process->pc.raw,
		.left = quantum.raw,
		.need = 0,
		.work = { .run_charges = 0 },
	};
	next = strategy(&r);

	/*
	 * Out of fuel, the PC names the pending step; after a YIELD, the
	 * instruction after it; at an end, the instruction that ended it.
	 */
	process->pc = smlm_code_units(r.pc);
	if (next == SMLM_STEP_OUT_OF_FUEL)
		call = (smlm_call_t){
			.result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			.needed = smlm_fuel(r.need),
			.left = smlm_fuel(r.left),
		};
	else if (next == SMLM_STEP_YIELDED)
		call = (smlm_call_t){
			.result = SMLM_ISA_RESULT_YIELDED,
			.left = smlm_fuel(r.left),
		};
	else
		call = ended(process, smlm_fuel(r.left));
	call.work = r.work;
	return (call);
}

smlm_isa_status_t
smlm_process_status(const smlm_process_t *process)
{
	return (process->status);
}

smlm_code_units_t
smlm_process_pc(const smlm_process_t *process)
{
	return (process->pc);
}

smlm_region_state_t
smlm_process_region(const smlm_process_t *process)
{
	return (process->region);
}

uint32_t
smlm_process_depth(const smlm_process_t *process)
{
	return (process->depth);
}

bool
smlm_process_mark(const smlm_process_t *process, uint32_t level,
    smlm_region_state_t *saved)
{
	if (level == 0 || level > process->depth)
		return (false);
	*saved = process->marks[level - 1];
	return (true);
}

/*
 * The process storage with every byte zero, as the process in it: a field
 * that the start does not set, such as the depth, the marks and the bump
 * offset, is zero.  This is the one place the caller's storage becomes a
 * process; the runtime's build without strict aliasing lets it, whatever
 * type the caller declared the storage with.
 */
static smlm_process_t *
cleared(smlm_process_storage_t *storage)
{
	size_t i;

	for (i = 0; i < sizeof(storage->interpreter_only); i++)
		storage->interpreter_only[i] = 0;
	return ((smlm_process_t *)(void *)storage);
}

/* The result of an ended process, which every call on it returns. */
static smlm_call_t
ended(const smlm_process_t *process, smlm_fuel_t left)
{
	if (process->status == SMLM_ISA_STATUS_HALTED)
		return ((smlm_call_t){
			.result = SMLM_ISA_RESULT_HALTED,
			.value = process->value,
			.left = left,
		});
	return ((smlm_call_t){
		.result = SMLM_ISA_RESULT_FAULTED,
		.fault = process->fault,
		.left = left,
	});
}
