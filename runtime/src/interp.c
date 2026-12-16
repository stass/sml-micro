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
 * The loop is the listing of design section 9 "Execution contract".  It
 * keeps the PC, the slot base, the fuel left and the base of the code
 * bytes in locals (smlm_hot_t) and writes the PC back when the call
 * returns.  It is built in three layers.  decode() reads the step at the
 * PC.  Each instruction is one step function, step_<mnemonic>(), which
 * holds all of that instruction's meaning: it first charges the cost of
 * its own opcode, a constant taken from the generated opcode table, does
 * nothing else if the cost does not fit, and then commits or faults.  A
 * dispatch picks the step for the opcode: step() is a switch, with a case
 * for each opcode of the generated enumeration and no default; other
 * dispatch strategies call the same step functions.  A step checks only
 * what depends on data: admission has established that the PC is an
 * instruction start, that every operand slot lies in the frame, that
 * every branch lands on an instruction start of the function and that no
 * path leaves its code.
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
 * What a step tells the dispatch: go on to the next step, or end the call
 * out of fuel, yielded, or at the end of the process.
 */
typedef enum smlm_step_next {
	SMLM_STEP_GO_ON = 1,
	SMLM_STEP_OUT_OF_FUEL,
	SMLM_STEP_YIELDED,
	SMLM_STEP_ENDED,
} smlm_step_next_t;

/*
 * The hot state of a call, which the dispatch keeps in locals and the
 * steps update: the code bytes, the slot base, the PC, the fuel left, and
 * the fuel the pending step needs when it does not fit.
 */
typedef struct smlm_hot smlm_hot_t;

struct smlm_hot {
	const uint8_t	*code;
	uint32_t	*slots;
	uint32_t	 pc;
	uint32_t	 left;
	uint32_t	 need;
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
static inline bool charge(smlm_hot_t *r, smlm_isa_opcode_t op);
static smlm_process_t *cleared(smlm_process_storage_t *storage);
static inline uint32_t cost(smlm_isa_opcode_t op);
static inline smlm_isa_opcode_t decode(const uint8_t *code, uint32_t pc,
    smlm_operands_t *o);
static smlm_call_t ended(const smlm_process_t *process, smlm_fuel_t left);
static inline smlm_step_next_t fault(smlm_process_t *process,
    smlm_isa_fault_t f);
static inline uint32_t length(smlm_isa_opcode_t op);
static inline smlm_step_next_t step(smlm_isa_opcode_t op,
    smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o);
static inline uint32_t trailing(const smlm_hot_t *r,
    const smlm_operands_t *o);
static const uint8_t *readable(const smlm_process_t *process, uint32_t owner,
    uint32_t *count);
static inline smlm_step_next_t step_nop(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_li(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_mov(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_add(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_sub(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_jnz(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_jmp(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_halt(smlm_process_t *process,
    smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_yield(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_enter(smlm_process_t *process,
    smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_leave(smlm_process_t *process,
    smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_get8(smlm_process_t *process,
    smlm_hot_t *r, const smlm_operands_t *o);
static inline smlm_step_next_t step_eq(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_and(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_shr(smlm_hot_t *r,
    const smlm_operands_t *o);
static inline smlm_step_next_t step_or(smlm_hot_t *r,
    const smlm_operands_t *o);
static bool	view_byte(const smlm_process_t *process, const uint32_t *view,
    uint32_t k, uint32_t *byte);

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
	smlm_operands_t o;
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
	};
	do
		next = step(decode(r.code, r.pc, &o), process, &r, &o);
	while (next == SMLM_STEP_GO_ON);

	/*
	 * Out of fuel, the PC names the pending step; after a YIELD, the
	 * instruction after it; at an end, the instruction that ended it.
	 */
	process->pc = smlm_code_units(r.pc);
	if (next == SMLM_STEP_OUT_OF_FUEL)
		return ((smlm_call_t){
			.result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			.needed = smlm_fuel(r.need),
			.left = smlm_fuel(r.left),
		});
	if (next == SMLM_STEP_YIELDED)
		return ((smlm_call_t){
			.result = SMLM_ISA_RESULT_YIELDED,
			.left = smlm_fuel(r.left),
		});
	return (ended(process, smlm_fuel(r.left)));
}

/*
 * The switch dispatch: the step of opcode op.  It has a case for each
 * opcode of the generated enumeration and no default: admission lets no
 * other opcode through, and the build's -Wswitch-enum makes a missing case
 * an error.
 */
static inline smlm_step_next_t
step(smlm_isa_opcode_t op, smlm_process_t *process, smlm_hot_t *r,
    const smlm_operands_t *o)
{
	switch (op) {
	case SMLM_ISA_OPCODE_NOP:
		return (step_nop(r, o));
	case SMLM_ISA_OPCODE_LI:
		return (step_li(r, o));
	case SMLM_ISA_OPCODE_MOV:
		return (step_mov(r, o));
	case SMLM_ISA_OPCODE_ADD:
		return (step_add(r, o));
	case SMLM_ISA_OPCODE_SUB:
		return (step_sub(r, o));
	case SMLM_ISA_OPCODE_JNZ:
		return (step_jnz(r, o));
	case SMLM_ISA_OPCODE_JMP:
		return (step_jmp(r, o));
	case SMLM_ISA_OPCODE_HALT:
		return (step_halt(process, r, o));
	case SMLM_ISA_OPCODE_YIELD:
		return (step_yield(r, o));
	case SMLM_ISA_OPCODE_ENTER:
		return (step_enter(process, r, o));
	case SMLM_ISA_OPCODE_LEAVE:
		return (step_leave(process, r, o));
	case SMLM_ISA_OPCODE_GET8:
		return (step_get8(process, r, o));
	case SMLM_ISA_OPCODE_EQ:
		return (step_eq(r, o));
	case SMLM_ISA_OPCODE_AND:
		return (step_and(r, o));
	case SMLM_ISA_OPCODE_SHR:
		return (step_shr(r, o));
	case SMLM_ISA_OPCODE_OR:
		return (step_or(r, o));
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
 * The steps, one function each.  A step charges the cost of its own opcode
 * first and does nothing else if it does not fit; then it commits, moving
 * the PC, or ends the process, leaving the PC at the instruction.  Its
 * operands are those decode() found at the PC.  A dispatch calls a step
 * only for the opcode it is named after.
 */

static inline smlm_step_next_t
step_nop(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_NOP))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_NOP);
	return (SMLM_STEP_GO_ON);
}

/* LI A,k: A becomes k, zero-extended. */
static inline smlm_step_next_t
step_li(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_LI))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = trailing(r, o);
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_LI);
	return (SMLM_STEP_GO_ON);
}

static inline smlm_step_next_t
step_mov(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_MOV))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = r->slots[o->b];
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_MOV);
	return (SMLM_STEP_GO_ON);
}

/* ADD, SUB, AND, OR: A becomes A op B, modulo 2^32. */
static inline smlm_step_next_t
step_add(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_ADD))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] += r->slots[o->b];
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_ADD);
	return (SMLM_STEP_GO_ON);
}

static inline smlm_step_next_t
step_sub(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_SUB))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] -= r->slots[o->b];
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_SUB);
	return (SMLM_STEP_GO_ON);
}

/* JNZ A,s: to s past the instruction if A is not zero, else past it. */
static inline smlm_step_next_t
step_jnz(smlm_hot_t *r, const smlm_operands_t *o)
{
	uint32_t end;

	if (!charge(r, SMLM_ISA_OPCODE_JNZ))
		return (SMLM_STEP_OUT_OF_FUEL);
	end = o->word_at + length(SMLM_ISA_OPCODE_JNZ);
	r->pc = r->slots[o->a] != 0 ? branch(end, trailing(r, o)) : end;
	return (SMLM_STEP_GO_ON);
}

static inline smlm_step_next_t
step_jmp(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_JMP))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->pc = branch(o->word_at + length(SMLM_ISA_OPCODE_JMP),
	    trailing(r, o));
	return (SMLM_STEP_GO_ON);
}

/* HALT A: the process ends with the value of A. */
static inline smlm_step_next_t
step_halt(smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_HALT))
		return (SMLM_STEP_OUT_OF_FUEL);
	process->status = SMLM_ISA_STATUS_HALTED;
	process->value = r->slots[o->a];
	return (SMLM_STEP_ENDED);
}

/* YIELD: past it, and the call returns. */
static inline smlm_step_next_t
step_yield(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_YIELD))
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
static inline smlm_step_next_t
step_enter(smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o)
{
	uint32_t k, room;

	if (!charge(r, SMLM_ISA_OPCODE_ENTER))
		return (SMLM_STEP_OUT_OF_FUEL);
	if (process->depth >= SMLM_ISA_REGION_MARKS)
		return (fault(process, SMLM_ISA_FAULT_REGION_LIMIT));
	k = trailing(r, o);
	process->marks[process->depth] = process->region;
	process->depth++;
	room = process->region.ceiling - process->region.bump;
	process->region.ceiling = process->region.bump + (k < room ? k : room);
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_ENTER);
	return (SMLM_STEP_GO_ON);
}

/*
 * LEAVE: the innermost mark restores the region state and is freed.
 * RegionLimit when no mark is in use; in the slice every mark is a
 * region's.
 */
static inline smlm_step_next_t
step_leave(smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_LEAVE))
		return (SMLM_STEP_OUT_OF_FUEL);
	if (process->depth == 0)
		return (fault(process, SMLM_ISA_FAULT_REGION_LIMIT));
	process->depth--;
	process->region = process->marks[process->depth];
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_LEAVE);
	return (SMLM_STEP_GO_ON);
}

/*
 * GET8 A,B,k: A becomes byte k of the view in B, B+1 and B+2, which lie in
 * the frame; Bounds when the view has no byte k.
 */
static inline smlm_step_next_t
step_get8(smlm_process_t *process, smlm_hot_t *r, const smlm_operands_t *o)
{
	uint32_t byte;

	if (!charge(r, SMLM_ISA_OPCODE_GET8))
		return (SMLM_STEP_OUT_OF_FUEL);
	if (!view_byte(process, &r->slots[o->b], trailing(r, o), &byte))
		return (fault(process, SMLM_ISA_FAULT_BOUNDS));
	r->slots[o->a] = byte;
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_GET8);
	return (SMLM_STEP_GO_ON);
}

/* EQ A,B: A becomes 1 if A equals B, otherwise 0. */
static inline smlm_step_next_t
step_eq(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_EQ))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] = r->slots[o->a] == r->slots[o->b] ? 1 : 0;
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_EQ);
	return (SMLM_STEP_GO_ON);
}

static inline smlm_step_next_t
step_and(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_AND))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] &= r->slots[o->b];
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_AND);
	return (SMLM_STEP_GO_ON);
}

/* SHR A,k: admission refuses a k of 32 or more. */
static inline smlm_step_next_t
step_shr(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_SHR))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] >>= trailing(r, o);
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_SHR);
	return (SMLM_STEP_GO_ON);
}

static inline smlm_step_next_t
step_or(smlm_hot_t *r, const smlm_operands_t *o)
{
	if (!charge(r, SMLM_ISA_OPCODE_OR))
		return (SMLM_STEP_OUT_OF_FUEL);
	r->slots[o->a] |= r->slots[o->b];
	r->pc = o->word_at + length(SMLM_ISA_OPCODE_OR);
	return (SMLM_STEP_GO_ON);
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
 * needed and charges nothing.
 */
static inline bool
charge(smlm_hot_t *r, smlm_isa_opcode_t op)
{
	uint32_t need;

	need = cost(op);
	if (need > r->left) {
		r->need = need;
		return (false);
	}
	r->left -= need;
	return (true);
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
