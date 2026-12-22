/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter: the start of a process, the passing of control from one
 * step to the next, and the saved state.  What each instruction does, the
 * check point of block fuel charging, the draw of a window, the step that
 * every instruction shares and the decision after each step are in steps.h,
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
 * the opcode byte of the unit at the PC alone, the WIDE prefix having an
 * entry of its own that selects by the byte of the word after it; it runs
 * the step by passing take_step() the opcode and its meaning from the list
 * of opcodes generated from spec/isa, and take_step() reads the operands
 * once the step is selected; and it goes where take_step() says, so it
 * names no opcode and decides nothing about fuel.  The switch and goto
 * strategies have take_step() run the cold leg of a step in place; the
 * tail-call strategy has it answer SMLM_STEP_COLD and runs the leg in a
 * step function of its own (cold_step()), so that a hot step function
 * makes no call (smlm_layout_t), and draws in the step function itself where
 * the draw calls nothing.  Each strategy
 * instantiates its dispatch once for each payment of smlm_payment_t, with
 * the payment a constant.  Code with advances starts at a check point and
 * goes from paid run to check point while the window holds each run; code
 * without them, and a check point that cannot pay its run, go to the
 * per-step path, which runs to the end of the window.  There a draw ends
 * the call or begins a window, which starts like the call.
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
 * value of the opcode byte: the WIDE prefix's leads to the prefix entry of
 * the same table, and any other byte that names no opcode to a trap, as the
 * switch traps after its cases: admission lets no such byte through, and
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
 * count_run(), count_check(), count_poll(), count_start() and the counts of
 * the window loads), and no
 * other build does.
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
 * A dispatch strategy's run of a call: from the PC of the hot state in
 * *home to the end of the call, paid as its advances allow, with the hot
 * state written back.  Returns how the call ended: out of fuel, stopped,
 * yielded or ended.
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
	    &entry, &rule))
		return ((smlm_start_outcome_t){ .refused = rule });

	/* The stack holds no argument word, so all of it is zero. */
	for (i = 0; i < request.stack_words.raw; i++)
		request.stack[i] = 0;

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
	p->pc = entry.entry;
	p->status = SMLM_ISA_STATUS_READY;
	*process = p;
	return ((smlm_start_outcome_t){ .started = true });
}

/* ---- The switch strategy ---------------------------------------------- */

#ifdef SMLM_BUILD_SWITCH

/* The step of an opcode: a case for each member of the generated list. */
#define	SWITCH_CASE(opcode, name)					\
	case opcode:							\
		return (take_step(payment, SMLM_ONE_FUNCTION, opcode,	\
		    meaning_##name, home, r));

/*
 * Runs the step at the PC, paid by payment, selected by byte, the opcode
 * byte at the PC.  The WIDE case selects once more by the byte of the word
 * after the prefix, which prefixed_opcode_byte() traps on if it is a
 * prefix too, so the loop turns at most twice.  The cases come from the
 * generated list, so none can be missing; no default: admission lets no
 * other byte through.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
switch_step(smlm_payment_t payment, uint8_t byte, smlm_home_t *home,
    smlm_hot_t *r)
{
	for (;;) {
		switch (byte) {
		SMLM_ISA_OPCODE_LIST(SWITCH_CASE)
		case SMLM_ISA_WIDE_PREFIX:
			byte = prefixed_opcode_byte(r->code, r->pc);
			continue;
		}
		/* Not reached but by a broken loan (see the top of the file). */
		__builtin_trap();
	}
}

#undef SWITCH_CASE

/*
 * The steps from the PC paid by payment, up to the first that goes on to a
 * check point, does not fit the window or ends the call.
 */
[[gnu::always_inline]] static inline smlm_step_next_t
switch_steps(smlm_payment_t payment, smlm_home_t *home, smlm_hot_t *r)
{
	smlm_step_next_t next;

	do
		next = switch_step(payment, opcode_byte(r->code, r->pc), home,
		    r);
	while (next == SMLM_STEP_GO_ON);
	return (next);
}

/*
 * A turn of the outer loop is a window.  Paid runs follow one another while
 * the window holds each; then, or at once for code without advances, the
 * per-step path runs to the end of the window, where a draw begins the next
 * or ends the call.  Each payment's steps appear once.
 */
static smlm_step_next_t
switch_call(smlm_home_t *home)
{
	smlm_hot_t r = home->hot;
	smlm_step_next_t next;

	do {
		next = SMLM_STEP_CHECK_POINT;
		if (window_payment(home, &r) == SMLM_PAID_RUN)
			do
				next = switch_steps(SMLM_PAID_RUN, home, &r);
			while (next == SMLM_STEP_CHECK_POINT &&
			    check_point(&r) == SMLM_PAID_RUN);
		if (next == SMLM_STEP_CHECK_POINT)
			next = switch_steps(SMLM_PER_STEP, home, &r);
		if (next == SMLM_STEP_DRAW)
			next = draw(home, &r);
	} while (next == SMLM_STEP_CHECK_POINT);
	write_back(home, &r, next);
	return (next);
}

#endif /* SMLM_BUILD_SWITCH */

/* ---- The computed-goto strategy --------------------------------------- */

#ifdef SMLM_BUILD_GOTO

/*
 * One label per payment and opcode, per_step_name and paid_name, and a
 * table of their addresses per payment, per_step and paid, indexed by the
 * opcode byte.  A byte that names no opcode leads to no_opcode, but the
 * WIDE prefix's, which leads to the payment's prefix label, per_step_wide
 * or paid_wide.  Labels as values and the indirect goto are clang
 * extensions that -Wpedantic flags; they are used in goto_call() alone.
 */
#define	GOTO_PER_STEP_LABEL(opcode, name)	&&per_step_##name,
#define	GOTO_PAID_LABEL(opcode, name)		&&paid_##name,
#define	GOTO_NONE(table, byte)						\
	(byte) == SMLM_ISA_WIDE_PREFIX ? &&table##_wide : &&no_opcode,
#define	GOTO_PER_STEP_NONE(byte)	GOTO_NONE(per_step, byte)
#define	GOTO_PAID_NONE(byte)		GOTO_NONE(paid, byte)

/* Jumps to the label in table of the opcode byte at the PC. */
#define	GOTO_NEXT(table)	goto *table[opcode_byte(h.code, h.pc)]

/*
 * The block of opcode paid by payment: its step, then where after() sends
 * control.  On the per-step path after() never answers a check point, and
 * only there does it answer a draw.
 */
#define	GOTO_STEP(table, payment, opcode, name)				\
table##_##name:								\
	next = take_step(payment, SMLM_ONE_FUNCTION, opcode,		\
	    meaning_##name, home, &h);					\
	if (next == SMLM_STEP_GO_ON)					\
		GOTO_NEXT(table);					\
	if (next == SMLM_STEP_CHECK_POINT)				\
		goto at_check_point;					\
	if (next == SMLM_STEP_DRAW)					\
		goto at_draw;						\
	goto out;

#define	GOTO_PER_STEP(opcode, name)					\
	GOTO_STEP(per_step, SMLM_PER_STEP, opcode, name)
#define	GOTO_PAID(opcode, name)						\
	GOTO_STEP(paid, SMLM_PAID_RUN, opcode, name)

/*
 * The prefix label of table: jumps to the label in table of the opcode of
 * the word after the WIDE prefix at the PC.
 */
#define	GOTO_WIDE(table)						\
table##_wide:								\
	goto *table[prefixed_opcode_byte(h.code, h.pc)];

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wgnu-label-as-value"

static smlm_step_next_t
goto_call(smlm_home_t *home)
{
	static const void *const per_step[] = {
		SMLM_ISA_OPCODE_BY_NUMBER(GOTO_PER_STEP_LABEL,
		    GOTO_PER_STEP_NONE)
	};
	static const void *const paid[] = {
		SMLM_ISA_OPCODE_BY_NUMBER(GOTO_PAID_LABEL, GOTO_PAID_NONE)
	};
	static_assert(sizeof(per_step) == 256 * sizeof(per_step[0]) &&
	    sizeof(paid) == 256 * sizeof(paid[0]),
	    "a label table has no entry for some opcode byte");
	smlm_hot_t h = home->hot;
	smlm_step_next_t next;

at_window:
	if (window_payment(home, &h) == SMLM_PAID_RUN)
		GOTO_NEXT(paid);
	GOTO_NEXT(per_step);
at_check_point:
	if (check_point(&h) == SMLM_PAID_RUN)
		GOTO_NEXT(paid);
	GOTO_NEXT(per_step);
at_draw:
	next = draw(home, &h);
	if (next == SMLM_STEP_CHECK_POINT)
		goto at_window;
	goto out;

	SMLM_ISA_OPCODE_LIST(GOTO_PER_STEP)
	SMLM_ISA_OPCODE_LIST(GOTO_PAID)

	GOTO_WIDE(per_step)
	GOTO_WIDE(paid)

no_opcode:
	/* Not reached but by a broken loan (see the top of the file). */
	__builtin_trap();
out:
	write_back(home, &h, next);
	return (next);
}

#pragma clang diagnostic pop

#undef GOTO_PER_STEP_LABEL
#undef GOTO_PAID_LABEL
#undef GOTO_NONE
#undef GOTO_PER_STEP_NONE
#undef GOTO_PAID_NONE
#undef GOTO_NEXT
#undef GOTO_STEP
#undef GOTO_PER_STEP
#undef GOTO_PAID
#undef GOTO_WIDE

#endif /* SMLM_BUILD_GOTO */

/* ---- The tail-call strategy ------------------------------------------- */

#ifdef SMLM_BUILD_TAIL

/*
 * A step function of the tail-call strategy.  The hot state that every
 * step reads travels in arguments: the code bytes, the slot base, the PC
 * and the window, which stay in registers where the calling convention
 * passes five arguments in registers (x86-64 and arm64 do; the Arm
 * convention of the M55 passes four, so there the window goes through the
 * stack, tracker idea tail_arguments_in_registers_on_m55).  The call's
 * constants, read by few steps and most only on a fault, are read in
 * place in *home, so no step function holds them across its step; the
 * function that ends the call writes the rest back into *home.
 *
 * Where the compiler has it for the target (SMLM_TAIL_PRESERVE_NONE,
 * runtime/cmake/dispatch.cmake), a step function has the preserve_none
 * convention: it keeps no general register for its caller but the frame
 * pointer (and on arm64 the link register), so a step that needs many
 * registers, or whose rare side calls a helper, pays for no saves on its
 * common path.  The convention is part of this type, so a call through a
 * table has it, a definition takes it from its declaration, and the
 * compiler refuses a musttail between two conventions.  tail_call() is the
 * one caller from outside.
 */
#ifdef SMLM_TAIL_PRESERVE_NONE
#define	TAIL_CONVENTION	[[clang::preserve_none]]
#else
#define	TAIL_CONVENTION
#endif

typedef smlm_step_next_t smlm_tail_t(smlm_home_t *home, const uint8_t *code,
    uint32_t *slots, uint32_t pc, smlm_fuel_window_t window) TAIL_CONVENTION;

#define	TAIL_PARAMS							\
	smlm_home_t *home, const uint8_t *code, uint32_t *slots,	\
	uint32_t pc, smlm_fuel_window_t window

/*
 * One step function per payment and opcode, tail_per_step_name and
 * tail_paid_name.  A byte that names no opcode leads to tail_no_opcode,
 * but the WIDE prefix's, which leads to the payment's prefix function,
 * tail_per_step_wide or tail_paid_wide.
 */
#define	TAIL_DECLARE(opcode, name)					\
	static smlm_tail_t tail_per_step_##name;			\
	static smlm_tail_t tail_paid_##name;
#define	TAIL_PER_STEP_ENTRY(opcode, name)	tail_per_step_##name,
#define	TAIL_PAID_ENTRY(opcode, name)		tail_paid_##name,
#define	TAIL_NONE(table, byte)						\
	(byte) == SMLM_ISA_WIDE_PREFIX ? table##_wide : tail_no_opcode,
#define	TAIL_PER_STEP_NONE(byte)	TAIL_NONE(tail_per_step, byte)
#define	TAIL_PAID_NONE(byte)		TAIL_NONE(tail_paid, byte)

SMLM_ISA_OPCODE_LIST(TAIL_DECLARE)
static smlm_tail_t tail_per_step_wide;
static smlm_tail_t tail_paid_wide;
static smlm_tail_t tail_per_step_cold;
static smlm_tail_t tail_paid_cold;
static smlm_tail_t tail_check_point;
static smlm_tail_t tail_window;
static smlm_tail_t tail_draw;
static smlm_tail_t tail_stopped;
static smlm_tail_t tail_no_opcode;

/* The step functions of each payment, indexed by the opcode byte. */
static smlm_tail_t *const tail_per_step[] = {
	SMLM_ISA_OPCODE_BY_NUMBER(TAIL_PER_STEP_ENTRY, TAIL_PER_STEP_NONE)
};
static smlm_tail_t *const tail_paid[] = {
	SMLM_ISA_OPCODE_BY_NUMBER(TAIL_PAID_ENTRY, TAIL_PAID_NONE)
};
static_assert(sizeof(tail_per_step) == 256 * sizeof(tail_per_step[0]) &&
    sizeof(tail_paid) == 256 * sizeof(tail_paid[0]),
    "a step-function table has no entry for some opcode byte");

/*
 * The hot state of a step function: its arguments, the constants in *home
 * by pointer, and in the build that counts it the work kept in *home.
 */
[[gnu::always_inline]] static inline smlm_hot_t
tail_hot(TAIL_PARAMS)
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
	    r.window));							\
} while (0)

/* Passes control to the step function of the instruction at r's PC. */
#define	TAIL_NEXT(table)	TAIL_PASS(table[opcode_byte(r.code, r.pc)])

/*
 * Passes control where a step function of table goes after its step told
 * it next: the next step, a check point, the cold leg of the same step in
 * the payment's cold function (table_cold), a draw, which is told the price
 * of the pending step in *home, or out of the call, which for a step that a
 * poll in place stopped is a function of its own (tail_stopped()), so that
 * the many steps that draw share it.  On the per-step path
 * after() never answers a check point, and only there does it answer a
 * draw.
 */
#define	TAIL_AFTER(table, next) do {					\
	if ((next) == SMLM_STEP_GO_ON)					\
		TAIL_NEXT(table);					\
	if ((next) == SMLM_STEP_CHECK_POINT)				\
		TAIL_PASS(tail_check_point);				\
	if ((next) == SMLM_STEP_COLD)					\
		TAIL_PASS(table##_cold);				\
	if ((next) == SMLM_STEP_STOPPED)				\
		TAIL_PASS(tail_stopped);				\
	if ((next) == SMLM_STEP_DRAW) {					\
		home->hot.need = r.need;				\
		TAIL_PASS(tail_draw);					\
	}								\
	write_back(home, &r, (next));					\
	return (next);							\
} while (0)

/*
 * The step function of opcode paid by payment.  A step of the per-step path
 * that drew a window whose check point paid the run at the step passes
 * control to its own function on the paid path, by name.
 */
#define	TAIL_STEP(table, payment, opcode, name)				\
static smlm_step_next_t							\
table##_##name(TAIL_PARAMS)						\
{									\
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);		\
	smlm_step_next_t next;						\
									\
	next = take_step(payment, SMLM_STEP_FUNCTIONS, opcode,		\
	    meaning_##name, home, &r);					\
	if (next == SMLM_STEP_RUN_PAID)					\
		TAIL_PASS(tail_paid_##name);				\
	TAIL_AFTER(table, next);					\
}

#define	TAIL_PER_STEP(opcode, name)					\
	TAIL_STEP(tail_per_step, SMLM_PER_STEP, opcode, name)
#define	TAIL_PAID(opcode, name)						\
	TAIL_STEP(tail_paid, SMLM_PAID_RUN, opcode, name)

SMLM_ISA_OPCODE_LIST(TAIL_PER_STEP)
SMLM_ISA_OPCODE_LIST(TAIL_PAID)

/*
 * The function of a WIDE prefix in table: passes control to the step
 * function in table of the opcode of the word after the prefix.
 */
#define	TAIL_WIDE(table)						\
static smlm_step_next_t							\
table##_wide(TAIL_PARAMS)						\
{									\
	[[clang::musttail]] return (table[prefixed_opcode_byte(code,	\
	    pc)](home, code, slots, pc, window));			\
}

TAIL_WIDE(tail_per_step)
TAIL_WIDE(tail_paid)

/*
 * The cold function of table: the cold leg (cold_step()) of the step at the
 * PC, paid by payment, whose step function was told SMLM_STEP_COLD and
 * passed control here with its hot state as the step left it, charged and
 * started.  The opcode is read again from the code, through a WIDE prefix.
 */
#define	TAIL_COLD(table, payment)					\
static smlm_step_next_t							\
table##_cold(TAIL_PARAMS)						\
{									\
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);		\
	smlm_step_next_t next;						\
	uint8_t byte;							\
									\
	byte = opcode_byte(code, pc);					\
	if (byte == SMLM_ISA_WIDE_PREFIX)				\
		byte = prefixed_opcode_byte(code, pc);			\
	next = cold_step(payment, (smlm_isa_opcode_t)byte, &r);		\
	TAIL_AFTER(table, next);					\
}

TAIL_COLD(tail_per_step, SMLM_PER_STEP)
TAIL_COLD(tail_paid, SMLM_PAID_RUN)

/* A check point, then the step at the PC paid as it chooses. */
static smlm_step_next_t
tail_check_point(TAIL_PARAMS)
{
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);

	if (check_point(&r) == SMLM_PAID_RUN)
		TAIL_NEXT(tail_paid);
	TAIL_NEXT(tail_per_step);
}

/* The beginning of a window, then the step at the PC paid as it chooses. */
static smlm_step_next_t
tail_window(TAIL_PARAMS)
{
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);

	if (window_payment(home, &r) == SMLM_PAID_RUN)
		TAIL_NEXT(tail_paid);
	TAIL_NEXT(tail_per_step);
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
 * (draw_in_place()): a draw for the step at the PC, whose price that
 * function left in *home, then the beginning of the next window, or the end
 * of the call.  Never inlined, so that a step function only passes control
 * here.
 */
[[gnu::noinline]] static smlm_step_next_t
tail_draw(TAIL_PARAMS)
{
	smlm_step_next_t next = tail_poll(home, window);
	smlm_hot_t r = tail_hot(home, code, slots, pc, home->hot.window);

	if (next == SMLM_STEP_CHECK_POINT)
		TAIL_PASS(tail_window);
	r.need = home->hot.need;
	write_back(home, &r, next);
	return (next);
}

/* The end of a call that a poll in place stopped. */
[[gnu::noinline]] static smlm_step_next_t
tail_stopped(TAIL_PARAMS)
{
	smlm_hot_t r = tail_hot(home, code, slots, pc, window);

	write_back(home, &r, SMLM_STEP_STOPPED);
	return (SMLM_STEP_STOPPED);
}

static smlm_step_next_t
tail_no_opcode(TAIL_PARAMS)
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
 * The way into the step functions, with the target's own convention: it
 * saves the registers that its caller expects kept and the steps do not
 * keep.  Never inlined, because clang on arm64 (seen with 22 and 23) does
 * not save the base pointer of a caller that has one (interpret() under
 * AddressSanitizer) around a call of a preserve_none function, and the
 * steps overwrite it.
 */
[[gnu::noinline]] static smlm_step_next_t
tail_call(smlm_home_t *home)
{
	const smlm_hot_t *h = &home->hot;

	return (tail_window(home, h->code, h->slots, h->pc, h->window));
}

#undef TAIL_CONVENTION
#undef TAIL_PARAMS
#undef TAIL_DECLARE
#undef TAIL_PER_STEP_ENTRY
#undef TAIL_PAID_ENTRY
#undef TAIL_NONE
#undef TAIL_PER_STEP_NONE
#undef TAIL_PAID_NONE
#undef TAIL_PASS
#undef TAIL_NEXT
#undef TAIL_AFTER
#undef TAIL_STEP
#undef TAIL_COLD
#undef TAIL_PER_STEP
#undef TAIL_PAID
#undef TAIL_WIDE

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
			.advances = smlm_code_advances(process->code),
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
	 * YIELD, the instruction after it; at an end, the instruction that
	 * ended it.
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
