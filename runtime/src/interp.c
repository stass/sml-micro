/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter: the start of a process, the per-step loop, and the
 * saved state.  The process type is complete here alone.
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
 * The loop gives the answers of the listing of design section 9
 * "Execution contract".  It keeps the PC, the slot base, the fuel left and
 * the base of the code bytes in locals (smlm_hot_t) and writes the PC back
 * when the call returns.  It is built in three layers.  decode() reads the
 * step at the PC.  Each instruction is one step function,
 * step_<mnemonic>(), which holds all of that instruction's meaning: on the
 * listing's path it first charges the cost of its own opcode, a constant
 * taken from the generated opcode table, and does nothing else if the cost
 * does not fit; then it commits or faults.  A dispatch picks the step for
 * the opcode: step() is a switch, with a case for each opcode of the
 * generated enumeration and no default; other dispatch strategies call the
 * same step functions.  A step checks only
 * what depends on data: admission has established that the PC is an
 * instruction start, that every operand slot lies in the frame, that
 * every branch lands on an instruction start of the function and that no
 * path leaves its code.
 *
 * Block fuel charging (design section 9, "Block fuel charging") pays for a
 * run of steps at once.  Code admitted with advances is run from check
 * points: where the call begins, and after each step that is not plain.
 * There check_point() reads the advance at the PC, and if one is kept and
 * fits the fuel left, it subtracts it and paid_run() runs the steps of the
 * run with no fuel work; otherwise listing() runs the listing up to the
 * next check point.  A run whose advance is kept but does not fit never
 * reaches it: the call ends first, out of fuel or at a fault.  A run whose
 * advance is not kept costs more than SMLM_ADVANCE_MAX, so under quanta no
 * larger it ends the call in the same way.  The two paths are separate
 * loops, each calling the steps with a constant payment, so a step of a
 * paid run tests neither the mode nor the fuel.  Inside a paid run the
 * fuel left is lower than the listing's by the prices of the run's steps
 * not yet run; a fault, the one way out of a run before its end, gives
 * them back (paid_run()), so every call returns the listing's figure.
 * Code admitted without advances runs the listing alone, in a loop of its
 * own that goes on through check points.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "load.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * A process.  What it started with: its code, a copy of the caller's
 * admitted code in code_storage; its stack; its test byte object (owner 0
 * when it has none).  Its saved state: the PC, the status, the payload of
 * its end (the value of a HALT, the fault of a step that could not commit)
 * and the region state, which is the current bump offset and ceiling and
 * the marks in use, marks[0] the outermost and marks[depth - 1] the
 * innermost.  The words of the frame are the stack's.
 */
struct smlm_process {
	smlm_code_storage_t	 code_storage;
	const smlm_code_t	*code;		/* the copy in code_storage */
	uint32_t		*stack;
	smlm_test_object_t	 object;
	smlm_region_state_t	 marks[SMLM_ISA_REGION_MARKS];
	smlm_region_state_t	 region;
	smlm_words_t		 stack_words;
	uint32_t		 depth;
	smlm_code_units_t	 pc;
	smlm_isa_status_t	 status;
	uint32_t		 value;		/* when halted */
	smlm_isa_fault_t	 fault;		/* when faulted */
};

_Static_assert(sizeof(smlm_process_t) <= sizeof(smlm_process_storage_t),
    "smlm_process_storage_t is too small for a process");
_Static_assert(_Alignof(smlm_process_t) <= _Alignof(smlm_process_storage_t),
    "smlm_process_storage_t is too weakly aligned for a process");

/*
 * What a step tells the dispatch: go on to the next step of the same run
 * (after a plain step), go on to a check point (after a step that is not
 * plain and did not end the call), or end the call out of fuel, yielded,
 * or at the end of the process.
 */
typedef enum smlm_step_next {
	SMLM_STEP_GO_ON = 1,
	SMLM_STEP_CHECK_POINT,
	SMLM_STEP_OUT_OF_FUEL,
	SMLM_STEP_YIELDED,
	SMLM_STEP_ENDED,
} smlm_step_next_t;

/*
 * How a step is paid for: by its own charge, as the listing pays, or by the
 * advance of its run, which the check point before it has paid.  The
 * dispatch passes a constant, so each step is compiled for each payment.
 */
typedef enum smlm_payment {
	SMLM_PAY_STEP = 1,
	SMLM_PAY_RUN,
} smlm_payment_t;

/*
 * The hot state of a call, which the dispatch keeps in locals and the
 * steps update: the code bytes, the slot base, the PC, the fuel left, the
 * fuel the pending step needs when it does not fit, and the fuel work of
 * the call, which only the host test build counts (count_work()).
 */
typedef struct smlm_hot smlm_hot_t;

struct smlm_hot {
	const uint8_t		*code;
	uint32_t		*slots;
	uint32_t		 pc;
	uint32_t		 left;
	uint32_t		 need;
	smlm_fuel_work_t	 work;
};

/*
 * The operands of the pending step: A and B with a prefix's nibbles, and
 * the position of its instruction word, from which the step counts its
 * length and finds its trailing unit.
 */
typedef struct smlm_operands smlm_operands_t;

struct smlm_operands {
	uint32_t	a;
	uint32_t	b;
	uint32_t	word_at;
};

static uint32_t	branch(uint32_t end, uint32_t delta);
static inline bool charge(smlm_payment_t pay, smlm_hot_t *r,
    smlm_isa_opcode_t op);
static smlm_step_next_t check_point(smlm_process_t *process, smlm_hot_t *r,
    const smlm_advance_t *advances);
static smlm_process_t *cleared(smlm_process_storage_t *storage);
static inline void count_work(smlm_hot_t *r, smlm_payment_t pay);
static inline uint32_t cost(smlm_isa_opcode_t op);
static inline smlm_isa_opcode_t decode(const uint8_t *code, uint32_t pc,
    smlm_operands_t *o);
static smlm_call_t ended(const smlm_process_t *process, smlm_fuel_t left);
static inline smlm_step_next_t fault(smlm_process_t *process,
    smlm_isa_fault_t f);
static inline uint32_t length(smlm_isa_opcode_t op);
static smlm_step_next_t listing(smlm_process_t *process, smlm_hot_t *r);
static smlm_step_next_t paid_run(smlm_process_t *process, smlm_hot_t *r,
    const smlm_advance_t *advances);
static inline smlm_step_next_t step(smlm_payment_t pay, smlm_isa_opcode_t op,
    smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o);
static inline uint32_t trailing(const smlm_hot_t *r,
    const smlm_operands_t *o);
static const uint8_t *readable(const smlm_process_t *process, uint32_t owner,
    uint32_t *count);
static inline smlm_step_next_t step_nop(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_li(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_mov(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_add(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_sub(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_jnz(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_jmp(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_halt(smlm_payment_t pay,
    smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_yield(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_enter(smlm_payment_t pay,
    smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_leave(smlm_payment_t pay,
    smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_get8(smlm_payment_t pay,
    smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_eq(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_and(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_shr(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_or(smlm_payment_t pay, smlm_hot_t *r,
    const smlm_operands_t *o);
static bool	view_byte(const smlm_process_t *process, const uint32_t *view,
    uint32_t k, uint32_t *byte);
static inline smlm_step_next_t went_on(smlm_isa_opcode_t op, smlm_hot_t *r,
    const smlm_operands_t *o);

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

smlm_call_t
smlm_interpret(smlm_process_t *process, smlm_fuel_t quantum)
{
	const smlm_advance_t *advances;
	smlm_operands_t o;
	smlm_call_t call;
	smlm_hot_t r;
	smlm_step_next_t next;

	if (process->status != SMLM_ISA_STATUS_READY)
		return (ended(process, quantum));

	r = (smlm_hot_t){
		.code = smlm_code_bytes(process->code),
		.slots = process->stack,
		.pc = process->pc.raw,
		.left = quantum.raw,
		.need = 0,
		.work = { .run_charges = 0 },
	};
	advances = smlm_code_advances(process->code);
	if (advances == NULL) {
		/* The listing alone: a check point is one more step. */
		do
			next = step(SMLM_PAY_STEP, decode(r.code, r.pc, &o),
			    process, &r, &o);
		while (next == SMLM_STEP_GO_ON ||
		    next == SMLM_STEP_CHECK_POINT);
	} else {
		do
			next = check_point(process, &r, advances);
		while (next == SMLM_STEP_CHECK_POINT);
	}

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

/*
 * A check point of code with advances: pays the run at the PC and runs it
 * when its advance is kept and fits the fuel left, and otherwise runs the
 * listing.  Zero, which no advance is, means that none is kept there.
 */
static smlm_step_next_t
check_point(smlm_process_t *process, smlm_hot_t *r,
    const smlm_advance_t *advances)
{
	uint32_t advance;

	advance = advances[r->pc];
	if (advance == 0 || advance > r->left)
		return (listing(process, r));
	r->left -= advance;
	count_work(r, SMLM_PAY_RUN);
	return (paid_run(process, r, advances));
}

/*
 * The listing, from the PC up to the next check point: each step is charged
 * its own cost before it has any effect, and runs only if the cost fits.
 */
static smlm_step_next_t
listing(smlm_process_t *process, smlm_hot_t *r)
{
	smlm_operands_t o;
	smlm_step_next_t next;

	do
		next = step(SMLM_PAY_STEP, decode(r->code, r->pc, &o), process,
		    r, &o);
	while (next == SMLM_STEP_GO_ON);
	return (next);
}

/*
 * The steps of a run that the check point has paid for, with no fuel work,
 * up to the step that is not plain.  A step that ends the process inside
 * the run, which only a fault can do before the run's end, leaves the PC
 * at itself: it has run, so the advance there less its price is what the
 * run holds for its steps not run, and that goes back to the fuel left.  At
 * the run's last step that is zero.
 */
static smlm_step_next_t
paid_run(smlm_process_t *process, smlm_hot_t *r,
    const smlm_advance_t *advances)
{
	smlm_isa_opcode_t op;
	smlm_operands_t o;
	smlm_step_next_t next;

	do {
		op = decode(r->code, r->pc, &o);
		next = step(SMLM_PAY_RUN, op, process, r, &o);
	} while (next == SMLM_STEP_GO_ON);
	if (next == SMLM_STEP_ENDED)
		r->left += advances[r->pc] - cost(op);
	return (next);
}

/*
 * The switch dispatch: the step of opcode op.  It has a case for each
 * opcode of the generated enumeration and no default: admission lets no
 * other opcode through, and the build's -Wswitch-enum makes a missing case
 * an error.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
step(smlm_payment_t pay, smlm_isa_opcode_t op, smlm_process_t *process,
    smlm_hot_t *r, const smlm_operands_t *o)
{
	switch (op) {
	case SMLM_ISA_OPCODE_NOP:
		return (step_nop(pay, r, o));
	case SMLM_ISA_OPCODE_LI:
		return (step_li(pay, r, o));
	case SMLM_ISA_OPCODE_MOV:
		return (step_mov(pay, r, o));
	case SMLM_ISA_OPCODE_ADD:
		return (step_add(pay, r, o));
	case SMLM_ISA_OPCODE_SUB:
		return (step_sub(pay, r, o));
	case SMLM_ISA_OPCODE_JNZ:
		return (step_jnz(pay, r, o));
	case SMLM_ISA_OPCODE_JMP:
		return (step_jmp(pay, r, o));
	case SMLM_ISA_OPCODE_HALT:
		return (step_halt(pay, process, r, o));
	case SMLM_ISA_OPCODE_YIELD:
		return (step_yield(pay, r, o));
	case SMLM_ISA_OPCODE_ENTER:
		return (step_enter(pay, process, r, o));
	case SMLM_ISA_OPCODE_LEAVE:
		return (step_leave(pay, process, r, o));
	case SMLM_ISA_OPCODE_GET8:
		return (step_get8(pay, process, r, o));
	case SMLM_ISA_OPCODE_EQ:
		return (step_eq(pay, r, o));
	case SMLM_ISA_OPCODE_AND:
		return (step_and(pay, r, o));
	case SMLM_ISA_OPCODE_SHR:
		return (step_shr(pay, r, o));
	case SMLM_ISA_OPCODE_OR:
		return (step_or(pay, r, o));
	}
	/*
	 * Not reached: admission admits no opcode outside the enumeration, and
	 * nothing but the interpreter writes the PC of a process.  Only a
	 * broken loan of the code or of the process storage gets here, and the
	 * call stops rather than guess.
	 */
	__builtin_trap();
}

/*
 * The steps, one function each.  Paid by itself, a step charges the cost of
 * its own opcode first and does nothing else if it does not fit; paid by
 * its run, it charges nothing.  Then it commits, moving the PC, or ends the
 * process, leaving the PC at the instruction.  Its operands are those
 * decode() found at the PC.  A dispatch calls a step only for the opcode it
 * is named after.  The steps, step() and charge() are always inlined, so
 * the payment that listing() and paid_run() pass is a constant in each of
 * the two loops, and a step of a paid run tests neither the payment nor
 * the fuel (design section 9, "Costs"); an inlining hint would leave that
 * to the optimizer.
 */

[[gnu::always_inline]] static inline smlm_step_next_t
step_nop(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_NOP))
		return (SMLM_STEP_OUT_OF_FUEL);
	return (went_on(SMLM_ISA_OPCODE_NOP, r, o));
}

/* LI A,k: A becomes k, zero-extended. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_li(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_LI))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = trailing(r, o);
	return (went_on(SMLM_ISA_OPCODE_LI, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_mov(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_MOV))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_MOV, r, o));
}

/* ADD, SUB, AND, OR: A becomes A op B, modulo 2^32. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_add(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_ADD))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] += r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_ADD, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_sub(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_SUB))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] -= r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_SUB, r, o));
}

/* JNZ A,s: to s past the instruction if A is not zero, else past it. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_jnz(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	uint32_t end;

	if (!charge(pay, r, SMLM_ISA_OPCODE_JNZ))
		return (SMLM_STEP_OUT_OF_FUEL);
	end = o->word_at + length(SMLM_ISA_OPCODE_JNZ);
	r->pc = r->slots[o->a] != 0 ? branch(end, trailing(r, o)) : end;
	return (went_on(SMLM_ISA_OPCODE_JNZ, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_jmp(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_JMP))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->pc = branch(o->word_at + length(SMLM_ISA_OPCODE_JMP),
	    trailing(r, o));
	return (went_on(SMLM_ISA_OPCODE_JMP, r, o));
}

/* HALT A: the process ends with the value of A. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_halt(smlm_payment_t pay, smlm_process_t *process, smlm_hot_t *r,
    const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_HALT))
		return (SMLM_STEP_OUT_OF_FUEL);
	process->status = SMLM_ISA_STATUS_HALTED;
	process->value = r->slots[o->a];
	return (SMLM_STEP_ENDED);
}

/* YIELD: past it, and the call returns. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_yield(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_YIELD))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_YIELD);
	return (SMLM_STEP_YIELDED);
}

/*
 * ENTER k: a mark saves the region state, and the ceiling becomes the
 * smaller of the old ceiling and the bump offset plus k.  The ceiling is
 * never below the bump offset, so that is the bump offset plus the
 * smaller of k and the room left, and no sum wraps.  RegionLimit when
 * every mark is in use.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
step_enter(smlm_payment_t pay, smlm_process_t *process, smlm_hot_t *r,
    const smlm_operands_t *o)
{
	uint32_t k, room;

	if (!charge(pay, r, SMLM_ISA_OPCODE_ENTER))
		return (SMLM_STEP_OUT_OF_FUEL);
	if (process->depth >= SMLM_ISA_REGION_MARKS)
		return (fault(process, SMLM_ISA_FAULT_REGION_LIMIT));
	k = trailing(r, o);
	process->marks[process->depth] = process->region;
	process->depth++;
	room = process->region.ceiling - process->region.bump;
	process->region.ceiling = process->region.bump + (k < room ? k : room);
	return (went_on(SMLM_ISA_OPCODE_ENTER, r, o));
}

/*
 * LEAVE: the innermost mark restores the region state and is freed.
 * RegionLimit when no mark is in use; in the slice every mark is a
 * region's.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
step_leave(smlm_payment_t pay, smlm_process_t *process, smlm_hot_t *r,
    const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_LEAVE))
		return (SMLM_STEP_OUT_OF_FUEL);
	if (process->depth == 0)
		return (fault(process, SMLM_ISA_FAULT_REGION_LIMIT));
	process->depth--;
	process->region = process->marks[process->depth];
	return (went_on(SMLM_ISA_OPCODE_LEAVE, r, o));
}

/*
 * GET8 A,B,k: A becomes byte k of the view in B, B+1 and B+2, which lie in
 * the frame; Bounds when the view has no byte k.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
step_get8(smlm_payment_t pay, smlm_process_t *process, smlm_hot_t *r,
    const smlm_operands_t *o)
{
	uint32_t byte;

	if (!charge(pay, r, SMLM_ISA_OPCODE_GET8))
		return (SMLM_STEP_OUT_OF_FUEL);
	if (!view_byte(process, &r->slots[o->b], trailing(r, o), &byte))
		return (fault(process, SMLM_ISA_FAULT_BOUNDS));
	r->slots[o->a] = byte;
	return (went_on(SMLM_ISA_OPCODE_GET8, r, o));
}

/* EQ A,B: A becomes 1 if A equals B, otherwise 0. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_eq(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_EQ))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = r->slots[o->a] == r->slots[o->b] ? 1 : 0;
	return (went_on(SMLM_ISA_OPCODE_EQ, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_and(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_AND))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] &= r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_AND, r, o));
}

/* SHR A,k: admission refuses a k of 32 or more. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_shr(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_SHR))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] >>= trailing(r, o);
	return (went_on(SMLM_ISA_OPCODE_SHR, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_or(smlm_payment_t pay, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(pay, r, SMLM_ISA_OPCODE_OR))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] |= r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_OR, r, o));
}

/*
 * The instruction at pc, which admission found to be an instruction start:
 * its opcode is the result, and *o its operands.  A WIDE prefix and the
 * instruction word after it are one step: the prefix's nibbles are the
 * high nibbles of A and B, and word_at, the position of the instruction
 * word from which a step counts its length, is pc + 1.
 */
static inline smlm_isa_opcode_t
decode(const uint8_t *code, uint32_t pc, smlm_operands_t *o)
{
	uint32_t prefix, word;

	o->word_at = pc;
	prefix = 0;
	word = smlm_code_unit_at(code, pc);
	if (smlm_unit_field(word, SMLM_ISA_WORD_FIELD_OP) ==
	    SMLM_ISA_WIDE_PREFIX) {
		prefix = word;
		o->word_at = pc + 1;
		word = smlm_code_unit_at(code, o->word_at);
	}
	o->a = smlm_unit_field(prefix, SMLM_ISA_WORD_FIELD_A) <<
	    smlm_unit_field_width(SMLM_ISA_WORD_FIELD_A) |
	    smlm_unit_field(word, SMLM_ISA_WORD_FIELD_A);
	o->b = smlm_unit_field(prefix, SMLM_ISA_WORD_FIELD_B) <<
	    smlm_unit_field_width(SMLM_ISA_WORD_FIELD_B) |
	    smlm_unit_field(word, SMLM_ISA_WORD_FIELD_B);
	return ((smlm_isa_opcode_t)smlm_unit_field(word,
	    SMLM_ISA_WORD_FIELD_OP));
}

/*
 * Charges the cost of op, a constant where op is one, and returns true if
 * it fits the fuel left; otherwise returns false with the cost as the fuel
 * needed and charges nothing.  A step of a paid run is charged nothing
 * here: its run's advance paid for it.
 */
[[gnu::always_inline]] static inline bool
charge(smlm_payment_t pay, smlm_hot_t *r, smlm_isa_opcode_t op)
{
	uint32_t need;

	if (pay == SMLM_PAY_RUN)
		return (true);
	count_work(r, SMLM_PAY_STEP);
	need = cost(op);
	if (need > r->left) {
		r->need = need;
		return (false);
	}
	r->left -= need;
	return (true);
}

/*
 * The end of a step of op that commits and goes on.  A plain step goes on
 * to the next instruction, and this is the one place that moves its PC
 * there: a paid run follows exactly the instructions whose prices its
 * advance summed, so a plain step cannot lead it anywhere else.  The step
 * stays in the same run.  A step that is not plain has moved the PC
 * itself, and the dispatch goes on to a check point.
 */
static inline smlm_step_next_t
went_on(smlm_isa_opcode_t op, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!smlm_plain(op))
		return (SMLM_STEP_CHECK_POINT);
	r->pc = o->word_at + length(op);
	return (SMLM_STEP_GO_ON);
}

/*
 * Counts one piece of fuel work in a build that counts it (design section
 * 9, "Tests"): the charge of a run, or the fuel check of a step that pays
 * for itself.  Elsewhere it is nothing.
 */
static inline void
count_work(smlm_hot_t *r, smlm_payment_t pay)
{
#ifdef SMLM_COUNT_FUEL_WORK
	if (pay == SMLM_PAY_RUN)
		r->work.run_charges++;
	else
		r->work.step_checks++;
#else
	(void)r;
	(void)pay;
#endif
}

/* The trailing unit k of the step: the unit after its instruction word. */
static inline uint32_t
trailing(const smlm_hot_t *r, const smlm_operands_t *o)
{
	return (smlm_code_unit_at(r->code, o->word_at + 1));
}

/*
 * Ends the process at a step that was paid for and cannot commit: nothing
 * else of the step happened.
 */
static inline smlm_step_next_t
fault(smlm_process_t *process, smlm_isa_fault_t f)
{
	process->status = SMLM_ISA_STATUS_FAULTED;
	process->fault = f;
	return (SMLM_STEP_ENDED);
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

/*
 * The generated lookups below are called with members of their
 * enumerations, and each member has its row, so they find it.  Each step
 * calls them with its own opcode, a constant, so they fold to constants
 * of the step.
 */

/* The fuel a step of op costs: from 1 to MAXSTEP (spec/isa). */
static inline uint32_t
cost(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return ((uint32_t)info.cost);
}

/* The length of an instruction of op in code units, without a prefix. */
static inline uint32_t
length(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };
	smlm_isa_form_info_t form = { .units = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	(void)smlm_isa_form_lookup(info.form, &form);
	return (form.units);
}

/*
 * The PC a branch lands on: end, the PC just past the branch, moved by the
 * signed reading of the trailing unit delta.  Admission has checked that
 * the target is an instruction start of the function; the sum is taken
 * modulo 2^32, which is the signed sum for every target it admits.
 */
static uint32_t
branch(uint32_t end, uint32_t delta)
{
	uint32_t sign;

	sign = UINT32_C(1) << (8 * SMLM_ISA_CODE_UNIT_BYTES - 1);
	return (end + delta - ((delta & sign) << 1));
}

/*
 * Whether the view in view[0], view[1] and view[2] (owner, bit offset, bit
 * length) has a byte k, which is then *byte (design section 9 "Regions and
 * views"): the bit offset is a multiple of eight, 8k + 8 is at most the bit
 * length, and the bytes this process may read through the owner word hold
 * one at offset / 8 + k.  These are tests of one load, not of the view.
 * No sum wraps: k is below 2^16, so 8k + 8 is at most 2^19, and
 * offset / 8 + k is below 2^29 + 2^16.  Each slot is read once.
 */
static bool
view_byte(const smlm_process_t *process, const uint32_t *view, uint32_t k,
    uint32_t *byte)
{
	const uint8_t *bytes;
	uint32_t count, index, length_bits, offset, owner;

	owner = view[0];
	offset = view[1];
	length_bits = view[2];
	if (offset % 8 != 0 || 8 * k + 8 > length_bits)
		return (false);
	bytes = readable(process, owner, &count);
	index = offset / 8 + k;
	if (bytes == NULL || index >= count)
		return (false);
	*byte = bytes[index];
	return (true);
}

/*
 * The owner lookup: the bytes this process may read through the word
 * owner, with their count in *count, or NULL for none.  In M1 that is the
 * process's one test byte object under its owner word, and nothing for any
 * other word.  The word 0 is null and denotes no bytes, even for an object
 * given under it, so it is tested before the owners are compared.
 */
static const uint8_t *
readable(const smlm_process_t *process, uint32_t owner, uint32_t *count)
{
	if (owner == 0 || owner != process->object.owner)
		return (NULL);
	*count = process->object.count;
	return (process->object.bytes);
}
