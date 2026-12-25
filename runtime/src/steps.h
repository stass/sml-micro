/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The meaning of each instruction, once: the interpreter's own header, which
 * interp.c alone includes (it defines SMLM_INTERPRETER first).  It holds the
 * process type, the hot state of a call, the step that every instruction
 * shares and the meaning of each instruction.  interp.c holds the dispatch
 * strategies, which pass control from step to step and reach each step through
 * the list of opcodes generated from spec/isa (SMLM_ISA_OPCODE_LIST).  This
 * header and admission's rules are the only runtime sources that name an
 * opcode; a build check (runtime/test/opcode_names.rb) refuses the name
 * anywhere else, so no strategy can treat one instruction apart.
 *
 * A step is take_step() around the meaning of one instruction.  It is
 * written once for all of them: it charges the price of the opcode and does
 * nothing else if the price does not fit, runs the meaning, moves the PC of a
 * step that goes on to the next instruction (moves_to_next()) and tells the
 * dispatch where control goes.  The meaning is one function per instruction,
 * meaning_<mnemonic>(), with one signature and no opcode in its body: it
 * commits, yields or faults.  A strategy passes take_step() the opcode and
 * its function from one entry of the generated list, so the opcode is stated
 * once, there.  A step checks only what depends on data: admission has
 * established that the PC is an instruction start, that every operand slot
 * lies in the frame, that every branch lands on an instruction start of the
 * function (where smlm_branch_from() of load.h takes the branch steps), that every function ID names a function and that no path leaves its
 * code.  The frame invariant holds at every step boundary: the running frame
 * lies in the stack (the start and every CALL and TAILCALL check it), and
 * below a frame that is not the entry frame lies the record its CALL wrote,
 * which no step of a frame above can name.
 *
 * Every step is paid for by itself, before it does anything, from the window
 * of its call, at most SMLM_ISA_POLL of its quantum (fuel_window.h).  When the
 * window does not hold the price of the step at the PC, the call ends there,
 * out of fuel or stopped, or draws a new window (draw()), so a draw falls at
 * a step boundary with nothing paid ahead.
 */

#ifndef SMLM_STEPS_H
#define SMLM_STEPS_H

/*
 * The process type is complete here, so only the interpreter may include
 * this header: the process is made and written by interp.c alone, and the
 * negative compile test
 * steps_outside_interpreter proves that another includer fails.
 */
#ifndef SMLM_INTERPRETER
#error "steps.h is the interpreter's own header; only interp.c includes it"
#endif

#include <float.h>
#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "codec.h"
#include "defs.h"
#include "fuel_window.h"
#include "interp.h"
#include "load.h"
#include "object.h"
#include "object_access.h"
#include "peers.h"
#include "smlm_isa.h"
#include "soft_sqrt.h"
#include "units.h"

/*
 * A process.  What it started with: its code, a copy of the caller's
 * admitted code in code_storage; its stack; its object memory.  Its saved
 * state: the PC, the frame base (slot 0 of the running frame is the stack
 * word at the base), the status, the payload of its end (the value of a HALT, the count of a RET
 * that ended it, the fault of a step that could not commit) and the region
 * state, the allocation interface's (object.h), whose bump offset is the
 * scratch's frontier.  The words of the frame are the stack's.
 */
struct smlm_process {
	smlm_code_storage_t	 code_storage;
	const smlm_code_t	*code;		/* the copy in code_storage */
	uint32_t		*stack;
	smlm_objects_t		*objects;	/* NULL when it has none */
	smlm_regions_storage_t	 regions_storage;
	smlm_regions_t		*regions;	/* in regions_storage */
	smlm_words_t		 stack_words;
	smlm_code_units_t	 pc;
	smlm_words_t		 base;
	smlm_isa_status_t	 status;
	uint32_t		 value;		/* halted: slot A; returned: B */
	smlm_isa_fault_t	 fault;		/* when faulted */
	const smlm_peers_t	*peers;		/* NULL when it is alone */
	uint32_t		 slot;		/* its own among peers */
	/* What the next process in its place starts with, as this one did. */
	smlm_code_units_t	 entry;
	uint32_t		 scratch_bytes;
	uint32_t		 devices;
};

_Static_assert(sizeof(smlm_process_t) <= sizeof(smlm_process_storage_t),
    "smlm_process_storage_t is too small for a process");
_Static_assert(_Alignof(smlm_process_t) <= _Alignof(smlm_process_storage_t),
    "smlm_process_storage_t is too weakly aligned for a process");

/*
 * What a step tells the dispatch: go on to the step at the PC, go on to the
 * cold leg of the same step (cold_step()), draw a new window (the window does
 * not hold the price of the step at the PC, which has not run: draw()), have
 * the step at the PC, which has not run, taken outside the loop of the call
 * (in_loop(), which a dispatch alone answers), or end
 * the call out of fuel, stopped, yielded, waiting, or at the process's end.  Only
 * draw() answers out of fuel and stopped.
 */
typedef enum smlm_step_next {
	SMLM_STEP_GO_ON = 1,
	SMLM_STEP_COLD,
	SMLM_STEP_DRAW,
	SMLM_STEP_OUT_OF_FUEL,
	SMLM_STEP_STOPPED,
	SMLM_STEP_YIELDED,
	SMLM_STEP_WAITING,
	SMLM_STEP_ENDED,
	SMLM_STEP_OUTSIDE,
} smlm_step_next_t;

/*
 * How a strategy lays out the steps, which each passes as a constant.  The
 * switch and goto strategies run a whole call in one function, which holds the
 * hot state whatever a step does: a step runs its cold leg in place, and the
 * strategy draws behind all of them (the switch strategy has a second
 * function, for the steps outside its loop, which draws for them).  The
 * tail-call strategy has a function for each step, which makes no call on the
 * way of a common step, so that it keeps no value live across one: it passes
 * the cold leg on, to a step function of its own (cold_step()), and makes in
 * place a draw that calls nothing (draw_in_place()), since leaving a step and
 * selecting it again costs several times what such a draw does.  It also pays,
 * where it can, before it reads the operands (pays_first()).
 */
typedef enum smlm_layout {
	SMLM_ONE_FUNCTION = 1,
	SMLM_STEP_FUNCTIONS,
} smlm_layout_t;

/*
 * The constants of a call: the process, its object memory (the process's own,
 * or NULL; a copy of the process's pointer, so that a step reaches it with one
 * load), the bytes of its code, from which a PC counts, its stack from the
 * first word to the end, the function table of the code and, in the build that
 * counts the work, the caller's counts of instructions started at each PC, or NULL
 * (count_start(), count_resumption()).  Few steps read them but on a fault,
 * chiefly the call and object steps, so they stay where interpret() wrote
 * them, in the call's home (smlm_home_t), and the source keeps no copy of one:
 * each use reads it in place through the hot state's pointer to them.  The
 * home's member, the hot state's pointer and the constants it points at are
 * all const, so neither a strategy nor a step can rebind one, and the
 * write-back at the end of a call (write_back()) has none of them to store.
 * The process, object memory and counts that the constants name are not const:
 * a step writes the end of the process (fault()), the objects and the counts.
 */
typedef struct smlm_call_constants {
	smlm_process_t		*process;
	/* What the inline legs of the object steps read: objects, never NULL. */
	const smlm_objects_t	*near;
	smlm_objects_t		*objects;
	const uint8_t		*code;
	uint32_t		*stack;
	uint32_t		*stack_end;
	smlm_function_table_t	 functions;
#ifdef SMLM_COUNT_WORK
	smlm_pc_counts_t	*pc_counts;
#endif
} smlm_call_constants_t;

/*
 * The hot state of a call, which a dispatch keeps in locals, or under the
 * tail-call strategy in the arguments each step passes the next, and the
 * steps update: the call's constants (read in place, above); the slot base (the
 * stack word at the frame base, which CALL and RET move); the place of the PC,
 * the address of the pending instruction's first byte, from which a step reads
 * its operands at constant distances and needs no base to add (pc_of() gives
 * the PC that the few steps which store one want); the window its steps are
 * paid from; the price of the
 * pending step when the window does not hold it (read only by the draw that
 * follows and, when the call ends out of fuel, as the fuel needed), and, in
 * the build that counts it, the work of the call (count_check(),
 * count_poll() and the counts of the window loads).
 *
 * The switch and goto strategies hold the state in registers only while its
 * address goes nowhere: one call out of line that is handed it puts the slot
 * base, the PC and the window in memory for every step of the loop.  So every
 * function that takes the state is always inlined, and one that is compiled out
 * of line takes what it needs of the state.  What a step does rarely, or by a
 * long way, goes into such a function, of at most four arguments, which travel
 * in registers: in the loop its code takes registers from every other step.
 *
 * A strategy keeps the PC and the window in its own copy and writes them back
 * when the call ends or a step outside its loop takes over (write_back()).
 * The stop invariant holds because no step calls a helper that can allocate,
 * collect or call the host (fault() only records the end in the process, and
 * the call returns at once); the first that does needs a write-back before it
 * (tracker hot_state_write_back).  A draw does call out, to the reader of the
 * stop flag that the call was lent, between two steps with nothing paid ahead:
 * the process's saved PC and frame base are then those of the call's start, so
 * the reader may read nothing of the process.
 */
typedef struct smlm_hot smlm_hot_t;

struct smlm_hot {
	const smlm_call_constants_t	*const call;
	uint32_t		*slots;
	const uint8_t		*at;
	smlm_fuel_window_t	 window;
	uint32_t		 need;
#ifdef SMLM_COUNT_WORK
	smlm_call_work_t	 work;
#endif
};

/*
 * The home of a call while a strategy runs it, in interpret()'s frame: the
 * constants, which interpret() writes as it makes the home and nothing
 * writes after, the hot state, whose call member points at them, as
 * interpret() made it and then as the strategy wrote it back, and the
 * reserve behind the window, which only a draw changes.  While the call
 * runs, the home's slot base, PC and window are stale, but where a strategy
 * hands a step to a function outside its loop, which starts from them and
 * leaves them current (read_back()): the strategy's
 * own copy is the one that moves, so no step reads them from the home.
 * Under the tail-call strategy in the build that counts the work, the
 * home's work is the running count, kept there before control passes from
 * one step function to the next.
 */
typedef struct smlm_home {
	const smlm_call_constants_t	 constants;
	smlm_hot_t		 hot;
	smlm_fuel_reserve_t	 reserve;
} smlm_home_t;

/*
 * Writes back into home what a step changes of r as the call, or the loop of a
 * strategy that hands on a step, ends with
 * next, for interpret() to read: the slot base, the PC, the window, the
 * fuel the pending step needs when the call ends out of fuel (read only
 * then, and storing it only then keeps the paid steps from loading it), and
 * the work.  The rest of r is const, so there is nothing else to store.
 */
[[gnu::always_inline]] static inline void
write_back(smlm_home_t *home, const smlm_hot_t *r, smlm_step_next_t next)
{
	home->hot.slots = r->slots;
	home->hot.at = r->at;
	home->hot.window = r->window;
	if (next == SMLM_STEP_OUT_OF_FUEL)
		home->hot.need = r->need;
#ifdef SMLM_COUNT_WORK
	home->hot.work = r->work;
#endif
}

/*
 * Reads into r what write_back() wrote to home but the need, which only a call
 * that ended leaves there: how a dispatch goes on after a step that a function
 * of its own took.
 */
[[gnu::always_inline]] static inline void
read_back(const smlm_home_t *home, smlm_hot_t *r)
{
	r->slots = home->hot.slots;
	r->at = home->hot.at;
	r->window = home->hot.window;
#ifdef SMLM_COUNT_WORK
	r->work = home->hot.work;
#endif
}

/*
 * The hot state in *home but the need, which a payment that fails sets, as a
 * dispatch starts from it.  The constants are
 * found from the home and not by the pointer kept there, which is the same
 * place: one register then serves both.  The switch loop reads the pointer
 * (switch_call()).
 */
[[gnu::always_inline]] static inline smlm_hot_t
hot_of(const smlm_home_t *home)
{
	return ((smlm_hot_t){
		.call = &home->constants,
		.slots = home->hot.slots,
		.at = home->hot.at,
		.window = home->hot.window,
#ifdef SMLM_COUNT_WORK
		.work = home->hot.work,
#endif
	});
}

/*
 * The meaning of one instruction, meaning_<mnemonic>() below: what a step of
 * it does once paid for.  *o holds the operands that take_step() read at the
 * PC, and end is the place just past the instruction.  It answers one of four
 * things: SMLM_STEP_GO_ON when it commits and goes on, having moved the PC
 * itself if the step does (moves_to_next()); SMLM_STEP_YIELDED when it yields,
 * the PC moved; SMLM_STEP_WAITING when it waits, the PC at the instruction;
 * SMLM_STEP_ENDED when it ends the process, with the PC left at
 * the instruction.  Never SMLM_STEP_DRAW, which only charge() decides.  The
 * meaning of an opcode that cold_meaning() names may also answer
 * SMLM_STEP_COLD, having done nothing, for the case its inline path does not
 * take; its cold leg, the cold_<mnemonic>() there, is a meaning too and
 * finishes the step.
 */
typedef smlm_step_next_t smlm_meaning_t(smlm_hot_t *r,
    const smlm_operands_t *o, const uint8_t *end);


/*
 * The opcodes with a cold leg, X(opcode, name) for each: the one list of them,
 * by which cold_<name>() is declared, found by cold_meaning() and run by
 * cold_step().
 */
#define	COLD_OPCODES(X)						\
	X(SMLM_ISA_OPCODE_LDW, ldw)					\
	X(SMLM_ISA_OPCODE_LDF, ldf)					\
	X(SMLM_ISA_OPCODE_STF, stf)					\
	X(SMLM_ISA_OPCODE_LDF2, ldf2)					\
	X(SMLM_ISA_OPCODE_STF2, stf2)					\
	X(SMLM_ISA_OPCODE_LDF3, ldf3)					\
	X(SMLM_ISA_OPCODE_STF3, stf3)					\
	X(SMLM_ISA_OPCODE_ADDOF, addof)					\
	X(SMLM_ISA_OPCODE_LDE, lde)					\
	X(SMLM_ISA_OPCODE_STE, ste)					\
	X(SMLM_ISA_OPCODE_LDEW, ldew)					\
	X(SMLM_ISA_OPCODE_STEW, stew)					\
	X(SMLM_ISA_OPCODE_LDED, lded)					\
	X(SMLM_ISA_OPCODE_STED, sted)					\
	X(SMLM_ISA_OPCODE_LDEB, ldeb)					\
	X(SMLM_ISA_OPCODE_STEB, steb)					\
	X(SMLM_ISA_OPCODE_LDEH, ldeh)					\
	X(SMLM_ISA_OPCODE_LDEHS, ldehs)					\
	X(SMLM_ISA_OPCODE_STEH, steh)					\
	X(SMLM_ISA_OPCODE_LDBY, ldby)					\
	X(SMLM_ISA_OPCODE_TAG, tag)					\
	X(SMLM_ISA_OPCODE_RESERVE, reserve)				\
	X(SMLM_ISA_OPCODE_ALLOC, alloc)					\
	X(SMLM_ISA_OPCODE_ALLOCN, allocn)

#define	COLD_DECLARE(opcode, name)	static smlm_meaning_t cold_##name;
COLD_OPCODES(COLD_DECLARE)
#undef COLD_DECLARE

static inline smlm_shape_id_t named_shape(const smlm_operands_t *o);
static inline bool pays_first(smlm_layout_t layout, smlm_isa_opcode_t op);
static inline void read_operands(const smlm_hot_t *r, smlm_isa_opcode_t op,
    smlm_operands_t *o);
static inline smlm_step_next_t charge(smlm_layout_t layout,
    smlm_home_t *home, smlm_hot_t *r, uint32_t need);
static inline uint32_t row_price(const smlm_hot_t *r, smlm_isa_opcode_t op);
static inline uint32_t step_price(smlm_layout_t layout, const smlm_hot_t *r,
    smlm_isa_opcode_t op, smlm_operands_t *o);
static inline bool runs_apart(smlm_layout_t layout, smlm_isa_opcode_t op);
static inline bool creates_array(smlm_isa_opcode_t op);
static inline smlm_step_next_t step_end(smlm_isa_opcode_t op, smlm_hot_t *r,
    const uint8_t *end, smlm_step_next_t next);
static inline smlm_step_next_t cold_step_of(smlm_isa_opcode_t op,
    smlm_hot_t *r);
static inline smlm_step_next_t cold_meaning(smlm_isa_opcode_t op,
    smlm_hot_t *r, const smlm_operands_t *o);
static inline void count_bytes_read(smlm_call_work_t *work, uint64_t from,
    uint64_t to);
static inline void count_check(smlm_hot_t *r);
static inline void count_poll(smlm_hot_t *r);
static inline void count_owner_resolution(smlm_call_work_t *work);
static inline void count_range_test(smlm_call_work_t *work);
static inline void count_window_load(smlm_hot_t *r);
static inline void count_start(const smlm_hot_t *r);
static inline void count_resumption(const smlm_hot_t *r,
    smlm_isa_opcode_t op, const uint8_t *end);
static inline smlm_function_word_t function_word(
    const smlm_call_constants_t *call, smlm_function_id_t id);
static inline smlm_function_word_t callee(const smlm_hot_t *r,
    const smlm_operands_t *o);
static inline bool closure_callee(const smlm_call_constants_t *call,
    uint32_t word, smlm_function_word_t *f);
static inline smlm_step_next_t fault(smlm_hot_t *r, smlm_isa_fault_t f);
static inline uint32_t length(smlm_isa_opcode_t op);
static inline void move_down(uint32_t *slots, uint32_t a, uint32_t b);
static inline uint64_t pair_at(const uint32_t *slots, uint32_t i);
static inline const uint8_t *past(smlm_isa_opcode_t op, const smlm_hot_t *r);
static inline uint32_t pc_of(const smlm_hot_t *r, const uint8_t *place);
static inline bool window_owner(smlm_call_work_t *work,
    const smlm_objects_t *objects, uint32_t owner, extent_t *extent);
static inline uint32_t room(const smlm_hot_t *r);
static inline uint64_t reverse_bytes(uint64_t value, uint32_t n);
static inline void set_pair(uint32_t *slots, uint32_t i, uint64_t v);
static bool window_bits(smlm_call_work_t *work,
    const smlm_objects_t *objects, uint32_t owner, uint64_t first,
    uint32_t width, uint64_t *bits);
static inline smlm_call_work_t *work_of(smlm_hot_t *r);

/*
 * The end of a window: the step at the PC costs r->need, which the window
 * does not hold.  Draws, and answers SMLM_STEP_GO_ON when a new window begins,
 * from which the step is paid like any other.  Otherwise the call ends: out
 * of fuel when it cannot pay the step, or stopped when the poll found the
 * stop flag set.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
draw(smlm_home_t *home, smlm_hot_t *r)
{
	switch (smlm_fuel_window_draw(&r->window, &home->reserve, r->need)) {
	case SMLM_DRAW_FILLED:
		count_poll(r);
		return (SMLM_STEP_GO_ON);
	case SMLM_DRAW_STOPPED:
		count_poll(r);
		return (SMLM_STEP_STOPPED);
	case SMLM_DRAW_TOO_DEAR:
		return (SMLM_STEP_OUT_OF_FUEL);
	}
	/* Not reached: the switch names every answer of a draw. */
	__builtin_trap();
}

/*
 * The draw of a step function for the step at the PC, which costs r->need,
 * made in place where it calls nothing.  Answers SMLM_STEP_GO_ON with the step
 * paid from the new window, SMLM_STEP_STOPPED when the poll found the flag
 * set, and SMLM_STEP_DRAW, with no poll made and nothing changed, when the
 * draw is the strategy's to make.  The window is a full one, which holds any
 * step, so the payment cannot fail.
 *
 * The seeded fault SMLM_STEPS_SEED_POLL_AGAIN hands on a draw whose poll
 * found the flag set, to be made again.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
draw_in_place(smlm_home_t *home, smlm_hot_t *r)
{
	smlm_step_next_t next;

	if (!smlm_fuel_window_draw_is_plain(r->window, &home->reserve))
		return (SMLM_STEP_DRAW);
	next = draw(home, r);
#ifdef SMLM_STEPS_SEED_POLL_AGAIN
	if (next == SMLM_STEP_STOPPED)
		return (SMLM_STEP_DRAW);
#endif
	if (next == SMLM_STEP_GO_ON) {
		count_check(r);
		(void)smlm_fuel_window_pay(&r->window, r->need);
	}
	return (next);
}

/*
 * Whether a step of op that commits goes on to the next instruction: it is
 * sequential, and it does not resume.  A step that resumes can leave a pending
 * operation and continue at the same PC, so it moves its own PC, as a step
 * that transfers control does.  With a constant op it folds to a constant.
 */
static inline bool
moves_to_next(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .flow = SMLM_ISA_FLOW_END };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.flow == SMLM_ISA_FLOW_SEQ && !info.resumes);
}

/*
 * Whether a dispatch that runs a call in one loop holds the step of op in it,
 * as the opcode's row says; any other step stands outside the loop.  With a
 * constant op it folds to a constant.
 */
static inline bool
in_loop(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .in_loop = false };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.in_loop);
}

/*
 * The end of a step of op, an instruction that ends at end, whose meaning, or
 * cold leg, answered next.  This is
 * the one place that moves the PC of a step that goes on to the next
 * instruction; any other has moved the PC itself (moves_to_next()).
 */
[[gnu::always_inline]] static inline smlm_step_next_t
step_end(smlm_isa_opcode_t op, smlm_hot_t *r, const uint8_t *end,
    smlm_step_next_t next)
{
	count_resumption(r, op, end);
	if (next == SMLM_STEP_GO_ON && moves_to_next(op))
		r->at = end;
	return (next);
}

/*
 * Whether a step of op pays before it reads its operands, in a strategy of
 * this layout: the one place that decides the order.  A step whose price
 * depends on its operands reads them first, under every strategy.  Any other
 * can pay first, and a step function does: no register then holds an
 * operand across the payment.  In one function
 * that holds many steps, paying first costs cycles on a core whose code comes
 * through a cache, so there the operands come first.  With a constant op it
 * folds to a constant.
 */
static inline bool
pays_first(smlm_layout_t layout, smlm_isa_opcode_t op)
{
#ifdef SMLM_STEPS_SEED_SEND_BY_CONTENT
	/* The seeded fault reads the message to price it: see step_price(). */
	if (smlm_pricing(op) == SMLM_ISA_PRICING_MESSAGE)
		return (false);
#endif
	return (layout == SMLM_STEP_FUNCTIONS && smlm_price_ignores_operands(op));
}

/*
 * Whether a strategy of this layout runs the whole of op's meaning in the leg
 * out of line, cold_meaning(): the element load and store, which it prices out
 * of line too, and the array creation, in one function that holds many steps.
 * Their inline legs and the read of the shape table would take registers from
 * the hot state there, and every other step would pay for it.  The rows that
 * state their element's form read no table, and keep their inline legs.  With a
 * constant op it folds to a constant.
 */
static inline bool
runs_apart(smlm_layout_t layout, smlm_isa_opcode_t op)
{
	return (layout == SMLM_ONE_FUNCTION &&
	    (op == SMLM_ISA_OPCODE_LDE || op == SMLM_ISA_OPCODE_STE ||
	    op == SMLM_ISA_OPCODE_ALLOCN));
}

/*
 * The step of op, the instruction at the PC, its cold leg run and its window
 * drawn as layout chooses, and where control goes after it: the one
 * definition around every instruction's meaning, which each strategy runs
 * once it has selected op.  meaning is op's meaning_<mnemonic>(), which a
 * strategy passes with op from one entry of the generated list of opcodes.
 * take_step() and the meanings are always inlined, so op, its price and the
 * length of its instruction are constants of each instantiation; an inlining
 * hint would leave that to the optimizer.  The meaning is reached through a
 * pointer that is a constant once take_step() is inlined, so it is inlined in
 * every optimized build; an unoptimized build (-O0, the sanitizer build)
 * calls it out of line, with the same answers.
 *
 * No byte of an instruction is read before its opcode is known, because the
 * last instruction of the code may be the opcode alone.  The step reads its
 * operands with the reader that admission judged them with (load.h), at the
 * places that its row fixes, before it is charged or after it, as pays_first()
 * decides.  In either order
 * a step that the window does not hold does nothing else, unless it can draw
 * in place (charge()): it leaves the PC as it found it.  Then the meaning
 * commits, yields or ends the process (step_end()).  A meaning that leaves the
 * step, paid and started, to its cold leg (SMLM_STEP_COLD) has the leg run
 * here, as layout chooses, or answers SMLM_STEP_COLD for the strategy to run it
 * (cold_step()); a step that runs apart (runs_apart()) goes to its leg at once.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
take_step(smlm_layout_t layout, smlm_isa_opcode_t op, smlm_meaning_t *meaning,
    smlm_home_t *home, smlm_hot_t *r)
{
	const uint8_t *end = past(op, r);
	smlm_step_next_t next;
	uint32_t need;
	/*
	 * Not initialized: a store here that no path needs changes the code
	 * that clang makes of the switch loop.
	 */
	smlm_operands_t o;

	if (pays_first(layout, op)) {
		need = row_price(r, op);
#ifdef SMLM_STEPS_SEED_OTHER_ROW
		/* The seeded fault: the price is that of the row of NOP. */
		need = row_price(r, SMLM_ISA_OPCODE_NOP);
#endif
#ifdef SMLM_STEPS_SEED_READS_AHEAD
		/* The seeded fault: the byte after the instruction is read. */
		(void)*(const volatile uint8_t *)end;
#endif
	} else {
		read_operands(r, op, &o);
		need = step_price(layout, r, op, &o);
	}
#ifdef SMLM_STEPS_SEED_CHUNK_UNPAID
	/* The seeded fault: a chunk of a copy runs, and is charged after it. */
	if (op == SMLM_ISA_OPCODE_PUTV) {
		smlm_step_next_t ran;

		read_operands(r, op, &o);
		ran = meaning(r, &o, end);
		next = charge(layout, home, r, need);
		return (next != SMLM_STEP_GO_ON ? next :
		    step_end(op, r, end, ran));
	}
#endif
	next = charge(layout, home, r, need);
#ifdef SMLM_STEPS_SEED_PC_UNPAID
	/* The seeded fault: a step that pays first moves the PC unpaid. */
	if (pays_first(layout, op) && next != SMLM_STEP_GO_ON)
		r->at++;
#endif
	if (next != SMLM_STEP_GO_ON)
		return (next);
	if (pays_first(layout, op))
		read_operands(r, op, &o);
	count_start(r);
	next = runs_apart(layout, op) ? SMLM_STEP_COLD :
	    meaning(r, &o, end);
	if (next == SMLM_STEP_COLD) {
		if (layout == SMLM_STEP_FUNCTIONS)
			return (next);
		next = cold_meaning(op, r, &o);
	}
	return (step_end(op, r, end, next));
}

/*
 * Leaves in *o the operands of the instruction of op at the PC: one load for
 * each byte that its row names, at a constant distance.
 */
[[gnu::always_inline]] static inline void
read_operands(const smlm_hot_t *r, smlm_isa_opcode_t op, smlm_operands_t *o)
{
	smlm_isa_opcode_info_t row = { .length = 0 };

	/* op names an opcode, so it has a row. */
	(void)smlm_isa_opcode_lookup((uint8_t)op, &row);
	smlm_operands_at(r->at, &row, o);
#ifdef SMLM_STEPS_SEED_OPERANDS_TWICE
	/* The seeded fault: the two bytes after the opcode are read again. */
	if (row.length > 2) {
		(void)*(const volatile uint8_t *)(r->at + 1);
		(void)*(const volatile uint8_t *)(r->at + 2);
	}
#endif
}

/*
 * The cold leg of the step of op at the PC, whose take_step() answered
 * SMLM_STEP_COLD, and where control goes after it: what the tail-call
 * strategy runs in the step function it passes control to on that answer.
 * The step was charged and started and did nothing else.  op is the opcode that
 * function reads again at the PC and not a constant, so each opcode of
 * COLD_OPCODES has a case of its own here, in which it is one: its row of the
 * opcode table folds away, and the case reads the operands.  Any
 * other opcode traps, and no step reaches that.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_step(smlm_isa_opcode_t op, smlm_hot_t *r)
{
#define	COLD_CASE(opcode, name)						\
	if (op == (opcode))						\
		return (cold_step_of((opcode), r));
	COLD_OPCODES(COLD_CASE)
#undef COLD_CASE
	__builtin_trap();
}

/* cold_step() of a constant op. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_step_of(smlm_isa_opcode_t op, smlm_hot_t *r)
{
	const uint8_t *end = past(op, r);
	smlm_operands_t o;

	read_operands(r, op, &o);
	return (step_end(op, r, end, cold_meaning(op, r, &o)));
}

/*
 * The cold meaning of op, whose meaning answered SMLM_STEP_COLD or which runs
 * wholly apart (runs_apart()), run with its operands *o: the cold_<mnemonic>()
 * of op.  Any other opcode has no cold leg and traps, and no step reaches that.
 * The seeded fault SMLM_STEPS_SEED_COLD_PAYS has the leg pay the row's cost
 * again.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_meaning(smlm_isa_opcode_t op, smlm_hot_t *r, const smlm_operands_t *o)
{
#ifdef SMLM_STEPS_SEED_COLD_PAYS
	(void)smlm_fuel_window_pay(&r->window, smlm_row_cost(op));
#endif
#define	COLD_CASE(opcode, name)						\
	if (op == (opcode))						\
		return (cold_##name(r, o, past(op, r)));
	COLD_OPCODES(COLD_CASE)
#undef COLD_CASE
	__builtin_trap();
}

/*
 * The meanings, one function each (smlm_meaning_t), inlined into take_step().
 * A strategy reaches meaning_<mnemonic>() only through take_step() with the
 * opcode it is named after.
 */

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_nop(smlm_hot_t *r SMLM_UNUSED, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end SMLM_UNUSED)
{
	return (SMLM_STEP_GO_ON);
}

/* LI A,k: A becomes k, zero-extended. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_li(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = smlm_trailing_unit(o);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_mov(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

/* ADD, SUB, AND, OR: A becomes A op B, modulo 2^32. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_add(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] += r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sub(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] -= r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

/* JNZ A,s: to s from its own first byte if A is not zero, else past it. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_jnz(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	r->at = r->slots[o->a] != 0 ?
	    smlm_branch_from(r->at, smlm_trailing_unit(o)) : end;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_jmp(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
#ifdef SMLM_STEPS_SEED_DELTA_FROM_END
	/* The seeded fault: the delta counts from the jump's end. */
	r->at = end;
#endif
	r->at = smlm_branch_from(r->at, smlm_trailing_unit(o));
	return (SMLM_STEP_GO_ON);
}

/* HALT A: the process ends with the value of A. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_halt(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->call->process->status = SMLM_ISA_STATUS_HALTED;
	r->call->process->value = r->slots[o->a];
	return (SMLM_STEP_ENDED);
}

/*
 * FAULT n: the process ends with the language fault numbered n and writes
 * nothing.  spec/isa numbers
 * the faults from 1 with no gap, each fault's number is its value in
 * smlm_isa_fault_t, and admission keeps n in FAULT's range, which is
 * exactly those numbers, so n names a fault.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fault(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (fault(r, (smlm_isa_fault_t)o->a));
}

/* YIELD: past it, and the call returns. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_yield(smlm_hot_t *r, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end)
{
	r->at = end;
	return (SMLM_STEP_YIELDED);
}

/*
 * The frame record that a CALL writes: the continuation PC in its low
 * SMLM_ISA_RECORD_PC_BITS bits and
 * the record slot A above them.  A PC is below SMLM_IMAGE_MAX_CODE_BYTES
 * and A below SMLM_ISA_OPERAND_VALUES, so both fit and the packing is exact.
 * The specs require both (spec/isa record_slot_does_not_fit; one PC width
 * gives record_pc_bits and spec/image's max_code_bytes); the assertion
 * checks the two generated headers against each other.
 */
static_assert(SMLM_IMAGE_MAX_CODE_BYTES <=
    (UINT64_C(1) << SMLM_ISA_RECORD_PC_BITS) &&
    SMLM_ISA_OPERAND_VALUES <=
    (UINT64_C(1) << (SMLM_ISA_SLOT_BITS - SMLM_ISA_RECORD_PC_BITS)),
    "a continuation PC or a record slot does not fit the frame record");

/* The end of a callee frame, A + 2 + last_slot, in meaning_call. */
static_assert((uint64_t)SMLM_ISA_OPERAND_VALUES + SMLM_IMAGE_MAX_FRAME_SLOTS <=
    UINT32_MAX, "a callee frame's end does not fit a uint32_t");

/*
 * CALL A,k: the frame of function k begins at slot A + 1 and must end
 * inside the stack, or the step faults with StackLimit and writes
 * nothing.  Otherwise it writes the frame record into slot A, moves the
 * slot base to slot A + 1 and continues at the entry of k.  A is below
 * SMLM_ISA_OPERAND_VALUES and last_slot below SMLM_IMAGE_MAX_FRAME_SLOTS, so
 * A + 2 + last_slot is at most their sum and the comparison does not wrap.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_call(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	/* Read once: the record's store could otherwise change it. */
	const uint8_t *code = r->call->code;
	smlm_function_word_t f;

	f = callee(r, o);
	if (o->a + 2 + f.last_slot.raw > room(r))
		return (fault(r, SMLM_ISA_FAULT_STACK_LIMIT));
	r->slots[o->a] = ((uint32_t)o->a << SMLM_ISA_RECORD_PC_BITS) |
	    (uint32_t)(end - code);
	r->slots += o->a + 1;
	r->at = code + f.entry.raw;
	return (SMLM_STEP_GO_ON);
}

/*
 * TAILCALL A,B,k: the frame of function k, at the same base, must end
 * inside the stack, or the step faults with StackLimit and writes
 * nothing.  Otherwise the B words from slot A move to slot 0 upward and
 * the step continues at the entry of k.  The record below the frame is
 * neither read nor written, so k returns to the caller of the function
 * that made the tail call.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_tailcall(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	smlm_function_word_t f;

	f = callee(r, o);
	if (f.last_slot.raw + 1 > room(r))
		return (fault(r, SMLM_ISA_FAULT_STACK_LIMIT));
	move_down(r->slots, o->a, o->b);
	r->at = r->call->code + f.entry.raw;
	return (SMLM_STEP_GO_ON);
}

/*
 * CALLC A: CALL A,k with k the function of the closure in slot A + 1,
 * which becomes slot 0 of the callee's frame.  A word that names no
 * closure faults with Bounds, and a frame that does not fit the stack with
 * StackLimit, each before a word is written.  Admission keeps A + 1 in the
 * caller's frame, so the read of slot A + 1 stays inside the stack; the
 * sum A + 2 + last_slot does not wrap for the reason meaning_call states.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_callc(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	/* Read once: the record's store could otherwise change it. */
	const uint8_t *code = r->call->code;
	smlm_function_word_t f;

	if (!closure_callee(r->call, r->slots[o->a + 1], &f))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	if (o->a + 2 + f.last_slot.raw > room(r))
		return (fault(r, SMLM_ISA_FAULT_STACK_LIMIT));
	r->slots[o->a] = ((uint32_t)o->a << SMLM_ISA_RECORD_PC_BITS) |
	    (uint32_t)(end - code);
	r->slots += o->a + 1;
	r->at = code + f.entry.raw;
	return (SMLM_STEP_GO_ON);
}

/*
 * TAILCALLC A,B: TAILCALL A,B,k with k the function of the closure in
 * slot A, the first of the B words, which lands in slot 0.  Admission
 * keeps B at least 1 and the B slots from A in the caller's frame, so the
 * read of slot A stays inside the stack.  It faults as CALLC does, before
 * a word moves.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_tailcallc(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	smlm_function_word_t f;

	if (!closure_callee(r->call, r->slots[o->a], &f))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	if (f.last_slot.raw + 1 > room(r))
		return (fault(r, SMLM_ISA_FAULT_STACK_LIMIT));
	move_down(r->slots, o->a, o->b);
	r->at = r->call->code + f.entry.raw;
	return (SMLM_STEP_GO_ON);
}

/*
 * RET A,B: the B words from slot A
 * move to slot 0 upward.  In the entry frame, whose base is the start of
 * the stack, the process ends with the result returned: its words are
 * the first B words of the stack, and the PC stays at the RET.  Below
 * it, the record in the word under the frame, which only the CALL that
 * made the frame wrote, gives the continuation PC, a start in the
 * caller's code after its CALL, and the caller's base: this frame's base
 * less 1 less the record slot A that the record holds.  Admission keeps the B slots from A in the frame
 * and B at most MAXSTEP less RET's cost.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ret(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	smlm_frame_record_t record;

	move_down(r->slots, o->a, o->b);
	if (r->slots == r->call->stack) {
		r->call->process->status = SMLM_ISA_STATUS_RETURNED;
		r->call->process->value = o->b;
		return (SMLM_STEP_ENDED);
	}
	record = smlm_frame_record_read(r->slots[-1]);
	r->at = r->call->code + record.pc;
	r->slots -= 1 + record.slot;
	return (SMLM_STEP_GO_ON);
}

/*
 * The step of an entry or an exit of a region, by what the region state
 * answered: Bounds where the object memory refuses it, as it does while a
 * build is open, and RegionLimit where the marks do.  The refusal while an
 * operation is pending never meets a running process, whose next step is
 * then that operation's.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
region_moved(smlm_hot_t *r, smlm_region_outcome_t outcome)
{
	switch (outcome) {
	case SMLM_REGION_DONE:
		return (SMLM_STEP_GO_ON);
	case SMLM_REGION_LIMIT:
		return (fault(r, SMLM_ISA_FAULT_REGION_LIMIT));
	case SMLM_REGION_REFUSED:
		break;
	}
	return (fault(r, SMLM_ISA_FAULT_BOUNDS));
}

/*
 * ENTER A: a mark saves the region state, and the ceiling becomes the
 * smaller of the old ceiling and the bump offset plus the count of bytes
 * in A, any word (smlm_region_enter, which keeps the sum from wrapping).
 * RegionLimit when every mark is in use, Bounds while a build is open.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_enter(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (region_moved(r, smlm_region_enter(r->call->process->regions,
	    r->slots[o->a])));
}

/*
 * LEAVE: the innermost mark restores the region state and is freed, which
 * moves the scratch's frontier back to the mark and so releases every
 * object of the region (smlm_region_leave).  RegionLimit when no mark is
 * in use or a scope made the innermost, Bounds while a build is open.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_leave(smlm_hot_t *r, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end SMLM_UNUSED)
{
	return (region_moved(r, smlm_region_leave(r->call->process->regions)));
}

/*
 * LDW A,B,window: the window load.  B is the base, an owner word and a bit
 * offset; the trailing unit names a width w and a displacement d.  A
 * becomes the w bits from bit offset + d of the bytes the owner word gives
 * this process, the first bit most significant: in A alone for w up to a
 * slot's bits, as the low and high words of a pair from A above, which
 * admission keeps inside the frame.  Bounds, writing nothing, when the
 * window is not wholly inside those bytes.  Both slots of B are read before
 * A is written, so A may overlap B.  The offset is read unsigned and the
 * position computed without wrapping, so no base wraps onto the owner's bytes.
 *
 * This is the short way: 1, 2 or 4 whole bytes of a byte string of the near
 * spaces.  Every other load, one that faults included, answers SMLM_STEP_COLD
 * for cold_ldw(), which is the whole step.  The work is counted for the way
 * that finishes the load, so one that an owner outside the near spaces sends on
 * counts one resolution.  The seeded fault SMLM_STEPS_SEED_BYTES_WRAP
 * (test/CMakeLists.txt) adds the bits of the place before it divides them.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldw(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	const uint32_t unit = smlm_trailing_unit(o);
	const uint32_t width = smlm_window_width(unit);
	const uint32_t displacement = smlm_window_displacement(unit);
	const uint32_t offset = r->slots[o->b + 1];
	/* The counts of bytes that the short way reads, as a set of bits. */
	const uint32_t counts = 1u << 1 | 1u << 2 | 1u << 4;
	/* Below 2^30, so neither this nor the end of the window wraps. */
#ifndef SMLM_STEPS_SEED_BYTES_WRAP
	const uint32_t first = offset / 8 + displacement / 8;
#else
	const uint32_t first = (offset + displacement) / 8;
#endif
	uint32_t value;

	/* One test: the place and the width are whole bytes. */
	if ((offset | displacement | width) % 8 != 0 ||
	    (counts >> width / 8 & 1) == 0 ||
	    !near_load_bytes(r->call->near, r->slots[o->b], first, width / 8,
	    &value))
		return (SMLM_STEP_COLD);
	count_window_load(r);
	count_owner_resolution(work_of(r));
	count_range_test(work_of(r));
	count_bytes_read(work_of(r), first, first + width / 8 - 1);
	r->slots[o->a] = value;
	return (SMLM_STEP_GO_ON);
}

/* The cold leg of LDW, as cold_ldf() is of LDF, for any owner and window. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldw(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint32_t unit = smlm_trailing_unit(o);
	uint32_t width = smlm_window_width(unit);
	uint64_t bits, first;

	count_window_load(r);
	first = (uint64_t)r->slots[o->b + 1] + smlm_window_displacement(unit);
	if (!window_bits(work_of(r), r->call->objects, r->slots[o->b], first,
	    width, &bits))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	if (width <= SMLM_ISA_SLOT_BITS)
		r->slots[o->a] = (uint32_t)bits;
	else
		set_pair(r->slots, o->a, bits);
	return (SMLM_STEP_GO_ON);
}

/*
 * LDBY A,B,c,k: A becomes the byte at the index that slot c and the constant k
 * add up to, of the bytes the owner word in slot B gives this process: LDW's
 * window of the 8 bits there.  Bounds, writing nothing, when they hold no such
 * byte.  The sum is modulo 2^32 and read unsigned, so one that leaves the
 * signed range names no byte of any owner.
 *
 * This is the short way, a byte string of the near spaces; every other owner,
 * and an index that names no byte, answer SMLM_STEP_COLD for cold_ldby(),
 * which is the whole step.  The near leg takes an index below 2^30, so that
 * its range test does not wrap.
 */
[[gnu::always_inline]] static inline uint32_t
byte_index(const smlm_hot_t *r, const smlm_operands_t *o)
{
	return (r->slots[smlm_byte_slot(o)] + (uint32_t)smlm_byte_addend(o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldby(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
#ifdef SMLM_STEPS_SEED_BYTE_INDEX_WRAPS
	const uint32_t first = byte_index(r, o) & UINT32_MAX >> 3;
#else
	const uint32_t first = byte_index(r, o);
#endif
	uint32_t value;

	if (first >> 30 != 0)
		return (SMLM_STEP_COLD);
	if (!near_load_bytes(r->call->near, r->slots[o->b], first, 1, &value))
		return (SMLM_STEP_COLD);
	count_window_load(r);
	count_owner_resolution(work_of(r));
	count_range_test(work_of(r));
	count_bytes_read(work_of(r), first, first);
	r->slots[o->a] = value;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldby(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t bits;

	count_window_load(r);
	if (!window_bits(work_of(r), r->call->objects, r->slots[o->b],
	    8 * (uint64_t)byte_index(r, o), 8, &bits))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	r->slots[o->a] = (uint32_t)bits;
	return (SMLM_STEP_GO_ON);
}

/*
 * The object family.  Each step resolves the
 * reference word in slot B once, through the resolver of the process's
 * object memory, and faults with Bounds, writing nothing, when it gives no
 * object for the access; a process with no object memory has no object.
 * The shape a step names is one of the table of a kind its row accepts,
 * and a field lies inside that shape's payload (admission's
 * shape_not_accepted and field_outside_shape).
 */

/*
 * TAG A,B: A becomes the tag of the constructor object that B names.  A word
 * outside the heap and the constant section, and a process with no object
 * memory, answer SMLM_STEP_COLD for cold_tag().
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_tag(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	switch (near_load_tag(r->call->near, r->slots[o->b], &r->slots[o->a])) {
	case NEAR_DONE:
		return (SMLM_STEP_GO_ON);
	case NEAR_REFUSED:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	case NEAR_FAR:
		break;
	}
	return (SMLM_STEP_COLD);
}

/* The cold leg of TAG, as cold_ldf() is of LDF. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_tag(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	const smlm_objects_t *objects = r->call->objects;
	uint32_t tag;

	if (objects == NULL ||
	    !smlm_object_tag(objects, r->slots[o->b], &tag))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	r->slots[o->a] = tag;
	return (SMLM_STEP_GO_ON);
}

/*
 * The words that the field step of op moves, from the word that its trailing
 * byte names: as many as its row's value operand spans, a constant with op.
 */
[[gnu::always_inline]] static inline smlm_field_run_t
row_run(smlm_isa_opcode_t op, const smlm_operands_t *o)
{
	smlm_isa_opcode_info_t row = { .length = 0 };
	smlm_isa_operand_info_t value = { .reads = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &row);
	(void)smlm_isa_operand_lookup(row.a, &value);
	return ((smlm_field_run_t){ .index = smlm_trailing_byte(o),
	    .count = smlm_operand_span(&value) });
}

/* The step of the field load op by the near spaces' leg: every row of it. */
[[gnu::always_inline]] static inline smlm_step_next_t
load_fields_near(smlm_isa_opcode_t op, smlm_hot_t *r, const smlm_operands_t *o)
{
	switch (near_load_fields(r->call->near, r->slots[o->b],
	    named_shape(o), row_run(op, o), &r->slots[o->a])) {
	case NEAR_DONE:
		return (SMLM_STEP_GO_ON);
	case NEAR_REFUSED:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	case NEAR_FAR:
		break;
	}
	return (SMLM_STEP_COLD);
}

/*
 * The cold leg of a field load (cold_meaning()): the step of a process with no
 * object memory, which has no object, or of a word outside the near spaces.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
load_fields_far(smlm_isa_opcode_t op, smlm_hot_t *r, const smlm_operands_t *o)
{
	const smlm_objects_t *objects = r->call->objects;

	if (objects == NULL || !smlm_load_fields_far(objects,
	    r->slots[o->b], named_shape(o), row_run(op, o), &r->slots[o->a]))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/* The step of the field store op by the heap's leg, as load_fields_near(). */
[[gnu::always_inline]] static inline smlm_step_next_t
store_fields_near(smlm_isa_opcode_t op, smlm_hot_t *r,
    const smlm_operands_t *o)
{
	switch (heap_store_fields(r->call->near, r->slots[o->b],
	    named_shape(o), row_run(op, o), &r->slots[o->a])) {
	case NEAR_DONE:
		return (SMLM_STEP_GO_ON);
	case NEAR_REFUSED:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	case NEAR_FAR:
		break;
	}
	return (SMLM_STEP_COLD);
}

/* The cold leg of a field store, as load_fields_far() is of a load. */
[[gnu::always_inline]] static inline smlm_step_next_t
store_fields_far(smlm_isa_opcode_t op, smlm_hot_t *r, const smlm_operands_t *o)
{
	smlm_objects_t *objects = r->call->objects;

	if (objects == NULL || !smlm_store_fields_far(objects,
	    r->slots[o->b], named_shape(o), row_run(op, o), &r->slots[o->a]))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/*
 * LDF A,B,s,i: A becomes word i of the payload of the object of exactly
 * shape s that B names.  A word outside the heap and the constant section, and
 * a process with no object memory, answer SMLM_STEP_COLD for cold_ldf().
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldf(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_fields_near(SMLM_ISA_OPCODE_LDF, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldf(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_fields_far(SMLM_ISA_OPCODE_LDF, r, o));
}

/*
 * LDF2 and LDF3 A,B,s,i: the two or three slots from A become as many words
 * of the payload from word i on, on one judgment of the object.  B is read
 * before A is written, so A may overlap it.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldf2(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_fields_near(SMLM_ISA_OPCODE_LDF2, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldf2(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_fields_far(SMLM_ISA_OPCODE_LDF2, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldf3(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_fields_near(SMLM_ISA_OPCODE_LDF3, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldf3(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_fields_far(SMLM_ISA_OPCODE_LDF3, r, o));
}

/*
 * STF A,B,s,i: word i of the payload of the cell of exactly shape s that B
 * names becomes A.  A word outside the heap, and a process with no object
 * memory, answer SMLM_STEP_COLD for cold_stf().
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_stf(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_fields_near(SMLM_ISA_OPCODE_STF, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_stf(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_fields_far(SMLM_ISA_OPCODE_STF, r, o));
}

/*
 * STF2 and STF3 A,B,s,i: as many words of the payload from word i on become
 * the two or three slots from A, on one judgment of the cell.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_stf2(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_fields_near(SMLM_ISA_OPCODE_STF2, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_stf2(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_fields_far(SMLM_ISA_OPCODE_STF2, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_stf3(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_fields_near(SMLM_ISA_OPCODE_STF3, r, o));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_stf3(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_fields_far(SMLM_ISA_OPCODE_STF3, r, o));
}

/*
 * LEN A,B,s: A becomes the count of elements of the array or vector of
 * exactly shape s that B names.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_len(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	const smlm_objects_t *objects = r->call->objects;
	uint32_t count;

	if (objects == NULL || !smlm_object_length(objects, r->slots[o->b],
	    named_shape(o), &count))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	r->slots[o->a] = count;
	return (SMLM_STEP_GO_ON);
}

/* The form of the element that the row of op states, a constant with op. */
[[gnu::always_inline]] static inline smlm_element_form_t
row_element(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t row = { .length = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &row);
	return (smlm_stated_element(&row));
}

/* The index that an element row reads from a slot. */
[[gnu::always_inline]] static inline uint32_t
slot_index(const smlm_hot_t *r, const smlm_operands_t *o)
{
	return (r->slots[smlm_trailing_byte(o)]);
}

/*
 * The index of a row that adds a constant to the slot, modulo 2^32: a sum past
 * the signed range is no index of any object, read unsigned as every index is.
 */
[[gnu::always_inline]] static inline uint32_t
moved_index(const smlm_hot_t *r, const smlm_operands_t *o)
{
#ifdef SMLM_STEPS_SEED_ADDEND_UNSIGNED
	return (slot_index(r, o) + (uint8_t)smlm_trailing_addend(o));
#else
	return (slot_index(r, o) + (uint32_t)smlm_trailing_addend(o));
#endif
}

/* The load of an element of form by the near spaces' leg: every row of it. */
[[gnu::always_inline]] static inline smlm_step_next_t
load_near(smlm_hot_t *r, const smlm_operands_t *o, smlm_element_form_t form,
    uint32_t index)
{
	switch (near_load_element(r->call->near, r->slots[o->b],
	    named_shape(o), form, index, &r->slots[o->a])) {
	case NEAR_DONE:
		return (SMLM_STEP_GO_ON);
	case NEAR_REFUSED:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	case NEAR_FAR:
		break;
	}
	return (SMLM_STEP_COLD);
}

/*
 * LDE A,B,s,c: the slots from A become the element at the index in slot c of
 * the array or vector of exactly shape s that slot B names: a packed element
 * zero-extended into A, nothing for an element of no slot.  The reference and the index
 * are read before A is written, so A may overlap them; admission keeps the
 * element's slots from A, which the object memory writes, in the frame.  The
 * element's form is the one step_price() read with the price.  A word outside
 * the near spaces, and a process with no object memory, answer SMLM_STEP_COLD
 * for cold_lde(), which some strategies run for every word (runs_apart()).
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_lde(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_near(r, o, o->element, slot_index(r, o)));
}

/*
 * LDEW, LDED and LDEB A,B,s,c: LDE for a shape whose element is one word, two
 * words or a packed byte, as admission has judged the shape, so the step reads
 * no table.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldew(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_near(r, o, row_element(SMLM_ISA_OPCODE_LDEW),
	    slot_index(r, o)));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_lded(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_near(r, o, row_element(SMLM_ISA_OPCODE_LDED),
	    slot_index(r, o)));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldeb(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_near(r, o, row_element(SMLM_ISA_OPCODE_LDEB),
	    slot_index(r, o)));
}

/*
 * LDEH and LDEHS A,B,s,c,k: LDE of an element packed in two bytes, at the index
 * that slot c and the constant k add up to; LDEHS extends the element's sign
 * into the slot.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldeh(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_near(r, o, row_element(SMLM_ISA_OPCODE_LDEH),
	    moved_index(r, o)));
}

/* What a load gave, with the sign of the element in slot A extended. */
[[gnu::always_inline]] static inline smlm_step_next_t
sign_extended(smlm_hot_t *r, const smlm_operands_t *o, smlm_step_next_t loaded)
{
	if (loaded == SMLM_STEP_GO_ON)
#ifdef SMLM_STEPS_SEED_HALF_UNSIGNED
		r->slots[o->a] = (uint16_t)r->slots[o->a];
#else
		r->slots[o->a] = (uint32_t)(int16_t)r->slots[o->a];
#endif
	return (loaded);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ldehs(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (sign_extended(r, o, load_near(r, o,
	    row_element(SMLM_ISA_OPCODE_LDEHS), moved_index(r, o))));
}

/* The load of an element at index by the resolver, for any word. */
[[gnu::always_inline]] static inline smlm_step_next_t
load_far(smlm_hot_t *r, const smlm_operands_t *o, uint32_t index)
{
	const smlm_objects_t *objects = r->call->objects;

	if (objects == NULL || !smlm_object_element_load(objects,
	    r->slots[o->b], named_shape(o), index, &r->slots[o->a]))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/* The cold leg of LDE, as cold_ldf() is of LDF, for any word. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_lde(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_far(r, o, slot_index(r, o)));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldeh(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (load_far(r, o, moved_index(r, o)));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldehs(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (sign_extended(r, o, load_far(r, o, moved_index(r, o))));
}

/* The cold legs of the rows that state their form, for any word. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldew(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (cold_lde(r, o, end));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_lded(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (cold_lde(r, o, end));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_ldeb(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (cold_lde(r, o, end));
}

/* The store of an element of form by the near spaces' leg: every row of it. */
[[gnu::always_inline]] static inline smlm_step_next_t
store_near(smlm_hot_t *r, const smlm_operands_t *o, smlm_element_form_t form,
    uint32_t index)
{
	switch (heap_store_element(r->call->near, r->slots[o->b],
	    named_shape(o), form, index, &r->slots[o->a])) {
	case NEAR_DONE:
		return (SMLM_STEP_GO_ON);
	case NEAR_REFUSED:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	case NEAR_FAR:
		break;
	}
	return (SMLM_STEP_COLD);
}

/*
 * STE A,B,s,c: the element at the index in slot c of the array of exactly
 * shape s that slot B names becomes the element in the slots from A, of a
 * packed element only its low bits.  A word outside the heap, and a process
 * with no object memory, answer SMLM_STEP_COLD for cold_ste().
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ste(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_near(r, o, o->element, slot_index(r, o)));
}

/* STEW, STED and STEB A,B,s,c: STE for the elements of LDEW, LDED and LDEB. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_stew(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_near(r, o, row_element(SMLM_ISA_OPCODE_STEW),
	    slot_index(r, o)));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sted(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_near(r, o, row_element(SMLM_ISA_OPCODE_STED),
	    slot_index(r, o)));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_steb(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_near(r, o, row_element(SMLM_ISA_OPCODE_STEB),
	    slot_index(r, o)));
}

/* STEH A,B,s,c,k: STE of an element packed in two bytes, at LDEH's index. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_steh(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_near(r, o, row_element(SMLM_ISA_OPCODE_STEH),
	    moved_index(r, o)));
}

/* The store of an element at index by the resolver, for any word. */
[[gnu::always_inline]] static inline smlm_step_next_t
store_far(smlm_hot_t *r, const smlm_operands_t *o, uint32_t index)
{
	smlm_objects_t *objects = r->call->objects;

	if (objects == NULL || !smlm_object_element_store(objects,
	    r->slots[o->b], named_shape(o), index, &r->slots[o->a]))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/* The cold leg of STE, as cold_lde() is of LDE. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_ste(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_far(r, o, slot_index(r, o)));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_steh(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (store_far(r, o, moved_index(r, o)));
}

/* The cold legs of the rows that state their form, for any word. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_stew(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (cold_ste(r, o, end));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_sted(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (cold_ste(r, o, end));
}

[[gnu::always_inline]] static inline smlm_step_next_t
cold_steb(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (cold_ste(r, o, end));
}

/*
 * FREEZE A,s: the array that A names, of exactly the array shape that the
 * vector shape s names, takes s as its shape in place.  Anything else the
 * resolver refuses, a vector already frozen
 * or an object still being created included, faults with Bounds, changing
 * nothing; a store that names the array shape then faults the same way.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_freeze(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	smlm_objects_t *objects = r->call->objects;

	if (objects == NULL || !smlm_freeze(objects, r->slots[o->a],
	    named_shape(o)))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/*
 * What a step of the collection point at r->at left: its room there, a
 * collection still pending, or the fault of the process (HeapLimit or Bounds).
 */
typedef enum point_outcome {
	POINT_THERE = 1,
	POINT_COLLECTING,
	POINT_FAULT,
} point_outcome_t;

/*
 * The hot state of the step at at with the slot base slots, for a function out
 * of line that a step hands these values: it holds no window and pays nothing.
 */
[[gnu::always_inline]] static inline smlm_hot_t
apart(const smlm_call_constants_t *call, uint32_t *slots, const uint8_t *at)
{
	return ((smlm_hot_t){
		.call = call,
		.slots = slots,
		.at = at,
	});
}

/* The frames of the process stopped at its collection point pc_of(r, r->at). */
[[gnu::always_inline]] static inline smlm_frames_t
point_frames(const smlm_hot_t *r)
{
	return ((smlm_frames_t){
		.stack = r->call->process->stack,
		.words = r->call->process->stack_words.raw,
		.base = (uint32_t)(r->slots - r->call->process->stack),
		.pc = pc_of(r, r->at),
	});
}

/*
 * A step of the collection point r->at of a process with object memory
 * that asks for words words of the heap.  With no operation pending, the
 * step at the instruction's entry: POINT_THERE where the words are free
 * beyond the frontier and the object memory does not collect at every
 * collection point; else it begins a collection that this instruction
 * owns, the process's pending operation, and answers POINT_COLLECTING.
 * With that collection pending, a step of it, at its phase's price
 * (step_price()): POINT_COLLECTING while it goes on, POINT_THERE from the
 * finishing step, which has made the room.  The PC stays at the
 * instruction until the caller completes it, so the collection runs over
 * the process's turns and no other instruction of the process runs
 * between its steps.  A refusal faults, no word of the process changed but
 * by a collection that ended: HeapLimit where no collection leaves the
 * room, Bounds where marking refused a word, another instruction's
 * operation is pending or a build is open.  POINT_FAULT has recorded the
 * fault, which ends the process.  Out of line, as create_at() is.
 */
[[gnu::noinline]] static point_outcome_t
collection_point(const smlm_call_constants_t *call, uint32_t *slots,
    const uint8_t *at, uint32_t words)
{
	smlm_objects_t *objects = call->objects;
	smlm_hot_t r = apart(call, slots, at);
	smlm_owner_t owner = { .kind = SMLM_PENDING_COLLECTION,
	    .pc = pc_of(&r, at) };
	smlm_frames_t frames = point_frames(&r);
	smlm_room_outcome_t outcome;
	uint32_t used;

	if (!collection_pending(objects)) {
		if (smlm_collection_begin(objects, owner, &frames, words,
		    &outcome))
			return (POINT_COLLECTING);
	} else if (!smlm_collection_step(objects, owner, UINT32_MAX, &used,
	    &outcome))
		return (POINT_COLLECTING);
	switch (outcome) {
	case SMLM_ROOM_THERE:
		return (POINT_THERE);
	case SMLM_ROOM_HEAP_LIMIT:
		(void)fault(&r, SMLM_ISA_FAULT_HEAP_LIMIT);
		return (POINT_FAULT);
	case SMLM_ROOM_BOUNDS:
		break;
	}
	(void)fault(&r, SMLM_ISA_FAULT_BOUNDS);
	return (POINT_FAULT);
}

/*
 * Static allocation.  Both steps resume, so each moves its own PC.
 *
 * RESERVE k: k words are free beyond the frontier of the heap, after a
 * collection where they are not, or the process faults with HeapLimit.
 * The collection runs in steps at this PC (collection_point()), and the
 * step that finishes it commits the RESERVE, moving the PC past it; the
 * instruction is not entered again.  A process with no object memory has
 * no heap: only RESERVE 0 commits there.  The seeded fault
 * SMLM_STEPS_SEED_PC_EARLY moves the PC past the RESERVE in the step that
 * begins its collection.
 *
 * The step that finds its room at once is here; any other answers
 * SMLM_STEP_COLD for cold_reserve(), which is the whole of it.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_reserve(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	const smlm_objects_t *objects = r->call->objects;

	if (objects == NULL ||
	    !reserved_at_once(objects, smlm_trailing_unit(o)))
		return (SMLM_STEP_COLD);
	r->at = end;
	return (SMLM_STEP_GO_ON);
}

/* RESERVE whole, for a step that meaning_reserve() leaves. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_reserve(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	uint32_t words = smlm_trailing_unit(o);

	if (r->call->objects == NULL) {
		if (words != 0)
			return (fault(r, SMLM_ISA_FAULT_HEAP_LIMIT));
	} else
		switch (collection_point(r->call, r->slots, r->at, words)) {
		case POINT_THERE:
			break;
		case POINT_COLLECTING:
#ifdef SMLM_STEPS_SEED_PC_EARLY
			r->at = end;
#endif
			return (SMLM_STEP_GO_ON);
		case POINT_FAULT:
			return (SMLM_STEP_ENDED);
		}
	r->at = end;
	return (SMLM_STEP_GO_ON);
}

/*
 * The word w read as a two's complement integer, with no conversion that C
 * leaves to the implementation.
 */
[[gnu::always_inline]] static inline int32_t
signed_word(uint32_t w)
{
	return (w <= INT32_MAX ? (int32_t)w :
	    (int32_t)(w - (uint32_t)INT32_MAX - 1u) + INT32_MIN);
}

/*
 * The step of a creation that the allocation interface did not begin, its
 * outcome any but SMLM_CREATE_STARTED.  COLLECTING goes on with the
 * collection begun in its place.  NO_ROOM faults with limit, or, for a
 * checked creation (TRYALLOCRN's), answers instead: null, the NONE of the
 * array option, in A and the PC at end.  TOO_LARGE faults with
 * ObjectTooLarge; every other outcome with Bounds.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
not_begun(smlm_hot_t *r, const smlm_operands_t *o, const uint8_t *end,
    smlm_isa_fault_t limit, bool checked, smlm_create_outcome_t outcome)
{
	switch (outcome) {
	case SMLM_CREATE_COLLECTING:
		return (SMLM_STEP_GO_ON);
	case SMLM_CREATE_NO_ROOM:
		if (!checked)
			return (fault(r, limit));
		r->slots[o->a] = 0;
		r->at = end;
		return (SMLM_STEP_GO_ON);
	case SMLM_CREATE_TOO_LARGE:
		return (fault(r, SMLM_ISA_FAULT_OBJECT_TOO_LARGE));
	case SMLM_CREATE_STARTED:
	case SMLM_CREATE_BUSY:
	case SMLM_CREATE_REFUSED:
	case SMLM_CREATE_BAD_COUNT:
		break;
	}
	return (fault(r, SMLM_ISA_FAULT_BOUNDS));
}

/*
 * One step of a creation owned by the instruction at r->at, in the heap
 * (ALLOC's and ALLOCN's) or the scratch (ALLOCR's, ALLOCRN's and
 * TRYALLOCRN's): of shape id (the
 * trailing unit), of count elements for an array, its source source_words
 * words that a step reads from source.  The step at the instruction's entry
 * begins the construction, which tests the room in one checked addition
 * before it writes (limit, HeapLimit or RegionLimit, where there is none:
 * in the scratch the room ends at the region's ceiling), and writes its
 * first chunk.  At a collection point (collects) whose room is short, or
 * under the stress mode that collects at every collection point, it
 * instead begins a collection that this PC owns; its steps follow at this
 * PC, and its finishing step makes the construction pending.  Every step
 * of the construction writes the next chunk of at most
 * SMLM_ISA_CREATION_CHUNK words.  While the construction is pending the PC
 * stays here, so the next step of the process is its next chunk at the
 * step's one price, and no other instruction of the process runs; the step
 * that writes the last word moves the frontier past the object, writes A
 * and moves the PC to end.  The construction is held in the process's
 * object memory, owned by this instruction (its kind and PC), and only this
 * step writes it; a step that finds a creation that another instruction
 * began, a collection that another collection point began or an open build
 * writes nothing and faults with Bounds.  A stop between two steps leaves the
 * frontier before the object, so nothing reads the words written.  The
 * source is read from the slots in the step that writes it: no other
 * instruction runs between the steps and A is written only in the last, so
 * the slots hold the values of the entry, their references updated by a
 * collection between.  Admission has checked the shape's kind
 * against the row and that the source lies in the frame, so the outcomes
 * other than room, a negative length, too large an object and a creation
 * asked for while a build is open cannot arise
 * for an admitted program; each still ends the process with the fault the
 * allocation interface names; a checked creation answers a lack of room
 * instead (not_begun()).  A process without object memory has no room in
 * any space, yet its creation meets the same refusals first, in the same
 * order (smlm_create_without_objects()), so a negative length faults with
 * Bounds and too large an object with ObjectTooLarge in every process.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
create_in(smlm_hot_t *r, const smlm_operands_t *o, const uint8_t *end,
    smlm_space_kind_t space, bool collects, bool checked, int32_t count,
    uint32_t source_words, const uint32_t *source)
{
	smlm_objects_t *objects = r->call->objects;
	smlm_object_t object;
	smlm_owner_t owner = { .kind = SMLM_PENDING_CREATION,
	    .pc = pc_of(r, r->at) };
	smlm_isa_fault_t limit = space == SMLM_SPACE_HEAP ?
	    SMLM_ISA_FAULT_HEAP_LIMIT : SMLM_ISA_FAULT_REGION_LIMIT;
	smlm_create_outcome_t begun;
	smlm_frames_t frames = point_frames(r);
	smlm_shape_id_t shape = named_shape(o);

	if (objects == NULL)
		return (not_begun(r, o, end, limit, checked,
		    smlm_create_without_objects(r->call->process->code, space, shape,
		    count, source_words)));
	/*
	 * The collection that this collection point began, which hands the
	 * creation over as it ends: its first chunk is the step after.
	 */
	if (collection_pending(objects))
		switch (collection_point(r->call, r->slots, r->at, 0)) {
		case POINT_THERE:
		case POINT_COLLECTING:
			return (SMLM_STEP_GO_ON);
		case POINT_FAULT:
			return (SMLM_STEP_ENDED);
		}
	if (!smlm_creation_pending(objects)) {
		/*
		 * A collection point makes its room first, by a collection that
		 * hands the creation over; a creation that the allocation
		 * interface refuses before testing room collects nothing.
		 */
		begun = collects ? smlm_create_at_point(objects, owner, &frames,
		    shape, count, source_words) : smlm_create_begin(objects, owner,
		    space, shape, count, source_words);
		if (begun != SMLM_CREATE_STARTED)
			return (not_begun(r, o, end, limit, checked, begun));
	}
	switch (smlm_create_step(objects, owner, source, &object)) {
	case SMLM_CREATE_MORE:
		return (SMLM_STEP_GO_ON);
	case SMLM_CREATE_DONE:
		r->slots[o->a] = smlm_object_word(&object);
		r->at = end;
		return (SMLM_STEP_GO_ON);
	case SMLM_CREATE_IDLE:
	case SMLM_CREATE_NOT_OWNER:
		break;
	}
	return (fault(r, SMLM_ISA_FAULT_BOUNDS));
}

/*
 * The step of op, the creation row at at, with the slot base slots: the array
 * or the region's object that one step makes whole, and any other step of a
 * creation, those too that ALLOC leaves (create_in()).  Every creation row
 * shares this one function out of line, which takes values and reads the
 * instruction again, so what a creation needs takes no register from the steps
 * of a loop.  The op keeps the rows' code apart, which the check of the
 * payments counts by row.  Answers the place that the step leaves the
 * PC at; one that ends the process has recorded the fault there.
 */
[[gnu::noinline]] static const uint8_t *
create_at(const smlm_call_constants_t *call, uint32_t *slots,
    const uint8_t *at, smlm_isa_opcode_t op)
{
	smlm_hot_t r = apart(call, slots, at);
	smlm_shape_t shape = { .slots = 0 };
	smlm_operands_t o;
	smlm_shape_id_t id;
	const uint32_t *source;
	const uint8_t *end;
	uint32_t count;
	bool array, heap;

	/* Of a constant op, so that nothing searches the table at run time. */
#define	CREATION_ROW(opcode)						\
	if (op == (opcode)) {						\
		read_operands(&r, (opcode), &o);			\
		end = past((opcode), &r);				\
		array = creates_array(opcode);				\
	} else
	CREATION_ROW(SMLM_ISA_OPCODE_ALLOC)
	CREATION_ROW(SMLM_ISA_OPCODE_ALLOCN)
	CREATION_ROW(SMLM_ISA_OPCODE_ALLOCR)
	CREATION_ROW(SMLM_ISA_OPCODE_ALLOCRN)
	CREATION_ROW(SMLM_ISA_OPCODE_TRYALLOCRN)
		__builtin_trap();
#undef CREATION_ROW
	id = named_shape(&o);
	heap = op == SMLM_ISA_OPCODE_ALLOC || op == SMLM_ISA_OPCODE_ALLOCN;
	count = array ? slots[o.b] : 0;
	source = &slots[o.b + (array ? 1 : 0)];

	/* An ALLOC that one step makes whole does not come here. */
	if (call->objects != NULL && op != SMLM_ISA_OPCODE_ALLOC &&
	    (heap ? create_array_whole(call->objects, id, count, source,
	    &slots[o.a]) : smlm_create_in_region(call->objects, id, count,
	    source, &slots[o.a])))
		return (end);
	(void)smlm_code_shape(call->process->code, id, &shape);
	(void)create_in(&r, &o, end,
	    heap ? SMLM_SPACE_HEAP : SMLM_SPACE_SCRATCH, array && heap,
	    op == SMLM_ISA_OPCODE_TRYALLOCRN, signed_word(count),
	    array ? smlm_element_slots(&shape) : shape.slots, source);
	return (r.at);
}

/* The step of the creation row at r's PC, by create_at(). */
[[gnu::always_inline]] static inline smlm_step_next_t
create(smlm_hot_t *r, smlm_isa_opcode_t op)
{
	r->at = create_at(r->call, r->slots, r->at, op);
	return (r->call->process->status == SMLM_ISA_STATUS_READY ?
	    SMLM_STEP_GO_ON : SMLM_STEP_ENDED);
}

/*
 * ALLOC A,B,s: a new heap object of bitmap shape s, its payload the
 * shape's words from slot B, its reference in A.  The object that this step
 * makes whole is made here; any other step, a later chunk of a larger object
 * or a fault, answers SMLM_STEP_COLD for cold_alloc(), which is the whole of
 * it.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_alloc(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	if (r->call->objects == NULL || !create_whole(r->call->objects,
	    named_shape(o), &r->slots[o->b], &r->slots[o->a]))
		return (SMLM_STEP_COLD);
	r->at = end;
	return (SMLM_STEP_GO_ON);
}

/* ALLOC whole, for a step that meaning_alloc() leaves. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_alloc(smlm_hot_t *r, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end SMLM_UNUSED)
{
	return (create(r, SMLM_ISA_OPCODE_ALLOC));
}

/*
 * ALLOCR A,B,s: ALLOC's object in the innermost region instead of the
 * heap: the same inputs, steps and price, but RegionLimit where its room
 * passes the region's ceiling, before it writes.  It takes nothing from
 * the heap's reservation; the step that writes its last word moves the
 * bump offset past the object, which the LEAVE of its region moves back.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_allocr(smlm_hot_t *r, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end SMLM_UNUSED)
{
	return (create(r, SMLM_ISA_OPCODE_ALLOCR));
}

/*
 * ALLOCN A,B,s: a new heap array of shape s, of the length in slot B, each
 * element the initial value in the element's slots from B + 1, its
 * reference in A, one chunk a step as ALLOC's, A written only in the last step, so A may lie
 * among the inputs.  The step at the entry faults with Bounds on a
 * negative length and with ObjectTooLarge above the element payload
 * bound, each before it writes.  It is a collection point: where its room
 * is short, its first step begins a collection that runs in steps at this
 * PC (collection_point()) and whose finishing step makes the creation
 * pending, its first chunk the step after; it faults with HeapLimit where
 * the collection leaves too little.  A
 * packed element is one slot, of which the allocation interface writes
 * only the element's low bits; an element of no slot is read from no
 * slot.  Admission has checked that s is an array shape of the table and
 * that the inputs lie in the frame.  The array that this step makes whole is
 * made here, as ALLOC's object is; any other step answers SMLM_STEP_COLD for
 * cold_allocn(), which is the whole of it and in some strategies every step
 * (runs_apart()).
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_allocn(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	if (r->call->objects == NULL || !create_array_whole(r->call->objects,
	    named_shape(o), r->slots[o->b],
	    &r->slots[o->b + 1], &r->slots[o->a]))
		return (SMLM_STEP_COLD);
	r->at = end;
	return (SMLM_STEP_GO_ON);
}

/* ALLOCN whole, for a step that meaning_allocn() leaves. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_allocn(smlm_hot_t *r, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end SMLM_UNUSED)
{
	return (create(r, SMLM_ISA_OPCODE_ALLOCN));
}

/*
 * ALLOCRN A,B,s: ALLOCN's array in the innermost region instead of the
 * heap, its frontier the scratch's bump offset: the same inputs, steps and price, and the same faults
 * before it writes, Bounds on a negative length and ObjectTooLarge above
 * the element payload bound, but RegionLimit where its room passes the
 * region's ceiling.  It is no collection point and takes nothing from the
 * heap's reservation; the step that writes its last word moves the bump
 * offset past the array, which the LEAVE of its region moves back.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_allocrn(smlm_hot_t *r, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end SMLM_UNUSED)
{
	return (create(r, SMLM_ISA_OPCODE_ALLOCRN));
}

/*
 * TRYALLOCRN A,B,s: ALLOCRN, checked.  Where ALLOCRN would fault with
 * RegionLimit, its first step writes null to A, the NONE of the array
 * option, and moves on, having written nothing else; its other faults,
 * steps and price are ALLOCRN's.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_tryallocrn(smlm_hot_t *r, const smlm_operands_t *o SMLM_UNUSED,
    const uint8_t *end SMLM_UNUSED)
{
	return (create(r, SMLM_ISA_OPCODE_TRYALLOCRN));
}

/*
 * Builds of bytes and bits.  The value under construction is the open build
 * of the process's object memory, so no step here holds a position or a
 * destination: a reserve opens the build, a write and the seal act on the
 * one that is open, and each faults with Bounds, changing nothing, where
 * none is.  A process with no object memory has no room and no build.
 */

/*
 * Begins the build of a reserve in space, of the bits that slot A counts, of
 * the built-in string whose shape ID is B (admission's
 * immediate_out_of_range).
 */
[[gnu::always_inline]] static inline smlm_create_outcome_t
begin_build(smlm_hot_t *r, const smlm_operands_t *o, smlm_space_kind_t space)
{
	smlm_frames_t frames = point_frames(r);
	smlm_shape_id_t shape = smlm_shape_id(o->b);
	int32_t bits = signed_word(r->slots[o->a]);

	if (r->call->objects == NULL)
		return (smlm_build_without_objects(r->call->process->code,
		    space, shape, bits));
	return (smlm_build_begin(r->call->objects, &frames, space, shape,
	    bits));
}

/*
 * BUILD A,s: opens a build in the heap, a collection point as ALLOCN is:
 * where its room is short its first step begins a collection, which runs in
 * steps at this PC, and the step that finishes it opens the build and moves
 * the PC past it.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_build(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	smlm_create_outcome_t begun;

	if (collection_pending(r->call->objects))
		switch (collection_point(r->call, r->slots, r->at, 0)) {
		case POINT_THERE:
			r->at = end;
			return (SMLM_STEP_GO_ON);
		case POINT_COLLECTING:
			return (SMLM_STEP_GO_ON);
		case POINT_FAULT:
			return (SMLM_STEP_ENDED);
		}
	begun = begin_build(r, o, SMLM_SPACE_HEAP);
	if (begun != SMLM_CREATE_STARTED)
		return (not_begun(r, o, end, SMLM_ISA_FAULT_HEAP_LIMIT, false,
		    begun));
	r->at = end;
	return (SMLM_STEP_GO_ON);
}

/*
 * BUILDR A,s: opens a build in the innermost region, RegionLimit where the
 * whole value would pass its ceiling.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_buildr(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	smlm_create_outcome_t begun = begin_build(r, o, SMLM_SPACE_SCRATCH);

	if (begun != SMLM_CREATE_STARTED)
		return (not_begun(r, o, end, SMLM_ISA_FAULT_REGION_LIMIT, false,
		    begun));
	return (SMLM_STEP_GO_ON);
}

/* A write of the low width bits of value; Bounds past the build's end. */
[[gnu::always_inline]] static inline smlm_step_next_t
put_integer(smlm_hot_t *r, uint64_t value, uint32_t width)
{
	if (r->call->objects == NULL ||
	    !smlm_build_integer(r->call->objects, value, width))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/* PUT A,n: the build's next bits are the low n + 1 bits of A. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_put(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (put_integer(r, r->slots[o->a], o->b + 1));
}

/* PUT64 A,n: the build's next bits are the low n + 1 bits of the pair A. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_put64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (put_integer(r, pair_at(r->slots, o->a), o->b + 1));
}

/*
 * The end of a chunk of a bulk write: the operation stays at this PC while it
 * has a chunk left, so the next step of the process is that chunk at the same
 * price, and moves the PC to end with its last.  Bounds where the chunk was
 * refused, having written nothing.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
bulk_step(smlm_hot_t *r, const uint8_t *end, smlm_bulk_t did)
{
	switch (did) {
	case SMLM_BULK_MORE:
		return (SMLM_STEP_GO_ON);
	case SMLM_BULK_DONE:
		r->at = end;
		return (SMLM_STEP_GO_ON);
	case SMLM_BULK_REFUSED:
		break;
	}
	return (fault(r, SMLM_ISA_FAULT_BOUNDS));
}

/* The instruction at the PC as the owner of a bulk write. */
[[gnu::always_inline]] static inline smlm_owner_t
bulk_owner(const smlm_hot_t *r)
{
	return ((smlm_owner_t){ .kind = SMLM_PENDING_BULK_WRITE,
	    .pc = pc_of(r, r->at) });
}

/*
 * The owner function of a copy into a build, the same lookup as a window
 * load's (window_owner()) but out of line: the bits that the word owner
 * names, none for a word that names no string and no loan.  Each call is one
 * owner resolution, counted here.
 */
[[gnu::always_inline]] static inline smlm_bit_source_t
copy_source(smlm_hot_t *r, uint32_t owner)
{
	count_owner_resolution(work_of(r));
	return (smlm_string_bits(r->call->objects, owner));
}

/*
 * PUTV A: the build's next bits are those of the view in the slots from A,
 * an owner, a bit offset and a bit length, a chunk a step.  Each chunk
 * resolves the owner that its slot names in that step, one resolution; a
 * copy of no bits resolves and tests nothing.  The seeded fault
 * SMLM_STEPS_SEED_RESOLVE_TWICE resolves it a second time.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_putv(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	const uint32_t *view = &r->slots[o->a];
	smlm_bit_source_t source = { .bytes = NULL, .extent = 0 };

	if (r->call->objects == NULL)
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	if (view[2] != 0)
		source = copy_source(r, view[0]);
#ifdef SMLM_STEPS_SEED_RESOLVE_TWICE
	if (view[2] != 0)
		source = copy_source(r, view[0]);
#endif
	return (bulk_step(r, end, smlm_build_copy(r->call->objects,
	    bulk_owner(r), source, view[1], view[2])));
}

/* PUTZ A: the build's next bits are as many zeros as A counts, a chunk a step. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_putz(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	if (r->call->objects == NULL)
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (bulk_step(r, end, smlm_build_zeros(r->call->objects,
	    bulk_owner(r), r->slots[o->a])));
}

/*
 * BUILDW A,B,s: opens a build behind the count of the writer in the pair B, of
 * the bits that slot A counts, or writes to A why it has no room for them and
 * goes on at s from its own first byte with no build open.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_buildw(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	smlm_isa_append_outcome_t refusal;

	if (r->call->objects == NULL)
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	switch (smlm_append_begin(r->call->objects, pair_at(r->slots, o->b),
	    signed_word(r->slots[o->a]))) {
	case SMLM_APPEND_STARTED:
		r->at = end;
		return (SMLM_STEP_GO_ON);
	case SMLM_APPEND_TOO_LARGE:
		refusal = SMLM_ISA_APPEND_OUTCOME_TOO_LARGE;
		break;
	case SMLM_APPEND_FULL:
		refusal = SMLM_ISA_APPEND_OUTCOME_FULL;
		break;
	case SMLM_APPEND_REFUSED:
	default:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	}
	r->slots[o->a] = refusal;
	r->at = smlm_branch_from(r->at, smlm_trailing_unit(o));
	return (SMLM_STEP_GO_ON);
}

/*
 * TRUNCW A,B: lowers the count of the writer in the pair B to the word in A;
 * Bounds where that is above it, and while a build is open.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_truncw(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	if (r->call->objects == NULL ||
	    !smlm_writer_truncate(r->call->objects, pair_at(r->slots, o->b),
	    r->slots[o->a]))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/*
 * SEAL A: the value is an object of its space, and the slots from A its
 * view: the owner, bit offset 0 and its length in bits.  An append's writer
 * counts its bytes, and the three slots are zero, the first the word of a
 * success.  Bounds, publishing nothing, where bits are missing.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_seal(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	smlm_object_t object;
	uint32_t bits;

	if (r->call->objects == NULL)
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	if (!smlm_build_seal(r->call->objects, &object, &bits)) {
		if (!smlm_append_seal(r->call->objects))
			return (fault(r, SMLM_ISA_FAULT_BOUNDS));
		r->slots[o->a] = 0;
		r->slots[o->a + 1] = 0;
		r->slots[o->a + 2] = 0;
		return (SMLM_STEP_GO_ON);
	}
	r->slots[o->a] = smlm_object_word(&object);
	r->slots[o->a + 1] = 0;
	r->slots[o->a + 2] = bits;
	return (SMLM_STEP_GO_ON);
}

/* EQ A,B: A becomes 1 if A equals B, otherwise 0. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_eq(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = r->slots[o->a] == r->slots[o->b] ? 1 : 0;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_and(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] &= r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

/* SHR A,n: admission keeps the immediate n in its range, 0 to 31. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shr(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] >>= o->b;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_or(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] |= r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

/*
 * The integers.  A slot is a u32 word; a
 * signed operation reads it as two's complement through signed_word() and
 * writes its result back as the word of the same bits, a conversion C
 * defines.  C leaves the signed minimum divided by -1, signed overflow and
 * a shift by the width or more undefined, so each meaning tests for them
 * before the operation, and every test that faults comes before the one
 * write.
 */

static_assert(-1 >> 1 == -1,
    "arithmetic shifts: >> of a negative number shifts in copies of its sign");

/*
 * w shifted right arithmetically by n, 0 to 31: the bits shifted in are
 * copies of bit 31.
 */
[[gnu::always_inline]] static inline uint32_t
shift_arithmetic(uint32_t w, uint32_t n)
{
	return ((uint32_t)(signed_word(w) >> n));
}

/* MUL A,B: A becomes A times B, modulo 2^32. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_mul(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] *= r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

/*
 * ADDO, SUBO, MULO A,B: the exact result of A and B read signed; Overflow
 * when it lies outside the signed range.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_addo(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t result;

	if (ckd_add(&result, signed_word(r->slots[o->a]),
	    signed_word(r->slots[o->b])))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	r->slots[o->a] = (uint32_t)result;
	return (SMLM_STEP_GO_ON);
}

/*
 * ADDOI A,B,k: A becomes the exact sum of B and k, both read signed;
 * Overflow, with nothing written, when it lies outside the signed range.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_addoi(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t result;

	if (ckd_add(&result, signed_word(r->slots[o->b]),
	    smlm_signed_unit(smlm_trailing_unit(o))))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	r->slots[o->a] = (uint32_t)result;
	return (SMLM_STEP_GO_ON);
}

/*
 * ADDOF A,B,s,i,k: word i of the payload of the cell of exactly shape s that B
 * names, and A, become the exact sum of that word and k, both read signed;
 * Bounds without such a cell, then Overflow, with nothing written, when the sum
 * lies outside the signed range.  It is LDF, ADDOI and STF on one judgment of
 * the cell.  A word outside the heap, and a process with no object memory,
 * answer SMLM_STEP_COLD for cold_addof().
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_addof(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	const uint32_t at = SMLM_IMAGE_OBJECT_HEADER_WORDS +
	    smlm_trailing_byte(o);
	writable_t cell;
	int32_t sum;

	switch (heap_cell(r->call->near, r->slots[o->b], named_shape(o),
	    &cell)) {
	case NEAR_DONE:
		break;
	case NEAR_REFUSED:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	case NEAR_FAR:
		return (SMLM_STEP_COLD);
	}
	if (ckd_add(&sum, signed_word(cell.words[at]), smlm_trailing_addend(o)))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	put_word(cell, at, (uint32_t)sum);
	r->slots[o->a] = (uint32_t)sum;
	return (SMLM_STEP_GO_ON);
}

/* The cold leg of ADDOF: the load, the addition and the store, each apart. */
[[gnu::always_inline]] static inline smlm_step_next_t
cold_addof(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	const smlm_field_run_t run = { .index = smlm_trailing_byte(o),
	    .count = 1 };
	const uint32_t cell = r->slots[o->b];
	smlm_objects_t *objects = r->call->objects;
	uint32_t value;
	int32_t sum;

	if (objects == NULL || !smlm_load_fields_far(objects, cell,
	    named_shape(o), run, &value))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	if (ckd_add(&sum, signed_word(value), smlm_trailing_addend(o)))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	value = (uint32_t)sum;
	if (!smlm_store_fields_far(objects, cell, named_shape(o), run, &value))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	r->slots[o->a] = value;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_subo(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t result;

	if (ckd_sub(&result, signed_word(r->slots[o->a]),
	    signed_word(r->slots[o->b])))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	r->slots[o->a] = (uint32_t)result;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_mulo(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t result;

	if (ckd_mul(&result, signed_word(r->slots[o->a]),
	    signed_word(r->slots[o->b])))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	r->slots[o->a] = (uint32_t)result;
	return (SMLM_STEP_GO_ON);
}

/*
 * QUOT A,B: A becomes A divided by B, both read signed, rounded toward
 * zero.  DivideByZero when B is 0; Overflow for the minimum by -1, whose
 * quotient is the maximum plus 1.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_quot(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t s, t;

	s = signed_word(r->slots[o->a]);
	t = signed_word(r->slots[o->b]);
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	if (s == INT32_MIN && t == -1)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	r->slots[o->a] = (uint32_t)(s / t);
	return (SMLM_STEP_GO_ON);
}

/*
 * REM A,B: A becomes the remainder of QUOT, with the sign of A.
 * DivideByZero when B is 0.  The remainder by -1 is 0, which C leaves
 * undefined for the minimum, so it is not computed.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_rem(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t s, t;

	s = signed_word(r->slots[o->a]);
	t = signed_word(r->slots[o->b]);
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	r->slots[o->a] = (t == -1) ? 0 : (uint32_t)(s % t);
	return (SMLM_STEP_GO_ON);
}

/*
 * DIV A,B: A becomes A divided by B, both read signed, rounded toward
 * negative infinity: the quotient toward zero, less 1 when the remainder
 * is not 0 and its sign is not B's.  Faults as QUOT does.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_div(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t s, t, q;

	s = signed_word(r->slots[o->a]);
	t = signed_word(r->slots[o->b]);
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	if (s == INT32_MIN && t == -1)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	q = s / t;
	if (s % t != 0 && (s % t < 0) != (t < 0))
		q--;
	r->slots[o->a] = (uint32_t)q;
	return (SMLM_STEP_GO_ON);
}

/*
 * MOD A,B: A becomes the remainder of DIV, with the sign of B: the
 * remainder of REM, plus B when it is not 0 and its sign is not B's.
 * DivideByZero when B is 0; the remainder by -1 is 0, as for REM.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_mod(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int32_t s, t, m;

	s = signed_word(r->slots[o->a]);
	t = signed_word(r->slots[o->b]);
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	m = (t == -1) ? 0 : s % t;
	if (m != 0 && (m < 0) != (t < 0))
		m += t;
	r->slots[o->a] = (uint32_t)m;
	return (SMLM_STEP_GO_ON);
}

/*
 * DIVU, REMU A,B: the quotient and the remainder of A and B read unsigned;
 * DivideByZero when B is 0.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_divu(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	if (r->slots[o->b] == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	r->slots[o->a] /= r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_remu(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	if (r->slots[o->b] == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	r->slots[o->a] %= r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

/* XOR A,B: bitwise exclusive or into A. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_xor(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] ^= r->slots[o->b];
	return (SMLM_STEP_GO_ON);
}

/* SHL, SAR A,n: admission keeps the immediate n in its range, 0 to 31. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shl(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] <<= o->b;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sar(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = shift_arithmetic(r->slots[o->a], o->b);
	return (SMLM_STEP_GO_ON);
}

/*
 * SHLV, SHRV, SARV A,B: A shifted by the u32 count in B.  A count of 32 or
 * more shifts every bit out: 0, or for SARV copies of the sign bit, which
 * is the arithmetic shift by 31.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shlv(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint32_t n;

	n = r->slots[o->b];
	r->slots[o->a] = n < 32 ? r->slots[o->a] << n : 0;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shrv(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint32_t n;

	n = r->slots[o->b];
	r->slots[o->a] = n < 32 ? r->slots[o->a] >> n : 0;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sarv(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint32_t n;

	n = r->slots[o->b];
	r->slots[o->a] = shift_arithmetic(r->slots[o->a], n < 32 ? n : 31);
	return (SMLM_STEP_GO_ON);
}

/*
 * LT, LTU A,B: A becomes 1 if A is below B, read signed or unsigned,
 * otherwise 0.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_lt(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = signed_word(r->slots[o->a]) <
	    signed_word(r->slots[o->b]) ? 1 : 0;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ltu(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = r->slots[o->a] < r->slots[o->b] ? 1 : 0;
	return (SMLM_STEP_GO_ON);
}

/*
 * JEQ, JLT A,B,s and JEQI, JLTI A,n,s: to s from its own first byte if the word
 * in A equals the word in B or the number n, or is below it, both read
 * signed; else past it.  n is 0 to 255, so it reads the same either way.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_jeq(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	r->at = r->slots[o->a] == r->slots[o->b] ?
	    smlm_branch_from(r->at, smlm_trailing_unit(o)) : end;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_jlt(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	r->at = signed_word(r->slots[o->a]) < signed_word(r->slots[o->b]) ?
	    smlm_branch_from(r->at, smlm_trailing_unit(o)) : end;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_jeqi(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	r->at = r->slots[o->a] == o->b ?
	    smlm_branch_from(r->at, smlm_trailing_unit(o)) : end;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_jlti(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	r->at = signed_word(r->slots[o->a]) < signed_word(o->b) ?
	    smlm_branch_from(r->at, smlm_trailing_unit(o)) : end;
	return (SMLM_STEP_GO_ON);
}

/*
 * SEXT, ZEXT A,n: A becomes its low n bits, extended by bit n - 1 or by
 * zeros; admission keeps n from 1 to 31.  The sign extension flips bit
 * n - 1 and subtracts it back, modulo 2^32.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sext(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint32_t low, sign;

	low = r->slots[o->a] & ((1u << o->b) - 1u);
	sign = 1u << (o->b - 1u);
	r->slots[o->a] = (low ^ sign) - sign;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_zext(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] &= (1u << o->b) - 1u;
	return (SMLM_STEP_GO_ON);
}

/*
 * FITS, FITU A,n: write nothing, and fault with Overflow unless A read
 * signed lies from -2^(n-1) to 2^(n-1) - 1 (only 0 for n = 0), or A read
 * unsigned lies below 2^n; admission keeps n from 0 to 31.  FITS moves the
 * signed range onto 0 to 2^n - 1 by adding half of 2^n, modulo 2^32; a word
 * outside the range lands at 2^n or above.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fits(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint32_t half;

	half = (1u << o->b) >> 1;
	if (r->slots[o->a] + half >= 1u << o->b)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fitu(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	if (r->slots[o->a] >= 1u << o->b)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	return (SMLM_STEP_GO_ON);
}

/*
 * LIH A,k: the high half of A becomes k and the low half stays.  A half
 * of a word is the width of the trailing unit that carries k.
 */
static_assert(2 * 8 * SMLM_ISA_TRAILING_UNIT_BYTES == SMLM_ISA_SLOT_BITS,
    "LIH: a trailing unit is half a word");
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_lih(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	constexpr uint32_t bits = 8 * SMLM_ISA_TRAILING_UNIT_BYTES;

	r->slots[o->a] = (smlm_trailing_unit(o) << bits) |
	    (r->slots[o->a] & ((1u << bits) - 1u));
	return (SMLM_STEP_GO_ON);
}

/*
 * The second forms: a 64-bit value is the
 * two slots from the one an operand names, low word first, which admission
 * keeps inside the frame.  Each meaning reads every source, pairs and the
 * count of a shift, into locals before it writes A, so operands that
 * overlap in part give the result of reading every source first.  A 32-bit
 * core computes a 64-bit product or quotient with the compiler's run-time
 * library; the result is the same on every build.
 */

/* The 64-bit value in slots i and i + 1, low word first. */
[[gnu::always_inline]] static inline uint64_t
pair_at(const uint32_t *slots, uint32_t i)
{
	return (((uint64_t)slots[i + 1] << 32) | slots[i]);
}

/* Slots i and i + 1 become the words of v, low word first. */
[[gnu::always_inline]] static inline void
set_pair(uint32_t *slots, uint32_t i, uint64_t v)
{
	slots[i] = (uint32_t)v;
	slots[i + 1] = (uint32_t)(v >> 32);
}

/*
 * The pair v read as a two's complement integer, with no conversion that C
 * leaves to the implementation.
 */
[[gnu::always_inline]] static inline int64_t
signed_pair(uint64_t v)
{
	return (v <= INT64_MAX ? (int64_t)v :
	    (int64_t)(v - (uint64_t)INT64_MAX - 1u) + INT64_MIN);
}

/*
 * v shifted right arithmetically by n, 0 to 63: the bits shifted in are
 * copies of bit 63.
 */
[[gnu::always_inline]] static inline uint64_t
shift_arithmetic_pair(uint64_t v, uint32_t n)
{
	return ((uint64_t)(signed_pair(v) >> n));
}

/* ADD64, SUB64, MUL64 A,B: A becomes A op B, modulo 2^64. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_add64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, pair_at(r->slots, o->a) + pair_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sub64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, pair_at(r->slots, o->a) - pair_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_mul64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, pair_at(r->slots, o->a) * pair_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

/*
 * ADDO64, SUBO64, MULO64 A,B: the exact result of A and B read signed;
 * Overflow when it lies outside the signed range of 64 bits.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_addo64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int64_t result;

	if (ckd_add(&result, signed_pair(pair_at(r->slots, o->a)),
	    signed_pair(pair_at(r->slots, o->b))))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	set_pair(r->slots, o->a, (uint64_t)result);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_subo64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int64_t result;

	if (ckd_sub(&result, signed_pair(pair_at(r->slots, o->a)),
	    signed_pair(pair_at(r->slots, o->b))))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	set_pair(r->slots, o->a, (uint64_t)result);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_mulo64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int64_t result;

	if (ckd_mul(&result, signed_pair(pair_at(r->slots, o->a)),
	    signed_pair(pair_at(r->slots, o->b))))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	set_pair(r->slots, o->a, (uint64_t)result);
	return (SMLM_STEP_GO_ON);
}

/*
 * What the floor of s / t leaves of s, which has the sign of t, not 0.  Out of
 * line: a core without a division of pairs calls a routine for it, and with t
 * kept across that call in the loop the hot steps lose a register.
 */
[[gnu::noinline]] static int64_t
floored_rest(int64_t s, int64_t t)
{
	const int64_t m = t == -1 ? 0 : s % t;

	return (m != 0 && (m < 0) != (t < 0) ? m + t : m);
}

/*
 * QUOT64, REM64, DIV64, MOD64 A,B: as QUOT, REM, DIV and MOD on words, on
 * A and B read signed.  DivideByZero when B is 0; QUOT64 and DIV64 of the
 * minimum by -1 are Overflow, REM64 and MOD64 of it 0, which C leaves
 * undefined, so it is not computed.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_quot64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int64_t s, t;

	s = signed_pair(pair_at(r->slots, o->a));
	t = signed_pair(pair_at(r->slots, o->b));
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	if (s == INT64_MIN && t == -1)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	set_pair(r->slots, o->a, (uint64_t)(s / t));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_rem64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int64_t s, t;

	s = signed_pair(pair_at(r->slots, o->a));
	t = signed_pair(pair_at(r->slots, o->b));
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	set_pair(r->slots, o->a, (t == -1) ? 0 : (uint64_t)(s % t));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_div64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int64_t s, t, q;

	s = signed_pair(pair_at(r->slots, o->a));
	t = signed_pair(pair_at(r->slots, o->b));
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	if (s == INT64_MIN && t == -1)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	q = s / t;
	if (s % t != 0 && (s % t < 0) != (t < 0))
		q--;
	set_pair(r->slots, o->a, (uint64_t)q);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_mod64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	int64_t s, t;

	s = signed_pair(pair_at(r->slots, o->a));
	t = signed_pair(pair_at(r->slots, o->b));
	if (t == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	set_pair(r->slots, o->a, (uint64_t)floored_rest(s, t));
	return (SMLM_STEP_GO_ON);
}

/*
 * DIVU64, REMU64 A,B: the quotient and the remainder of A and B read
 * unsigned; DivideByZero when B is 0.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_divu64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t u, y;

	u = pair_at(r->slots, o->a);
	y = pair_at(r->slots, o->b);
	if (y == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	set_pair(r->slots, o->a, u / y);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_remu64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t u, y;

	u = pair_at(r->slots, o->a);
	y = pair_at(r->slots, o->b);
	if (y == 0)
		return (fault(r, SMLM_ISA_FAULT_DIVIDE_BY_ZERO));
	set_pair(r->slots, o->a, u % y);
	return (SMLM_STEP_GO_ON);
}

/* SHL64, SHR64, SAR64 A,n: admission keeps the immediate n from 0 to 63. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shl64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, pair_at(r->slots, o->a) << o->b);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shr64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, pair_at(r->slots, o->a) >> o->b);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sar64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a,
	    shift_arithmetic_pair(pair_at(r->slots, o->a), o->b));
	return (SMLM_STEP_GO_ON);
}

/*
 * SHLV64, SHRV64, SARV64 A,B: the pair A shifted by the u32 count in slot
 * B, which may be a slot of A's pair.  A count of 64 or more shifts every
 * bit out: 0, or for SARV64 copies of the sign bit, which is the arithmetic
 * shift by 63.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shlv64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t v;
	uint32_t n;

	v = pair_at(r->slots, o->a);
	n = r->slots[o->b];
	set_pair(r->slots, o->a, n < 64 ? v << n : 0);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_shrv64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t v;
	uint32_t n;

	v = pair_at(r->slots, o->a);
	n = r->slots[o->b];
	set_pair(r->slots, o->a, n < 64 ? v >> n : 0);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sarv64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t v;
	uint32_t n;

	v = pair_at(r->slots, o->a);
	n = r->slots[o->b];
	set_pair(r->slots, o->a, shift_arithmetic_pair(v, n < 64 ? n : 63));
	return (SMLM_STEP_GO_ON);
}

/*
 * EQ64, LT64, LTU64 A,B: the first slot of A becomes 1 if the pair A equals
 * or is below the pair B, read signed or unsigned, otherwise 0; the second
 * slot of A stays.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_eq64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] =
	    pair_at(r->slots, o->a) == pair_at(r->slots, o->b) ? 1 : 0;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_lt64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = signed_pair(pair_at(r->slots, o->a)) <
	    signed_pair(pair_at(r->slots, o->b)) ? 1 : 0;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ltu64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] =
	    pair_at(r->slots, o->a) < pair_at(r->slots, o->b) ? 1 : 0;
	return (SMLM_STEP_GO_ON);
}

/*
 * FITS64, FITU64 A,n: as FITS and FITU on the pair A; admission keeps n
 * from 0 to 63.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fits64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t half;

	half = (UINT64_C(1) << o->b) >> 1;
	if (pair_at(r->slots, o->a) + half >= UINT64_C(1) << o->b)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fitu64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	if (pair_at(r->slots, o->a) >= UINT64_C(1) << o->b)
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	return (SMLM_STEP_GO_ON);
}

/*
 * REV, REV64 A,n: the low n bytes of A, a word or a pair, in reverse order,
 * zeros above them; admission keeps n from 2 to the bytes of A.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_rev(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = (uint32_t)reverse_bytes(r->slots[o->a], o->b);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_rev64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, reverse_bytes(pair_at(r->slots, o->a), o->b));
	return (SMLM_STEP_GO_ON);
}

/*
 * Floating point: an f32 is the
 * pattern in one slot, a real the pattern in the pair from its slot.  An
 * arithmetic step computes in its declared type, rounded once (contraction
 * off, the evaluation method asserted below; a square root is the builtin,
 * which -fno-math-errno makes the core's instruction where the core has the
 * format in hardware), and
 * then makes a NaN result the canonical NaN of spec/isa by one integer test
 * of its pattern, so no core's or helper's NaN pattern shows.  A pattern
 * moves between a slot and a C float through a union, which keeps every
 * bit; nothing else here holds a float.  Each meaning reads its operands
 * into locals before it writes A, as the integer steps do.
 *
 * Seeded faults show that the float vectors catch a broken step.
 * SMLM_STEPS_SEED_NAN_TEST drops the NaN test, so a
 * NaN result keeps the pattern the core gives it; the compiler's
 * differential test runs its float programs on a runner built with it.
 * Compiled only into the 32-bit x86 test build, which shows that its float
 * vectors catch the x87:
 * SMLM_STEPS_SEED_X87 drops the assertions below, so a build for the x87
 * compiles and rounds a real sum twice, and SMLM_STEPS_SEED_CAST converts
 * a u64 to an f32 with C's conversion in place of the runtime's routine.
 */
#if !defined(SMLM_STEPS_SEED_X87)
static_assert(__FLT_EVAL_METHOD__ == 0,
    "float steps: each operation must be evaluated in its declared type");
/*
 * On 32-bit x86 the evaluation method is 0 for a build with SSE but without
 * SSE2, whose real arithmetic is still the x87's and rounds twice; the
 * build's flags are -msse2 -mfpmath=sse (runtime/CMakeLists.txt).
 */
#if defined(__i386__) && !defined(__SSE2_MATH__)
#error "float steps: 32-bit x86 must compute both formats with SSE2"
#endif
#endif
static_assert(sizeof(float) == 4 && sizeof(double) == 8,
    "float steps: f32 and real are binary32 and binary64");

typedef union {
	uint32_t	bits;
	float		value;
} smlm_f32_t;

typedef union {
	uint64_t	bits;
	double		value;
} smlm_f64_t;

/* The f32 in slot i. */
[[gnu::always_inline]] static inline float
f32_at(const uint32_t *slots, uint32_t i)
{
	return ((smlm_f32_t){ .bits = slots[i] }.value);
}

/* The real in slots i and i + 1. */
[[gnu::always_inline]] static inline double
f64_at(const uint32_t *slots, uint32_t i)
{
	return ((smlm_f64_t){ .bits = pair_at(slots, i) }.value);
}

/*
 * Slot i becomes the f32 pattern bits, the canonical NaN if bits is a NaN:
 * the one NaN test of every f32 result, which a step computing with
 * integers gives as a pattern and set_f32 as a float.
 */
[[gnu::always_inline]] static inline void
set_f32_bits(uint32_t *slots, uint32_t i, uint32_t bits)
{
#if defined(SMLM_STEPS_SEED_NAN_TEST)
	slots[i] = bits;
#else
	slots[i] = (bits & 0x7FFFFFFFu) > 0x7F800000u ?
	    SMLM_ISA_CANONICAL_NAN_F32 : bits;
#endif
}

/* Slot i becomes the pattern of x, the canonical NaN if x is a NaN. */
[[gnu::always_inline]] static inline void
set_f32(uint32_t *slots, uint32_t i, float x)
{
	set_f32_bits(slots, i, ((smlm_f32_t){ .value = x }).bits);
}

/* Slots i and i + 1 become the real pattern bits, canonical if a NaN. */
[[gnu::always_inline]] static inline void
set_f64_bits(uint32_t *slots, uint32_t i, uint64_t bits)
{
#if defined(SMLM_STEPS_SEED_NAN_TEST)
	set_pair(slots, i, bits);
#else
	set_pair(slots, i, (bits & UINT64_C(0x7FFFFFFFFFFFFFFF)) >
	    UINT64_C(0x7FF0000000000000) ?
	    (uint64_t)SMLM_ISA_CANONICAL_NAN_REAL_HIGH << 32 : bits);
#endif
}

/* Slots i and i + 1 become the pattern of x, canonical if x is a NaN. */
[[gnu::always_inline]] static inline void
set_f64(uint32_t *slots, uint32_t i, double x)
{
	set_f64_bits(slots, i, ((smlm_f64_t){ .value = x }).bits);
}

/* FADD, FSUB, FMUL, FDIV A,B: A becomes A op B, rounded once. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fadd(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f32(r->slots, o->a, f32_at(r->slots, o->a) + f32_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fsub(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f32(r->slots, o->a, f32_at(r->slots, o->a) - f32_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fmul(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f32(r->slots, o->a, f32_at(r->slots, o->a) * f32_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fdiv(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f32(r->slots, o->a, f32_at(r->slots, o->a) / f32_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

/* FSQRT A,B: A becomes the square root of B, rounded once. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fsqrt(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
#ifdef SMLM_NO_FPU
	set_f32_bits(r->slots, o->a, smlm_soft_sqrt32(r->slots[o->b]));
#else
	set_f32(r->slots, o->a, __builtin_sqrtf(f32_at(r->slots, o->b)));
#endif
	return (SMLM_STEP_GO_ON);
}

/*
 * FEQ, FLT, FLE A,B: A becomes 1 if A equals, is below, or is at most B,
 * otherwise 0.  C's comparisons are IEEE 754's: -0 equals +0, and a NaN
 * operand makes each false.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_feq(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = f32_at(r->slots, o->a) == f32_at(r->slots, o->b);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_flt(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = f32_at(r->slots, o->a) < f32_at(r->slots, o->b);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fle(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = f32_at(r->slots, o->a) <= f32_at(r->slots, o->b);
	return (SMLM_STEP_GO_ON);
}

/* FADD64, FSUB64, FMUL64, FDIV64 A,B: as FADD to FDIV on reals. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fadd64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f64(r->slots, o->a, f64_at(r->slots, o->a) + f64_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fsub64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f64(r->slots, o->a, f64_at(r->slots, o->a) - f64_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fmul64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f64(r->slots, o->a, f64_at(r->slots, o->a) * f64_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fdiv64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f64(r->slots, o->a, f64_at(r->slots, o->a) / f64_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

/* FSQRT64 A,B: the pair A becomes the square root of the pair B. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fsqrt64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
#if defined(SMLM_NO_FPU) || defined(SMLM_NO_FPU_DP)
	set_f64_bits(r->slots, o->a, smlm_soft_sqrt64(pair_at(r->slots, o->b)));
#else
	set_f64(r->slots, o->a, __builtin_sqrt(f64_at(r->slots, o->b)));
#endif
	return (SMLM_STEP_GO_ON);
}

/*
 * FEQ64, FLT64, FLE64 A,B: as FEQ to FLE on reals; the result goes into
 * the first slot of A and the second stays.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_feq64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = f64_at(r->slots, o->a) == f64_at(r->slots, o->b);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_flt64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = f64_at(r->slots, o->a) < f64_at(r->slots, o->b);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_fle64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = f64_at(r->slots, o->a) <= f64_at(r->slots, o->b);
	return (SMLM_STEP_GO_ON);
}

/*
 * Conversions into a float.  Between the formats and from an i32, C's
 * conversion is IEEE 754's on these binary formats, rounded once in the
 * port's round-to-nearest environment, as the
 * arithmetic is; a NaN from F2D or D2F is made canonical like any result,
 * and a conversion from an i32 gives no NaN, so its pattern is stored as
 * it is.  From a 64-bit integer the result is the runtime's own integer
 * routine below, never a C conversion: a 32-bit core calls a helper for
 * that, and 32-bit x86 uses the x87, whose precision control rounds twice.
 * B is read into a local before A is written.
 */

/* The number of significant bits of n: 0 for 0, else 1 to 64. */
[[gnu::always_inline]] static inline unsigned
bit_length(uint64_t n)
{
	unsigned length;

	length = 0;
	for (unsigned step = 32; step != 0; step >>= 1) {
		if ((n >> step) != 0) {
			n >>= step;
			length += step;
		}
	}
	return (length + (unsigned)n);
}

/*
 * The pattern of the integer of sign negative and magnitude n, rounded
 * once, to nearest with ties to even, into the binary format whose
 * significand has p bits (implicit bit included), whose exponent bias is
 * bias and whose pattern has width bits.  The kept bits t (p of them)
 * round up when the dropped remainder is above half the weight of t's
 * last bit, and at exactly half when t is odd.  The pattern is then
 * below, the biased exponent of n's leading bit less one, shifted above
 * the fraction bits, plus t: t's own leading bit adds the one back, so a
 * carry out of t steps the exponent.  n is below 2^64, far inside either
 * format's range, so the result is never subnormal or infinite.  0 is
 * +0.
 */
[[gnu::always_inline]] static inline uint64_t
float_of_integer(bool negative, uint64_t n, unsigned p, unsigned bias,
    unsigned width)
{
	unsigned length, drop, below;
	uint64_t t, rest, half;

	if (n == 0)
		return (0);
	length = bit_length(n);
	if (length <= p)
		t = n << (p - length);
	else {
		drop = length - p;
		t = n >> drop;
		rest = n & ((UINT64_C(1) << drop) - 1u);
		half = UINT64_C(1) << (drop - 1u);
		t += rest > half || (rest == half && (t & 1u) != 0);
	}
	below = bias + length - 2u;
	return (((uint64_t)negative << (width - 1u)) +
	    ((uint64_t)below << (p - 1u)) + t);
}

static_assert(FLT_RADIX == 2 && FLT_MANT_DIG == 24 && FLT_MAX_EXP == 128 &&
    DBL_MANT_DIG == 53 && DBL_MAX_EXP == 1024,
    "float steps: f32 and real are binary32 and binary64");

/* float_of_integer into f32 and into real. */
[[gnu::always_inline]] static inline uint32_t
f32_of_integer(bool negative, uint64_t n)
{
	return ((uint32_t)float_of_integer(negative, n, FLT_MANT_DIG,
	    FLT_MAX_EXP - 1, 32));
}

[[gnu::always_inline]] static inline uint64_t
f64_of_integer(bool negative, uint64_t n)
{
	return (float_of_integer(negative, n, DBL_MANT_DIG, DBL_MAX_EXP - 1,
	    64));
}

/* The magnitude of the i64 v, which is negative if v > INT64_MAX. */
[[gnu::always_inline]] static inline uint64_t
i64_magnitude(uint64_t v)
{
	return (v > INT64_MAX ? 0u - v : v);
}

/* F2D A,B: the pair A becomes the f32 B as a real, exactly. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2d(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f64(r->slots, o->a, (double)f32_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

/* D2F A,B: A becomes the real in the pair B rounded once to f32. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2f(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_f32(r->slots, o->a, (float)f64_at(r->slots, o->b));
	return (SMLM_STEP_GO_ON);
}

/* I2F, I2D A,B: A becomes the i32 B, rounded once to f32 or exact. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_i2f(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	r->slots[o->a] = ((smlm_f32_t){
	    .value = (float)signed_word(r->slots[o->b]) }).bits;
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_i2d(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, ((smlm_f64_t){
	    .value = (double)signed_word(r->slots[o->b]) }).bits);
	return (SMLM_STEP_GO_ON);
}

/* L2F, L2D A,B: A becomes the i64 in the pair B rounded once. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_l2f(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t v;

	v = pair_at(r->slots, o->b);
	r->slots[o->a] = f32_of_integer(v > INT64_MAX, i64_magnitude(v));
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_l2d(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	uint64_t v;

	v = pair_at(r->slots, o->b);
	set_pair(r->slots, o->a, f64_of_integer(v > INT64_MAX, i64_magnitude(v)));
	return (SMLM_STEP_GO_ON);
}

/* UL2F, UL2D A,B: A becomes the u64 in the pair B rounded once. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ul2f(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
#if defined(SMLM_STEPS_SEED_CAST)
	r->slots[o->a] = ((smlm_f32_t){
	    .value = (float)pair_at(r->slots, o->b) }).bits;
#else
	r->slots[o->a] = f32_of_integer(false, pair_at(r->slots, o->b));
#endif
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_ul2d(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, f64_of_integer(false, pair_at(r->slots, o->b)));
	return (SMLM_STEP_GO_ON);
}

/*
 * Conversions to an integer.  A NaN, an infinity or a value whose rounding
 * lies outside the integer type is Overflow, and A is not written.  The
 * range is tested before any C conversion, since C leaves the conversion of
 * a float outside the range undefined, and a NaN fails every range test,
 * as every comparison with it is false.  To an i32 the step truncates with
 * C's conversion, inside the range, and then steps the truncated t by one
 * where the rounding asks it: the fraction x - t is exact in x's format (t
 * is x itself once x has no fraction), so no rounding mode enters.  To an
 * i64 the result is the runtime's own integer routine, i64_of_float, never
 * a C conversion, for the reasons the conversions from a 64-bit integer
 * give above.
 */
typedef enum smlm_rounding {
	SMLM_ROUND_FLOOR = 1,
	SMLM_ROUND_CEILING,
	SMLM_ROUND_TRUNCATE,
	SMLM_ROUND_NEAREST,
} smlm_rounding_t;

/*
 * x rounded, from t, x truncated toward zero, and the fraction x - t
 * (below 1 in magnitude) as its sign (-1, 0 or 1) and the comparison of its
 * magnitude with one half (-1 below, 0 at, 1 above).  Floor steps a
 * negative fraction down and ceiling a positive one up; to nearest steps
 * past one half, and at one half when t is odd, so a tie goes to the even
 * neighbor.  The caller's range test keeps the result inside i32.
 */
[[gnu::always_inline]] static inline int32_t
rounded_i32(smlm_rounding_t rounding, int32_t t, int sign, int against_half)
{
	switch (rounding) {
	case SMLM_ROUND_FLOOR:
		return (sign < 0 ? t - 1 : t);
	case SMLM_ROUND_CEILING:
		return (sign > 0 ? t + 1 : t);
	case SMLM_ROUND_TRUNCATE:
		return (t);
	case SMLM_ROUND_NEAREST:
		break;
	}
	if (against_half > 0 || (against_half == 0 && (t & 1) != 0))
		return (t + sign);
	return (t);
}

/*
 * The magnitude of a fraction compared with one half: -1 below, 0 at, 1
 * above.  The comparisons are exact in the fraction's own format.
 */
[[gnu::always_inline]] static inline int
f32_against_half(float fraction)
{
	return ((fraction > 0.5f || fraction < -0.5f) -
	    (fraction < 0.5f && fraction > -0.5f));
}

[[gnu::always_inline]] static inline int
f64_against_half(double fraction)
{
	return ((fraction > 0.5 || fraction < -0.5) -
	    (fraction < 0.5 && fraction > -0.5));
}

/*
 * An f32 to an i32.  An f32 of magnitude 2^23 or more has no fraction, and
 * no f32 lies between 2^31 - 128 and 2^31 or between -2^31 - 256 and -2^31,
 * so under every rounding the result fits exactly when -2^31 <= x < 2^31.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
i32_of_f32(smlm_hot_t *r, const smlm_operands_t *o, smlm_rounding_t rounding)
{
	float x, fraction;
	int32_t t;

	x = f32_at(r->slots, o->b);
	if (!(x >= -0x1p31f && x < 0x1p31f))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	t = (int32_t)x;
	fraction = x - (float)t;
	r->slots[o->a] = (uint32_t)rounded_i32(rounding, t,
	    (fraction > 0.0f) - (fraction < 0.0f), f32_against_half(fraction));
	return (SMLM_STEP_GO_ON);
}

/*
 * Whether the real x rounds to a value inside i32: x itself bounded by the
 * reals that round to the range's ends, each exact in binary64.
 */
[[gnu::always_inline]] static inline bool
f64_fits_i32(double x, smlm_rounding_t rounding)
{
	switch (rounding) {
	case SMLM_ROUND_FLOOR:
		return (x >= -0x1p31 && x < 0x1p31);
	case SMLM_ROUND_CEILING:
		return (x > -0x1p31 - 1.0 && x <= 0x1p31 - 1.0);
	case SMLM_ROUND_TRUNCATE:
		return (x > -0x1p31 - 1.0 && x < 0x1p31);
	case SMLM_ROUND_NEAREST:
		break;
	}
	return (x >= -0x1p31 - 0.5 && x < 0x1p31 - 0.5);
}

/* A real to an i32: every range keeps x's truncation inside i32. */
[[gnu::always_inline]] static inline smlm_step_next_t
i32_of_f64(smlm_hot_t *r, const smlm_operands_t *o, smlm_rounding_t rounding)
{
	double x, fraction;
	int32_t t;

	x = f64_at(r->slots, o->b);
	if (!f64_fits_i32(x, rounding))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	t = (int32_t)x;
	fraction = x - (double)t;
	r->slots[o->a] = (uint32_t)rounded_i32(rounding, t,
	    (fraction > 0.0) - (fraction < 0.0), f64_against_half(fraction));
	return (SMLM_STEP_GO_ON);
}

/*
 * Whether rounding takes a number of sign negative past its truncated
 * magnitude t, given the dropped fraction rest and the weight half of one
 * half in the same units: floor for a negative number with a fraction,
 * ceiling for a positive one; to nearest past one half, and at one half
 * when odd says t is odd.
 */
[[gnu::always_inline]] static inline bool
magnitude_up(smlm_rounding_t rounding, bool negative, uint64_t rest,
    uint64_t half, bool odd)
{
	switch (rounding) {
	case SMLM_ROUND_FLOOR:
		return (negative && rest != 0);
	case SMLM_ROUND_CEILING:
		return (!negative && rest != 0);
	case SMLM_ROUND_TRUNCATE:
		return (false);
	case SMLM_ROUND_NEAREST:
		break;
	}
	return (rest > half || (rest == half && odd));
}

/*
 * The float of pattern bits, in the binary format whose significand has p
 * bits (implicit bit included), whose exponent bias is bias and whose
 * pattern has width bits, rounded to an integer: true with the i64's
 * pattern in *out when it fits i64, false for a NaN, an infinity or a value
 * outside i64.  The number is m * 2^e, m the significand as an integer;
 * with e >= 0 it has no fraction, and its magnitude is 2^64 or more, outside
 * i64, once e + p passes 64.  With e < 0 the fraction is the low -e bits of
 * m; past 63 bits every m (below 2^p) is all fraction and below one half,
 * as it is at 63, so the shift stops there: a shift by 64 or more is
 * undefined in C, and p < 63 keeps m below one half of 2^63.  The magnitude
 * t then steps up
 * by one where the rounding asks it, and must not pass 2^63 - 1, or 2^63
 * for a negative number.
 */
static_assert(FLT_MANT_DIG < 63 && DBL_MANT_DIG < 63,
    "i64_of_float: a fraction shifted out by 63 bits is below one half");

[[gnu::always_inline]] static inline bool
i64_of_float(uint64_t bits, unsigned p, unsigned bias, unsigned width,
    smlm_rounding_t rounding, uint64_t *out)
{
	unsigned top, field, shift;
	bool negative;
	uint64_t m, t, rest, half;
	int e;

	top = (1u << (width - p)) - 1u;
	negative = (bits >> (width - 1u)) != 0;
	field = (unsigned)(bits >> (p - 1u)) & top;
	m = bits & ((UINT64_C(1) << (p - 1u)) - 1u);
	if (field == top)
		return (false);
	if (field == 0)
		e = 1 - (int)bias - (int)(p - 1u);
	else {
		m |= UINT64_C(1) << (p - 1u);
		e = (int)field - (int)bias - (int)(p - 1u);
	}
	if (e >= 0) {
		if ((unsigned)e + p > 64u)
			return (false);
		t = m << e;
		rest = 0;
		half = 1;
	} else {
		shift = (unsigned)-e < 63u ? (unsigned)-e : 63u;
		t = m >> shift;
		rest = m & ((UINT64_C(1) << shift) - 1u);
		half = UINT64_C(1) << (shift - 1u);
	}
	t += magnitude_up(rounding, negative, rest, half, (t & 1u) != 0);
	if (t > (negative ? UINT64_C(1) << 63 : (uint64_t)INT64_MAX))
		return (false);
	*out = negative ? 0u - t : t;
	return (true);
}

/* An f32 and a real to an i64, by i64_of_float. */
[[gnu::always_inline]] static inline smlm_step_next_t
i64_of_f32(smlm_hot_t *r, const smlm_operands_t *o, smlm_rounding_t rounding)
{
	uint64_t v;

	if (!i64_of_float(r->slots[o->b], FLT_MANT_DIG, FLT_MAX_EXP - 1, 32,
	    rounding, &v))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	set_pair(r->slots, o->a, v);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
i64_of_f64(smlm_hot_t *r, const smlm_operands_t *o, smlm_rounding_t rounding)
{
	uint64_t v;

	if (!i64_of_float(pair_at(r->slots, o->b), DBL_MANT_DIG,
	    DBL_MAX_EXP - 1, 64, rounding, &v))
		return (fault(r, SMLM_ISA_FAULT_OVERFLOW));
	set_pair(r->slots, o->a, v);
	return (SMLM_STEP_GO_ON);
}

/*
 * F2IM, F2IP, F2IZ, F2IN; D2I*; F2L*; D2L* A,B: A becomes the f32 or real B
 * rounded to an i32 or an i64, toward minus infinity (M), toward plus
 * infinity (P), toward zero (Z) or to nearest with ties to even (N).
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2im(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f32(r, o, SMLM_ROUND_FLOOR));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2ip(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f32(r, o, SMLM_ROUND_CEILING));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2iz(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f32(r, o, SMLM_ROUND_TRUNCATE));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2in(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f32(r, o, SMLM_ROUND_NEAREST));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2im(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f64(r, o, SMLM_ROUND_FLOOR));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2ip(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f64(r, o, SMLM_ROUND_CEILING));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2iz(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f64(r, o, SMLM_ROUND_TRUNCATE));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2in(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i32_of_f64(r, o, SMLM_ROUND_NEAREST));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2lm(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f32(r, o, SMLM_ROUND_FLOOR));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2lp(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f32(r, o, SMLM_ROUND_CEILING));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2lz(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f32(r, o, SMLM_ROUND_TRUNCATE));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_f2ln(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f32(r, o, SMLM_ROUND_NEAREST));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2lm(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f64(r, o, SMLM_ROUND_FLOOR));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2lp(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f64(r, o, SMLM_ROUND_CEILING));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2lz(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f64(r, o, SMLM_ROUND_TRUNCATE));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_d2ln(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (i64_of_f64(r, o, SMLM_ROUND_NEAREST));
}

/*
 * Rounding to an integral value is the runtime's own integer routine on the
 * pattern, as the conversions to an i64 are: the runtime links no C math
 * library, so C's floor and its siblings are not offered.
 *
 * The float of pattern bits, in the binary format whose significand has p
 * bits (implicit bit included), whose exponent bias is bias and whose
 * pattern has width bits, rounded to an integral value of that format.  A
 * pattern whose exponent field is bias + p - 1 or more holds no fraction
 * (an infinity and a NaN among them, which the caller's NaN test makes
 * canonical), and is the result as it is.  Otherwise the magnitude splits
 * into the pattern of its integer part and the dropped fraction rest, and
 * unit, the increment of the pattern worth 1 at this exponent, is added
 * back where the rounding steps the magnitude up, a carry stepping the
 * exponent.  From 1 up, the fraction is the pattern's bits below unit, and
 * half the unit is one half.  Below 1 the integer part is 0, which is even,
 * and rest is the whole magnitude, compared with the pattern of one half,
 * as patterns order as the values they hold; unit is then the pattern of 1.
 * The sign bit is kept, so a zero result has the operand's sign.  Whether
 * the integer part is odd is its units bit; between 1 and 2 that bit is the
 * exponent field's lowest, which the odd bias sets, as 1 is odd.
 */
static_assert((FLT_MAX_EXP - 1) % 2 == 1 && (DBL_MAX_EXP - 1) % 2 == 1,
    "integral_of_float: the exponent field of 1 must be odd");

[[gnu::always_inline]] static inline uint64_t
integral_of_float(uint64_t bits, unsigned p, unsigned bias, unsigned width,
    smlm_rounding_t rounding)
{
	uint64_t sign, magnitude, unit, half, rest;
	unsigned field;

	sign = UINT64_C(1) << (width - 1u);
	magnitude = bits & (sign - 1u);
	field = (unsigned)(magnitude >> (p - 1u));
	if (field >= bias + p - 1u)
		return (bits);
	if (field >= bias) {
		unit = UINT64_C(1) << (bias + p - 1u - field);
		half = unit >> 1;
		rest = magnitude & (unit - 1u);
	} else {
		unit = (uint64_t)bias << (p - 1u);
		half = (uint64_t)(bias - 1u) << (p - 1u);
		rest = magnitude;
	}
	magnitude -= rest;
	if (magnitude_up(rounding, (bits & sign) != 0, rest, half,
	    (magnitude & unit) != 0))
		magnitude += unit;
	return ((bits & sign) | magnitude);
}

/* An f32 and a real rounded to an integral value, by integral_of_float. */
[[gnu::always_inline]] static inline smlm_step_next_t
integral_f32(smlm_hot_t *r, const smlm_operands_t *o, smlm_rounding_t rounding)
{
	uint64_t bits;

	bits = integral_of_float(r->slots[o->b], FLT_MANT_DIG, FLT_MAX_EXP - 1,
	    32, rounding);
	set_f32_bits(r->slots, o->a, (uint32_t)bits);
	return (SMLM_STEP_GO_ON);
}

[[gnu::always_inline]] static inline smlm_step_next_t
integral_f64(smlm_hot_t *r, const smlm_operands_t *o, smlm_rounding_t rounding)
{
	uint64_t bits;

	bits = integral_of_float(pair_at(r->slots, o->b), DBL_MANT_DIG,
	    DBL_MAX_EXP - 1, 64, rounding);
	set_f64_bits(r->slots, o->a, bits);
	return (SMLM_STEP_GO_ON);
}

/*
 * FRIM, FRIP, FRIZ, FRIN; FRI*64 A,B: A becomes the f32 or real B
 * rounded to an integral value of its format, toward minus infinity (M),
 * toward plus infinity (P), toward zero (Z) or to nearest with ties to even
 * (N).
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_frim(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f32(r, o, SMLM_ROUND_FLOOR));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_frip(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f32(r, o, SMLM_ROUND_CEILING));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_friz(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f32(r, o, SMLM_ROUND_TRUNCATE));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_frin(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f32(r, o, SMLM_ROUND_NEAREST));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_frim64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f64(r, o, SMLM_ROUND_FLOOR));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_frip64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f64(r, o, SMLM_ROUND_CEILING));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_friz64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f64(r, o, SMLM_ROUND_TRUNCATE));
}

[[gnu::always_inline]] static inline smlm_step_next_t
meaning_frin64(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (integral_f64(r, o, SMLM_ROUND_NEAREST));
}

/*
 * The steps that reach another process.  What each does is a function of its
 * own, never inlined and handed no hot state, so that the one function of the
 * switch and goto strategies keeps its registers for the common steps.
 */

/* SELF A: the pair from A becomes the address of the process. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_self(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	const smlm_process_t *process = r->call->process;

	smlm_peers_self(process->peers, process->slot, &r->slots[o->a]);
	return (SMLM_STEP_GO_ON);
}

/*
 * WHEREIS A,B: the three slots from A become 1 and the address of the live
 * process of the service that B names, or zeros.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_whereis(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	smlm_peers_whereis(r->call->process->peers, r->slots[o->b],
	    &r->slots[o->a]);
	return (SMLM_STEP_GO_ON);
}

/*
 * A step of the send by the instruction at pc of the message at message, to the
 * service that *a names, or to the process whose address the two words at a
 * hold, with its outcome in *a.  Whichever it is, each step finds it anew.
 */
[[gnu::noinline]] static smlm_sending_t
send_from(const smlm_process_t *process, bool service, uint32_t pc,
    uint32_t descriptor, const uint32_t *message, uint32_t *a)
{
	const smlm_peers_t *peers = process->peers;

	return (smlm_peers_send(peers, service ?
	    smlm_peer_of_service(peers, a[0]) : smlm_peer_at(peers, a[0], a[1]),
	    process->objects, pc, descriptor, message, a));
}

/*
 * What a step of a send or a reply does by what that came to.  One whose walk
 * goes on leaves the PC at the instruction, whose next step goes on with it.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
end_sending(smlm_hot_t *r, smlm_sending_t how, const uint8_t *end)
{
	switch (how) {
	case SMLM_SENDING_DONE:
		r->at = end;
		return (SMLM_STEP_GO_ON);
	case SMLM_SENDING_GOES_ON:
		return (SMLM_STEP_GO_ON);
	case SMLM_SENDING_BAD_MESSAGE:
		break;
	}
	return (fault(r, SMLM_ISA_FAULT_BAD_MESSAGE));
}

/* SEND and SENDS. */
[[gnu::always_inline]] static inline smlm_step_next_t
send_step(smlm_hot_t *r, const smlm_operands_t *o, const uint8_t *end,
    bool service)
{
	return (end_sending(r, send_from(r->call->process, service,
	    pc_of(r, r->at), smlm_trailing_unit(o), &r->slots[o->b],
	    &r->slots[o->a]), end));
}

/* SEND A,B,d: A becomes the outcome of a send to the address in A and A + 1. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_send(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (send_step(r, o, end, false));
}

/* SENDS A,B,d: A becomes the outcome of a send to the service that A names. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sends(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (send_step(r, o, end, true));
}

/*
 * What the step of a receive did, beside its answer to the dispatch: the fault,
 * with SMLM_STEP_ENDED, and the place of the next step, at first the receive's
 * own; pc, the receive's own place as a count of bytes; and end, where the next
 * step is once the receive is over.
 */
typedef struct {
	smlm_isa_fault_t	refused;
	uint32_t		pc;
	const uint8_t		*at;
	const uint8_t		*end;
} receive_end_t;

/*
 * What the step of a receive does by its receipt: SMLM_STEP_GO_ON when it took
 * a message or part of one, timed out or removed a canceled marker,
 * SMLM_STEP_WAITING when it waits, or SMLM_STEP_ENDED with the fault, where
 * region says which space had no room.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
received(smlm_receipt_t receipt, bool region, receive_end_t *how)
{
	switch (receipt) {
	case SMLM_RECEIPT_REMOVED:
	case SMLM_RECEIPT_GOES_ON:
		return (SMLM_STEP_GO_ON);
	case SMLM_RECEIPT_TAKEN:
	case SMLM_RECEIPT_TIMED_OUT:
		how->at = how->end;
		return (SMLM_STEP_GO_ON);
	case SMLM_RECEIPT_WAITING:
		return (SMLM_STEP_WAITING);
	case SMLM_RECEIPT_BAD_MESSAGE:
		how->refused = SMLM_ISA_FAULT_BAD_MESSAGE;
		break;
	case SMLM_RECEIPT_BUILD_OPEN:
		how->refused = SMLM_ISA_FAULT_BOUNDS;
		break;
	case SMLM_RECEIPT_NO_ROOM:
		how->refused = region ? SMLM_ISA_FAULT_REGION_LIMIT :
		    SMLM_ISA_FAULT_HEAP_LIMIT;
		break;
	}
	return (SMLM_STEP_ENDED);
}

/*
 * A receive into the heap, or into the innermost region, of the message and its
 * origin to the slots at to, answered as received() does.
 */
[[gnu::noinline]] static smlm_step_next_t
receive_to(const smlm_process_t *process, bool region, uint32_t descriptor,
    uint32_t *to, receive_end_t *how)
{
	smlm_receive_space_t space = SMLM_RECEIVE_HEAP;

	if (region)
		space = smlm_region_depth(process->regions) > 0 ?
		    SMLM_RECEIVE_REGION : SMLM_RECEIVE_NO_REGION;
	return (received(smlm_peers_receive(process->peers, process->slot,
	    process->objects, how->pc, space, descriptor, to), region, how));
}

/*
 * The end of a receive's step, which next and *how answer (received()).  One
 * that waits leaves the PC at the instruction, which runs again from its first
 * test once a send, a firing or its deadline has made the process ready; so do
 * one that removed a canceled marker and one whose message takes another step,
 * and those go on at once.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
end_receive(smlm_hot_t *r, smlm_step_next_t next, const receive_end_t *how)
{
	if (next == SMLM_STEP_ENDED)
		return (fault(r, how->refused));
	r->at = how->at;
	return (next);
}

/* RECV and RECVR. */
[[gnu::always_inline]] static inline smlm_step_next_t
receive_step(smlm_hot_t *r, const smlm_operands_t *o, const uint8_t *end,
    bool region)
{
	receive_end_t how = { .refused = SMLM_ISA_FAULT_BAD_MESSAGE,
	    .pc = pc_of(r, r->at), .at = r->at, .end = end };
	smlm_step_next_t next;

	next = receive_to(r->call->process, region, smlm_trailing_unit(o),
	    &r->slots[o->a], &how);
	return (end_receive(r, next, &how));
}

/* RECV A,d: the slots from A become the next message and its origin. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_recv(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (receive_step(r, o, end, false));
}

/* RECVR A,d: RECV with the objects of the message in the innermost region. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_recvr(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (receive_step(r, o, end, true));
}

/*
 * A receive into the heap with the deadline at at, where its outcome goes,
 * answered as received() does.
 */
[[gnu::noinline]] static smlm_step_next_t
receive_by(const smlm_process_t *process, uint32_t descriptor, uint32_t *at,
    receive_end_t *how)
{
	return (received(smlm_peers_receive_by(process->peers, process->slot,
	    process->objects, how->pc, descriptor, at), false, how));
}

/*
 * RECVBY A,d: the slots from A, which hold a deadline and a token, become 1, the
 * next message and its origin, or zeros where none came before the deadline.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_recvby(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	receive_end_t how = { .refused = SMLM_ISA_FAULT_BAD_MESSAGE,
	    .pc = pc_of(r, r->at), .at = r->at, .end = end };
	smlm_step_next_t next;

	next = receive_by(r->call->process, smlm_trailing_unit(o),
	    &r->slots[o->a], &how);
	return (end_receive(r, next, &how));
}

/* DUE A,B: the pair A becomes the instant the duration in the pair B from now. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_due(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	set_pair(r->slots, o->a, smlm_peers_instant(r->call->process->peers,
	    pair_at(r->slots, o->b)));
	return (SMLM_STEP_GO_ON);
}

/*
 * SLEEP A: the process goes on once the clock is later than the instant in the
 * pair A.  Until then the PC stays at the instruction, which runs again from its
 * test whatever has made the process ready.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_sleep(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	const smlm_process_t *process = r->call->process;

	if (!smlm_peers_sleep(process->peers, process->slot,
	    pair_at(r->slots, o->a)))
		return (SMLM_STEP_WAITING);
	r->at = end;
	return (SMLM_STEP_GO_ON);
}

/*
 * A step of the registration by the instruction at pc of a timer with the
 * message at message and the request at at.
 */
[[gnu::noinline]] static smlm_enrollment_t
enroll_timer(const smlm_process_t *process, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at)
{
	return (smlm_peers_timer(process->peers, process->slot,
	    process->objects, pc, descriptor, message, at));
}

/* What a step of a registration, which did how, makes of the process. */
[[gnu::always_inline]] static inline smlm_step_next_t
end_enrolling(smlm_hot_t *r, smlm_enrollment_t how, const uint8_t *end)
{
	switch (how) {
	case SMLM_ENROLLED:
		r->at = end;
		return (SMLM_STEP_GO_ON);
	case SMLM_ENROLLING_GOES_ON:
		return (SMLM_STEP_GO_ON);
	case SMLM_ENROLLING_NO_DEVICE:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	case SMLM_ENROLLING_BAD_MESSAGE:
		break;
	case SMLM_ENROLLING_QUOTA:
		return (fault(r, SMLM_ISA_FAULT_QUOTA));
	}
	return (fault(r, SMLM_ISA_FAULT_BAD_MESSAGE));
}

/*
 * TIMER A,B,d: A becomes the token of a timer that delivers the message in the
 * slots from B to the process itself, once the duration in the pair A has
 * passed, and again after each further one where slot A + 2 is not zero.  A
 * walk that goes on leaves the PC at the instruction, as a send's does.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_timer(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (end_enrolling(r, enroll_timer(r->call->process,
	    pc_of(r, r->at), smlm_trailing_unit(o), &r->slots[o->b],
	    &r->slots[o->a]), end));
}

/* WATCH for the process, in a step of its walk, as enroll_timer(). */
[[gnu::noinline]] static smlm_enrollment_t
enroll_watch(const smlm_process_t *process, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at)
{
	return (smlm_peers_watch(process->peers, process->slot,
	    process->objects, pc, descriptor, message, at));
}

/*
 * WATCH A,B,d: A, which holds the word of a device, becomes the token of its
 * watch, which delivers the message in the slots from B to the process itself,
 * now and again whenever the device signals.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_watch(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end)
{
	return (end_enrolling(r, enroll_watch(r->call->process,
	    pc_of(r, r->at), smlm_trailing_unit(o), &r->slots[o->b],
	    &r->slots[o->a]), end));
}

/* CANCEL A: the registration that the token in A names, if any, is ended. */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_cancel(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	const smlm_process_t *process = r->call->process;

	smlm_peers_cancel(process->peers, process->slot, r->slots[o->a]);
	return (SMLM_STEP_GO_ON);
}

/* EXPECT, for the process, with what it gives in the four words at to. */
[[gnu::noinline]] static bool
expect_reply(const smlm_process_t *process, uint32_t *to)
{
	return (smlm_peers_expect(process->peers, process->slot, to));
}

/*
 * EXPECT A: the three slots from A become the address of a new reply target of
 * the process, and the one after them its token.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_expect(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	if (!expect_reply(r->call->process, &r->slots[o->a]))
		return (fault(r, SMLM_ISA_FAULT_QUOTA));
	return (SMLM_STEP_GO_ON);
}

/*
 * A step of the reply by the instruction at pc of the message at message to the
 * target whose address is at at.
 */
[[gnu::noinline]] static smlm_sending_t
reply_to(const smlm_process_t *process, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at)
{
	return (smlm_peers_reply(process->peers, process->objects, pc,
	    descriptor, message, at));
}

/*
 * REPLY A,B,d: A becomes the outcome of the reply with the message in the slots
 * from B to the target whose address is in the three slots from A.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_reply(smlm_hot_t *r, const smlm_operands_t *o, const uint8_t *end)
{
	return (end_sending(r, reply_to(r->call->process, pc_of(r, r->at),
	    smlm_trailing_unit(o), &r->slots[o->b], &r->slots[o->a]), end));
}

/*
 * The need and the operation that a call on a device names, its trailing unit
 * and the byte after it, in one word: what goes out of line takes it as one
 * value.
 */
[[gnu::always_inline]] static inline uint32_t
operation_named(const smlm_operands_t *o)
{
	return (smlm_trailing_unit(o) | smlm_trailing_byte(o) << 16);
}

/*
 * Calls the operation that named says on the device whose word is word, with
 * its arguments from a on and its results over them.  Returns false, having
 * asked no driver and written nothing, when the process holds no device of that
 * word or one of another kind than the need's.  The driver is handed values and
 * the device's own state alone; it reads nothing of the engine, so nothing of
 * the hot state is written back before the call.  Two fields of the operation
 * bound what is read and written to the span that admission kept in the frame.
 */
[[gnu::noinline]] static bool
call_device(const smlm_process_t *process, uint32_t named, uint32_t word,
    uint32_t *a)
{
	const smlm_kind_t *kind = smlm_code_need_kind(process->code,
	    named & UINT16_MAX);
	const smlm_held_t *device = smlm_peer_device(process->peers,
	    process->slot, word);
	const smlm_operation_t *operation;
	uint32_t count;
	uint64_t answer;

#ifndef SMLM_STEPS_SEED_DEVICE_OF_ANY_KIND
	if (device == NULL || device->entry->kind != kind)
#else
	/* The seeded fault: the word is trusted to be of the need's kind. */
	if (device == NULL)
#endif
		return (false);
	operation = &kind->operations[named >> 16];
	count = operation->arguments;
	answer = device->entry->calls[named >> 16](device->state, count > 0 ? a[0] : 0,
	    count > 1 ? a[1] : 0, count > 2 ? a[2] : 0);
#ifndef SMLM_STEPS_SEED_DEVICE_WRITES_ALL
	if (operation->results > 0)
		a[0] = (uint32_t)answer;
	if (operation->results > 1)
#else
	/* The seeded fault: a word that the operation does not return. */
	a[0] = (uint32_t)answer;
#endif
		a[1] = (uint32_t)(answer >> 32);
	return (true);
}

/*
 * DEVICE A,B,n,k: operation k of the kind of need n, on the device whose word
 * is in B, takes its arguments from A on and leaves its results there.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_device(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	if (!call_device(r->call->process, operation_named(o),
	    r->slots[o->b], &r->slots[o->a]))
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	return (SMLM_STEP_GO_ON);
}

/* What an opening did; it wrote a slot but for the faults. */
typedef enum opening : unsigned char {
	OPENING_LENT,
	OPENING_DECLINED,
	OPENING_BOUNDS,
	OPENING_LIMIT,
} opening_t;

/*
 * What the engine keeps of what a driver lent.  The view that the callback
 * gets, the bytes it can read or the room it can write, and the count that the
 * driver is told at the close all follow from it, so they agree whatever a
 * driver answers: of more bytes than the interface allows, the first ones, as
 * many as it does, whose bits fit a word; and for a take at a null address, by
 * which every reader of an owner knows that there is none, no bytes at an
 * address that is not null.
 */
static inline smlm_lent_t
lent_kept(smlm_lent_t lent, smlm_scope_kind_t scope)
{
	static const uint8_t none[1];

	if (scope == SMLM_SCOPE_LOAN && lent.bytes == NULL)
		return ((smlm_lent_t){ .bytes = none });
#ifndef SMLM_STEPS_SEED_LENT_UNBOUNDED
	if (lent.length > SMLM_LENT_BYTES_MAX)
		lent.length = SMLM_LENT_BYTES_MAX;
#endif
	return (lent);
}

/*
 * Opens the scope of the operation that named says on the device whose word is
 * word, for the scoped call whose slots begin at a.  What the process lacks is
 * settled before the driver is asked, so nothing is ever lent that no scope
 * holds.  What is lent stands in the device's row, whose scope names it by the
 * device, so a driver that lends while a scope holds its row, against its
 * contract, ends the process before the row changes.  So does one that lends a
 * fill room at no address, where a refusal was due.
 */
[[gnu::noinline]] static opening_t
open_scope(const smlm_process_t *process, smlm_objects_t *objects,
    uint32_t named, uint32_t word, uint32_t *a)
{
	const smlm_kind_t *kind = smlm_code_need_kind(process->code,
	    named & UINT16_MAX);
	const smlm_held_t *device = smlm_peer_device(process->peers,
	    process->slot, word);
	const smlm_operation_t *operation = &kind->operations[named >> 16];
	const uint32_t count = operation->arguments;
	const smlm_scope_kind_t scope = operation->form == SMLM_FORM_FILL ?
	    SMLM_SCOPE_WRITER : SMLM_SCOPE_LOAN;
	smlm_region_outcome_t ready;
	smlm_lent_t lent;
	uint64_t answer, number;

#ifndef SMLM_STEPS_SEED_DEVICE_OF_ANY_KIND
	if (device == NULL || device->entry->kind != kind || objects == NULL)
#else
	/* The seeded fault of call_device(). */
	if (device == NULL || objects == NULL)
#endif
		return (OPENING_BOUNDS);
	ready = smlm_scope_ready(objects, scope);
	if (ready == SMLM_REGION_REFUSED)
		return (OPENING_BOUNDS);
#ifndef SMLM_STEPS_SEED_ASKED_WITHOUT_ROOM
	if (ready == SMLM_REGION_LIMIT)
		return (OPENING_LIMIT);
#endif
	lent = (smlm_lent_t){ .bytes = NULL };
	answer = device->entry->scopes[named >> 16].open(device->state,
	    count > 0 ? a[2] : 0, count > 1 ? a[3] : 0, count > 2 ? a[4] : 0,
	    &lent);
	if (ready == SMLM_REGION_LIMIT)
		return (OPENING_LIMIT);
	if ((uint32_t)answer != 0) {
		a[0] = (uint32_t)answer;
		if (operation->results > 1)
			a[1] = (uint32_t)(answer >> 32);
		return (OPENING_DECLINED);
	}
#ifndef SMLM_STEPS_SEED_SECOND_LOAN
	/* Seeded fault: without this, a second loan moves the first one. */
	if (smlm_scope_holds(objects, word))
		return (OPENING_BOUNDS);
#endif
	if (scope == SMLM_SCOPE_WRITER && lent.room == NULL)
		return (OPENING_BOUNDS);
	lent = lent_kept(lent, scope);
	smlm_peers_lent(process->peers, device, lent);
	if (scope == SMLM_SCOPE_WRITER) {
		number = smlm_writer_open(objects, word);
		a[2] = (uint32_t)number;
		a[3] = (uint32_t)(number >> 32);
		return (OPENING_LENT);
	}
	a[2] = smlm_loan_open(objects, word);
	a[3] = 0;
	a[4] = 8 * lent.length;
	return (OPENING_LENT);
}

/* The bytes of an instruction of op; folds as collects_at(). */
static inline uint32_t
bytes_of(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .length = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.length);
}

/*
 * OPEN A,B,n,k: the driver of the device whose word is in B lends bytes or room
 * for operation k of the kind of need n, and the process goes on at the call of
 * the callback; or it refuses, and the process goes on after the closing, which
 * admission keeps behind that call.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_open(smlm_hot_t *r, const smlm_operands_t *o, const uint8_t *end)
{
	switch (open_scope(r->call->process, r->call->objects,
	    operation_named(o), r->slots[o->b], &r->slots[o->a])) {
	case OPENING_LENT:
		r->at = end;
		return (SMLM_STEP_GO_ON);
	case OPENING_DECLINED:
		r->at = end + bytes_of(SMLM_ISA_OPCODE_CALLC) +
		    bytes_of(SMLM_ISA_OPCODE_CLOSE);
		return (SMLM_STEP_GO_ON);
	case OPENING_LIMIT:
		return (fault(r, SMLM_ISA_FAULT_REGION_LIMIT));
	case OPENING_BOUNDS:
	default:
		return (fault(r, SMLM_ISA_FAULT_BOUNDS));
	}
}

/*
 * Closes the scope of the operation that named says, for the scoped call whose
 * slots begin at a.  The mark says whose scope it is, so the driver told is the
 * one that lent, and nothing is told or changed where the step faults.  The
 * seeded fault SMLM_STEPS_SEED_FILL_WHOLE tells the driver to send all the room,
 * and SMLM_STEPS_SEED_DISPOSITION_UNREAD to send where the callback failed.
 */
[[gnu::noinline]] static smlm_region_outcome_t
close_scope(const smlm_process_t *process, smlm_objects_t *objects,
    uint32_t named, uint32_t *a)
{
	const smlm_kind_t *kind = smlm_code_need_kind(process->code,
	    named & UINT16_MAX);
	const uint32_t form = kind->operations[named >> 16].form;
	const smlm_held_t *device;
	const smlm_scope_t *driver;
	smlm_region_outcome_t outcome;
	smlm_innermost_t scope;
	uint32_t count;

	if (objects == NULL)
		return (SMLM_REGION_LIMIT);
	outcome = smlm_scope_innermost(objects, &scope);
	if (outcome != SMLM_REGION_DONE)
		return (outcome);
	device = smlm_peer_device(process->peers, process->slot, scope.device);
	if (device == NULL)
		return (SMLM_REGION_REFUSED);
	driver = &device->entry->scopes[named >> 16];
	count = device->lent.length;
	if (form == SMLM_FORM_TAKE_PREFIX) {
		count = a[1];
#ifdef SMLM_STEPS_SEED_COUNT_SIGNED
		/* The seeded fault: a count below zero passes. */
		if ((int32_t)count > (int32_t)device->lent.length)
#else
		/* A count below zero is above every length as a word. */
		if (count > device->lent.length)
#endif
			return (SMLM_REGION_REFUSED);
	}
#ifndef SMLM_STEPS_SEED_FILL_WHOLE
	if (form == SMLM_FORM_FILL)
		count = scope.written;
#endif
#ifndef SMLM_STEPS_SEED_DISPOSITION_UNREAD
	/* The word of an Ok alone is zero. */
	if (form == SMLM_FORM_FILL && a[1] != 0)
		driver->discard(device->state);
	else
#endif
		driver->close(device->state, count);
	smlm_scope_close(objects);
	a[0] = 0;
	return (SMLM_REGION_DONE);
}

/*
 * CLOSE A,n,k: the end of the scope that the opening of its scoped call opened,
 * by what the callback left in the slot after A.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
meaning_close(smlm_hot_t *r, const smlm_operands_t *o,
    const uint8_t *end SMLM_UNUSED)
{
	return (region_moved(r, close_scope(r->call->process,
	    r->call->objects, operation_named(o), &r->slots[o->a])));
}

/*
 * The price of a call on a device whose row costs cost: that of the crossing
 * and the units of the driver's part, whatever the device answers.
 */
[[gnu::noinline]] static uint32_t
operation_price(const smlm_process_t *process, uint32_t cost, uint32_t named)
{
#ifndef SMLM_STEPS_SEED_DRIVER_UNPAID
	return (cost + smlm_code_operation_units(process->code,
	    named & UINT16_MAX, named >> 16));
#else
	/* The seeded fault: the driver's part is free. */
	(void)process;
	(void)named;
	return (cost);
#endif
}

/*
 * The price of the next step of a receive whose row costs cost: that, which
 * pays for the most units that a step of a walk may do, or the least where the
 * step will find no message or will not read it.
 */
[[gnu::noinline]] static uint32_t
record_price(const smlm_process_t *process, uint32_t cost, uint32_t descriptor)
{
	return (smlm_peers_pending(process->peers, process->slot, descriptor) ?
	    cost : 1);
}

/* Whether op is priced by the record that it takes; folds as collects_at(). */
static inline bool
takes_record(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .pricing = SMLM_ISA_PRICING_TABLE };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.pricing == SMLM_ISA_PRICING_RECORD);
}

/*
 * Whether op is a collection point, from its row of the generated opcode
 * facts; with a constant op it folds to a constant.
 */
static inline bool
collects_at(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .collection_point = false };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.collection_point);
}

/*
 * Whether a collection is pending at the PC, the step of op, and then in
 * *fuel what the generated collector figures give its phase: the price of
 * the step, read from the phase alone, whatever the step finds.  Only a
 * collection point finds a collection pending, as the PC stays at the point
 * that began one until it ends, so no other step asks.  The seeded fault
 * SMLM_STEPS_SEED_PHASE_UNPAID finds none, so every step is priced by op.
 */
[[gnu::always_inline]] static inline bool
phase_price(const smlm_hot_t *r, smlm_isa_opcode_t op, uint32_t *fuel)
{
#ifndef SMLM_STEPS_SEED_PHASE_UNPAID
	smlm_sched_collector_step_info_t figures = { .fuel = 1 };
	smlm_sched_collector_step_t phase;

	if (collects_at(op) && collection_pending(r->call->objects) &&
	    smlm_collection_phase(r->call->objects, &phase)) {
		/* Every phase has its row: the enumeration is the rows. */
		(void)smlm_sched_collector_step_lookup(phase, &figures);
		*fuel = figures.fuel;
		return (true);
	}
#else
	(void)r;
	(void)op;
	(void)fuel;
#endif
	return (false);
}

/*
 * Whether op is a creation whose shape is an array, which admission holds it
 * to: every step of it is priced at a whole chunk, whatever the shape and the
 * length (smlm_code_creation_words()).  With a constant op it folds to a
 * constant.
 */
static inline bool
creates_array(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .accepts = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.pricing == SMLM_ISA_PRICING_CREATION &&
	    info.accepts == 1u << SMLM_IMAGE_SHAPE_KIND_ARRAY);
}

/*
 * The price of the next step, of op at the PC with operands *o: that of the
 * phase of a pending collection (phase_price()), that of a receive
 * (record_price()), that of a call on a device (operation_price()), otherwise
 * smlm_price() of op, its operands and the admitted tables.  The
 * seeded fault SMLM_STEPS_SEED_SEND_BY_CONTENT prices a send by the message in
 * its slots.  An element row whose meaning runs in the step is priced from the
 * form read into o->element, which the meaning then takes; the seeded fault
 * SMLM_STEPS_SEED_VECTOR_OWN_FORM reads a vector's own entry, which states no
 * element, for its array's.
 */
[[gnu::always_inline]] static inline uint32_t
step_price(smlm_layout_t layout, const smlm_hot_t *r, smlm_isa_opcode_t op,
    smlm_operands_t *o)
{
	uint32_t fuel;

	if (phase_price(r, op, &fuel))
		return (fuel);
	if (takes_record(op))
		return (record_price(r->call->process, smlm_row_cost(op),
		    smlm_trailing_unit(o)));
	if (smlm_pricing(op) == SMLM_ISA_PRICING_OPERATION)
		return (operation_price(r->call->process, smlm_row_cost(op),
		    operation_named(o)));
#ifdef SMLM_STEPS_SEED_SEND_BY_CONTENT
	if (smlm_pricing(op) == SMLM_ISA_PRICING_MESSAGE &&
	    r->call->objects != NULL) {
		smlm_message_walk_t w;
		uint8_t record[SMLM_IMAGE_GREATEST_MESSAGE_LIMIT];

		w.units = SMLM_ISA_WALK_UNITS;
		if (smlm_message_pack_first(&w, r->call->objects,
		    smlm_trailing_unit(o), &r->slots[o->b], SMLM_IMAGE_GREATEST_MESSAGE_LIMIT,
		    record) == SMLM_PACKED)
			return (1 + (uint32_t)(w.place.to - record) / 32);
	}
#endif
	/* The shape of such a row need not be read for its price. */
	if (creates_array(op))
		return (smlm_price_with(op, o, SMLM_ISA_CREATION_CHUNK));
	/* The object memory holds the code's shape table at hand. */
	if (smlm_pricing(op) == SMLM_ISA_PRICING_CREATION &&
	    r->call->objects != NULL)
		return (smlm_price_with(op, o, smlm_shapes_creation_words(
		    r->call->objects->shapes, named_shape(o))));
	if (smlm_pricing(op) == SMLM_ISA_PRICING_ELEMENT &&
	    !runs_apart(layout, op) && r->call->objects != NULL) {
#ifdef SMLM_STEPS_SEED_VECTOR_OWN_FORM
		smlm_shape_t own = { .width = 0 };

		(void)smlm_shapes_find(r->call->objects->shapes,
		    named_shape(o), &own);
		o->element = smlm_element_form(&own);
#else
		o->element = smlm_shapes_element(r->call->objects->shapes,
		    named_shape(o));
#endif
		return (smlm_price_with(op, o, smlm_form_slots(o->element)));
	}
	return (smlm_price(r->call->process->code, op, o));
}

/*
 * step_price() for an op whose price ignores its operands
 * (smlm_price_ignores_operands()), which are not read yet and so are not
 * asked for.
 */
[[gnu::always_inline]] static inline uint32_t
row_price(const smlm_hot_t *r, smlm_isa_opcode_t op)
{
	uint32_t fuel;

	if (phase_price(r, op, &fuel))
		return (fuel);
	return (smlm_row_cost(op));
}

/*
 * Charges need, the price of the next step, and returns SMLM_STEP_GO_ON if
 * the window holds it.  Otherwise the step draws: SMLM_STEP_DRAW, with the
 * price in r->need and nothing charged, leaves the draw to the strategy, and
 * a step function first tries to make it in place (draw_in_place()).  The
 * seeded fault SMLM_STEPS_SEED_CHECKED_TWICE checks the price a second time,
 * which changes no answer.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
charge(smlm_layout_t layout, smlm_home_t *home, smlm_hot_t *r, uint32_t need)
{
	count_check(r);
#ifdef SMLM_STEPS_SEED_CHECKED_TWICE
	{
		smlm_fuel_window_t checked = r->window;

		count_check(r);
		(void)smlm_fuel_window_pay(&checked, need);
	}
#endif
	if (smlm_fuel_window_pay(&r->window, need))
		return (SMLM_STEP_GO_ON);
	r->need = need;
	if (layout == SMLM_ONE_FUNCTION)
		return (SMLM_STEP_DRAW);
	return (draw_in_place(home, r));
}

/*
 * Count one piece of fuel work in a build that counts it: the fuel check of
 * a step and the poll of a draw.  Elsewhere they are nothing.
 */
[[gnu::always_inline]] static inline void
count_check(smlm_hot_t *r)
{
#ifdef SMLM_COUNT_WORK
	r->work.step_checks++;
#else
	(void)r;
#endif
}

[[gnu::always_inline]] static inline void
count_poll(smlm_hot_t *r)
{
#ifdef SMLM_COUNT_WORK
	r->work.polls++;
#else
	(void)r;
#endif
}

/* The counts of the call's work, or NULL in a build that counts nothing. */
[[gnu::always_inline]] static inline smlm_call_work_t *
work_of(smlm_hot_t *r)
{
#ifdef SMLM_COUNT_WORK
	return (&r->work);
#else
	(void)r;
	return (NULL);
#endif
}

/*
 * Count the window work of a load in a build that counts it: a window load
 * started, an owner resolution and a range test it made, and the bytes of its
 * owner from from to to, which hold the window it reads: the record of the
 * window's place and not of the reads.  Elsewhere they are nothing.
 */
[[gnu::always_inline]] static inline void
count_window_load(smlm_hot_t *r)
{
#ifdef SMLM_COUNT_WORK
	r->work.window_loads++;
	r->work.first_byte = 0;
	r->work.last_byte = 0;
	r->work.last_reads = 0;
#else
	(void)r;
#endif
}

[[gnu::always_inline]] static inline void
count_owner_resolution(smlm_call_work_t *work)
{
#ifdef SMLM_COUNT_WORK
	work->owner_resolutions++;
#else
	(void)work;
#endif
}

[[gnu::always_inline]] static inline void
count_range_test(smlm_call_work_t *work)
{
#ifdef SMLM_COUNT_WORK
	work->range_tests++;
#else
	(void)work;
#endif
}

[[gnu::always_inline]] static inline void
count_bytes_read(smlm_call_work_t *work, uint64_t from, uint64_t to)
{
#ifdef SMLM_COUNT_WORK
	work->first_byte = (uint32_t)from;
	work->last_byte = (uint32_t)to;
	work->last_reads = (uint32_t)(to - from) + 1;
	work->bytes_read += work->last_reads;
#else
	(void)work;
	(void)from;
	(void)to;
#endif
}

/*
 * Count the instruction at the PC as started, in a build that counts the
 * fuel work and a call given a buffer for it: at its first paid step,
 * unless the step before left it to be resumed (count_resumption()).
 * Elsewhere it is nothing.
 */
[[gnu::always_inline]] static inline void
count_start(const smlm_hot_t *r)
{
#ifdef SMLM_COUNT_WORK
	smlm_pc_counts_t *counts = r->call->pc_counts;

	if (counts == NULL || counts->resuming)
		return;
	counts->counts[pc_of(r, r->at)]++;
	if (counts->started != NULL)
		counts->started(pc_of(r, r->at), r->slots);
#else
	(void)r;
#endif
}

/*
 * Record, after a paid step of op, whether the next paid step resumes the
 * same instruction, in a build that counts the fuel work and a call given
 * a buffer for it.  Only an opcode that resumes leaves a pending operation
 * of its own with the PC at itself, and it moves its PC past itself in the
 * step that ends its work, so a step of it that leaves the PC short of the
 * next instruction is resumed by the next.  After any other step the next
 * starts an instruction: a builder's next instruction, entered with the
 * builder's construction pending, and an instruction that branches to
 * itself both count.  Elsewhere it is nothing.
 */
[[gnu::always_inline]] static inline void
count_resumption(const smlm_hot_t *r, smlm_isa_opcode_t op,
    const uint8_t *end)
{
#ifdef SMLM_COUNT_WORK
	smlm_isa_opcode_info_t info = { .resumes = false };

	if (r->call->pc_counts == NULL)
		return;
	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	r->call->pc_counts->resuming = info.resumes && r->at != end;
#else
	(void)r;
	(void)op;
	(void)end;
#endif
}

/*
 * The B words from slot a to slot 0 upward, in ascending order, which
 * reads every source before it writes it because the destination lies
 * below the source.  Words already in place (a of 0) move nowhere.
 */
static inline void
move_down(uint32_t *slots, uint32_t a, uint32_t b)
{
	uint32_t i;

	if (a == 0)
		return;
	/*
	 * Most returns move a word or two: the compiler's copy of four words a
	 * turn would save registers in every step that returns.
	 */
#pragma clang loop vectorize(disable) unroll(disable)
	for (i = 0; i < b; i++)
		slots[i] = slots[a + i];
}

/*
 * The words of the stack from the frame base to its end.  The frame
 * invariant keeps the running frame inside the stack, so this is at
 * least the frame and the subtraction does not wrap.
 */
[[gnu::always_inline]] static inline uint32_t
room(const smlm_hot_t *r)
{
	return ((uint32_t)(r->call->stack_end - r->slots));
}

/*
 * The function that the trailing unit of a CALL or TAILCALL names, which
 * admission keeps below the count of functions (function_id_out_of_range).
 */
[[gnu::always_inline]] static inline smlm_function_word_t
callee(const smlm_hot_t *r, const smlm_operands_t *o)
{
	return (function_word(r->call, smlm_function_id(smlm_trailing_unit(o))));
}

/*
 * The word of function id, which admission kept below the count of
 * functions; only a broken loan of the code reaches the trap.
 */
static inline smlm_function_word_t
function_word(const smlm_call_constants_t *call, smlm_function_id_t id)
{
	if (id.raw >= call->functions.count)
		__builtin_trap();
	return (smlm_function_word_at(call->functions, id));
}

/*
 * The function of the closure that word names: fills *f and returns true
 * when the resolver gives an object of a closure shape for a closure call,
 * and returns false for every other word (null, an interior word, another
 * shape, a process with no object memory).  The resolver gives only a
 * shape of the table, so the shape lookup finds it, and admission keeps a
 * closure shape's function below the count of functions; only a broken
 * loan of the code reaches the trap.  It takes the call's constants and not
 * the hot state, whose address no function out of line may have.
 */
static inline bool
closure_callee(const smlm_call_constants_t *call, uint32_t word,
    smlm_function_word_t *f)
{
	const smlm_objects_t *objects = call->objects;
	smlm_access_t access = { .kind = SMLM_ACCESS_CALL };
	smlm_object_t object;
	smlm_shape_t shape;

	if (objects == NULL || !resolve_word(objects, word, &access, &object))
		return (false);
	if (!smlm_code_shape(call->process->code, object.shape, &shape))
		__builtin_trap();
	*f = function_word(call, smlm_function_id(shape.link));
	return (true);
}

/* The shape that the trailing unit of the instruction names. */
[[gnu::always_inline]] static inline smlm_shape_id_t
named_shape(const smlm_operands_t *o)
{
	return (smlm_shape_id(smlm_trailing_unit(o)));
}

/*
 * Ends the process at a step that was paid for and cannot commit: nothing
 * else of the step happened.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
fault(smlm_hot_t *r, smlm_isa_fault_t f)
{
	r->call->process->status = SMLM_ISA_STATUS_FAULTED;
	r->call->process->fault = f;
	return (SMLM_STEP_ENDED);
}

/*
 * The generated lookups below are called with members of their
 * enumerations, and each member has its row, so they find it.  take_step()
 * calls them with the opcode its strategy passed, a constant, so they fold
 * to constants of the step.
 */

/* The bytes of an instruction of op. */
static inline uint32_t
length(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .length = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.length);
}

/* The place just past the instruction of op at the PC. */
[[gnu::always_inline]] static inline const uint8_t *
past(smlm_isa_opcode_t op, const smlm_hot_t *r)
{
	return (r->at + length(op));
}

/* The PC of place, a byte of the code of the call or the end of the code. */
[[gnu::always_inline]] static inline uint32_t
pc_of(const smlm_hot_t *r, const uint8_t *place)
{
	return ((uint32_t)(place - r->call->code));
}

/* The low n bytes of value, n at most 8, in reverse order. */
static inline uint64_t
reverse_bytes(uint64_t value, uint32_t n)
{
	uint64_t reversed = 0;

	for (uint32_t i = 0; i < n; i++) {
		reversed = (reversed << 8) | (value & 0xFFu);
		value >>= 8;
	}
	return (reversed);
}

/*
 * The width bits (1 to 64) from bit lead (0 to 7) of the first of bytes on,
 * the first most significant: the rest of the first byte, then whole bytes,
 * then the leading bits of the last.  Only bytes that hold one of the bits
 * are read, and nothing is shifted out of value, which holds at most width
 * bits once it takes a second byte.  Out of line, since most windows are
 * whole bytes (window_bits()), and so without the hot state.
 */
[[gnu::noinline]] static uint64_t
gather_bits(const uint8_t *bytes, uint32_t lead, uint32_t width)
{
	/* The bits from the start of the byte at bytes to the window's end. */
	uint32_t left = lead + width;
	uint64_t value = *bytes & (0xFFu >> lead);

	if (left <= 8)
		return (value >> (8 - left));
	for (left -= 8; left >= 8; left -= 8)
		value = value << 8 | *++bytes;
	if (left > 0)
		value = value << left | (uint32_t)*++bytes >> (8 - left);
	return (value);
}

/*
 * Whether the width bits (1 to 64) from bit first of the bytes this process
 * may read through owner lie inside its extent, which are then *bits, the
 * first most significant.  The owner is resolved once and tested once, on
 * exactly those bits: first + width is at most the extent.  The sum cannot
 * wrap, since first is below 2^33 and the extent below 2^35.  Every way to
 * the bits lies behind that test and reads only the bytes that hold them.  A
 * window of 8, 16, 32 or 64 bits at the start of a byte is the integer in
 * its bytes, which are all its own; any other is gathered.  The seeded
 * faults SMLM_STEPS_SEED_RESOLVE_TWICE, SMLM_STEPS_SEED_START_ONLY,
 * SMLM_STEPS_SEED_RANGE_BYTE_SHORT and SMLM_STEPS_SEED_BYTES_EXCHANGED
 * (test/CMakeLists.txt) resolve the owner a second time, test only that the
 * window starts inside the extent, let it end up to a byte past the extent,
 * and give the bytes of a 16-bit window in the other order.  In a sanitizer
 * build SMLM_STEPS_SEED_READS_AROUND reads the aligned eight bytes around the
 * window's first byte too.  Out of line, and handed what it needs by value,
 * since in a loop that holds every step its code would take room, and the
 * address of the hot state its registers.
 */
[[gnu::noinline]] static bool
window_bits(smlm_call_work_t *work, const smlm_objects_t *objects,
    uint32_t owner, uint64_t first, uint32_t width, uint64_t *bits)
{
	extent_t extent;
	const uint8_t *bytes;
	bool at_byte;

	if (!window_owner(work, objects, owner, &extent))
		return (false);
#ifdef SMLM_STEPS_SEED_RESOLVE_TWICE
	(void)window_owner(work, objects, owner, &extent);
#endif
	/* The one range test, counted beside it. */
	count_range_test(work);
#if defined(SMLM_STEPS_SEED_START_ONLY)
	if (first >= extent.bits)
#elif defined(SMLM_STEPS_SEED_RANGE_BYTE_SHORT)
	if (first + width > extent.bits + 8)
#else
	if (first + width > extent.bits)
#endif
		return (false);
	count_bytes_read(work, first / 8, (first + width - 1) / 8);
	bytes = extent.bytes + (size_t)(first / 8);
	at_byte = first % 8 == 0;
#ifdef SMLM_STEPS_SEED_READS_AROUND
	(void)*(const volatile uint64_t *)((uintptr_t)bytes & ~(uintptr_t)7);
#endif
	/* Not a switch over the width, which compiles to a table jump. */
	if (__builtin_expect(at_byte && width == 16, 1)) {
		*bits = whole_bytes(bytes, 2);
#ifdef SMLM_STEPS_SEED_BYTES_EXCHANGED
		*bits = reverse_bytes(*bits, 2);
#endif
	} else if (__builtin_expect(at_byte && width == 32, 1)) {
		*bits = whole_bytes(bytes, 4);
	} else if (__builtin_expect(at_byte && width == 8, 1)) {
		*bits = whole_bytes(bytes, 1);
	} else if (at_byte && width == 64) {
		*bits = (uint64_t)whole_bytes(bytes, 4) << 32;
		*bits |= whole_bytes(bytes + 4, 4);
	} else {
		*bits = gather_bits(bytes, (uint32_t)(first % 8), width);
	}
	return (true);
}

/*
 * The owner function of the window load: the bytes this process may read
 * through the word owner, with their extent, in *extent; false for none.
 * A word gives the byte or bit string it names in the process's object
 * memory, the constants of its code included, or what a driver has lent the
 * process under the loan descriptor it names (owner_extent(), which gives
 * nothing for null), and a process without object memory has no bytes to
 * give.  So a word gives only bytes of this process.  Each call is one
 * owner resolution, which it counts on entry in the build that counts the
 * window work.
 */
[[gnu::always_inline]] static inline bool
window_owner(smlm_call_work_t *work, const smlm_objects_t *objects,
    uint32_t owner, extent_t *extent)
{
	count_owner_resolution(work);
	return (objects != NULL && owner_extent(objects, owner, extent));
}

#endif /* !SMLM_STEPS_H */
