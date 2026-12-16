/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The meaning of each instruction, once: the interpreter's own header,
 * which interp.c alone includes (it defines SMLM_INTERPRETER first).  It
 * holds the process type, the hot state of a call, one step function per
 * instruction, the check point of block fuel charging and the decision
 * after each step.  interp.c holds the
 * dispatch strategies (design section 9, "Dispatch strategies"), which
 * pass control from step to step and reach each step through the list of
 * opcodes generated from spec/isa (SMLM_ISA_OPCODE_LIST).  This header and
 * admission's rules are the only runtime sources that name an opcode; a
 * build check (runtime/test/opcode_names.rb) refuses the name anywhere
 * else, so no strategy can treat one instruction apart.
 *
 * Each instruction is one step function, step_<mnemonic>(), with one
 * signature, so that a strategy can reach every step the same way.  On the
 * listing's path a step first charges the cost of its own opcode, a
 * constant taken from the generated opcode table, and does nothing else
 * if the cost does not fit; then it commits or faults.  A step checks only
 * what depends on data: admission has established that the PC is an
 * instruction start, that every operand slot lies in the frame, that every
 * branch lands on an instruction start of the function and that no path
 * leaves its code.
 *
 * Block fuel charging (design section 9, "Block fuel charging") pays for a
 * run of steps at once.  Code admitted with advances is run from check
 * points: where the call begins, and after each step that is not plain.
 * There check_point() reads the advance at the PC, and if one is kept and
 * fits the fuel left, it subtracts it and the steps of the run follow with
 * no fuel work (SMLM_MODE_PAID); otherwise the listing runs up to the next
 * check point (SMLM_MODE_LISTING).  A run whose advance is kept but does
 * not fit never reaches it: the call ends first, out of fuel or at a fault.
 * A run whose advance is not kept costs more than SMLM_ADVANCE_MAX, so
 * under quanta no larger it ends the call in the same way.  Every strategy
 * runs the steps of each mode in a dispatch of its own with the mode a
 * constant, so a step of a paid run tests neither the mode nor the fuel.
 * Inside a paid run the fuel left is lower than the listing's by the prices
 * of the run's steps not yet run; a fault, the one way out of a run before
 * its end, gives them back (after()), so every call returns the listing's
 * figure.  Code admitted without advances runs the listing alone, through
 * check points (SMLM_MODE_OFF).
 */

#ifndef SMLM_STEPS_H
#define SMLM_STEPS_H

/*
 * The process type is complete here, so only the interpreter may include
 * this header: the process is made and written by interp.c alone (design
 * section 9, "Execution contract"), and the negative compile test
 * steps_outside_interpreter proves that another includer fails.
 */
#ifndef SMLM_INTERPRETER
#error "steps.h is the interpreter's own header; only interp.c includes it"
#endif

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
 * How the steps of a dispatch are paid for, which each strategy passes as
 * a constant, so that each step is compiled for each mode: by their own
 * charges, through check points, when the code has no advances (off); by
 * their own charges up to the next check point (listing); or by the
 * advance of their run, which the check point before them paid (paid).
 */
typedef enum smlm_mode {
	SMLM_MODE_OFF = 1,
	SMLM_MODE_LISTING,
	SMLM_MODE_PAID,
} smlm_mode_t;

/*
 * The hot state of a call, which a dispatch keeps in locals and the steps
 * update: the process, its code bytes and advances (NULL when block
 * charging is off), the slot base, the PC, the fuel left, the fuel the
 * pending step needs when it does not fit, and the fuel work of the call,
 * which only the host test build counts (count_run(), count_check()).
 *
 * A strategy keeps the PC and the fuel in its own copy for the whole call
 * and writes them back when the call ends.  The stop invariant (design
 * section 9) holds because no step calls a helper that can allocate,
 * collect or call the host (fault() only records the end in the process,
 * and the call returns at once); the first that does needs a write-back
 * before it (tracker hot_state_write_back).
 */
typedef struct smlm_hot smlm_hot_t;

struct smlm_hot {
	smlm_process_t		*process;
	const uint8_t		*code;
	const smlm_advance_t	*advances;
	uint32_t		*slots;
	uint32_t		 pc;
	uint32_t		 left;
	uint32_t		 need;
	smlm_fuel_work_t	 work;
};

static uint32_t	branch(uint32_t end, uint32_t delta);
static inline bool charge(smlm_mode_t mode, smlm_hot_t *r,
    smlm_isa_opcode_t op);
static inline uint32_t cost(smlm_isa_opcode_t op);
static inline void count_check(smlm_hot_t *r);
static inline void count_run(smlm_hot_t *r);
static inline smlm_step_next_t fault(smlm_hot_t *r, smlm_isa_fault_t f);
static inline uint32_t length(smlm_isa_opcode_t op);
static const uint8_t *readable(const smlm_process_t *process, uint32_t owner,
    uint32_t *count);
static inline uint32_t trailing(const smlm_hot_t *r,
    const smlm_operands_t *o);
static bool	view_byte(const smlm_process_t *process, const uint32_t *view,
    uint32_t k, uint32_t *byte);
static inline smlm_step_next_t went_on(smlm_isa_opcode_t op, smlm_hot_t *r,
    const smlm_operands_t *o);

/*
 * The instruction at pc, which admission found to be a whole instruction
 * start: its opcode is the result, and *o its operands, read by the reader
 * admission judged them with (load.h).
 */
static inline smlm_isa_opcode_t
decode(const uint8_t *code, uint32_t pc, smlm_operands_t *o)
{
	smlm_operands_at(code, pc, o);
	return ((smlm_isa_opcode_t)o->op);
}

/*
 * The opcode byte of the instruction at pc, as a dispatch table indexes it:
 * every value of the byte has an entry, so no instruction can index past
 * a table.
 */
static inline uint8_t
opcode_byte(const uint8_t *code, uint32_t pc)
{
	smlm_operands_t o;

	smlm_operands_at(code, pc, &o);
	return ((uint8_t)o.op);
}

/*
 * The mode of the steps from a check point: pays the run at the PC and
 * returns SMLM_MODE_PAID when its advance is kept and fits the fuel left,
 * and otherwise returns SMLM_MODE_LISTING.  Zero, which no advance is,
 * means that none is kept there.
 */
[[gnu::always_inline]] static inline smlm_mode_t
check_point(smlm_hot_t *r)
{
	uint32_t advance;

	advance = r->advances[r->pc];
	if (advance == 0 || advance > r->left)
		return (SMLM_MODE_LISTING);
	r->left -= advance;
	count_run(r);
	return (SMLM_MODE_PAID);
}

/*
 * Where control goes after a step of op, run in mode, that told the
 * dispatch next; every strategy goes where this says.  SMLM_STEP_GO_ON:
 * the next step in the same mode.  SMLM_STEP_CHECK_POINT: a check point.
 * Anything else: out of the call, with that answer.
 *
 * Without advances there is nothing for a check point to read, so in the
 * off mode a step that is not plain goes on like any other.  A step that
 * ends the process inside a paid run, which only a fault can do before
 * the run's end, leaves the PC at itself: it has run, so the advance there
 * less its price is what the run holds for its steps not run, and that
 * goes back to the fuel left.  At the run's last step that is zero.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
after(smlm_mode_t mode, smlm_isa_opcode_t op, smlm_step_next_t next,
    smlm_hot_t *r)
{
	if (next == SMLM_STEP_CHECK_POINT && mode == SMLM_MODE_OFF)
		return (SMLM_STEP_GO_ON);
	if (next == SMLM_STEP_ENDED && mode == SMLM_MODE_PAID)
		r->left += r->advances[r->pc] - cost(op);
	return (next);
}

/*
 * The steps, one function each.  Paid by itself, a step charges the cost of
 * its own opcode first and does nothing else if it does not fit; paid by
 * its run, it charges nothing.  Then it commits, moving the PC, or ends the
 * process, leaving the PC at the instruction.  Its operands are those
 * decode() found at the PC.  A dispatch calls a step only for the opcode it
 * is named after.  The steps, charge() and after() are always inlined, so
 * the mode that a dispatch passes is a constant in each of its
 * instantiations, and a step of a paid run tests neither the mode nor the
 * fuel (design section 9, "Costs"); an inlining hint would leave that to
 * the optimizer.
 */

[[gnu::always_inline]] static inline smlm_step_next_t
step_nop(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_NOP))
		return (SMLM_STEP_OUT_OF_FUEL);
	return (went_on(SMLM_ISA_OPCODE_NOP, r, o));
}

/* LI A,k: A becomes k, zero-extended. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_li(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_LI))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = trailing(r, o);
	return (went_on(SMLM_ISA_OPCODE_LI, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_mov(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_MOV))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_MOV, r, o));
}

/* ADD, SUB, AND, OR: A becomes A op B, modulo 2^32. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_add(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_ADD))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] += r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_ADD, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_sub(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_SUB))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] -= r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_SUB, r, o));
}

/* JNZ A,s: to s past the instruction if A is not zero, else past it. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_jnz(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	uint32_t end;

	if (!charge(mode, r, SMLM_ISA_OPCODE_JNZ))
		return (SMLM_STEP_OUT_OF_FUEL);
	end = o->word_at + length(SMLM_ISA_OPCODE_JNZ);
	r->pc = r->slots[o->a] != 0 ? branch(end, trailing(r, o)) : end;
	return (went_on(SMLM_ISA_OPCODE_JNZ, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_jmp(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_JMP))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->pc = branch(o->word_at + length(SMLM_ISA_OPCODE_JMP),
	    trailing(r, o));
	return (went_on(SMLM_ISA_OPCODE_JMP, r, o));
}

/* HALT A: the process ends with the value of A. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_halt(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_HALT))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->process->status = SMLM_ISA_STATUS_HALTED;
	r->process->value = r->slots[o->a];
	return (SMLM_STEP_ENDED);
}

/* YIELD: past it, and the call returns. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_yield(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_YIELD))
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
step_enter(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	smlm_process_t *process;
	uint32_t k, room;

	if (!charge(mode, r, SMLM_ISA_OPCODE_ENTER))
		return (SMLM_STEP_OUT_OF_FUEL);
	process = r->process;
	if (process->depth >= SMLM_ISA_REGION_MARKS)
		return (fault(r, SMLM_ISA_FAULT_REGION_LIMIT));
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
step_leave(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	smlm_process_t *process;

	if (!charge(mode, r, SMLM_ISA_OPCODE_LEAVE))
		return (SMLM_STEP_OUT_OF_FUEL);
	process = r->process;
	if (process->depth == 0)
		return (fault(r, SMLM_ISA_FAULT_REGION_LIMIT));
	process->depth--;
	process->region = process->marks[process->depth];
	return (went_on(SMLM_ISA_OPCODE_LEAVE, r, o));
}

/*
 * GET8 A,B,k: A becomes byte k of the view in B, B+1 and B+2, which lie in
 * the frame; Bounds when the view has no byte k.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
step_get8(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	uint32_t byte;

	if (!charge(mode, r, SMLM_ISA_OPCODE_GET8))
		return (SMLM_STEP_OUT_OF_FUEL);
	if (!view_byte(r->process, &r->slots[o->b], trailing(r, o), &byte))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	r->slots[o->a] = byte;
	return (went_on(SMLM_ISA_OPCODE_GET8, r, o));
}

/* EQ A,B: A becomes 1 if A equals B, otherwise 0. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_eq(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_EQ))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = r->slots[o->a] == r->slots[o->b] ? 1 : 0;
	return (went_on(SMLM_ISA_OPCODE_EQ, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_and(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_AND))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] &= r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_AND, r, o));
}

/* SHR A,k: admission refuses a k of 32 or more. */
[[gnu::always_inline]] static inline smlm_step_next_t
step_shr(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_SHR))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] >>= trailing(r, o);
	return (went_on(SMLM_ISA_OPCODE_SHR, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
step_or(smlm_mode_t mode, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(mode, r, SMLM_ISA_OPCODE_OR))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] |= r->slots[o->b];
	return (went_on(SMLM_ISA_OPCODE_OR, r, o));
}

/*
 * Charges the cost of op, a constant where op is one, and returns true if
 * it fits the fuel left; otherwise returns false with the cost as the fuel
 * needed and charges nothing.  A step of a paid run is charged nothing
 * here: its run's advance paid for it.
 */
[[gnu::always_inline]] static inline bool
charge(smlm_mode_t mode, smlm_hot_t *r, smlm_isa_opcode_t op)
{
	uint32_t need;

	if (mode == SMLM_MODE_PAID)
		return (true);
	count_check(r);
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
 * Count one piece of fuel work in a build that counts it (design section
 * 9, "Tests"): the charge of a run, and the fuel check of a step that pays
 * for itself.  Elsewhere they are nothing.
 */
static inline void
count_run(smlm_hot_t *r)
{
#ifdef SMLM_COUNT_FUEL_WORK
	r->work.run_charges++;
#else
	(void)r;
#endif
}

static inline void
count_check(smlm_hot_t *r)
{
#ifdef SMLM_COUNT_FUEL_WORK
	r->work.step_checks++;
#else
	(void)r;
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
fault(smlm_hot_t *r, smlm_isa_fault_t f)
{
	r->process->status = SMLM_ISA_STATUS_FAULTED;
	r->process->fault = f;
	return (SMLM_STEP_ENDED);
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

#endif /* !SMLM_STEPS_H */
