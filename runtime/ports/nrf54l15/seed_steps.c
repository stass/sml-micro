/* SPDX-License-Identifier: BSD-2-Clause */

/*
 * The stack bound's seeds of dispatch: two small interpreters of one code,
 * one by tail calls through a constant table of step functions and one by
 * computed goto through a constant table of labels.  The bound accepts them
 * as they are (none) and refuses each fault planted in one of them, selected
 * by SMLM_NRF54L15_SEED_STEPS_<fault>:
 *
 *   none                nothing planted;
 *   kept_frame          a step calls the next step and works on its answer,
 *                       so its frame stays;
 *   unmarked            a step's call of the next step is not marked
 *                       musttail, though this build makes it a jump;
 *   held_elsewhere      a variable holds a step's address too, so another
 *                       call than the dispatch may reach it;
 *   entry_read          a function that does not dispatch reads a step's
 *                       address out of the table;
 *   large_frame         a step has a frame larger than the main stack;
 *   writable_table      the steps' pointers are loaded from a table that
 *                       can change;
 *   altered_table       a step passes on another address than that of the
 *                       table it was handed;
 *   kept_table          a step keeps the address of the table it was handed
 *                       in a variable, so another function may read an entry;
 *   assembly_table      a step hands its table to inline assembly;
 *   declared_step       a pointer the target file gives a step for calls the
 *                       step with another table;
 *   aliased_step        the step is called with another table by a second
 *                       name;
 *   branched_step       assembly branches to a step with another table;
 *   unknown_call        a step hands its table to a pointer's function;
 *   goto_anywhere       a jump to an address that came from elsewhere;
 *   label_held          the address of a place inside a function that has
 *                       no computed goto.
 *
 * Each fault's firmware is built only by its test, which expects the
 * refusal; none runs.
 */

#include <stdint.h>

#include "nrf54l15.h"
#include "smlm_run.h"

/* The code: pairs of an opcode and an operand. */
enum { SEED_ADD, SEED_SUB, SEED_HALT, SEED_SCALED, SEED_OPCODES = 16 };

static const uint8_t code_bytes[] = {
	SEED_ADD, 5, SEED_SUB, 2, SEED_HALT, 0
};
/* Read once, so the compiler cannot run the code itself. */
static const uint8_t *volatile seed_code = code_bytes;

/* ---- Tail calls -------------------------------------------------------- */

#if defined(SMLM_NRF54L15_SEED_STEPS_declared_step)
/* The name that a line of the target file gives. */
#define	step_sub	step_declared
#endif

/* A step is handed the table of the steps, and hands it on. */
#if defined(SMLM_NRF54L15_SEED_STEPS_writable_table)
typedef volatile struct seed_table seed_table_t;
#else
typedef const struct seed_table seed_table_t;
#endif

#define	SEED_PARAMS							\
	(const uint8_t *code, uint32_t sum, seed_table_t *table)

typedef uint32_t seed_step_t SEED_PARAMS;

struct seed_table {
	seed_step_t	*steps[SEED_OPCODES];
};

/*
 * Never inlined, and of more opcodes than clang turns a call through a
 * constant table into a choice of direct calls for, so that every variant
 * dispatches through the table.
 */
[[gnu::noinline]] static seed_step_t step_add, step_sub, step_halt;

/* The opcodes that end the run with the sum scaled by their number. */
#define	SEED_SCALED_LIST(X)						\
	X(3) X(4) X(5) X(6) X(7) X(8) X(9) X(10) X(11) X(12) X(13)	\
	X(14) X(15)
#define	SEED_DECLARE(n)	[[gnu::noinline]] static seed_step_t step_scaled_##n;
#define	SEED_ENTRY(n)	step_scaled_##n,
SEED_SCALED_LIST(SEED_DECLARE)

static seed_table_t seed_steps = { {
	step_add, step_sub, step_halt, SEED_SCALED_LIST(SEED_ENTRY)
} };

#if defined(SMLM_NRF54L15_SEED_STEPS_kept_frame)
#define	SEED_NEXT(code, sum)						\
	return (table->steps[(code)[2]]((code) + 2, (sum), table) + 1)
#elif defined(SMLM_NRF54L15_SEED_STEPS_unmarked)
#define	SEED_NEXT(code, sum)						\
	return (table->steps[(code)[2]]((code) + 2, (sum), table))
#else
#define	SEED_NEXT(code, sum)						\
	[[clang::musttail]] return (table->steps[(code)[2]]((code) + 2,	\
	    (sum), table))
#endif

#if defined(SMLM_NRF54L15_SEED_STEPS_kept_table)
static seed_table_t *volatile seed_kept;
#elif defined(SMLM_NRF54L15_SEED_STEPS_unknown_call)
static void (*volatile seed_keeper)(seed_table_t *table);
#endif

static uint32_t
step_add SEED_PARAMS
{
#if defined(SMLM_NRF54L15_SEED_STEPS_large_frame)
	volatile uint8_t frame[16 * 1024];

	frame[sum % sizeof(frame)] = code[1];
	sum += frame[(sum + 1) % sizeof(frame)];
#endif
	sum += code[1];
	SEED_NEXT(code, sum);
}

static uint32_t
step_sub SEED_PARAMS
{
#if defined(SMLM_NRF54L15_SEED_STEPS_kept_table)
	seed_kept = table;
#endif
	sum -= code[1];
#if defined(SMLM_NRF54L15_SEED_STEPS_altered_table)
	[[clang::musttail]] return (table->steps[code[2]](code + 2, sum,
	    table + (sum >> 31)));
#else
	SEED_NEXT(code, sum);
#endif
}

static uint32_t
step_halt SEED_PARAMS
{
#if defined(SMLM_NRF54L15_SEED_STEPS_assembly_table)
	__asm__ volatile ("" : : "r"(table));
#elif defined(SMLM_NRF54L15_SEED_STEPS_unknown_call)
	seed_keeper(table);
#endif
	(void)table;
	return (sum + code[1]);
}

#define	SEED_DEFINE(n)							\
static uint32_t								\
step_scaled_##n SEED_PARAMS						\
{									\
	(void)table;							\
	return (sum * (n) + code[1]);					\
}
SEED_SCALED_LIST(SEED_DEFINE)

[[gnu::noinline]] static uint32_t
run_steps(const uint8_t *code)
{
	return (seed_steps.steps[code[0]](code, 0, &seed_steps) + 1);
}

/* ---- Computed goto ------------------------------------------------------ */

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wgnu-label-as-value"

#define	SEED_GOTO(code)	goto *labels[(code)[0]]

[[gnu::noinline]] static uint32_t
run_labels(const uint8_t *code)
{
	static const void *const labels[SEED_SCALED] = {
		&&add, &&sub, &&halt
	};
	uint32_t sum = 0;

	SEED_GOTO(code);
add:
	sum += code[1];
	code += 2;
	SEED_GOTO(code);
sub:
	sum -= code[1];
	code += 2;
	SEED_GOTO(code);
halt:
	return (sum + code[1]);
}

#pragma clang diagnostic pop

/* ---- Faults of their own ------------------------------------------------ */

#if defined(SMLM_NRF54L15_SEED_STEPS_goto_anywhere)
[[gnu::noinline]] static uint32_t
seed_place(uint32_t n)
{
	__asm__ volatile ("mov pc, %0" : : "r"(n));
	return (n);
}
#elif defined(SMLM_NRF54L15_SEED_STEPS_label_held)
[[gnu::noinline]] static uint32_t
seed_place(uint32_t n)
{
	__asm__ volatile (
	    "	nop\n"
	    "1:	b	2f\n"
	    "	.p2align 2\n"
	    "	.word	1b\n"
	    "2:" : "+r"(n));
	return (n);
}
#elif defined(SMLM_NRF54L15_SEED_STEPS_held_elsewhere)
static seed_step_t *volatile seed_held = step_halt;

static uint32_t
seed_place(uint32_t n)
{
	return (n + (uint32_t)(uintptr_t)seed_held);
}
#elif defined(SMLM_NRF54L15_SEED_STEPS_entry_read)
[[gnu::noinline]] static uint32_t
seed_place(uint32_t n)
{
	return ((uint32_t)(uintptr_t)seed_steps.steps[n % SEED_OPCODES]);
}
#elif defined(SMLM_NRF54L15_SEED_STEPS_declared_step)
static seed_step_t *volatile seed_held = step_sub;

[[gnu::noinline]] static uint32_t
seed_place(uint32_t n)
{
	return (seed_held(seed_code, n, nullptr) + 1);
}
#elif defined(SMLM_NRF54L15_SEED_STEPS_branched_step)
[[gnu::noinline]] static uint32_t
seed_place(uint32_t n)
{
	__asm__ volatile (
	    "	movs	r2, #0\n"
	    "	bl	step_add"
	    : "+r"(n) : : "r0", "r1", "r2", "r3", "r12", "lr", "memory");
	return (n);
}
#elif defined(SMLM_NRF54L15_SEED_STEPS_aliased_step)
[[gnu::weak, gnu::alias("step_add")]] seed_step_t step_other;

[[gnu::noinline]] static uint32_t
seed_place(uint32_t n)
{
	return (step_other(seed_code, n, nullptr) + 1);
}
#elif defined(SMLM_NRF54L15_SEED_STEPS_kept_table)
static uint32_t
seed_place(uint32_t n)
{
	return ((uint32_t)(uintptr_t)seed_kept->steps[n % SEED_OPCODES]);
}
#else
static uint32_t
seed_place(uint32_t n)
{
	return (n);
}
#endif

void
smlm_nrf54l15_main(void)
{
	uint32_t sum = run_steps(seed_code) + run_labels(seed_code);

	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, seed_place(sum));
}
