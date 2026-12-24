/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter: the start of a process, the passing of control from one
 * step to the next, and the saved state.  What each instruction does, the
 * draw of a window and the step that every instruction shares are in steps.h,
 * the interpreter's own header; the process type is complete there and here
 * alone.  The window that a call spends its fuel through is
 * fuel_window.h's.
 *
 * The start judges the request before it writes anything: the entry must
 * be a function of the code, and that function's frame must fit the
 * stack.  Admission has kept every operand of every instruction inside its
 * function's frame, and every CALL and TAILCALL checks that the frame it
 * makes fits the stack, so a process that starts can name no word outside
 * its stack.  The start then clears the stack and writes the
 * saved state, with the admitted code copied in, so the process holds no
 * reference to a descriptor its caller could reuse.  The request is read
 * once, so what is checked is what is used.
 *
 * A call gives the answers its contract lists.  interpret() makes the home
 * of the call (smlm_home_t), its constants and its hot state, and hands it
 * to one dispatch strategy, which runs the steps from the PC to the end of
 * the call and writes the hot state back (write_back()).
 * A strategy adds only the passing of control: it selects the next step by
 * the opcode byte of the unit at the PC, the WIDE prefix having an entry of its
 * own that selects again by the byte of the word after it, so that no step
 * tests for a prefix; it runs the step by passing take_step() the opcode, its
 * meaning from the list of opcodes generated from spec/isa and where its
 * operands come from; and it goes where take_step() says, so it
 * names no opcode and decides nothing about fuel.  The switch and goto
 * strategies have take_step() run the cold leg of a step in place; the
 * tail-call strategy has it answer SMLM_STEP_COLD and runs the leg in a
 * step function of its own (cold_step()), so that a hot step function
 * makes no call (smlm_layout_t), and draws in the step function itself where
 * the draw calls nothing.  After a draw that begins a window, the step at the
 * PC is paid like any other.
 *
 * - switch_call(): a loop that selects the step with a switch.  The loop
 *   holds the steps that their rows name for it (in_loop()); for any other
 *   it writes the hot state back, has switch_outside() take that one step, and
 *   reads the state again.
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
 * value of the opcode byte: the WIDE prefix's leads to the prefix entry, and
 * any other byte that names no opcode to a trap, as
 * switch_outside() traps after its cases: admission lets no such byte through, and
 * only a broken loan of the code or of the process storage reaches one.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The interpreter's own header, steps.h, refuses every other includer. */
#define	SMLM_INTERPRETER

/*
 * smlm_interpret_by reports the work of its call and the instructions it
 * starts at each PC, so the build that offers it counts them (steps.h,
 * count_check(), count_poll(), count_start() and the counts of the window
 * loads), and no other build does.
 */
#ifdef SMLM_EVERY_DISPATCH
#define	SMLM_COUNT_WORK
#endif

#include "admission.h"
#include "fuel_window.h"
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
 * A dispatch strategy's run of a call: from the PC of the hot state in *home
 * to the end of the call, with the hot state written back.  Returns how the
 * call ended: out of fuel, stopped, yielded, waiting or ended.
 */
typedef smlm_step_next_t smlm_strategy_t(smlm_home_t *home);

static smlm_process_t *cleared(smlm_process_storage_t *storage);
static smlm_call_t ended(const smlm_process_t *process, smlm_fuel_t left);
static inline smlm_call_t interpret(smlm_strategy_t *strategy,
    smlm_process_t *process, smlm_fuel_t quantum,
    const smlm_stop_reader_t *stop, smlm_pc_counts_t *pc_counts,
    smlm_call_work_t *work);

smlm_start_outcome_t
smlm_process_start(const smlm_start_t *start, smlm_process_storage_t *storage,
    smlm_process_t **process)
{
	smlm_isa_class_rule_t rule;
	smlm_function_t entry;
	smlm_process_t *p;
	smlm_start_t request;
	uint32_t i;

	request = *start;
	if (request.objects != NULL &&
	    !smlm_objects_for(request.objects, request.code))
		return ((smlm_start_outcome_t){ .objects_of_other_code = true });
	if (!smlm_class_starts(request.code, request.entry, request.stack_words,
	    request.devices, &entry, &rule))
		return ((smlm_start_outcome_t){ .refused = rule });

	for (i = 0; i < request.stack_words.raw; i++)
		request.stack[i] = 0;
#ifndef SMLM_INTERP_SEED_DEVICES_UNWRITTEN
	/* Seeded fault: without this, every word names the first device. */
	for (i = 0; i < request.devices; i++)
		request.stack[i] = i;
#endif

	p = cleared(storage);
	p->code = smlm_code_copy(request.code, &p->code_storage);
	p->stack = request.stack;
	p->stack_words = request.stack_words;
	/* The steps read the shape table through the process's own copy. */
	p->objects = request.objects;
	p->regions = smlm_regions_init(&p->regions_storage,
	    request.scratch_bytes);
	if (p->objects != NULL)
		smlm_objects_bind(p->objects, p->code, p->regions);
	p->peers = request.objects != NULL ? request.peers : NULL;
	p->slot = request.slot;
	p->pc = entry.entry;
	p->status = SMLM_ISA_STATUS_READY;
	*process = p;
	return ((smlm_start_outcome_t){ .started = true });
}

/* A table made of the generated list has an entry for every opcode byte. */
#define	ONE_ENTRY(opcode, name)	0,
#define	ONE_NONE(byte)		0,
static_assert(sizeof((const char[]){
    SMLM_ISA_OPCODE_BY_NUMBER(ONE_ENTRY, ONE_NONE) }) == 256,
    "the list of the opcode bytes leaves one out");
#undef ONE_ENTRY
#undef ONE_NONE

/* ---- The switch strategy ---------------------------------------------- */

#ifdef SMLM_BUILD_SWITCH

/*
 * Where a function that selects by a switch leaves the step at the PC: in the
 * loop of the call, with the steps that the opcode's row names for it
 * (in_loop()), or outside it, with every other.
 */
typedef enum switch_part {
	SWITCH_LOOP = 1,
	SWITCH_OUTSIDE,
} switch_part_t;

/*
 * The step of an opcode in the part that holds it; in the other part, no
 * case.  The test is of constants, so nothing of the step stays there.
 */
#define	SWITCH_CASE(opcode, name)					\
	case opcode:							\
		if (in_loop(opcode) != (part == SWITCH_LOOP))		\
			break;						\
		return (take_step(SMLM_ONE_FUNCTION,			\
		    SMLM_OPERANDS_SELECTED, opcode, meaning_##name,	\
		    home, r, &o));

/*
 * Selects the step at the PC, and runs it if part holds it.  The WIDE case
 * selects once more, by the word after the prefix, so the steps test for no
 * prefix; select_prefixed() traps on a second prefix, so the loop turns at most
 * twice.  The cases come from the generated list, so none can be missing.  Any
 * other byte leaves the loop of the call (SMLM_STEP_OUTSIDE) and traps there:
 * admission lets no byte through that names no opcode, and only a broken loan
 * reaches the trap (see the top of the file).  So a row whose step is outside
 * adds nothing to the loop, whose table has the same entry for its byte as for
 * one that names no opcode.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
switch_step(switch_part_t part, smlm_home_t *home, smlm_hot_t *r)
{
	smlm_operands_t o;
	uint8_t byte;

	byte = select_plain(r, &o);
	for (;;) {
		switch (byte) {
		SMLM_ISA_OPCODE_LIST(SWITCH_CASE)
		case SMLM_ISA_WIDE_PREFIX:
			byte = select_prefixed(r, &o);
			continue;
		}
		if (part == SWITCH_LOOP)
			return (SMLM_STEP_OUTSIDE);
		__builtin_trap();
	}
}

#undef SWITCH_CASE

/*
 * One step that stands outside the loop of the call, at the PC of the hot
 * state in *home, with its draw when the window does not hold its price.
 * Writes the hot state back, and answers SMLM_STEP_GO_ON when the loop goes on,
 * at the same step after a draw, or how the call ended.
 *
 * Never inlined: the compiler gives registers to the values of a function and
 * lays its code out as a whole, so a step in the loop's function can cost each
 * program that runs the loop, one that never takes the step too.
 */
[[gnu::noinline]] static smlm_step_next_t
switch_outside(smlm_home_t *home)
{
	smlm_hot_t r = hot_of(home);
	smlm_step_next_t next;

	next = switch_step(SWITCH_OUTSIDE, home, &r);
	if (next == SMLM_STEP_DRAW)
		next = draw(home, &r);
	write_back(home, &r, next);
	return (next);
}

/*
 * The test for a step that goes on stands first and alone, so that clang
 * sends each case straight back to the selection: a loop condition that a
 * draw shares makes every step report through one test of its answer.  Never
 * inlined: in its caller the loop would share registers with the start and the
 * end of a call.  It takes the hot state as the home has it and not by
 * hot_of(), with which clang keeps the slot base on the stack on a Cortex-M33,
 * a load in nearly every step.
 */
[[gnu::noinline]] static smlm_step_next_t
switch_call(smlm_home_t *home)
{
	smlm_hot_t r = home->hot;
	smlm_step_next_t next;

	for (;;) {
		next = switch_step(SWITCH_LOOP, home, &r);
		if (next == SMLM_STEP_GO_ON)
			continue;
		if (next == SMLM_STEP_OUTSIDE) {
			write_back(home, &r, next);
			next = switch_outside(home);
			if (next != SMLM_STEP_GO_ON)
				return (next);
			read_back(home, &r);
			continue;
		}
		if (next == SMLM_STEP_DRAW)
			next = draw(home, &r);
		if (next != SMLM_STEP_GO_ON)
			break;
	}
	write_back(home, &r, next);
	return (next);
}

#endif /* SMLM_BUILD_SWITCH */

/* ---- The computed-goto strategy --------------------------------------- */

#ifdef SMLM_BUILD_GOTO

/*
 * One label per opcode, step_name, and a table of their addresses, steps,
 * indexed by the opcode byte.  A byte that names no opcode leads to
 * no_opcode, but the WIDE prefix's, which leads to the prefix label, wide.
 * Labels as values and the indirect goto are clang extensions that -Wpedantic
 * flags; they are used in goto_call() alone.
 */
#define	GOTO_LABEL(opcode, name)	&&step_##name,
#define	GOTO_NONE(byte)							\
	(byte) == SMLM_ISA_WIDE_PREFIX ? &&wide : &&no_opcode,

/* Reads the operands at the PC and jumps to the label of the opcode byte. */
#define	GOTO_NEXT	goto *steps[select_plain(&h, &o)]

/* The block of opcode: its step, then where that sends control. */
#define	GOTO_STEP(opcode, name)						\
step_##name:								\
	next = take_step(SMLM_ONE_FUNCTION, SMLM_OPERANDS_SELECTED,	\
	    opcode, meaning_##name, home, &h, &o);			\
	if (next == SMLM_STEP_GO_ON)					\
		GOTO_NEXT;						\
	if (next == SMLM_STEP_DRAW)					\
		goto at_draw;						\
	goto out;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wgnu-label-as-value"

static smlm_step_next_t
goto_call(smlm_home_t *home)
{
	static const void *const steps[] = {
		SMLM_ISA_OPCODE_BY_NUMBER(GOTO_LABEL, GOTO_NONE)
	};
	smlm_hot_t h = hot_of(home);
	smlm_operands_t o;
	smlm_step_next_t next;

	GOTO_NEXT;
at_draw:
	next = draw(home, &h);
	if (next == SMLM_STEP_GO_ON)
		GOTO_NEXT;
	goto out;

	SMLM_ISA_OPCODE_LIST(GOTO_STEP)

wide:
	goto *steps[select_prefixed(&h, &o)];
no_opcode:
	/* Not reached but by a broken loan (see the top of the file). */
	__builtin_trap();
out:
	write_back(home, &h, next);
	return (next);
}

#pragma clang diagnostic pop

#undef GOTO_LABEL
#undef GOTO_NONE
#undef GOTO_NEXT
#undef GOTO_STEP

#endif /* SMLM_BUILD_GOTO */

/* ---- The tail-call strategy ------------------------------------------- */

#ifdef SMLM_BUILD_TAIL

/*
 * A step function of the tail-call strategy.  The hot state that every
 * step reads travels in arguments: the code bytes, the slot base, the PC
 * and the window, which stay in registers with the home's address where the
 * calling convention passes five arguments in registers, as x86-64 and arm64
 * do, or has a register for the home beside those of its arguments
 * (TAIL_HOME, below).  The call's constants, read by few steps and most only
 * on a fault, are read in place in *home, so no step function holds them
 * across its step; the function that ends the call writes the rest back into
 * *home.
 *
 * Where the compiler has it for the target (SMLM_TAIL_PRESERVE_NONE,
 * runtime/cmake/dispatch.cmake), a step function has the preserve_none
 * convention: it keeps no general register for its caller but the frame
 * pointer (and on arm64 the link register), so a step that needs many
 * registers, or whose rare side calls a helper, pays for no saves on its
 * common path.  The 32-bit Arm convention passes four arguments in registers
 * and the fifth on the stack, a store and a load of the window in every step;
 * there (SMLM_TAIL_SWIFT) a step function has the swiftcall convention, which
 * is the target's own but for one more register, r10, that carries the
 * parameter marked swift_context: the home, which few steps read.
 *
 * The convention is part of this type and of each definition, so a call
 * through a table has it, and the compiler refuses a definition or a musttail
 * of another.  tail_call() is the one caller from outside.
 *
 * preserve_none passes more arguments in registers than the hot state has, so
 * there the table of the step functions travels as one more (TAIL_TABLE), and
 * no step computes its address.  Elsewhere a step names the table.
 */
#if defined(SMLM_TAIL_PRESERVE_NONE)
#define	TAIL_CONVENTION	[[clang::preserve_none]]
#define	TAIL_HOME
#define	TAIL_CARRIES_TABLE
#elif defined(SMLM_TAIL_SWIFT)
#define	TAIL_CONVENTION	[[clang::swiftcall]]
#define	TAIL_HOME	[[clang::swift_context]]
#else
#define	TAIL_CONVENTION
#define	TAIL_HOME
#endif

/* The step functions, indexed by the opcode byte. */
typedef struct tail_table tail_table_t;

/*
 * The table as the last parameter of a step function, as the argument that a
 * step function passes on and tail_call() starts with, and as a step names it.
 */
#ifdef TAIL_CARRIES_TABLE
#define	TAIL_TABLE_PARAM	, const tail_table_t *table SMLM_UNUSED
#define	TAIL_TABLE_PASSED	, table
#define	TAIL_TABLE_FIRST	, &tail_plain_table
#define	TAIL_TABLE		table
#else
#define	TAIL_TABLE_PARAM
#define	TAIL_TABLE_PASSED
#define	TAIL_TABLE_FIRST
#define	TAIL_TABLE		(&tail_plain_table)
#endif

/* The moving part of the hot state, as parameters. */
#define	TAIL_STATE							\
	const uint8_t *code, uint32_t *slots, uint32_t pc,		\
	smlm_fuel_window_t window

/* The parameters and the convention of a step function. */
#define	TAIL_PARAMS							\
	(TAIL_HOME smlm_home_t *home, TAIL_STATE TAIL_TABLE_PARAM)	\
	TAIL_CONVENTION

typedef smlm_step_next_t smlm_tail_t TAIL_PARAMS;

struct tail_table {
	smlm_tail_t	*steps[256];
};

/*
 * Two step functions per opcode: tail_step_name of the instruction without a
 * prefix, and tail_wide_name of the one with it, whose table tail_wide() alone
 * selects by.  So neither tests which form it runs, and a program that runs few
 * prefixed instructions runs none of the second set.  A byte that names no
 * opcode leads to tail_no_opcode, but the WIDE prefix's in the plain table,
 * which leads to tail_wide.  After a prefix it names no step: admission lets no
 * second prefix through, and only a broken loan (see the top of the file)
 * reaches the trap.
 */
#define	TAIL_DECLARE(opcode, name)					\
static smlm_tail_t tail_step_##name, tail_wide_##name;
#define	TAIL_ENTRY(opcode, name)	tail_step_##name,
#define	TAIL_WIDE_ENTRY(opcode, name)	tail_wide_##name,
#define	TAIL_NONE_WIDE(byte)		tail_no_opcode,
#define	TAIL_NONE(byte)							\
	(byte) == SMLM_ISA_WIDE_PREFIX ? tail_wide : tail_no_opcode,

SMLM_ISA_OPCODE_LIST(TAIL_DECLARE)
static smlm_tail_t tail_wide;
static smlm_tail_t tail_cold;
static smlm_tail_t tail_draw;
static smlm_tail_t tail_stopped;
static smlm_tail_t tail_no_opcode;

static const tail_table_t tail_plain_table = { {
	SMLM_ISA_OPCODE_BY_NUMBER(TAIL_ENTRY, TAIL_NONE)
} };
static const tail_table_t tail_wide_table = { {
	SMLM_ISA_OPCODE_BY_NUMBER(TAIL_WIDE_ENTRY, TAIL_NONE_WIDE)
} };

/*
 * The hot state of a step function: its arguments, the constants in *home
 * by pointer, and in the build that counts it the work kept in *home.
 */
[[gnu::always_inline]] static inline smlm_hot_t
tail_hot(smlm_home_t *home, TAIL_STATE)
{
	return ((smlm_hot_t){
		.call = &home->constants,
		.code = code,
		.slots = slots,
		.pc = pc,
		.window = window,
#ifdef SMLM_COUNT_WORK
		.work = home->hot.work,
#endif
	});
}

/*
 * Keeps the fuel work of r in *home before control passes on, in a build
 * that counts it; elsewhere it is nothing.
 */
static inline void
tail_keep_work(smlm_home_t *home, const smlm_hot_t *r)
{
#ifdef SMLM_COUNT_WORK
	home->hot.work = r->work;
#else
	(void)home;
	(void)r;
#endif
}

/* Passes control to the step function f with the hot state r. */
#define	TAIL_PASS(f) do {						\
	tail_keep_work(home, &r);					\
	[[clang::musttail]] return ((f)(home, r.code, r.slots, r.pc,	\
	    r.window TAIL_TABLE_PASSED));				\
} while (0)

/* Passes control to the step function of the instruction at r's PC. */
#define	TAIL_NEXT	TAIL_PASS(					\
	TAIL_TABLE->steps[opcode_byte(r.code, r.pc)])

/*
 * Passes control where a step function goes after its step told it next: the
 * next step, the cold leg of the same step, a draw, which is told the price
 * of the pending step in *home, or out of the call, which for a step that a
 * poll in place stopped is a function of its own (tail_stopped()), so that
 * the many steps that draw share it.
 */
#define	TAIL_AFTER(next) do {						\
	if ((next) == SMLM_STEP_GO_ON)					\
		TAIL_NEXT;						\
	if ((next) == SMLM_STEP_COLD)					\
		TAIL_PASS(tail_cold);					\
	if ((next) == SMLM_STEP_STOPPED)				\
		TAIL_PASS(tail_stopped);				\
	if ((next) == SMLM_STEP_DRAW) {					\
		home->hot.need = r.need;				\
		TAIL_PASS(tail_draw);					\
	}								\
	write_back(home, &r, (next));					\
	return (next);							\
} while (0)

/* The two step functions of opcode. */
#define	TAIL_STEP(opcode, name)						\
TAIL_FUNCTION(tail_step_##name, SMLM_OPERANDS_PLAIN, opcode, name)	\
TAIL_FUNCTION(tail_wide_##name, SMLM_OPERANDS_PREFIXED, opcode, name)

/* The step function of opcode that finds its operands as from says. */
#define	TAIL_FUNCTION(function, from, opcode, name)			\
static smlm_step_next_t							\
function TAIL_PARAMS							\
{									\
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);		\
	smlm_step_next_t next;						\
									\
	next = take_step(SMLM_STEP_FUNCTIONS, from, opcode,		\
	    meaning_##name, home, &r, NULL);				\
	TAIL_AFTER(next);						\
}

SMLM_ISA_OPCODE_LIST(TAIL_STEP)

/*
 * The function of a WIDE prefix: passes control to the step function, of those
 * that read a prefix, of the opcode of the word after the prefix.  The PC stays
 * at the prefix, the start of the instruction.
 */
static smlm_step_next_t
tail_wide TAIL_PARAMS
{
	[[clang::musttail]] return (tail_wide_table.steps[opcode_byte(code,
	    pc + 1)](home, code, slots, pc, window TAIL_TABLE_PASSED));
}

/*
 * The cold leg (cold_step()) of the step at the PC, whose step function was
 * told SMLM_STEP_COLD and passed control here with its hot state as the step
 * left it, charged and started.  The opcode is read again from the code,
 * through a WIDE prefix.
 */
static smlm_step_next_t
tail_cold TAIL_PARAMS
{
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);
	smlm_operands_t o;
	smlm_step_next_t next;
	uint8_t byte;

	byte = select_plain(&r, &o);
	if (byte == SMLM_ISA_WIDE_PREFIX)
		byte = select_prefixed(&r, &o);
	next = cold_step((smlm_isa_opcode_t)byte, &r, &o);
	TAIL_AFTER(next);
}

/*
 * The draw itself, for the price that *home holds, leaving in *home the
 * window it was handed or the new one.  Never inlined: it may call the
 * observer of the polls through a pointer, and the cycle of tail calls would
 * then hold a call that returns, so nothing would bound the stack.
 */
[[gnu::noinline]] static smlm_step_next_t
tail_poll(smlm_home_t *home, smlm_fuel_window_t window)
{
	home->hot.window = window;
	return (draw(home, &home->hot));
}

/*
 * The end of a window that its last step function did not draw in place
 * (draw_in_place()): a draw for the step at the PC, whose price that function
 * left in *home, then that step again, or the end of the call.  Never inlined,
 * so that a step function only passes control here.
 */
[[gnu::noinline]] static smlm_step_next_t
tail_draw TAIL_PARAMS
{
	smlm_step_next_t next = tail_poll(home, window);
	smlm_hot_t r = tail_hot(home, code, slots, pc, home->hot.window);

	if (next == SMLM_STEP_GO_ON)
		TAIL_NEXT;
	r.need = home->hot.need;
	write_back(home, &r, next);
	return (next);
}

/* The end of a call that a poll in place stopped. */
[[gnu::noinline]] static smlm_step_next_t
tail_stopped TAIL_PARAMS
{
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);

	write_back(home, &r, SMLM_STEP_STOPPED);
	return (SMLM_STEP_STOPPED);
}

static smlm_step_next_t
tail_no_opcode TAIL_PARAMS
{
	/* Not reached but by a broken loan (see the top of the file). */
	(void)home;
	(void)code;
	(void)slots;
	(void)pc;
	(void)window;
	__builtin_trap();
}

/*
 * The way into the step functions, to that of the instruction at the PC, with
 * the target's own convention: it saves the registers that its caller expects
 * kept and the steps do not keep.  Never inlined, because clang on arm64 (seen
 * with 22 and 23) does not save the base pointer of a caller that has one
 * (interpret() under AddressSanitizer) around a call of a preserve_none
 * function, and the steps overwrite it.
 */
[[gnu::noinline]] static smlm_step_next_t
tail_call(smlm_home_t *home)
{
	const smlm_hot_t *h = &home->hot;

	return (tail_plain_table.steps[opcode_byte(h->code, h->pc)](home,
	    h->code, h->slots, h->pc, h->window TAIL_TABLE_FIRST));
}

#undef TAIL_CONVENTION
#undef TAIL_HOME
#undef TAIL_PARAMS
#undef TAIL_CARRIES_TABLE
#undef TAIL_TABLE_PARAM
#undef TAIL_TABLE_PASSED
#undef TAIL_TABLE_FIRST
#undef TAIL_TABLE
#undef TAIL_STATE
#undef TAIL_DECLARE
#undef TAIL_ENTRY
#undef TAIL_NONE
#undef TAIL_WIDE_ENTRY
#undef TAIL_NONE_WIDE
#undef TAIL_PASS
#undef TAIL_NEXT
#undef TAIL_AFTER
#undef TAIL_STEP
#undef TAIL_FUNCTION

#endif /* SMLM_BUILD_TAIL */

/* ---- The entries ------------------------------------------------------- */

smlm_call_t
smlm_interpret(smlm_process_t *process, smlm_fuel_t quantum,
    const smlm_stop_reader_t *stop)
{
#if defined(SMLM_DISPATCH_IS_SWITCH)
	return (interpret(switch_call, process, quantum, stop, NULL, NULL));
#elif defined(SMLM_DISPATCH_IS_GOTO)
	return (interpret(goto_call, process, quantum, stop, NULL, NULL));
#elif defined(SMLM_DISPATCH_IS_TAIL)
	return (interpret(tail_call, process, quantum, stop, NULL, NULL));
#else
#error "the build names no dispatch strategy (runtime/cmake/dispatch.cmake)"
#endif
}

#ifdef SMLM_EVERY_DISPATCH
smlm_call_t
smlm_interpret_by(smlm_dispatch_t dispatch, smlm_process_t *process,
    smlm_fuel_t quantum, const smlm_stop_reader_t *stop,
    smlm_call_work_t *work, smlm_pc_counts_t *pc_counts)
{
	smlm_call_t call;

	if (pc_counts != NULL) {
		/*
		 * Not reached: the caller sizes the buffer to the code, so
		 * every PC a step starts at indexes it.
		 */
		if (pc_counts->counts == NULL || pc_counts->units !=
		    smlm_code_length(process->code).raw)
			__builtin_trap();
	}
	switch (dispatch) {
	case SMLM_DISPATCH_SWITCH:
		call = interpret(switch_call, process, quantum, stop,
		    pc_counts, work);
		break;
	case SMLM_DISPATCH_GOTO:
		call = interpret(goto_call, process, quantum, stop, pc_counts,
		    work);
		break;
	case SMLM_DISPATCH_TAIL:
		call = interpret(tail_call, process, quantum, stop, pc_counts,
		    work);
		break;
	default:
		/* Not reached: the caller passes a member of smlm_dispatch_t. */
		__builtin_trap();
	}
	return (call);
}
#endif

/*
 * Leaves the fuel work of the call in home in *work, unless work is NULL,
 * in the build that counts it; elsewhere it is nothing.
 */
static inline void
leave_work(smlm_call_work_t *work, const smlm_home_t *home)
{
#ifdef SMLM_COUNT_WORK
	if (work != NULL)
		*work = home->hot.work;
#else
	(void)work;
	(void)home;
#endif
}

/*
 * A call of the interpreter under strategy, which is a constant where the
 * entries call it.  In the build that counts the fuel work, pc_counts is
 * where the steps count the instructions they start (count_start(),
 * count_resumption()), or NULL.  There too, work is where the call leaves
 * its fuel work, or NULL; a call on a process that has ended runs no step,
 * so its work is none.  Elsewhere both are NULL and unused.
 */
[[gnu::always_inline]] static inline smlm_call_t
interpret(smlm_strategy_t *strategy, smlm_process_t *process,
    smlm_fuel_t quantum, const smlm_stop_reader_t *stop,
    smlm_pc_counts_t *pc_counts, smlm_call_work_t *work)
{
	smlm_home_t home = {
		.constants = {
			.process = process,
			.objects = process->objects,
			.functions = smlm_code_functions(process->code),
#ifdef SMLM_COUNT_WORK
			.pc_counts = pc_counts,
#endif
		},
		.hot = {
			.call = &home.constants,
			.code = smlm_code_bytes(process->code),
			.slots = process->stack + process->base.raw,
			.pc = process->pc.raw,
			.need = 0,
		},
	};
	smlm_call_t call;
	smlm_step_next_t next;
	smlm_fuel_t left;

#ifndef SMLM_COUNT_WORK
	(void)pc_counts;
#endif
	if (process->status != SMLM_ISA_STATUS_READY) {
		leave_work(work, &home);
		return (ended(process, quantum));
	}
	home.hot.window = smlm_fuel_window_open(&home.reserve, quantum, stop);
	next = strategy(&home);
	leave_work(work, &home);
	left = smlm_fuel_window_left(home.hot.window, &home.reserve);

	/*
	 * Out of fuel or stopped, the PC names the pending step; after a
	 * YIELD, the instruction after it; waiting, the receive that found
	 * nothing; at an end, the instruction that ended it.
	 */
	process->pc = smlm_code_units(home.hot.pc);
	process->base = smlm_words((uint32_t)(home.hot.slots - process->stack));
	if (next == SMLM_STEP_OUT_OF_FUEL)
		call = (smlm_call_t){
			.result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			.needed = smlm_fuel(home.hot.need),
			.left = left,
		};
	else if (next == SMLM_STEP_STOPPED)
		call = (smlm_call_t){
			.result = SMLM_ISA_RESULT_STOPPED,
			.left = left,
		};
	else if (next == SMLM_STEP_YIELDED)
		call = (smlm_call_t){
			.result = SMLM_ISA_RESULT_YIELDED,
			.left = left,
		};
	else if (next == SMLM_STEP_WAITING)
		call = (smlm_call_t){
			.result = SMLM_ISA_RESULT_WAITING,
			.left = left,
		};
	else
		call = ended(process, left);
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

smlm_words_t
smlm_process_base(const smlm_process_t *process)
{
	return (process->base);
}

smlm_region_state_t
smlm_process_region(const smlm_process_t *process)
{
	return (smlm_region_now(process->regions));
}

uint32_t
smlm_process_depth(const smlm_process_t *process)
{
	return (smlm_region_depth(process->regions));
}

bool
smlm_process_mark(const smlm_process_t *process, uint32_t level,
    smlm_region_state_t *saved)
{
	return (smlm_region_mark(process->regions, level, saved));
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

/*
 * The result of an ended process, which every call on it returns.  The
 * switch names every status and has no default, so a status added to
 * spec/isa fails the build here (-Wswitch-enum) until it has its result.
 */
static smlm_call_t
ended(const smlm_process_t *process, smlm_fuel_t left)
{
	switch (process->status) {
	case SMLM_ISA_STATUS_HALTED:
		return ((smlm_call_t){
			.result = SMLM_ISA_RESULT_HALTED,
			.value = process->value,
			.left = left,
		});
	case SMLM_ISA_STATUS_RETURNED:
		return ((smlm_call_t){
			.result = SMLM_ISA_RESULT_RETURNED,
			.words = process->value,
			.left = left,
		});
	case SMLM_ISA_STATUS_FAULTED:
		return ((smlm_call_t){
			.result = SMLM_ISA_RESULT_FAULTED,
			.fault = process->fault,
			.left = left,
		});
	case SMLM_ISA_STATUS_READY:
		break;
	}
	/* Not reached: interpret() calls this only for a process that ended. */
	__builtin_trap();
}
