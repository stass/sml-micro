/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter under schedules of quanta.  What is tested is that the state
 * of a process is a function
 * of what it started with and of the fuel it has spent.  Under any sequence
 * of quanta a process runs a prefix of its one uninterrupted run, a call
 * never commits a step it has not paid for, a call that can pay for the
 * pending step makes progress, and the fuel a call reports as needed is the
 * cost of that step.  test_process.c holds the other half: every process of
 * spec/isa under the schedules the specification states, against its model.
 *
 * The oracle of the random programs is the single-step run of the same
 * program in a second process: each call is given exactly the fuel needed, and
 * the need is checked against the cost that the generated tables give the step
 * pending at the saved PC: an instruction's, from the opcode table, or, while a
 * collection is under way, its phase's, from the collector figures.  Its steps,
 * each with the fuel that the call under test has spent before it, also give
 * the polls that call must make: one before each step that a window of
 * SMLM_ISA_POLL no longer holds and the call can pay.  The fuel of each of its
 * points is therefore a sum of the tables' costs, not a figure of the
 * interpreter's own, and its calls cross a call boundary after every step, each
 * with no fuel left that a step could misspend, where the run under test
 * crosses one at arbitrary places with fuel to spare.  Which phase a collection
 * is in is the runtime's own word here: that a step stays in the phase it paid
 * for is test_object.c's question.  What the instructions compute is not this
 * file's question: test_process.c checks it against the model of spec/isa, and
 * a second model of the instructions here would be a second copy of their
 * meaning to keep in step with the first.
 *
 * The reference runs under one fixed strategy, the switch (support.h),
 * whatever is under test.  Every test that compares calls with the reference
 * runs its program in a lineup: one process under each dispatch strategy, all
 * under the same quanta and compared with each other and with the reference
 * after every call.  So the strategies are compared call by call, against a
 * reference whose strategy is that of the first process but whose schedule, a
 * single step per call, is independent of every quantum under test.  Those
 * tests run once; the tests that check one process at a time run under each
 * strategy (strategies.h).  Code is admitted only by open_process().
 *
 * A seeded failure of a check is an edited program, or an adapter put around
 * the interpreter that breaks the contract; none needs an option in the
 * runtime.  The interpreter is called only through an interp_t, and the
 * saved state is read through the readers of interp.h; the bytes of a
 * process's storage are compared, never written, where the contract asks
 * that a call leave them byte-identical.  So a build of the runtime that
 * dispatches steps another way runs these tests unchanged.  Every call is
 * watched (support.h): one that escapes its fuel and never returns aborts
 * the test, naming the program, the seed, the strategy and the call.
 *
 * The random tests run a fixed range of seeds.  A failure prints its seed,
 * and SMLM_SEED=<seed> in the environment runs that seed alone;
 * SMLM_SEED=<first>-<last> runs that range instead, as make soak does.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "defs.h"
#include "instr.h"
#include "interp.h"
#include "least_quotas.h"
#include "memory.h"
#include "object.h"
#include "strategies.h"
#include "smlm_admission_vectors.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_sched.h"
#include "smlm_process_vectors.h"
#include "support.h"
#include "unit.h"
#include "units.h"
#include "vectors.h"

#ifdef SMLM_SANITIZED
#include <sanitizer/asan_interface.h>
#else
#define	ASAN_POISON_MEMORY_REGION(from, bytes)	((void)(from), (void)(bytes))
#define	ASAN_UNPOISON_MEMORY_REGION(from, bytes)	((void)(from), (void)(bytes))
#endif

#define	PROCESS_COUNT \
	(sizeof(smlm_process_vectors) / sizeof(smlm_process_vectors[0]))

/*
 * The bounds of the random tests, each independent of the others: the
 * bytes of a random program, the size of a quantum, the count of
 * calls, and the fuel of a run.  Fuel spent does not bound the calls, since
 * a call can spend nothing.  SEEDS is the count of seeds each random test
 * runs, from 1.
 */
#define	MAX_BYTES	128
#define	MAX_QUANTUM	(4 * SMLM_ISA_POLL)
#define	MAX_CALLS	256
#define	MAX_FUEL	4096
#define	FUNDED_CALLS	(MAX_BYTES + MAX_FUEL / SMLM_ISA_MAXSTEP)
#define	SEEDS		2000

/* The largest frame. */
#define	MAX_FRAME	256

/*
 * The words a process of this file has beyond its entry frame unless its
 * stack is given, room for calls, and the largest stack.
 */
#define	SPARE_WORDS	64
#define	MAX_STACK	(MAX_FRAME + SPARE_WORDS)

/*
 * The byte string a random program's window loads read, its count of bytes
 * and the reference word of its header, the first word of the constant
 * section of every program of this file; and the scratch size of a random
 * program's process.  CONSTANT_WORDS is that section's size in words.
 */
#define	IMAGE(w)	(UINT32_C(1) << 31 | 4 * (w))
#define	OWNER		IMAGE(0)
#define	OBJECT_BYTES	16
#define	SCRATCH		64
#define	CONSTANT_WORDS	12

#define	COUNT(array)	(sizeof(array) / sizeof((array)[0]))

/*
 * The decimal number below 2^32 at the start of text, with *end at the
 * first character after it; or false when there is none or it is too large.
 */
static bool
seed_at(const char *text, const char **end, uint64_t *seed)
{
	const char *p;

	*seed = 0;
	for (p = text; *p >= '0' && *p <= '9' && *seed <= UINT32_MAX; p++)
		*seed = 10 * *seed + (uint64_t)(*p - '0');
	*end = p;
	return (p != text && *seed <= UINT32_MAX);
}

/*
 * The seeds a random test runs: 1 to SEEDS, or what SMLM_SEED names: one
 * seed, or a range <first>-<last> with first <= last, each a decimal number
 * below 2^32.  The test stops on any other value.  Returns true for the
 * fixed range alone: its seeds are known to reach every outcome a test
 * checks it reached, which a range SMLM_SEED names need not.
 */
static bool
seed_range(uint64_t *first, uint64_t *last)
{
	const char *named, *p;

	named = getenv("SMLM_SEED");
	if (named == NULL) {
		*first = 1;
		*last = SEEDS;
		return (true);
	}
	if (seed_at(named, &p, first)) {
		*last = *first;
		if (*p == '\0')
			return (false);
		if (*p == '-' && seed_at(p + 1, &p, last) && *p == '\0' &&
		    *first <= *last)
			return (false);
	}
	fprintf(stderr, "test_schedules: SMLM_SEED is neither a number below "
	    "2^32 nor a range <first>-<last> of them\n");
	exit(2);
}

/* A stream of numbers from a seed: splitmix64. */
typedef struct rng rng_t;

struct rng {
	uint64_t	state;
};

/* A number from 0 to n - 1, for n from 1. */
static uint32_t
draw(rng_t *r, uint32_t n)
{
	uint64_t z;

	r->state += UINT64_C(0x9E3779B97F4A7C15);
	z = r->state;
	z = (z ^ (z >> 30)) * UINT64_C(0xBF58476D1CE4E5B9);
	z = (z ^ (z >> 27)) * UINT64_C(0x94D049BB133111EB);
	z ^= z >> 31;
	return ((uint32_t)(z % n));
}

/* One of count values, picked by r. */
static uint32_t
pick(rng_t *r, const uint32_t *values, size_t count)
{
	return (values[draw(r, (uint32_t)count)]);
}

/* A word of 32 random bits. */
static uint32_t
draw_word(rng_t *r)
{
	return (draw(r, 1u << 16) << 16 | draw(r, 1u << 16));
}

/*
 * A program of one function, built here: its function word, in table_bytes
 * bytes (load.h reads a word of at most four), its code, and its last slot.
 */
typedef struct program program_t;

struct program {
	uint8_t		table[sizeof(uint32_t)];
	smlm_asm_t	code;
	size_t		table_bytes;
	uint32_t	last_slot;
	uint8_t		constants[CONSTANT_WORDS * 4];
};

/*
 * The bytes of the byte string OWNER, and of the heap string: each differs
 * from its own bit reversal and from every other, so a window read with
 * its bits or its bytes in the wrong order gives another value.
 */
static const uint8_t owner_bytes[OBJECT_BYTES] = { 0x01, 0x13, 0x26, 0x38,
    0x4C, 0x57, 0x6B, 0x70, 0x8E, 0x95, 0xA3, 0xC4, 0xD9, 0xE2, 0xF6, 0x2A };
/* The bit string BITS of BITS_COUNT bits; its last byte has bits beyond. */
static const uint8_t bits_bytes[3] = { 0xB6, 0x29, 0xE7 };
/* The byte string FOUR of four bytes, the last of the section. */
static const uint8_t four_bytes[4] = { 0x0F, 0xF0, 0x81, 0x42 };

/*
 * The constant section's strings: OWNER at word 0, BITS at word 6 and FOUR
 * at word 9, so readable words lie on both sides of each string.  The heap
 * string is the first object of a heap (memory.h), with the bytes of OWNER.
 */
#define	BITS		IMAGE(6)
#define	BITS_COUNT	20
#define	FOUR		IMAGE(9)
#define	HEAP_OWNER	(4 * SMLM_MEMORY_HEAP_AT)

static void	constant_section(uint8_t *constants);

static smlm_isa_opcode_info_t
opcode_of(uint32_t op)
{
	smlm_isa_opcode_info_t opcode = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &opcode);
	return (opcode);
}

/* Starts an empty program whose one function has the last slot given. */
static void
begin(program_t *p, uint32_t last_slot)
{
	smlm_image_word_field_info_t slot = { .width = 0 };
	smlm_image_word_info_t function = { .bytes = 0 };
	uint32_t word;
	size_t i;

	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_LAST_SLOT,
	    &slot);
	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &function);
	memset(p, 0, sizeof(*p));
	p->last_slot = last_slot;
	p->table_bytes = (size_t)function.bytes;
	if (p->table_bytes > sizeof(p->table)) {
		fprintf(stderr, "test_schedules: a function word of %zu "
		    "bytes\n", p->table_bytes);
		exit(1);
	}
	/* The function's entry is PC 0. */
	word = last_slot << slot.shift;
	for (i = 0; i < p->table_bytes; i++)
		p->table[i] = (uint8_t)(word >> 8 * i);
	constant_section(p->constants);
}

/* The word of count bytes from bytes, the first at its low end. */
static uint32_t
word_of(const uint8_t *bytes, uint32_t count)
{
	uint32_t w = 0;

	for (uint32_t i = 0; i < count && i < 4; i++)
		w |= (uint32_t)bytes[i] << 8 * i;
	return (w);
}

static uint32_t
header(uint32_t shape, uint32_t size)
{
	smlm_header_t h;

	(void)smlm_header_make(smlm_shape_id(shape), size, &h);
	return (h.raw);
}

/* Writes the constant section of every program of this file. */
static void
constant_section(uint8_t *constants)
{
	const uint32_t words[CONSTANT_WORDS] = {
		header(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 5), OBJECT_BYTES,
		word_of(owner_bytes, 4), word_of(owner_bytes + 4, 4),
		word_of(owner_bytes + 8, 4), word_of(owner_bytes + 12, 4),
		header(SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING, 2), BITS_COUNT,
		word_of(bits_bytes, 3),
		header(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 2), 4,
		word_of(four_bytes, 4),
	};

	for (uint32_t i = 0; i < CONSTANT_WORDS; i++)
		for (uint32_t b = 0; b < 4; b++)
			constants[4 * i + b] = (uint8_t)(words[i] >> 8 * b);
}

static smlm_sections_t
sections_of(program_t *p)
{
	return ((smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = p->table,
		.code = p->code.bytes,
		.table_bytes = p->table_bytes,
		.code_bytes = smlm_asm_finish(&p->code),
		.constants = p->constants,
		.constants_bytes = sizeof(p->constants),
	});
}

/*
 * A process and what it is lent: the storage of its admitted code, which
 * this file keeps to read instructions from, its process storage and a stack
 * of exactly its entry function's frame, an allocation of exactly its size,
 * so that an access past it is a sanitizer report.  watch holds its strategy
 * and names its next call for the
 * watchdog (support.h); call() counts the calls, and keeps the fuel work of
 * the last in work and its polls, which it can stop, in polls.  A process
 * that has opened stays where it is: watch points at its polls.
 */
typedef struct process process_t;

struct process {
	smlm_code_storage_t	 code_storage;
	smlm_process_storage_t	 storage;
	const smlm_code_t	*code;
	smlm_memory_t		*memory;
	smlm_process_t		*process;
	uint32_t		*stack;
	uint32_t		 words;
	smlm_watch_t		 watch;
	smlm_call_work_t	 work;
	smlm_polls_t		 polls;
	bool			 unobserved;
};

/* Frees what open_process() lent; a process that did not open holds none. */
static void
close_process(process_t *p)
{
	free(p->memory);
	free(p->stack);
	p->memory = NULL;
	p->stack = NULL;
}

/*
 * Admits the sections in the role, makes the object memory of code with a
 * constant section (memory.h), whose heap holds a byte string of owner_bytes
 * when heap is set, and starts the entry function on a stack of its frame,
 * with the scratch size given, to run under the strategy.  Returns false,
 * holding nothing to close, if admission, the object memory or the start
 * refuses, or if the frame is larger than MAX_FRAME.  The sections must
 * outlive the process.  This is the one place this file admits code.
 */
static bool
open_process(smlm_dispatch_t strategy, smlm_isa_role_t role,
    const smlm_sections_t *sections, uint32_t entry, uint32_t stack_words,
    uint32_t scratch, bool heap, process_t *p)
{
	smlm_function_t function;
	smlm_refusal_t refusal;
	smlm_sections_t lent;
	uint8_t *map;
	size_t map_bytes;
	uint32_t owner;
	bool admitted;

	p->polls = (smlm_polls_t){ .count = 0 };
	p->unobserved = false;
	p->watch = (smlm_watch_t){ .strategy = strategy, .polls = &p->polls };
	map_bytes = smlm_admission_scratch_bytes(sections);
	map = smlm_unit_alloc(map_bytes);
	/* Every bit set: admission must clear the map it is lent. */
	memset(map, 0xFF, map_bytes);
	p->memory = smlm_unit_alloc(sizeof(*p->memory));
	lent = *sections;
	admitted = smlm_memory_lend(p->memory, &lent) &&
	    smlm_admit(role, &lent, map, map_bytes, &p->code_storage,
	    &p->code, &refusal) == SMLM_ADMITTED &&
	    smlm_memory_open(p->memory, p->code);
	free(map);
	p->stack = NULL;
	p->process = NULL;
	if (admitted && heap)
		admitted = smlm_memory_string(p->memory, p->code, owner_bytes,
		    OBJECT_BYTES, &owner) && owner == HEAP_OWNER;
	/* A snapshot_t holds a stack of at most MAX_STACK words. */
	if (!admitted || !smlm_code_function(p->code, smlm_function_id(entry),
	    &function) || function.last_slot.raw >= MAX_FRAME ||
	    stack_words > MAX_STACK) {
		close_process(p);
		return (false);
	}
	p->words = stack_words != 0 ? stack_words :
	    function.last_slot.raw + 1 + SPARE_WORDS;
	p->stack = smlm_unit_alloc(p->words * sizeof(uint32_t));
	if (!smlm_process_start(&(smlm_start_t){
		.code = p->code,
		.objects = p->memory->objects,
		.stack = p->stack,
		.entry = smlm_function_id(entry),
		.stack_words = smlm_words(p->words),
		.scratch_bytes = scratch,
	}, &p->storage, &p->process).started) {
		close_process(p);
		return (false);
	}
	return (true);
}

/*
 * A process of spec/isa, from a program that may be an edited copy of its
 * own, with its constant section, which holds its byte strings.
 */
static smlm_sections_t
vector_sections(const smlm_vector_t *program)
{
	return ((smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = program->table,
		.code = program->code,
		.constants = program->constants,
		.table_bytes = program->table_bytes,
		.code_bytes = program->code_bytes,
		.constants_bytes = program->constants_bytes,
	});
}

/* A process of spec/isa under the strategy run now, named for the watchdog. */
static bool
open_vector(const smlm_process_vector_t *v, const smlm_vector_t *program,
    process_t *p)
{
	smlm_sections_t sections;

	sections = vector_sections(program);
	if (!open_process(smlm_strategy(), program->role, &sections, v->entry,
	    v->stack_words, v->scratch, false, p))
		return (false);
	p->watch.what = v->name;
	return (true);
}

/*
 * The interpreter as the tests call it: smlm_watched_interpret, or an
 * adapter around it that a seeded failure puts in its place.  Each writes
 * the call's fuel work to *work.  banked is the banking adapter's fuel.
 */
typedef struct interp interp_t;

struct interp {
	smlm_call_t	(*run)(interp_t *self, const smlm_watch_t *watch,
	    smlm_process_t *process, smlm_fuel_t quantum,
	    smlm_call_work_t *work);
	uint32_t	  banked;
};

/*
 * A call of p under its strategy, its fuel work kept in p->work.  With
 * p->unobserved set nothing is told of its polls, so its steps draw where
 * nothing observes them; its work still counts the polls, and p->polls holds
 * none.
 */
static smlm_call_t
call(interp_t *in, process_t *p, uint32_t quantum)
{
	smlm_call_t got;

	p->watch.polls = p->unobserved ? NULL : &p->polls;
	p->polls.count = 0;
	got = in->run(in, &p->watch, p->process, smlm_fuel(quantum),
	    &p->work);
	p->watch.call++;
	return (got);
}

static smlm_call_t
honest(interp_t *self SMLM_UNUSED, const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_call_work_t *work)
{
	return (smlm_watched_interpret(watch, process, quantum, work,
	    NULL));
}

/*
 * A seeded failure: fuel that a call leaves is kept and added to the next
 * quantum, so the process holds a balance between calls.
 */
static smlm_call_t
banking(interp_t *self, const smlm_watch_t *watch, smlm_process_t *process,
    smlm_fuel_t quantum, smlm_call_work_t *work)
{
	smlm_call_t got;
	uint32_t given;

	given = quantum.raw + self->banked;
	got = smlm_watched_interpret(watch, process, smlm_fuel(given),
	    work, NULL);
	self->banked = got.left.raw;
	got.left = smlm_fuel(got.left.raw < quantum.raw ? got.left.raw :
	    quantum.raw);
	return (got);
}

/*
 * A seeded failure: a call that spent fuel reports one more fuel left than
 * it did.
 */
static smlm_call_t
one_more_left(interp_t *self SMLM_UNUSED, const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_call_work_t *work)
{
	smlm_call_t got;

	got = smlm_watched_interpret(watch, process, quantum, work,
	    NULL);
	if (got.left.raw < quantum.raw)
		got.left.raw++;
	return (got);
}

/*
 * A seeded failure under one strategy: under the tail strategy, a call that
 * spent fuel reports one more fuel left than it did.
 */
static smlm_call_t
tail_one_more_left(interp_t *self, const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_call_work_t *work)
{
	if (watch->strategy == SMLM_DISPATCH_TAIL)
		return (one_more_left(self, watch, process, quantum, work));
	return (smlm_watched_interpret(watch, process, quantum, work,
	    NULL));
}

/*
 * A seeded failure under one strategy: under the goto strategy, a call
 * reports one more check of a step than it made.
 */
static smlm_call_t
goto_one_more_check(interp_t *self SMLM_UNUSED, const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_call_work_t *work)
{
	smlm_call_t got;

	got = smlm_watched_interpret(watch, process, quantum, work,
	    NULL);
	if (watch->strategy == SMLM_DISPATCH_GOTO)
		work->step_checks++;
	return (got);
}

/* The cost of each opcode, by number: the generated table's, or a seed's. */
typedef struct costs costs_t;

struct costs {
	uint32_t	of[256];
};

static costs_t
table_costs(void)
{
	smlm_isa_opcode_info_t info;
	costs_t costs;
	uint32_t n;

	for (n = 0; n < 256; n++) {
		info = (smlm_isa_opcode_info_t){ .cost = 0 };
		costs.of[n] = smlm_isa_opcode_lookup((uint8_t)n, &info) ?
		    (uint32_t)info.cost : 0;
	}
	return (costs);
}

/*
 * The fuel that the generated collector figures give the phase of the
 * collection under way in p, or 0 when none is.
 */
static uint32_t
phase_fuel(const process_t *p)
{
	smlm_sched_collector_step_info_t figures = { .fuel = 0 };
	smlm_sched_collector_step_t phase;

	if (!smlm_collection_phase(p->memory->objects, &phase))
		return (0);
	(void)smlm_sched_collector_step_lookup(phase, &figures);
	return ((uint32_t)figures.fuel);
}

/*
 * The price of the step pending at the saved PC, or 0 if no instruction
 * starts there.  A collection runs in steps of its own at the PC of the
 * instruction that began it, each at its phase's fuel; any other step costs
 * its opcode's cost, plus its B for the pricing kind that counts it.
 */
static uint32_t
pending_cost(const process_t *p, const costs_t *costs)
{
	smlm_test_instr_t instr;
	uint32_t phase;

	phase = phase_fuel(p);
	if (phase != 0)
		return (phase);
	if (!smlm_test_instr_at(p->code, smlm_process_pc(p->process).raw,
	    &instr))
		return (0);
	if (instr.opcode.pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT)
		return (costs->of[instr.opcode.number] + instr.b);
	return (costs->of[instr.opcode.number]);
}

/* Whether two processes of one program are in the same saved state. */
static bool
same_state(const process_t *a, const process_t *b)
{
	return (a->words == b->words && smlm_same_state(a->process, a->stack,
	    b->process, b->stack, a->words));
}

/*
 * Every byte a call may write: the process storage and the stack.  A call
 * that changes nothing leaves them byte-identical.
 */
typedef struct snapshot snapshot_t;

struct snapshot {
	smlm_process_storage_t	storage;
	uint32_t		stack[MAX_STACK];
};

static void
take(const process_t *p, snapshot_t *s)
{
	memcpy(&s->storage, &p->storage, sizeof(s->storage));
	memcpy(s->stack, p->stack, p->words * sizeof(uint32_t));
}

static bool
unchanged(const process_t *p, const snapshot_t *s)
{
	return (memcmp(&s->storage, &p->storage, sizeof(s->storage)) == 0 &&
	    memcmp(s->stack, p->stack, p->words * sizeof(uint32_t)) == 0);
}

/* The status a call's result leaves the process in. */
static bool
status_agrees(const process_t *p, smlm_isa_result_t result)
{
	smlm_isa_status_t status;

	status = smlm_process_status(p->process);
	switch (result) {
	case SMLM_ISA_RESULT_OUT_OF_FUEL:
	case SMLM_ISA_RESULT_YIELDED:
	case SMLM_ISA_RESULT_WAITING:
	case SMLM_ISA_RESULT_STOPPED:
		return (status == SMLM_ISA_STATUS_READY);
	case SMLM_ISA_RESULT_HALTED:
		return (status == SMLM_ISA_STATUS_HALTED);
	case SMLM_ISA_RESULT_RETURNED:
		return (status == SMLM_ISA_STATUS_RETURNED);
	case SMLM_ISA_RESULT_FAULTED:
		return (status == SMLM_ISA_STATUS_FAULTED);
	}
	return (false);
}

/*
 * A call with a quantum below the cost of the pending step: it returns out
 * of fuel needing that cost, leaves all its quantum, and changes no byte of
 * the process.  Returns NULL, or the promise the call broke.
 */
static const char *
below_cost(interp_t *in, process_t *p, uint32_t quantum, uint32_t cost)
{
	snapshot_t before;
	smlm_call_t got;

	take(p, &before);
	got = call(in, p, quantum);
	if (got.result != SMLM_ISA_RESULT_OUT_OF_FUEL ||
	    got.needed.raw != cost)
		return ("a quantum below the pending step's cost is not out "
		    "of fuel needing that cost");
	if (got.left.raw != quantum)
		return ("a quantum below the pending step's cost spent fuel");
	if (!unchanged(p, &before))
		return ("a quantum below the pending step's cost changed the "
		    "process");
	return (NULL);
}

/*
 * A process under the single-step schedule: each call is given exactly the
 * fuel that the previous call reported as needed, and where none was
 * reported, at the start and after a YIELD, a call with a quantum of zero
 * asks first.  spent is the fuel the process has spent, last the answer of
 * the last call that was given fuel, need the fuel the pending step needs,
 * or 0 when no call has said, and reads the count of window loads that
 * read their window.
 */
typedef struct stepper stepper_t;

struct stepper {
	interp_t	*in;
	process_t	*p;
	const costs_t	*costs;
	smlm_call_t	 last;
	uint32_t	 need;
	uint32_t	 spent;
	uint32_t	 reads;
	bool		 ended;
};

static stepper_t
start_stepping(interp_t *in, process_t *p, const costs_t *costs)
{
	return ((stepper_t){ .in = in, .p = p, .costs = costs });
}

/* The opcode of the instruction at the saved PC. */
static uint32_t
pending_op(const process_t *p)
{
	smlm_test_instr_t instr;

	(void)smlm_test_instr_at(p->code, smlm_process_pc(p->process).raw,
	    &instr);
	return ((uint32_t)instr.opcode.number);
}

/*
 * One step of the single-step schedule, on a process that has not ended.
 * The ask changes nothing and names the cost of the pending step in the
 * table; the call given that much spends all of it; and an out of fuel
 * after it names the cost of the next pending step.  Returns NULL, or the
 * promise a call broke.
 */
static const char *
single_step(stepper_t *s)
{
	smlm_call_t got;
	uint32_t given, op;
	const char *broken;

	if (s->need == 0) {
		broken = below_cost(s->in, s->p, 0,
		    pending_cost(s->p, s->costs));
		if (broken != NULL)
			return (broken);
		s->need = pending_cost(s->p, s->costs);
	}
	given = s->need;
	op = pending_op(s->p);
	got = call(s->in, s->p, given);
	s->last = got;
	s->need = 0;
	if (got.left.raw != 0)
		return ("a call given the fuel needed did not spend it all");
	s->spent += given;
	if (!status_agrees(s->p, got.result))
		return ("a call's result disagrees with the status it left");
	if (op == SMLM_ISA_OPCODE_LDW &&
	    got.result != SMLM_ISA_RESULT_FAULTED)
		s->reads++;
	if (smlm_is_end(got.result))
		s->ended = true;
	else if (got.result == SMLM_ISA_RESULT_OUT_OF_FUEL) {
		if (got.needed.raw != pending_cost(s->p, s->costs))
			return ("the fuel needed is not the cost of the "
			    "pending step in the table");
		s->need = got.needed.raw;
	}
	return (NULL);
}

/*
 * Whether a process is in the state of a point of its spec/isa run: the
 * PC, the status, every slot of its frame, the depth, the ceiling, and the
 * ceiling each live mark saved; every bump offset is zero in the slice.
 */
static bool
at_point(const process_t *p, const smlm_vector_point_t *want)
{
	smlm_saved_t s;
	size_t i;

	if (!smlm_read_saved(p->process, &s) || s.pc != want->pc ||
	    s.status != want->status ||
	    s.depth != want->depth || s.region.bump != 0 ||
	    s.region.ceiling != want->ceiling || s.base != want->base ||
	    p->words != want->word_count)
		return (false);
	for (i = 0; i < want->depth; i++)
		if (s.marks[i].bump != 0 || s.marks[i].ceiling != want->marks[i])
			return (false);
	for (i = 0; i < p->words; i++)
		if (p->stack[i] != want->words[i])
			return (false);
	return (true);
}

/*
 * Runs a process of spec/isa under the single-step schedule through in,
 * with the cost table given, checking that every call that is given fuel
 * runs exactly one step, from a point of the specification's run to the
 * next, and that the end is the specification's.  The run is followed to
 * its end or to the last point the specification explores.  Returns NULL,
 * or the promise broken, with the index of the step in *at.
 */
static const char *
steps_through_points(const smlm_process_vector_t *v, interp_t *in,
    const costs_t *costs, size_t *at)
{
	process_t p;
	stepper_t s;
	const char *broken;

	*at = 0;
	if (!open_vector(v, v->program, &p))
		return ("the process was not admitted and started");
	s = start_stepping(in, &p, costs);
	broken = NULL;
	while (broken == NULL && *at + 1 < v->point_count && !s.ended) {
		broken = single_step(&s);
		if (broken == NULL && (s.spent != v->points[*at + 1].spent ||
		    !at_point(&p, &v->points[*at + 1])))
			broken = "a single step did not reach the "
			    "specification's next point";
		if (broken == NULL)
			(*at)++;
	}
	if (broken == NULL && s.ended &&
	    (s.last.result == SMLM_ISA_RESULT_HALTED ? s.last.value != v->value :
	    s.last.result == SMLM_ISA_RESULT_RETURNED ? s.last.words != v->value :
	    s.last.fault != v->fault))
		broken = "the end is not the specification's";
	close_process(&p);
	return (broken);
}

/*
 * The single-step schedule over every process of spec/isa: every call that
 * is given fuel runs exactly one step and spends that step's cost, and the
 * need each call reports is the cost of the pending step in the generated
 * table.  This is the counting test for the fuel column of the instruction
 * table.
 */
static void
test_single_step(smlm_unit_t *unit)
{
	const smlm_process_vector_t *v;
	interp_t in = { .run = honest };
	costs_t costs;
	size_t at, i;
	const char *broken;

	costs = table_costs();
	for (i = 0; i < PROCESS_COUNT; i++) {
		v = &smlm_process_vectors[i];
		broken = steps_through_points(v, &in, &costs, &at);
		if (broken != NULL) {
			fprintf(stderr, "test_schedules: %s, step %zu: %s\n",
			    v->name, at, broken);
			SMLM_CHECK(unit, false);
		}
	}
}

/*
 * A seeded failure: each call that is given fuel gets one less than its
 * quantum.
 */
static smlm_call_t
short_by_one(interp_t *self SMLM_UNUSED, const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_call_work_t *work)
{
	smlm_call_t got;

	if (quantum.raw == 0)
		return (smlm_watched_interpret(watch, process, quantum, work,
		    NULL));
	got = smlm_watched_interpret(watch, process,
	    smlm_fuel(quantum.raw - 1), work, NULL);
	got.left.raw++;
	return (got);
}

/*
 * Seeded failures of the single step.  Quanta of the fuel needed less one
 * never run a step: enter_first's ENTER, which needs 2, is given 1, spends
 * nothing, and the single step fails before its first point.  A harness
 * cost table with ENTER at 1 disagrees with the need the interpreter
 * reports at the start.
 */
static void
test_single_step_seeded_failures(smlm_unit_t *unit)
{
	const smlm_process_vector_t *v;
	interp_t in = { .run = honest }, shorted = { .run = short_by_one };
	costs_t costs, wrong;
	size_t at;

	v = smlm_process_vector_named("isa/enter_first/enter_first");
	costs = table_costs();
	SMLM_CHECK(unit, steps_through_points(v, &shorted, &costs, &at) !=
	    NULL);
	SMLM_CHECK(unit, at == 0);

	wrong = costs;
	wrong.of[SMLM_ISA_OPCODE_ENTER] = 1;
	SMLM_CHECK(unit, steps_through_points(v, &in, &wrong, &at) != NULL);
	SMLM_CHECK(unit, at == 0);
}

/*
 * The bytes of p's code that a step that is not paid has no business with:
 * all that follow the opcode and the operand bytes at the PC, and none where
 * the price of the step is read through its operands.
 */
static size_t
unread_code(const process_t *p, const uint8_t **from)
{
	smlm_isa_opcode_info_t opcode;
	smlm_operands_t o;
	const uint8_t *end;

	smlm_test_operands_at(p->code, smlm_process_pc(p->process).raw, &o);
	opcode = opcode_of(o.op);
	end = smlm_code_bytes(p->code) + smlm_code_length(p->code).raw;
	*from = o.trailing;
	return (opcode.pricing != SMLM_ISA_PRICING_TABLE ? 0 :
	    (size_t)(end - o.trailing));
}

/*
 * Walks a process of spec/isa under the single-step schedule and, at every
 * point, makes a call of every quantum below the pending step's cost
 * (below_cost).  Under AddressSanitizer those calls run as if the code ended
 * at the operands of the step, so one that reads further before it is
 * paid is reported.  Returns NULL, or the promise broken, with the fuel spent
 * in *spent.
 */
static const char *
below_cost_at_every_point(const smlm_process_vector_t *v,
    const costs_t *costs, uint32_t *spent)
{
	interp_t in = { .run = honest };
	process_t p;
	stepper_t s;
	const uint8_t *from;
	size_t bytes;
	uint32_t cost, q;
	const char *broken;

	*spent = 0;
	if (!open_vector(v, v->program, &p))
		return ("the process was not admitted and started");
	s = start_stepping(&in, &p, costs);
	broken = NULL;
	while (broken == NULL && !s.ended &&
	    s.spent < v->points[v->point_count - 1].spent) {
		cost = pending_cost(&p, costs);
		bytes = unread_code(&p, &from);
		ASAN_POISON_MEMORY_REGION(from, bytes);
		for (q = 0; broken == NULL && q < cost; q++)
			broken = below_cost(&in, &p, q, cost);
		ASAN_UNPOISON_MEMORY_REGION(from, bytes);
		if (broken == NULL)
			broken = single_step(&s);
	}
	*spent = s.spent;
	close_process(&p);
	return (broken);
}

/*
 * Makes calls calls of quantum 0 and of quantum 1 in turn through in, a
 * fresh copy, on a fresh enter_first, whose ENTER needs 2, and returns NULL
 * if each is out of fuel and changes nothing, or the promise the first to
 * differ broke.
 */
static const char *
enter_first_unfunded(interp_t in, uint32_t calls)
{
	const smlm_process_vector_t *v;
	process_t p;
	uint32_t i;
	const char *broken;

	v = smlm_process_vector_named("isa/enter_first/enter_first");
	if (!open_vector(v, v->program, &p))
		return ("the process was not admitted and started");
	broken = NULL;
	for (i = 0; broken == NULL && i < calls; i++)
		broken = below_cost(&in, &p, i % 2, 2);
	close_process(&p);
	return (broken);
}

/*
 * A quantum smaller than the pending step: at every point of every process
 * of spec/isa, every quantum below the pending step's cost returns out of
 * fuel with that cost as the need, leaves its whole quantum and changes no
 * byte of the process; the faulting steps of window_none, full and
 * leave_unopened included.  enter_first keeps doing so for sixty-four calls
 * each of 0 and of 1, and under the banking adapter, which adds the fuel one
 * call leaves to the next quantum, its ENTER commits on the second call of
 * 1, the fourth call.
 */
static void
test_below_cost(smlm_unit_t *unit)
{
	const smlm_process_vector_t *v;
	interp_t in = { .run = honest }, bank = { .run = banking };
	costs_t costs;
	uint32_t spent;
	size_t i;
	const char *broken;

	costs = table_costs();
	for (i = 0; i < PROCESS_COUNT; i++) {
		v = &smlm_process_vectors[i];
		broken = below_cost_at_every_point(v, &costs, &spent);
		if (broken != NULL) {
			fprintf(stderr, "test_schedules: %s after %u fuel: %s\n",
			    v->name, spent, broken);
			SMLM_CHECK(unit, false);
		}
	}
	SMLM_CHECK(unit, enter_first_unfunded(in, 128) == NULL);
	/* The quanta 0, 1, 0, 1: the bank holds 1 from the second call. */
	SMLM_CHECK(unit, enter_first_unfunded(bank, 3) == NULL);
	SMLM_CHECK(unit, enter_first_unfunded(bank, 4) != NULL);
}

/*
 * Runs a process under uniform quanta of q until a call ends it, for at
 * most MAX_CALLS calls, and returns the last call, with the fuel spent in
 * *spent.
 */
static smlm_call_t
run_uniform(interp_t *in, process_t *p, uint32_t q, uint32_t *spent)
{
	smlm_call_t got;
	uint32_t calls;

	*spent = 0;
	got = (smlm_call_t){ .result = SMLM_ISA_RESULT_OUT_OF_FUEL };
	for (calls = 0; calls < MAX_CALLS && !smlm_is_end(got.result);
	    calls++) {
		got = call(in, p, q);
		*spent += q - got.left.raw;
	}
	return (got);
}

/* The golden program: from 3 down in steps of step, the sum of the counts. */
static void
write_golden(smlm_asm_t *p, uint32_t step)
{
	smlm_label_t loop;

	smlm_op_li(p, 0, 3);
	smlm_op_li(p, 1, 0);
	smlm_op_li(p, 2, step);
	loop = smlm_asm_here(p);
	smlm_op_add(p, 1, 0);
	smlm_op_sub(p, 0, 2);
	smlm_op_jnz(p, 0, loop);
	smlm_op_halt(p, 1);
}

/*
 * The golden program with LI r2,1 changed to LI r2,3 halts with 3 after 7
 * fuel at every quantum from 1 to 16.
 * test_process.c compares every call of the unedited program's runs at
 * those quanta with the specification (schedules u1 to u16); the edited
 * program, which no specification case states, shows that the runs follow
 * the code they are given.
 */
static void
test_golden_every_quantum(smlm_unit_t *unit)
{
	const smlm_process_vector_t *v;
	smlm_vector_t seeded;
	interp_t in = { .run = honest };
	smlm_call_t got;
	process_t p;
	uint32_t q, spent;
	smlm_asm_t code = { .size = 0 }, own = { .size = 0 };

	v = smlm_process_vector_named("isa/golden/golden");
	write_golden(&own, 1);
	SMLM_CHECK(unit, smlm_vector_is("isa/golden/golden", &own));
	write_golden(&code, 3);
	seeded = *v->program;
	seeded.code = code.bytes;
	seeded.code_bytes = smlm_asm_finish(&code);
	for (q = 1; q <= 16; q++) {
		SMLM_CHECK(unit, open_vector(v, &seeded, &p));
		got = run_uniform(&in, &p, q, &spent);
		close_process(&p);
		SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
		SMLM_CHECK_EQ(unit, got.value, 3);
		SMLM_CHECK_EQ(unit, spent, 7);
	}
}

/*
 * Sixteen calls of quantum q on a fresh jmps (JMP +0 at PC 0 to PC 2, then
 * JMP -2 at PC 2 to itself): each must be out of fuel needing 1 and spend
 * q, and every call after the first must leave the process byte-identical
 * to what it was before.  Returns NULL, or the promise a call broke, with
 * the PC after the last call in *pc.
 */
static const char *
jumps_in_place(uint32_t q, uint32_t *pc)
{
	const smlm_process_vector_t *v;
	interp_t in = { .run = honest };
	snapshot_t before;
	smlm_call_t got;
	process_t p;
	uint32_t calls;
	const char *broken;

	*pc = 0;
	v = smlm_process_vector_named("isa/jump_forward_after_jmp/jmps");
	if (!open_vector(v, v->program, &p))
		return ("the process was not admitted and started");
	broken = NULL;
	for (calls = 0; broken == NULL && calls < 16; calls++) {
		take(&p, &before);
		got = call(&in, &p, q);
		/* Out of fuel needing 1, with all of q spent. */
		if (got.result != SMLM_ISA_RESULT_OUT_OF_FUEL ||
		    got.needed.raw != 1 || got.left.raw != 0)
			broken = "a call is not out of fuel needing 1 after "
			    "spending its quantum";
		else if (calls > 0 && !unchanged(&p, &before))
			broken = "a JMP to itself changed the process";
	}
	*pc = smlm_process_pc(p.process).raw;
	close_process(&p);
	return (broken);
}

/*
 * A step that changes nothing: under quanta of 1 every call runs
 * one JMP and spends 1, and from the second call on, the JMP to itself,
 * the process is byte-identical before and after each call: progress is
 * fuel spent, not a change of the saved state.  Under quanta of 0 the same
 * calls spend nothing and the process stays at PC 0.
 */
static void
test_step_changes_nothing(smlm_unit_t *unit)
{
	uint32_t pc;

	SMLM_CHECK(unit, jumps_in_place(1, &pc) == NULL);
	SMLM_CHECK_EQ(unit, pc, opcode_of(SMLM_ISA_OPCODE_JMP).length);
	SMLM_CHECK(unit, jumps_in_place(0, &pc) == NULL);
	SMLM_CHECK_EQ(unit, pc, 0);
}

/*
 * An instruction of a random program, drawn before the program is written:
 * its opcode and its operands as smlm_op_any takes them, but for a branch
 * the number of the instruction it leads to, once that is drawn.
 */
typedef struct draft draft_t;

struct draft {
	uint32_t	op;
	uint32_t	a;
	uint32_t	b;
	uint32_t	k;
	uint32_t	displacement;
	uint32_t	target;
};

static bool
falls_through(uint32_t op)
{
	smlm_isa_opcode_info_t opcode = { .cost = 0 };
	smlm_isa_flow_info_t flow = { .falls_through = false };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &opcode);
	(void)smlm_isa_flow_lookup(opcode.flow, &flow);
	return (flow.falls_through);
}

static bool
branches(uint32_t op)
{
	return (opcode_of(op).trailing == SMLM_ISA_TRAILING_S);
}

/* Whether op calls a function, in a new frame or, a tail call, in its own. */
static bool
calls(uint32_t op)
{
	return (opcode_of(op).trailing == SMLM_ISA_TRAILING_FN);
}

/*
 * Whether op ends most random runs that reach it: it ends the process, or
 * it faults in most states a random program is in, LDW and LDBY on a base
 * of random words, LEAVE with no region open, a write or a seal with no build
 * open, a reserve of a build of a random count, EXPECT with no mailbox and
 * TAG, which reaches a constructor object only if a random word names one.
 * Such an opcode is drawn a quarter as often as the others, so that runs last.
 */
static bool
mostly_ends(uint32_t op)
{
	smlm_isa_opcode_info_t opcode = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &opcode);
	return (opcode.flow == SMLM_ISA_FLOW_END ||
	    opcode.flow == SMLM_ISA_FLOW_RETURN ||
	    op == SMLM_ISA_OPCODE_LDW || op == SMLM_ISA_OPCODE_LDBY ||
	    op == SMLM_ISA_OPCODE_LEAVE ||
	    op == SMLM_ISA_OPCODE_BUILD || op == SMLM_ISA_OPCODE_BUILDR ||
	    op == SMLM_ISA_OPCODE_PUT || op == SMLM_ISA_OPCODE_PUT64 ||
	    op == SMLM_ISA_OPCODE_PUTV || op == SMLM_ISA_OPCODE_PUTZ ||
	    op == SMLM_ISA_OPCODE_SEAL || op == SMLM_ISA_OPCODE_TAG ||
	    op == SMLM_ISA_OPCODE_EXPECT);
}

/*
 * An opcode of the table: among those a straight-line program may hold,
 * which are no branch and no call (a random program has one function, so
 * its tail calls loop and its calls recurse, each level costing its prefix
 * of the function, until the stack runs out, which MAX_BYTES quanta of
 * MAXSTEP need not reach), or with loops among every one; with last, one
 * that does not fall through.
 */
static uint32_t
draw_opcode(rng_t *r, bool loops, bool last)
{
	smlm_isa_opcode_info_t info;
	uint32_t n;

	for (;;) {
		n = draw(r, 256);
		if (!smlm_isa_opcode_lookup((uint8_t)n, &info))
			continue;
		/* A random program has no shapes, messages or needs to name. */
		if (info.accepts != 0 ||
		    info.trailing == SMLM_ISA_TRAILING_DESCRIPTOR ||
		    info.trailing == SMLM_ISA_TRAILING_OPERATION ||
		    (!loops && (branches(n) || calls(n))) ||
		    (last && falls_through(n)) ||
		    (mostly_ends(n) && draw(r, 4) != 0))
			continue;
		return (n);
	}
}

/* The slots of the value of a window of width bits. */
static uint32_t
window_slots(uint32_t width)
{
	return (width > 32 ? 2 : 1);
}

/*
 * A random value of an operand field of role that admission admits: a slot
 * whose span lies in a frame whose last slot is last_slot, a number in the
 * opcode's range for an immediate, and 0 for an unused field.  A count that
 * the price includes runs to MAXSTEP less the cost, and to no more slots
 * than the frame has; count is the instruction's B, drawn first, which a
 * counted operand spans.
 */
static uint32_t
draw_field(rng_t *r, const smlm_isa_opcode_info_t *opcode,
    smlm_isa_operand_t role, uint32_t count, uint32_t last_slot)
{
	smlm_isa_operand_info_t info = { .immediate = false };
	uint32_t high, span;

	(void)smlm_isa_operand_lookup(role, &info);
	if (info.immediate) {
		high = opcode->high;
		if (opcode->pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT) {
			high = SMLM_ISA_MAXSTEP - (uint32_t)opcode->cost;
			if (high > last_slot + 1)
				high = last_slot + 1;
		}
		return (opcode->low + draw(r, high - opcode->low + 1u));
	}
	span = info.reads > info.writes ? info.reads : info.writes;
	if (info.counted)
		span = count;
	return (span == 0 ? 0 : draw(r, last_slot + 2 - span));
}

/* A draft instruction of op with random operands inside the frame. */
static draft_t
draw_operands(rng_t *r, uint32_t op, uint32_t last_slot)
{
	static const uint32_t trailing[] = {
		0, 1, 2, 3, 7, 8, 16, 31, 64, 0xFFFF,
	};
	smlm_isa_opcode_info_t opcode;
	draft_t d = { .op = op };

	opcode = opcode_of(op);
	d.b = draw_field(r, &opcode, opcode.b, 0, last_slot);
	d.a = draw_field(r, &opcode, opcode.a, d.b, last_slot);
	d.k = draw(r, 2) == 0 ? pick(r, trailing,
	    sizeof(trailing) / sizeof(trailing[0])) : draw(r, 1u << 16);
	/* A random program has one function, which a call names. */
	if (opcode.trailing == SMLM_ISA_TRAILING_FN)
		d.k = 0;
	if (opcode.a == SMLM_ISA_OPERAND_WINDOW_OUT) {
		d.displacement = d.k / 64;
		d.k = 1 + d.k % 64;
		/* Its value lies in the frame: one slot below the last. */
		if (d.a + window_slots(d.k) - 1 > last_slot)
			d.a = last_slot - 1;
	}
	/* The slot of the index lies in the frame; any byte is a constant. */
	if (opcode.trailing == SMLM_ISA_TRAILING_BYTE_AT) {
		d.displacement = d.k % 256 - 128;
		d.k = draw(r, last_slot + 1);
	}
	return (d);
}

/* Appends d to p, a branch to target. */
static void
emit_draft(smlm_asm_t *p, const draft_t *d, smlm_label_t target)
{
	smlm_op_any(p, (smlm_isa_opcode_t)d->op, d->a, d->b, d->k,
	    d->displacement, target);
}

/* The bytes of the instruction d. */
static uint32_t
draft_bytes(const draft_t *d)
{
	smlm_asm_t alone = { .size = 0 };

	emit_draft(&alone, d, smlm_asm_label(&alone));
	return (smlm_asm_next_pc(&alone));
}

/* The bytes of the longest instruction of the table. */
static uint32_t
longest_bytes(void)
{
	uint32_t bytes = 0, op;

	for (op = 0; op <= UINT8_MAX; op++)
		if (opcode_of(op).length > bytes)
			bytes = opcode_of(op).length;
	return (bytes);
}

/*
 * A random program of at most MAX_BYTES bytes, from the rows of the
 * generated opcode table, which admission must admit in the test role.  A
 * straight-line program has no branch and no call, and ends with an
 * instruction that does not fall through and is no branch: HALT.  A loop
 * program has branches to any instruction, forward or back, and ends with any
 * instruction that does not fall through.  Its frame is 4 to 32 slots, or
 * sometimes 256, so that an operand can name any slot of a byte.  Half the
 * window loads that fit are led by LI and LIH, which put the reference word
 * OWNER in the first base slot, and LI of a bit offset of 0 to 31, and name a
 * window of 1 to 64 bits at a displacement of 0 to 31, so that some window
 * loads read their window.
 */
static void
random_program(rng_t *r, bool loops, program_t *out)
{
	draft_t drafts[MAX_BYTES], d;
	smlm_label_t at[MAX_BYTES] = { { .number = 0 } };
	const uint32_t longest = longest_bytes();
	uint32_t base[3], budget, count, i, last_slot, used;

	/* The longest span of a field that is drawn is four slots. */
	last_slot = draw(r, 8) == 0 ? MAX_FRAME - 1 : 3 + draw(r, 29);
	budget = longest + draw(r, MAX_BYTES - longest + 1);
	count = 0;
	used = 0;
	/* Room for the instruction drawn and for the last one. */
	while (used + 2 * longest <= budget) {
		d = draw_operands(r, draw_opcode(r, loops, false), last_slot);
		if (d.op == SMLM_ISA_OPCODE_LDW && draw(r, 2) == 0 &&
		    used + 5 * longest <= budget) {
			/* LI and LIH of OWNER, LI of the offset. */
			base[0] = OWNER & 0xFFFF;
			base[1] = OWNER >> 16;
			base[2] = draw(r, 32);
			d.k = 1 + draw(r, 64);
			d.displacement = draw(r, 32);
			if (d.a + window_slots(d.k) - 1 > last_slot)
				d.a = last_slot - 1;
			for (i = 0; i < 3; i++) {
				drafts[count] = (draft_t){
					.op = i == 1 ? SMLM_ISA_OPCODE_LIH :
					    SMLM_ISA_OPCODE_LI,
					.a = d.b + (i == 2),
					.k = base[i],
				};
				used += draft_bytes(&drafts[count]);
				count++;
			}
		}
		drafts[count] = d;
		used += draft_bytes(&d);
		count++;
	}
	drafts[count] = draw_operands(r, draw_opcode(r, loops, true),
	    last_slot);
	count++;

	begin(out, last_slot);
	for (i = 0; i < count; i++)
		if (branches(drafts[i].op)) {
			drafts[i].target = draw(r, count);
			if (at[drafts[i].target].number == 0)
				at[drafts[i].target] = smlm_asm_label(&out->code);
		}
	for (i = 0; i < count; i++) {
		if (at[i].number != 0)
			smlm_asm_place(&out->code, at[i]);
		emit_draft(&out->code, &drafts[i], at[drafts[i].target]);
	}
}

/*
 * A schedule of 1 to MAX_CALLS random quanta from 0 to MAX_QUANTUM, half of
 * them below 4, near the costs of the slice's steps, where a quantum and a
 * cost meet, and a quarter about a window or less.  Returns the count.
 */
static uint32_t
random_schedule(rng_t *r, uint32_t *quanta)
{
	uint32_t count, i;

	count = 1 + draw(r, MAX_CALLS);
	for (i = 0; i < count; i++)
		quanta[i] = draw(r, 2) == 0 ? draw(r, 4) :
		    draw(r, draw(r, 2) == 0 ? SMLM_ISA_POLL + 9 :
		    MAX_QUANTUM + 1);
	return (count);
}

/*
 * A promise broken, or none (promise NULL), with the process that broke it
 * named for a report: a strategy of a lineup, the reference, or the lineup when
 * no one process did.
 */
typedef struct breach breach_t;

struct breach {
	const char	*promise;
	char		 culprit[64];
};

/*
 * What a run against the reference found: the count of calls that kept
 * every promise; the promise the next one broke, if one did; the results
 * the calls returned, a bit for each; the window loads that read their
 * window; the collections that finished; and whether the process ended.
 */
typedef struct verdict verdict_t;

struct verdict {
	breach_t	 breach;
	uint32_t	 calls;
	uint32_t	 results;
	uint32_t	 reads;
	uint64_t	 collections;
	bool		 ended;
};

/*
 * Checks the answer got of one call, made with quantum on process p.  If
 * the process had ended before the call, end is the end it returned then;
 * otherwise end is NULL and cost is the table's cost of the step pending
 * before the call.  The fuel left is at most the quantum; an ended process
 * returns its end again and spends nothing; a quantum below the cost runs
 * no step; one that covers it makes progress, spending at least the cost;
 * an out of fuel needs the cost of the step now pending, more than the
 * fuel left; a stopped call could have paid for that step; and the polls of
 * an observed call lie from 1 to SMLM_ISA_POLL of its fuel apart
 * (smlm_polls_apart()).
 */
static const char *
check_call(const process_t *p, const costs_t *costs, uint32_t quantum,
    uint32_t cost, const smlm_call_t *end, const smlm_call_t *got)
{
	if (got->left.raw > quantum)
		return ("a call left more fuel than its quantum");
	if (!status_agrees(p, got->result))
		return ("a call's result disagrees with the status it left");
	if (end != NULL)
		return (smlm_same_end(got, end) && got->left.raw == quantum ?
		    NULL : "a call on an ended process did not return its end "
		    "or spent fuel");
	if (quantum < cost && (got->result != SMLM_ISA_RESULT_OUT_OF_FUEL ||
	    got->left.raw != quantum))
		return ("a quantum below the pending step's cost ran a step");
	if (quantum >= cost && quantum - got->left.raw < cost)
		return ("a call that could pay for the pending step made no "
		    "progress");
	if (got->result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
	    (got->needed.raw <= got->left.raw ||
	    got->needed.raw != pending_cost(p, costs)))
		return ("out of fuel does not need the cost of the pending "
		    "step, more than the fuel left");
	if (got->result == SMLM_ISA_RESULT_STOPPED &&
	    pending_cost(p, costs) > got->left.raw)
		return ("a call was stopped at a step it could not pay");
	if (!p->unobserved &&
	    !smlm_polls_apart(&p->polls, quantum - got->left.raw))
		return ("a call spent more than POLL without a poll, or polled "
		    "twice with nothing spent between");
	return (NULL);
}

/*
 * The promises of the lineup's comparisons: with the reference, whose
 * state each process under test must reach and whose steps imply its fuel
 * work and its polls, and with the first process under test, whose answer
 * and polls each must give.
 */
static const char not_the_reference[] =
    "the state at the fuel spent is not the reference's";
static const char not_the_reference_work[] =
    "the fuel work is not what the reference's steps imply";
static const char not_the_reference_polls[] =
    "the polls are not where the reference's steps put them";
static const char not_the_first_answer[] =
    "the answer differs from the first strategy's";
static const char not_the_first_polls[] =
    "the polls differ from the first strategy's";

/*
 * A program run under every strategy against one reference: under_test holds
 * a process under each, in the order of smlm_strategies, all under the same
 * quanta, and reference a process of the same program under the reference
 * strategy (support.h) and the single-step schedule, which reference_steps
 * drives.  The processes under test are called through in, which a seeded
 * failure replaces and which must keep no state from one call to the next,
 * since all of them share it; the reference is always called through honest.
 * spent is the fuel each process under test has spent, and end the end they
 * returned once ended is set.  reference_steps points into the lineup, so an
 * open lineup is never copied.  A run stops at MAX_FUEL, so nothing is
 * compared past it.
 */
typedef struct lineup lineup_t;

struct lineup {
	interp_t	*in;
	interp_t	 honest;
	costs_t		 costs;
	process_t	 under_test[SMLM_STRATEGIES];
	process_t	 reference;
	stepper_t	 reference_steps;
	smlm_call_t	 end;
	uint32_t	 spent;
	bool		 ended;
};

/*
 * The promise, if any, with the process of l that broke it: p, or the
 * lineup as a whole when p is NULL.
 */
static breach_t
breach(const lineup_t *l, const process_t *p, const char *promise)
{
	breach_t b = { .promise = promise };

	if (promise == NULL)
		return (b);
	if (p == NULL)
		snprintf(b.culprit, sizeof(b.culprit), "the lineup");
	else if (p == &l->reference)
		snprintf(b.culprit, sizeof(b.culprit), "the reference");
	else
		snprintf(b.culprit, sizeof(b.culprit),
		    "%s", smlm_strategy_name(p->watch.strategy));
	return (b);
}

/*
 * Opens a lineup of the entry function of a program, admitted in the test
 * role and started with the scratch size given, with the heap string when
 * heap is set (open_process()); the watchdog names its calls what, with the
 * seed (0 for none).  Returns false, holding nothing to close, if a process
 * was not admitted and started.
 */
static bool
open_lineup(lineup_t *l, interp_t *in, const char *what, uint64_t seed,
    const smlm_sections_t *sections, uint32_t entry, uint32_t stack_words,
    uint32_t scratch, bool heap)
{
	size_t opened;

	*l = (lineup_t){ .in = in, .honest = { .run = honest } };
	l->costs = table_costs();
	if (!open_process(SMLM_REFERENCE_STRATEGY, SMLM_ISA_ROLE_TEST, sections,
	    entry, stack_words, scratch, heap, &l->reference))
		return (false);
	l->reference.watch.what = what;
	l->reference.watch.seed = seed;
	for (opened = 0; opened < SMLM_STRATEGIES; opened++) {
		if (!open_process(smlm_strategies[opened], SMLM_ISA_ROLE_TEST,
		    sections, entry, stack_words, scratch, heap,
		    &l->under_test[opened]))
			break;
		l->under_test[opened].watch.what = what;
		l->under_test[opened].watch.seed = seed;
	}
	if (opened < SMLM_STRATEGIES) {
		while (opened > 0)
			close_process(&l->under_test[--opened]);
		close_process(&l->reference);
		return (false);
	}
	l->reference_steps = start_stepping(&l->honest, &l->reference,
	    &l->costs);
	return (true);
}

static void
close_lineup(lineup_t *l)
{
	size_t i;

	for (i = 0; i < SMLM_STRATEGIES; i++)
		close_process(&l->under_test[i]);
	close_process(&l->reference);
}

/*
 * The first stage of a lineup's call: a call of quantum on each process
 * under test, in turn.  Each call must keep the promises of check_call(),
 * change no byte of the process if the quantum is below the pending step's
 * cost, and give the first process's answer (smlm_same_answer) and make its
 * polls.  *got is the first process's answer.
 */
static breach_t
call_every_strategy(lineup_t *l, uint32_t quantum, smlm_call_t *got)
{
	smlm_call_t answers[SMLM_STRATEGIES];
	snapshot_t before;
	process_t *p;
	uint32_t cost;
	size_t i;
	const char *promise;

	for (i = 0; i < SMLM_STRATEGIES; i++) {
		p = &l->under_test[i];
		cost = l->ended ? 0 : pending_cost(p, &l->costs);
		if (!l->ended && quantum < cost)
			take(p, &before);
		/*
		 * Nothing observes every second call, unless its polls may
		 * stop it, and its first poll stops every fourth.
		 */
		p->unobserved = !p->polls.stops && p->watch.call % 2 == 1;
		p->watch.stopped = p->watch.call % 4 == 3;
		answers[i] = call(l->in, p, quantum);
		if (i == 0)
			*got = answers[0];
		promise = check_call(p, &l->costs, quantum, cost,
		    l->ended ? &l->end : NULL, &answers[i]);
		if (promise == NULL && !l->ended && quantum < cost &&
		    !unchanged(p, &before))
			promise = "a quantum below the pending step's cost "
			    "changed the process";
		if (promise == NULL && !smlm_same_answer(&answers[i],
		    &answers[0]))
			promise = not_the_first_answer;
		if (promise == NULL && !smlm_same_polls(&p->polls,
		    &l->under_test[0].polls))
			promise = not_the_first_polls;
		if (promise != NULL)
			return (breach(l, p, promise));
	}
	return (breach(l, NULL, NULL));
}

/*
 * Tells the model of l's call the reference's pending step, before which
 * the call has spent spent; stopped, that the call was stopped at it.
 */
static void
work_step(const lineup_t *l, smlm_work_model_t *model, uint32_t spent,
    bool stopped)
{
	smlm_work_step(model, &(smlm_work_pending_t){
		.price = pending_cost(&l->reference, &l->costs),
		.spent = spent,
		.stopped = stopped,
	});
}

/*
 * The second stage of a lineup's call of quantum, whose answer was got:
 * the reference is stepped to the fuel the processes under test have now
 * spent, which it must reach exactly, and each of them must be in its
 * saved state and have done the fuel work and made the polls that the
 * reference's steps imply (support.h); a first end must be the
 * reference's end.
 */
static breach_t
catch_up_reference(lineup_t *l, uint32_t quantum, const smlm_call_t *got)
{
	smlm_work_model_t model = smlm_work_begin(quantum);
	stepper_t *s;
	uint32_t begun;
	size_t i;
	const char *promise;

	s = &l->reference_steps;
	begun = s->spent;
	while (!s->ended && s->spent < l->spent) {
		work_step(l, &model, s->spent - begun, false);
		promise = single_step(s);
		if (promise != NULL)
			return (breach(l, &l->reference, promise));
	}
	/* The processes under test agree, so a fuel no step ends is theirs. */
	if (s->spent != l->spent)
		return (breach(l, NULL, not_the_reference));
	for (i = 0; i < SMLM_STRATEGIES; i++)
		if (!same_state(&l->under_test[i], &l->reference))
			return (breach(l, &l->under_test[i],
			    not_the_reference));
	if (got->result == SMLM_ISA_RESULT_OUT_OF_FUEL ||
	    got->result == SMLM_ISA_RESULT_STOPPED)
		work_step(l, &model, s->spent - begun,
		    got->result == SMLM_ISA_RESULT_STOPPED);
	for (i = 0; i < SMLM_STRATEGIES; i++)
		if (!l->under_test[i].unobserved &&
		    !smlm_same_polls(&l->under_test[i].polls, &model.polls))
			return (breach(l, &l->under_test[i],
			    not_the_reference_polls));
	for (i = 0; i < SMLM_STRATEGIES; i++)
		if (!smlm_same_work(&l->under_test[i].work, &model.work))
			return (breach(l, &l->under_test[i],
			    not_the_reference_work));
	if (smlm_is_end(got->result) && !l->ended) {
		if (!smlm_same_end(got, &s->last))
			return (breach(l, NULL, "the run ended otherwise than "
			    "the reference"));
		l->ended = true;
		l->end = *got;
	}
	return (breach(l, NULL, NULL));
}

/*
 * A call of quantum on every process of the lineup, checked in its two
 * stages.  *got is the first process's answer, whatever broke.
 */
static breach_t
lineup_call(lineup_t *l, uint32_t quantum, smlm_call_t *got)
{
	breach_t b;

	b = call_every_strategy(l, quantum, got);
	if (b.promise != NULL)
		return (b);
	l->spent += quantum - got->left.raw;
	return (catch_up_reference(l, quantum, got));
}

/*
 * What a run is given besides its program: count quanta, one a call; stops,
 * unless NULL, by which the first poll of call i at stops[i] or more fuel
 * finds the stop flag set; and collect_always, by which every collection
 * point collects, whatever room it has, and not only where room is short.
 */
typedef struct schedule schedule_t;

struct schedule {
	const uint32_t	*quanta;
	const uint32_t	*stops;
	uint32_t	 count;
	bool		 collect_always;
};

/*
 * Runs function 0 of a program in a lineup, admitted in the test role and
 * started with the scratch size given, under the schedule through in, the
 * calls named what with the seed for the watchdog.  The run ends at the
 * first promise broken, when the quanta run out, or when the fuel reaches
 * MAX_FUEL.
 */
static verdict_t
run_with_stops(interp_t *in, const char *what, uint64_t seed,
    const smlm_sections_t *sections, uint32_t scratch,
    const schedule_t *schedule)
{
	lineup_t l;
	smlm_call_t got;
	verdict_t v = { .calls = 0 };
	size_t i;

	if (!open_lineup(&l, in, what, seed, sections, 0, 0, scratch, false)) {
		v.breach = breach(NULL, NULL,
		    "the program was not admitted and started");
		return (v);
	}
	if (schedule->collect_always) {
		smlm_objects_collect_always(l.reference.memory->objects);
		for (i = 0; i < SMLM_STRATEGIES; i++)
			smlm_objects_collect_always(
			    l.under_test[i].memory->objects);
	}
	while (v.breach.promise == NULL && v.calls < schedule->count &&
	    l.spent < MAX_FUEL) {
		for (i = 0; schedule->stops != NULL && i < SMLM_STRATEGIES;
		    i++) {
			l.under_test[i].polls.stops = true;
			l.under_test[i].polls.stop_from =
			    schedule->stops[v.calls];
		}
		v.breach = lineup_call(&l, schedule->quanta[v.calls], &got);
		v.results |= 1u << got.result;
		if (v.breach.promise == NULL)
			v.calls++;
	}
	v.reads = l.reference_steps.reads;
	if (l.reference.memory->objects != NULL)
		v.collections = smlm_objects_collections(
		    l.reference.memory->objects).count;
	v.ended = l.ended;
	close_lineup(&l);
	return (v);
}

/*
 * run_with_stops() with no stop of an observed call: only the calls whose polls
 * nothing observes are stopped, every fourth at its first poll.  A collection
 * point collects only where room is short.
 */
static verdict_t
run_against_reference(interp_t *in, const char *what, uint64_t seed,
    const smlm_sections_t *sections, uint32_t scratch,
    const uint32_t *quanta, uint32_t count)
{
	return (run_with_stops(in, what, seed, sections, scratch,
	    &(schedule_t){ .quanta = quanta, .count = count }));
}

/*
 * Equal prefixes: random straight-line and loop programs under random
 * schedules, each run in a lineup, compared with each other and with the
 * reference after every call by the answer, the fuel spent and the saved
 * state, never by waiting for an end.  Even seeds draw a straight-line
 * program and odd ones a loop program, and in every other pair of seeds each
 * call is stopped by its first poll at or past a random fuel.  Four seeds of
 * every eight run with a collection at every collection point: without it a
 * collection waits for a loop that fills the heap, which hardly any seed
 * draws.  A straight-line program has at most MAX_BYTES instructions and each
 * call that can pay for a step runs one, so after its random quanta it must
 * end within FUNDED_CALLS more quanta of MAXSTEP (progress under a schedule
 * that funds the pending step): one for each instruction, and as many for
 * the steps of its collections as MAX_FUEL pays for at MAXSTEP, the price of
 * every phase.  Over the seeds the calls return every result, some window
 * loads read and some collections finish, so the programs reach the
 * boundaries of YIELD, of faults and of a collection's steps as well as those
 * of the quanta.
 */
static void
test_equal_prefixes(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	rng_t r;
	verdict_t v;
	uint64_t collections, first, last, seed;
	uint32_t count, i, quanta[MAX_CALLS + FUNDED_CALLS], reads, results;
	uint32_t stops[MAX_CALLS + FUNDED_CALLS];
	bool fixed, loops;

	collections = 0;
	reads = 0;
	results = 0;
	fixed = seed_range(&first, &last);
	for (seed = first; seed <= last; seed++) {
		r = (rng_t){ .state = seed };
		loops = seed % 2 == 1;
		random_program(&r, loops, &program);
		count = random_schedule(&r, quanta);
		for (i = 0; !loops && i < FUNDED_CALLS; i++)
			quanta[count++] = SMLM_ISA_MAXSTEP;
		for (i = 0; i < count; i++)
			stops[i] = draw(&r, MAX_QUANTUM);
		sections = sections_of(&program);
		v = run_with_stops(&in, "equal prefixes", seed, &sections,
		    SCRATCH, &(schedule_t){
			.quanta = quanta,
			.stops = seed / 2 % 2 == 1 ? stops : NULL,
			.count = count,
			.collect_always = seed / 4 % 2 == 1,
		    });
		if (v.breach.promise == NULL && !loops && !v.ended)
			v.breach = breach(NULL, NULL, "a straight-line "
			    "program did not end under quanta of MAXSTEP");
		if (v.breach.promise != NULL) {
			fprintf(stderr, "test_schedules: seed %llu (%s "
			    "program of %u units), call %u, %s: %s; rerun "
			    "with SMLM_SEED=%llu\n", (unsigned long long)seed,
			    loops ? "loop" : "straight-line", smlm_asm_next_pc(&program.code),
			    v.calls, v.breach.culprit, v.breach.promise,
			    (unsigned long long)seed);
			SMLM_CHECK(unit, false);
		}
		collections += v.collections;
		reads += v.reads;
		results |= v.results;
	}
	if (!fixed)
		return;
	SMLM_CHECK(unit, reads > 0);
	SMLM_CHECK(unit, collections > 0);
	SMLM_CHECK_EQ(unit, results,
	    1u << SMLM_ISA_RESULT_OUT_OF_FUEL | 1u << SMLM_ISA_RESULT_YIELDED |
	    1u << SMLM_ISA_RESULT_HALTED | 1u << SMLM_ISA_RESULT_FAULTED |
	    1u << SMLM_ISA_RESULT_RETURNED | 1u << SMLM_ISA_RESULT_STOPPED);
}

/*
 * The seeded failure of equal prefixes: around the golden
 * program, whose state differs at every two neighboring fuel counts, an
 * adapter that reports one more fuel left than a call returned claims a
 * fuel at which the reference is in another state: the call of 16 halts
 * after 13, and the adapter claims 12, at which the reference is ready at
 * the HALT.  The same lie told under tail alone is an answer that differs
 * from the first strategy's, and a check of a step more told by goto is fuel
 * work that the reference's steps do not imply; both name the strategy that
 * lied.  Honest,
 * the same schedule passes.
 */
static void
test_equal_prefixes_seeded_failure(smlm_unit_t *unit)
{
	static const uint32_t quanta[] = { 16 };
	smlm_sections_t sections;
	interp_t in = { .run = honest }, liar = { .run = one_more_left },
	    tail_liar = { .run = tail_one_more_left },
	    goto_liar = { .run = goto_one_more_check };
	verdict_t got;

	sections = vector_sections(
	    smlm_process_vector_named("isa/golden/golden")->program);
	got = run_against_reference(&in, "golden", 0, &sections, 0,
	    quanta, 1);
	SMLM_CHECK(unit, got.breach.promise == NULL);

	got = run_against_reference(&liar, "golden", 0, &sections, 0,
	    quanta, 1);
	SMLM_CHECK(unit, got.breach.promise == not_the_reference);
	SMLM_CHECK_EQ(unit, got.calls, 0);

	got = run_against_reference(&tail_liar, "golden", 0, &sections, 0, quanta, 1);
	SMLM_CHECK(unit, got.breach.promise == not_the_first_answer);
	SMLM_CHECK(unit, strcmp(got.breach.culprit, "tail") == 0);

	got = run_against_reference(&goto_liar, "golden", 0, &sections, 0, quanta, 1);
	SMLM_CHECK(unit, got.breach.promise == not_the_reference_work);
	SMLM_CHECK(unit, strcmp(got.breach.culprit, "goto") == 0);
}

/*
 * A seeded failure under every strategy: a call that ends out of fuel
 * reports one more check of a step than it made.
 */
static smlm_call_t
out_of_fuel_one_more_check(interp_t *self SMLM_UNUSED,
    const smlm_watch_t *watch, smlm_process_t *process, smlm_fuel_t quantum,
    smlm_call_work_t *work)
{
	smlm_call_t got;

	got = smlm_watched_interpret(watch, process, quantum, work,
	    NULL);
	if (got.result == SMLM_ISA_RESULT_OUT_OF_FUEL)
		work->step_checks++;
	return (got);
}

/*
 * The fuel work of every call is exact, the calls that end out of fuel
 * included: the golden program runs out of fuel under quanta of 5.  An
 * adapter that adds a check to each such call, the same under every strategy,
 * is fuel work the reference's steps do not imply, and the first strategy is
 * named.  Honest, the same schedule passes.
 */
static void
test_exact_work_seeded_failure(smlm_unit_t *unit)
{
	static const uint32_t quanta[] = { 5, 5, 5, 5 };
	smlm_sections_t sections;
	interp_t in = { .run = honest },
	    liar = { .run = out_of_fuel_one_more_check };
	verdict_t got;

	sections = vector_sections(
	    smlm_process_vector_named("isa/golden/golden")->program);
	got = run_against_reference(&in, "golden", 0, &sections, 0,
	    quanta, COUNT(quanta));
	SMLM_CHECK(unit, got.breach.promise == NULL);

	got = run_against_reference(&liar, "golden", 0, &sections, 0,
	    quanta, COUNT(quanta));
	SMLM_CHECK(unit, got.breach.promise == not_the_reference_work);
	SMLM_CHECK(unit, strcmp(got.breach.culprit, "switch") == 0);
	SMLM_CHECK_EQ(unit, got.calls, 0);
}

/*
 * A call and its expected answer: the result, its payload (the fuel
 * needed, the value of the HALT or the fault; nothing for yielded), the
 * fuel left and the PC after it, and with check_r0 the value of slot 0.
 */
typedef struct expected_call expected_call_t;

struct expected_call {
	uint32_t		 quantum;
	smlm_isa_result_t	 result;
	uint32_t		 payload;
	uint32_t		 left;
	/* Where the process is: the count of instructions of its function before. */
	uint32_t		 at;
	uint32_t		 r0;
	bool			 check_r0;
};

/*
 * The operands of the window program that a case changes: the owner's word
 * and the offset, the width and displacement of the first window, and the
 * first slot and displacement of the third.
 */
typedef struct window_program window_program_t;

struct window_program {
	uint32_t	owner;
	uint32_t	offset;
	uint32_t	width;
	uint32_t	first_at;
	uint32_t	pair;
	uint32_t	pair_at;
};

/*
 * A process of spec/isa and the calls it must answer as expected.  Its code
 * is what write appends, of window for the window program, or the program's
 * own where write is NULL.  A call whose result is 0 ends the calls.
 */
typedef struct case_run case_run_t;

struct case_run {
	const char		*what;
	const char		*process;
	void			 (*write)(smlm_asm_t *p,
				    const window_program_t *window);
	window_program_t	 window;
	expected_call_t		 calls[3];
};

/* The PC of the instruction that count others precede from entry on. */
static uint32_t
pc_after(const smlm_code_t *code, uint32_t entry, uint32_t count)
{
	smlm_function_t function = { .entry = { 0 } };
	smlm_test_instr_t instr;
	uint32_t pc;

	(void)smlm_code_function(code, smlm_function_id(entry), &function);
	pc = function.entry.raw;
	while (count-- > 0 && smlm_test_instr_at(code, pc, &instr))
		pc += instr.units;
	return (pc);
}

static bool
call_is(const process_t *p, uint32_t entry, const smlm_call_t *got,
    const expected_call_t *want)
{
	uint32_t payload;

	switch (got->result) {
	case SMLM_ISA_RESULT_OUT_OF_FUEL:
		payload = got->needed.raw;
		break;
	case SMLM_ISA_RESULT_HALTED:
		payload = got->value;
		break;
	case SMLM_ISA_RESULT_RETURNED:
		payload = got->words;
		break;
	case SMLM_ISA_RESULT_FAULTED:
		payload = (uint32_t)got->fault;
		break;
	case SMLM_ISA_RESULT_YIELDED:
	case SMLM_ISA_RESULT_WAITING:
	case SMLM_ISA_RESULT_STOPPED:
		payload = 0;
		break;
	}
	return (got->result == want->result && payload == want->payload &&
	    got->left.raw == want->left &&
	    smlm_process_pc(p->process).raw ==
	    pc_after(p->code, entry, want->at) &&
	    (!want->check_r0 || p->stack[0] == want->r0));
}

/*
 * Whether the saved state is as it was before a call (*state, *bytes) in
 * all but the status: the PC, the region state, the marks and the slots.
 */
static bool
unchanged_but_status(const process_t *p, const smlm_saved_t *state,
    const snapshot_t *bytes)
{
	smlm_saved_t now;

	if (!smlm_read_saved(p->process, &now))
		return (false);
	now.status = state->status;
	return (smlm_same_saved(&now, state) && memcmp(bytes->stack, p->stack,
	    p->words * sizeof(uint32_t)) == 0);
}

/*
 * Runs a case in a lineup, started at its process's entry function in the
 * test role, the role of every program of spec/isa a case names.  Besides the
 * lineup's own checks, which agree every process with the first, each call
 * must answer as expected, and a call that spends only the cost of the
 * step pending before it and faults must leave the saved state as it was
 * but for the status (a fault is
 * paid for and commits nothing).  Returns the promise broken, if one was,
 * with the index of the call in *at.
 */
static breach_t
run_case(const case_run_t *c, size_t *at)
{
	const smlm_process_vector_t *v;
	const expected_call_t *want;
	smlm_sections_t sections;
	smlm_vector_t program;
	interp_t in = { .run = honest };
	lineup_t l;
	process_t *first;
	snapshot_t bytes;
	smlm_saved_t state;
	smlm_call_t got;
	breach_t b;
	uint32_t cost;
	smlm_asm_t code = { .size = 0 };
	size_t i;

	v = smlm_process_vector_named(c->process);
	program = *v->program;
	if (c->write != NULL) {
		c->write(&code, &c->window);
		program.code = code.bytes;
		program.code_bytes = smlm_asm_finish(&code);
	}
	*at = 0;
	sections = vector_sections(&program);
	if (!open_lineup(&l, &in, c->what, 0, &sections, v->entry,
	    v->stack_words, v->scratch, false))
		return (breach(NULL, NULL,
		    "the process was not admitted and started"));
	/*
	 * Every process under test is in the first one's state, read without
	 * disagreement, as the last call's comparison found; the expected
	 * answers are checked on the first.
	 */
	first = &l.under_test[0];
	b = breach(&l, NULL, NULL);
	for (i = 0; b.promise == NULL && i < COUNT(c->calls) &&
	    c->calls[i].result != 0; i++) {
		*at = i;
		want = &c->calls[i];
		cost = pending_cost(first, &l.costs);
		(void)smlm_read_saved(first->process, &state);
		take(first, &bytes);
		b = lineup_call(&l, want->quantum, &got);
		if (b.promise == NULL && !call_is(first, v->entry, &got,
		    want))
			b = breach(&l, first,
			    "the call did not answer as expected");
		else if (b.promise == NULL &&
		    got.result == SMLM_ISA_RESULT_FAULTED &&
		    want->quantum - got.left.raw == cost &&
		    !unchanged_but_status(first, &state, &bytes))
			b = breach(&l, first,
			    "a fault changed the saved state");
	}
	close_lineup(&l);
	return (b);
}

/* Runs every case of a table; the caller checks that none broke. */
static bool
cases_hold(const case_run_t *cases, size_t count)
{
	breach_t b;
	size_t at, i;
	bool held;

	held = true;
	for (i = 0; i < count; i++) {
		b = run_case(&cases[i], &at);
		if (b.promise != NULL) {
			fprintf(stderr, "test_schedules: %s, call %zu, %s: "
			    "%s\n", cases[i].what, at, b.culprit, b.promise);
			held = false;
		}
	}
	return (held);
}

/*
 * Large quanta: one call of 2^32 - 1 or of 2^31 runs the golden
 * program and enter_first to their HALT and leaves the rest; a quantum of
 * 12 leaves the golden program ready at its HALT.
 */
static void
test_large_quanta(smlm_unit_t *unit)
{
	static const case_run_t cases[] = {
		{ "golden under 2^32 - 1", "isa/golden/golden", NULL, { 0 }, {
			{ .quantum = UINT32_MAX,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 6,
			    .left = UINT32_MAX - 13, .at = 6 },
		} },
		{ "golden under 2^31", "isa/golden/golden", NULL, { 0 }, {
			{ .quantum = UINT32_C(1) << 31,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 6,
			    .left = (UINT32_C(1) << 31) - 13, .at = 6 },
		} },
		{ "enter_first under 2^32 - 1", "isa/enter_first/enter_first",
		    NULL, { 0 }, {
			{ .quantum = UINT32_MAX,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 0,
			    .left = UINT32_MAX - 5, .at = 2 },
		} },
		{ "enter_first under 2^31", "isa/enter_first/enter_first",
		    NULL, { 0 }, {
			{ .quantum = UINT32_C(1) << 31,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 0,
			    .left = (UINT32_C(1) << 31) - 5, .at = 2 },
		} },
		{ "golden under 12, the seeded failure", "isa/golden/golden",
		    NULL, { 0 }, {
			{ .quantum = 12, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 1, .left = 0, .at = 6 },
		} },
	};

	SMLM_CHECK(unit, cases_hold(cases, COUNT(cases)));
}

/* The yield program with a NOP for its YIELD. */
static void
without_yield(smlm_asm_t *p, const window_program_t *window SMLM_UNUSED)
{
	smlm_op_li(p, 0, 7);
	smlm_op_nop(p);
	smlm_op_halt(p, 0);
}

/* The full program with HALT r0 for its seventeenth ENTER. */
static void
sixteen_enters(smlm_asm_t *p, const window_program_t *window SMLM_UNUSED)
{
	for (uint32_t i = 0; i < 16; i++)
		smlm_op_enter(p, 0);
	smlm_op_halt(p, 0);
	smlm_op_halt(p, 0);
}

/*
 * The boundaries of YIELD and of a fault, with their seeded failures.  The
 * yield program (LI r0,7; YIELD; HALT r0) under 16 yields with 14 left at
 * its HALT; it is ready there, and the next call spends 1 and halts.  Under 1
 * and then 0 the YIELD is pending, out of fuel needing 1, not yielded.  With the
 * YIELD changed to a NOP the first call halts.  The full program's
 * seventeenth ENTER, after 32 fuel, is out of fuel needing 2 under
 * 33, and a call of 2 pays for it and faults with RegionLimit, leaving the
 * saved state but the status as it was.  With HALT r0 in place of that ENTER
 * the program halts with 0 after 33.
 */
static void
test_yield_and_fault(smlm_unit_t *unit)
{
	static const case_run_t cases[] = {
		{ "yield under 16 and 16", "isa/yield/yield", NULL, { 0 }, {
			{ .quantum = 16, .result = SMLM_ISA_RESULT_YIELDED,
			    .left = 14, .at = 2 },
			{ .quantum = 16, .result = SMLM_ISA_RESULT_HALTED,
			    .payload = 7, .left = 15, .at = 2 },
		} },
		{ "yield under 1 and 0", "isa/yield/yield", NULL, { 0 }, {
			{ .quantum = 1, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 1, .left = 0, .at = 1 },
			{ .quantum = 0, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 1, .left = 0, .at = 1 },
		} },
		{ "yield with a NOP for its YIELD", "isa/yield/yield",
		    without_yield, { 0 }, {
			{ .quantum = 16, .result = SMLM_ISA_RESULT_HALTED,
			    .payload = 7, .left = 13, .at = 2 },
		} },
		{ "full under 33 and 2", "isa/region_marks_full/full",
		    NULL, { 0 }, {
			{ .quantum = 33, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 2, .left = 1, .at = 16 },
			{ .quantum = 2, .result = SMLM_ISA_RESULT_FAULTED,
			    .payload = SMLM_ISA_FAULT_REGION_LIMIT, .left = 0,
			    .at = 16 },
		} },
		{ "full with sixteen ENTERs", "isa/region_marks_full/full",
		    sixteen_enters, { 0 }, {
			{ .quantum = 64, .result = SMLM_ISA_RESULT_HALTED,
			    .payload = 0, .left = 31, .at = 16 },
		} },
	};

	SMLM_CHECK(unit, cases_hold(cases, COUNT(cases)));
}

/*
 * A function of the window program: the owner's word in r1, the offset in
 * r2, whose high half alone is written when it has one; three windows; the
 * sum of the first two halts.
 */
static void
write_window(smlm_asm_t *p, const window_program_t *w)
{
	smlm_op_li(p, 1, w->owner & 0xFFFF);
	smlm_op_lih(p, 1, w->owner >> 16);
	if (w->offset >> 16 != 0)
		smlm_op_lih(p, 2, w->offset >> 16);
	else
		smlm_op_li(p, 2, w->offset);
	smlm_op_ldw(p, 0, 1, w->width, w->first_at);
	smlm_op_ldw(p, 3, 1, 8, 24);
	smlm_op_ldw(p, w->pair, 1, 64, w->pair_at);
	smlm_op_add(p, 0, 3);
	smlm_op_halt(p, 0);
}

/* The window program with window for its function 0. */
static void
with_window(smlm_asm_t *p, const window_program_t *window)
{
	write_window(p, window);
	write_window(p, &(window_program_t){ IMAGE(5), 0, 8, 0, 4, 4 });
	write_window(p, &(window_program_t){ IMAGE(1), 0, 8, 0, 4, 4 });
}

/*
 * LDW: the window program of spec/isa with other operands.  Its constant
 * section holds the byte strings 11 22 33 44 55 66 77 88 99 at word 0 and 01
 * 02 03 04 at word 5.  Function 0 is LI and LIH of r1 to the string at word
 * 0; LI r2,0; LDW r0,r1,8,0; LDW r3,r1,8,24; LDW r4,r1,64,4; ADD r0,r3; HALT
 * r0.  Functions 1 and 2 are the same code over the string at word 5 and over
 * the count word at word 1.  Where a load faults, a first call stops before
 * it, showing what the loads before it gave in r0, and a call of 2 pays for
 * the fault alone.  Unchanged, function 0 halts with 55 hex.  A window that
 * ends at the string's last bit reads, one a bit longer faults; the 64-bit
 * window overruns the string of four bytes though constant words follow
 * it; a word that names no string (an interior word, null, the word 4,
 * the first word of an empty heap) faults; an offset negative
 * as an int faults rather than wrapping onto the bytes; a 64-bit window
 * whose A is B + 1 reads its base before writing.
 */
static void
test_window_operands(smlm_unit_t *unit)
{
#define	WINDOW_STOPS(r0_before, before, spent_before) \
	{ .quantum = (spent_before), \
	    .result = SMLM_ISA_RESULT_OUT_OF_FUEL, .payload = 2, .left = 0, \
	    .at = (before), .r0 = (r0_before), .check_r0 = true }, \
	{ .quantum = 2, .result = SMLM_ISA_RESULT_FAULTED, \
	    .payload = SMLM_ISA_FAULT_BOUNDS, .left = 0, .at = (before) }
#define	WINDOW_HALTS(value) \
	{ .quantum = 64, .result = SMLM_ISA_RESULT_HALTED, \
	    .payload = (value), .left = 53, .at = 7 }
	static const case_run_t cases[] = {
		{ "window unedited", "isa/window/window", NULL, { 0 },
		    { WINDOW_HALTS(0x55) } },
		{ "one bit, bit 3", "isa/window/window",
		    with_window, { IMAGE(0), 0, 1, 3, 4, 4 },
		    { WINDOW_HALTS(0x45) } },
		{ "32 bits from bit 0", "isa/window/window",
		    with_window, { IMAGE(0), 0, 32, 0, 4, 4 },
		    { WINDOW_HALTS(0x11223388) } },
		{ "an offset of 1 bit", "isa/window/window",
		    with_window, { IMAGE(0), 1, 8, 0, 4, 4 },
		    { WINDOW_HALTS(0xAA) } },
		{ "64 bits ending at the last bit", "isa/window/window",
		    with_window, { IMAGE(0), 0, 8, 0, 4, 8 },
		    { WINDOW_HALTS(0x55) } },
		{ "64 bits one bit past the end", "isa/window/window",
		    with_window, { IMAGE(0), 0, 8, 0, 4, 9 },
		    { WINDOW_STOPS(0x11, 5, 7) } },
		{ "64 bits past the string of four", "isa/window/window_other",
		    NULL, { 0 }, { WINDOW_STOPS(0x01, 5, 7) } },
		{ "the count word", "isa/window/window_none", NULL, { 0 },
		    { WINDOW_STOPS(0, 3, 3) } },
		{ "an interior word", "isa/window/window",
		    with_window, { IMAGE(2), 0, 8, 0, 4, 4 },
		    { WINDOW_STOPS(0, 3, 3) } },
		{ "owner word 0", "isa/window/window",
		    with_window, { 0, 0, 8, 0, 4, 4 },
		    { WINDOW_STOPS(0, 3, 3) } },
		{ "owner word 4", "isa/window/window",
		    with_window, { 4, 0, 8, 0, 4, 4 },
		    { WINDOW_STOPS(0, 3, 3) } },
		{ "offset FFFF0000", "isa/window/window",
		    with_window, { IMAGE(0), 0xFFFF0000, 8, 0, 4, 4 },
		    { WINDOW_STOPS(0, 3, 3) } },
		{ "64 bits into B + 1", "isa/window/window",
		    with_window, { IMAGE(0), 0, 8, 0, 2, 4 },
		    { WINDOW_HALTS(0x12233456) } },
	};
#undef WINDOW_STOPS
#undef WINDOW_HALTS
	smlm_asm_t own = { .size = 0 };

	with_window(&own, &(window_program_t){ IMAGE(0), 0, 8, 0, 4, 4 });
	SMLM_CHECK(unit, smlm_vector_is("isa/window/window", &own));
	SMLM_CHECK(unit, cases_hold(cases, COUNT(cases)));
}

/*
 * Appends code that leaves word in slot: LI of its high half, sixteen
 * doublings by ADD, then LI of its low half into slot temp and OR.
 */
static void
emit_word(program_t *p, uint32_t slot, uint32_t temp, uint32_t word)
{
	uint32_t i;

	smlm_op_li(&p->code, slot, word >> 16);
	for (i = 0; i < 16; i++)
		smlm_op_add(&p->code, slot, slot);
	smlm_op_li(&p->code, temp, word & 0xFFFF);
	smlm_op_or(&p->code, slot, temp);
}

/* The base of a window load in slots 1 and 2, and its window. */
typedef struct base base_t;

struct base {
	uint32_t	owner;
	uint32_t	offset;		/* in bits */
	uint32_t	width;		/* 1 to 64 */
	uint32_t	displacement;	/* in bits */
	bool		high;		/* halt with the high word of a pair */
};

/*
 * A string the window loads of this file's programs can read: its
 * reference word, its bytes and its extent in bits.
 */
typedef struct string string_t;

struct string {
	uint32_t	 owner;
	const uint8_t	*bytes;
	uint64_t	 bits;
};

/* The strings of a process opened with its heap string; no other word reads. */
static const string_t strings[] = {
	{ OWNER, owner_bytes, 8 * OBJECT_BYTES },
	{ BITS, bits_bytes, BITS_COUNT },
	{ FOUR, four_bytes, 8 * sizeof(four_bytes) },
	{ HEAP_OWNER, owner_bytes, 8 * OBJECT_BYTES },
};

/*
 * Runs LDW r5,r1,window and HALT r5, or HALT of the high word in r6 when
 * base->high, after code that builds the base in r1 and r2, in a lineup of
 * processes whose object memory holds this file's constants and the heap
 * string, with one quantum more than the program can spend, and checks the
 * outcome against the contract computed here bit by bit, without wrapping:
 * the owner word is the reference word of one of strings[], and offset +
 * displacement + width is at most its extent.  Then the HALT returns the
 * window's bits, the first most significant, and otherwise LDW faults with
 * Bounds at its PC.  The lineup's comparison makes every strategy and the
 * reference agree; the watchdog names the calls what, with the seed.
 * Returns what went wrong, if anything; *reads is whether the window was
 * expected to read.
 */
static breach_t
window_as_expected(const char *what, uint64_t seed, const base_t *base,
    bool *reads)
{
	interp_t in = { .run = honest };
	const string_t *named = NULL;
	smlm_sections_t sections;
	program_t program;
	lineup_t l;
	smlm_call_t got;
	breach_t b;
	uint64_t bit, expected, first, i;
	uint32_t ldw_pc, quantum, word;

	for (i = 0; i < COUNT(strings); i++)
		if (strings[i].owner == base->owner)
			named = &strings[i];
	first = (uint64_t)base->offset + base->displacement;
	*reads = named != NULL && first + base->width <= named->bits;
	expected = 0;
	for (i = 0; *reads && i < base->width; i++) {
		bit = first + i;
		expected = (expected << 1) |
		    ((named->bytes[bit / 8] >> (7 - bit % 8)) & 1u);
	}
	word = base->high && base->width > 32 ? (uint32_t)(expected >> 32) :
	    (uint32_t)expected;

	begin(&program, 6);
	emit_word(&program, 1, 4, base->owner);
	emit_word(&program, 2, 4, base->offset);
	ldw_pc = smlm_asm_next_pc(&program.code);
	smlm_op_ldw(&program.code, 5, 1, base->width, base->displacement);
	if (base->high && base->width > 32)
		smlm_op_mov(&program.code, 5, 6);
	smlm_op_halt(&program.code, 5);
	sections = sections_of(&program);
	quantum = 2 * SMLM_ISA_MAXSTEP * smlm_asm_next_pc(&program.code);
	if (!open_lineup(&l, &in, what, seed, &sections, 0, 0, 0, true))
		return (breach(NULL, NULL,
		    "the program was not admitted and started"));
	/* The processes under test agree; the first speaks for all. */
	b = lineup_call(&l, quantum, &got);
	if (b.promise == NULL && *reads &&
	    (got.result != SMLM_ISA_RESULT_HALTED || got.value != word))
		b = breach(&l, NULL, "LDW did not read the expected bits");
	else if (b.promise == NULL && !*reads &&
	    (got.result != SMLM_ISA_RESULT_FAULTED ||
	    got.fault != SMLM_ISA_FAULT_BOUNDS ||
	    smlm_process_pc(l.under_test[0].process).raw != ldw_pc))
		b = breach(&l, NULL,
		    "LDW did not fault with Bounds at its PC");
	close_lineup(&l);
	return (b);
}

/*
 * A hostile owner: random words, or half the time words near the strings
 * of the object memory (each string's reference word, the words 4 before
 * and after it, its count and payload words, the image bit, the heap's
 * frontier, words not a multiple of four), and a random window, in the two
 * slots of a base built with LI, ADD and OR, then LDW through it.  The
 * model knows only the strings' reference words and extents, so a word the
 * resolver should refuse that reads, or a string read past its extent,
 * fails.  The listed owner with offset 0 and a window of 8 bits at 0 reads
 * byte 0, and the seeds reach both outcomes, so an expected outcome that
 * is always Bounds fails.
 */
static void
test_hostile_owner(smlm_unit_t *unit)
{
	static const uint32_t owners[] = {
		0, OWNER, OWNER - 4, OWNER + 1, IMAGE(1), IMAGE(2), IMAGE(5),
		BITS, BITS + 4, BITS - 4, FOUR, FOUR + 4, IMAGE(CONSTANT_WORDS),
		OWNER | 0x10000, HEAP_OWNER, HEAP_OWNER + 1, HEAP_OWNER + 4,
		HEAP_OWNER + 8, 4 * (SMLM_MEMORY_HEAP_AT + 2 + OBJECT_BYTES / 4),
		UINT32_MAX,
	};
	static const uint32_t offsets[] = {
		0, 1, 7, 8, BITS_COUNT - 1, BITS_COUNT, 8 * OBJECT_BYTES - 64,
		8 * OBJECT_BYTES - 1, 8 * OBJECT_BYTES, UINT32_MAX,
		UINT32_MAX - 7, UINT32_C(1) << 31,
	};
	static const uint32_t widths[] = { 1, 7, 8, 9, 32, 33, 63, 64 };
	static const uint32_t displacements[] = {
		0, 1, 8, SMLM_ISA_WINDOW_DISPLACEMENT_MAX,
	};
	base_t base;
	rng_t r;
	uint64_t first, last, seed;
	breach_t b;
	bool fixed, reads, read_seen, fault_seen;

	base = (base_t){ .owner = OWNER, .offset = 0, .width = 8 };
	b = window_as_expected("hostile owner", 0, &base, &reads);
	if (b.promise != NULL || !reads) {
		fprintf(stderr, "test_schedules: the listed owner's byte 0, "
		    "%s: %s\n", b.promise != NULL ? b.culprit : "the lineup",
		    b.promise != NULL ? b.promise : "no byte was expected");
		SMLM_CHECK(unit, false);
	}

	read_seen = false;
	fault_seen = false;
	fixed = seed_range(&first, &last);
	for (seed = first; seed <= last; seed++) {
		r = (rng_t){ .state = seed };
		base.owner = draw(&r, 2) == 0 ?
		    pick(&r, owners, COUNT(owners)) : draw_word(&r);
		base.offset = draw(&r, 2) == 0 ?
		    pick(&r, offsets, COUNT(offsets)) :
		    draw(&r, 8 * OBJECT_BYTES);
		base.width = draw(&r, 2) == 0 ?
		    pick(&r, widths, COUNT(widths)) : 1 + draw(&r, 64);
		base.displacement = draw(&r, 2) == 0 ?
		    pick(&r, displacements, COUNT(displacements)) :
		    draw(&r, 64);
		base.high = draw(&r, 2) == 0;
		b = window_as_expected("hostile owner", seed, &base, &reads);
		if (b.promise != NULL) {
			fprintf(stderr, "test_schedules: seed %llu, owner %#x, "
			    "offset %#x, width %u, displacement %u, %s: %s; "
			    "rerun with SMLM_SEED=%llu\n",
			    (unsigned long long)seed, base.owner, base.offset,
			    base.width, base.displacement, b.culprit, b.promise,
			    (unsigned long long)seed);
			SMLM_CHECK(unit, false);
		}
		read_seen = read_seen || reads;
		fault_seen = fault_seen || !reads;
	}
	SMLM_CHECK(unit, !fixed || (read_seen && fault_seen));
}

/*
 * The counting test of the fuel work: a call that needs no draw checks the
 * fuel once for each step, whatever the steps are, and polls never.  The
 * golden program halts with 6 after thirteen steps; LI and RET of one word
 * are two; and a CALL, its callee and the return through both are six.
 */
static void
test_fuel_work(smlm_unit_t *unit)
{
	static const struct {
		const char	*name;
		uint32_t	 quantum, steps;
	} runs[] = {
		{ "isa/golden/golden", 13, 13 },
		{ "isa/ret/ret_in_place", 5, 2 },
		{ "isa/calls/call_sum", 14, 6 },
	};
	const smlm_process_vector_t *v;
	interp_t in = { .run = honest };
	smlm_call_t got;
	process_t p;

	for (size_t i = 0; i < COUNT(runs); i++) {
		v = smlm_process_vector_named(runs[i].name);
		SMLM_CHECK(unit, open_vector(v, v->program, &p));
		got = call(&in, &p, runs[i].quantum);
		SMLM_CHECK(unit, smlm_is_end(got.result));
		SMLM_CHECK_EQ(unit, got.left.raw, 0);
		SMLM_CHECK_EQ(unit, (intmax_t)p.work.step_checks,
		    runs[i].steps);
		SMLM_CHECK_EQ(unit, (intmax_t)p.work.polls, 0);
		close_process(&p);
	}
}

/*
 * A process of a program of this file under the strategy being run: admitted in
 * the test role, started at function 0 with no heap string and no scratch.
 */
static bool
open_program(program_t *program, process_t *p)
{
	smlm_sections_t sections;

	sections = sections_of(program);
	return (open_process(smlm_strategy(), SMLM_ISA_ROLE_TEST, &sections, 0, 0, 0,
	    false, p));
}

/*
 * Two LIs, then a TAILCALL of thirteen words, price 16, to a function whose frame
 * does not fit the stack.  A quantum of the LIs' prices plus 15 commits the
 * LIs and runs out of fuel needing 16; plus 16, the TAILCALL faults with
 * StackLimit, leaving no fuel and the stack as the LIs left it.
 */
static void
test_tail_call_fault(smlm_unit_t *unit)
{
	const smlm_process_vector_t *v;
	const smlm_vector_point_t *lis;
	interp_t in = { .run = honest };
	smlm_call_t got;
	process_t p;
	uint32_t i;

	v = smlm_process_vector_named("isa/calls/tail_limit");
	lis = &v->points[2];
	SMLM_CHECK(unit, open_vector(v, v->program, &p));
	got = call(&in, &p, 17);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_OUT_OF_FUEL);
	SMLM_CHECK_EQ(unit, got.needed.raw, 16);
	SMLM_CHECK_EQ(unit, got.left.raw, 15);
	SMLM_CHECK(unit, at_point(&p, lis));
	close_process(&p);

	SMLM_CHECK(unit, open_vector(v, v->program, &p));
	got = call(&in, &p, 18);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_FAULTED);
	SMLM_CHECK_EQ(unit, got.fault, SMLM_ISA_FAULT_STACK_LIMIT);
	SMLM_CHECK_EQ(unit, got.left.raw, 0);
	SMLM_CHECK_EQ(unit, smlm_process_pc(p.process).raw, lis->pc);
	for (i = 0; i < p.words; i++)
		SMLM_CHECK_EQ(unit, p.stack[i], lis->words[i]);
	close_process(&p);
}

/*
 * A fault is found by a step that has been paid for: LEAVE, of price 2, then
 * HALT, with no region open.  Quanta of 0 and 1 are out of fuel needing 2 and
 * change nothing; quanta of 2, 3 and 4 fault with RegionLimit, leaving 0, 1
 * and 2.
 */
static void
test_fault_is_paid(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	program_t program;
	snapshot_t before;
	smlm_call_t got;
	process_t p;

	begin(&program, 0);
	smlm_op_leave(&program.code);
	smlm_op_halt(&program.code, 0);
	for (uint32_t q = 0; q <= 4; q++) {
		SMLM_CHECK(unit, open_program(&program, &p));
		take(&p, &before);
		got = call(&in, &p, q);
		if (q < 2) {
			SMLM_CHECK_EQ(unit, got.result,
			    SMLM_ISA_RESULT_OUT_OF_FUEL);
			SMLM_CHECK_EQ(unit, got.needed.raw, 2);
			SMLM_CHECK_EQ(unit, got.left.raw, q);
			SMLM_CHECK(unit, unchanged(&p, &before));
		} else {
			SMLM_CHECK_EQ(unit, got.result,
			    SMLM_ISA_RESULT_FAULTED);
			SMLM_CHECK_EQ(unit, got.fault,
			    SMLM_ISA_FAULT_REGION_LIMIT);
			SMLM_CHECK_EQ(unit, got.left.raw, q - 2);
		}
		close_process(&p);
	}
}

/*
 * A fault at each of four steps, the others NOP, then HALT.  The step
 * that faults is LEAVE with no region open, LDW of a base with a null
 * owner, ENTER with every mark in use, or ADDOI of 1 to the largest int.  A
 * prefix of REGION_MARKS ENTERs fills the marks, and one of LI and LIH loads
 * slot 1; the first call pays exactly the prefix.  Under every second quantum
 * up to 8, more than any of the programs spends after its prefix, then quanta
 * of MAXSTEP, every call under every strategy of a lineup agrees with the
 * single-step reference, the fuel left at the fault included.
 */
static void
test_fault_at_each_step(smlm_unit_t *unit)
{
	static const smlm_isa_opcode_t faulting[] = {
		SMLM_ISA_OPCODE_LEAVE, SMLM_ISA_OPCODE_LDW,
		SMLM_ISA_OPCODE_ENTER, SMLM_ISA_OPCODE_ADDOI,
	};
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	verdict_t v;
	uint32_t at, base, f, i, prefix, q, quanta[5];

	for (f = 0; f < COUNT(faulting); f++) {
		/*
		 * LDW reads its base in slots 1 and 2, both zero, and ADDOI
		 * its source in slot 1.
		 */
		base = faulting[f] == SMLM_ISA_OPCODE_LDW ||
		    faulting[f] == SMLM_ISA_OPCODE_ADDOI ? 1 : 0;
		for (at = 0; at < 4; at++) {
			begin(&program, 3);
			prefix = 0;
			if (faulting[f] == SMLM_ISA_OPCODE_ENTER) {
				for (i = 0; i < SMLM_ISA_REGION_MARKS; i++)
					smlm_op_enter(&program.code, 0);
				prefix = 2 * SMLM_ISA_REGION_MARKS;
			}
			if (faulting[f] == SMLM_ISA_OPCODE_ADDOI) {
				smlm_op_li(&program.code, 1, 0xFFFF);
				smlm_op_lih(&program.code, 1, 0x7FFF);
				prefix = 2;
			}
			/* The constant is 1, and the window of one bit. */
			for (i = 0; i < 4; i++)
				if (i != at)
					smlm_op_nop(&program.code);
				else
					smlm_op_any(&program.code, faulting[f],
					    0, base, 1, 0,
					    (smlm_label_t){ .number = 0 });
			smlm_op_halt(&program.code, 0);
			sections = sections_of(&program);
			for (q = 0; q <= 8; q++) {
				quanta[0] = prefix;
				quanta[1] = q;
				for (i = 2; i < COUNT(quanta); i++)
					quanta[i] = SMLM_ISA_MAXSTEP;
				v = run_against_reference(&in, "fault at a step",
				    0, &sections, 0, quanta,
				    COUNT(quanta));
				if (v.breach.promise == NULL && !v.ended)
					v.breach = breach(NULL, NULL,
					    "the program did not end");
				if (v.breach.promise != NULL) {
					fprintf(stderr, "test_schedules: fault "
					    "of opcode %#x at step %u, second "
					    "quantum %u, call %u, %s: %s\n",
					    faulting[f], at, q, v.calls,
					    v.breach.culprit,
					    v.breach.promise);
					SMLM_CHECK(unit, false);
				}
			}
		}
	}
}

/*
 * Each row that compares and branches, taken and not: LI and ADDOI, then the
 * branch, together of the price PAID; then LI, which a taken branch skips,
 * and HALT.  Slot 0 is 1 or 2 at the branch and what it is compared with is
 * 2: slot 1, which the LI loads, or a number.  Under every first quantum up to
 * PAID and 3 more, past the HALT, then quanta of MAXSTEP, every call under
 * every strategy of a lineup agrees with the single-step reference.  A first
 * quantum of PAID stops at the instruction the branch went to.
 */
static void
test_compare_and_branch(smlm_unit_t *unit)
{
	enum { PAID = 1 + 1 + 2 };	/* LI, ADDOI and the branch */
	static const struct {
		smlm_isa_opcode_t	op;
		uint32_t		b, k;
		bool			taken;
	} ends[] = {
		{ SMLM_ISA_OPCODE_JEQ, 1, 2, true },
		{ SMLM_ISA_OPCODE_JEQ, 1, 1, false },
		{ SMLM_ISA_OPCODE_JLT, 1, 1, true },
		{ SMLM_ISA_OPCODE_JLT, 1, 2, false },
		{ SMLM_ISA_OPCODE_JEQI, 2, 2, true },
		{ SMLM_ISA_OPCODE_JEQI, 2, 1, false },
		{ SMLM_ISA_OPCODE_JLTI, 2, 1, true },
		{ SMLM_ISA_OPCODE_JLTI, 2, 2, false },
	};
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	smlm_call_t got;
	program_t program;
	process_t p;
	verdict_t v;
	smlm_label_t past;
	uint32_t e, i, q, quanta[5];

	for (e = 0; e < COUNT(ends); e++) {
		begin(&program, 2);
		smlm_op_li(&program.code, 1, 2);
		smlm_op_addoi(&program.code, 0, 0, ends[e].k);
		past = smlm_asm_label(&program.code);
		smlm_op_any(&program.code, ends[e].op, 0, ends[e].b, 0, 0, past);
		smlm_op_li(&program.code, 2, 7);
		smlm_asm_place(&program.code, past);
		smlm_op_halt(&program.code, 2);
		sections = sections_of(&program);
		for (q = 0; q <= PAID + 3; q++) {
			quanta[0] = q;
			for (i = 1; i < COUNT(quanta); i++)
				quanta[i] = SMLM_ISA_MAXSTEP;
			v = run_against_reference(&in, "compare and branch",
			    0, &sections, 0, quanta, COUNT(quanta));
			if (v.breach.promise == NULL && !v.ended)
				v.breach = breach(NULL, NULL,
				    "the program did not end");
			if (v.breach.promise != NULL) {
				fprintf(stderr, "test_schedules: end %u, first "
				    "quantum %u, call %u, %s: %s\n", e, q,
				    v.calls, v.breach.culprit,
				    v.breach.promise);
				SMLM_CHECK(unit, false);
			}
		}

		SMLM_CHECK(unit, open_program(&program, &p));
		got = call(&in, &p, PAID);
		SMLM_CHECK(unit, got.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    got.needed.raw == 1 && got.left.raw == 0);
		got = call(&in, &p, SMLM_ISA_MAXSTEP);
		SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
		SMLM_CHECK_EQ(unit, got.value, ends[e].taken ? 0 : 7);
		close_process(&p);
	}
}

/*
 * The steps of a high slot: a frame of 256 slots and a loop of three rounds
 * that counts in slot 200.  LI r200,3 and LI r1,1; then NOP, SUB r200,r1 and
 * JNZ r200 back to the NOP; then HALT r200: twelve steps of price 1.  Under every
 * first quantum from 0 to 13, the price plus one, so that the last first call
 * ends the program, then quanta of MAXSTEP, every call under every strategy
 * of a lineup agrees with the single-step reference by the fuel left and by
 * the fuel work.  A call of twelve then halts with nothing left, so an operand
 * costs the same whatever slot it names.
 */
static void
test_high_slot_steps(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	smlm_label_t round;
	process_t p;
	smlm_call_t end;
	verdict_t v;
	uint32_t i, q, quanta[5];

	begin(&program, MAX_FRAME - 1);
	smlm_op_li(&program.code, 200, 3);
	smlm_op_li(&program.code, 1, 1);
	round = smlm_asm_here(&program.code);
	smlm_op_nop(&program.code);
	smlm_op_sub(&program.code, 200, 1);
	smlm_op_jnz(&program.code, 200, round);
	smlm_op_halt(&program.code, 200);
	sections = sections_of(&program);
	for (q = 0; q <= 13; q++) {
		quanta[0] = q;
		for (i = 1; i < COUNT(quanta); i++)
			quanta[i] = SMLM_ISA_MAXSTEP;
		v = run_against_reference(&in, "high slot", 0,
		    &sections, 0, quanta, COUNT(quanta));
		if (v.breach.promise == NULL && !v.ended)
			v.breach = breach(NULL, NULL, "the program did not end");
		if (v.breach.promise != NULL) {
			fprintf(stderr, "test_schedules: high slot, first "
			    "quantum %u, call %u, %s: %s\n", q, v.calls,
			    v.breach.culprit, v.breach.promise);
			SMLM_CHECK(unit, false);
		}
	}
	SMLM_CHECK(unit, open_program(&program, &p));
	end = call(&in, &p, 12);
	SMLM_CHECK_EQ(unit, end.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, end.left.raw, 0);
	close_process(&p);
}

/*
 * Collections between the steps of a program: a loop that eight times builds a
 * string of 16 words in a heap of 64 and keeps the last one alone, so that a
 * BUILD finds no room and collects, more than once.  Each step of a collection
 * is pending at the BUILD and costs its phase's fuel, not the BUILD's.  Every
 * other call is given the cost of the dearest instruction of the loop, which
 * pays for each of them and for no step of a collection.  The run must end:
 * every collection hands over to its BUILD.
 */
static void
test_collection_steps(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	smlm_label_t round;
	verdict_t v;
	smlm_sched_collector_step_info_t figures;
	uint32_t dearest, i, phase, q, quanta[MAX_CALLS];

	dearest = (uint32_t)opcode_of(SMLM_ISA_OPCODE_PUTZ).cost;
	for (phase = 1; phase <= SMLM_SCHED_COLLECTOR_STEP_COUNT; phase++) {
		figures = (smlm_sched_collector_step_info_t){ .fuel = 0 };
		(void)smlm_sched_collector_step_lookup(
		    (smlm_sched_collector_step_t)phase, &figures);
		SMLM_CHECK(unit, (uint32_t)figures.fuel > dearest);
	}
	begin(&program, 5);
	smlm_op_li(&program.code, 0, 512);
	smlm_op_li(&program.code, 4, 8);
	smlm_op_li(&program.code, 5, 1);
	round = smlm_asm_here(&program.code);
	smlm_op_build(&program.code, 0, 0);
	smlm_op_putz(&program.code, 0);
	smlm_op_seal(&program.code, 1);
	smlm_op_sub(&program.code, 4, 5);
	smlm_op_jnz(&program.code, 4, round);
	smlm_op_halt(&program.code, 4);
	sections = sections_of(&program);
	for (q = SMLM_ISA_MAXSTEP; q <= 4 * SMLM_ISA_MAXSTEP; q++) {
		for (i = 0; i < COUNT(quanta); i++)
			quanta[i] = i % 2 == 0 ? dearest : q;
		v = run_against_reference(&in, "collection steps", 0,
		    &sections, 0, quanta, COUNT(quanta));
		if (v.breach.promise != NULL)
			fprintf(stderr, "test_schedules: collection steps, "
			    "quantum %u, call %u, %s: %s\n", q, v.calls,
			    v.breach.culprit, v.breach.promise);
		SMLM_CHECK(unit, v.breach.promise == NULL && v.ended &&
		    v.collections >= 2);
	}
}

/*
 * The polls of a loop, under every strategy at once: a round of 20, which
 * does not divide a window, so that windows end at different steps of it.
 * Each strategy must poll where the reference's steps put the polls, under
 * quanta that end inside a window and at its end.
 */
static void
test_polls_of_a_loop(smlm_unit_t *unit)
{
	static const uint32_t quanta[] = { 1000 };
	static const uint32_t short_quanta[] = { 33, 64, 65, 100, 31, 97, 200 };
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	smlm_label_t next, round;
	verdict_t v;
	uint32_t i;

	begin(&program, 1);
	smlm_op_li(&program.code, 0, 12);
	smlm_op_li(&program.code, 1, 1);
	round = smlm_asm_here(&program.code);
	for (i = 0; i < 10; i++)
		smlm_op_nop(&program.code);
	next = smlm_asm_label(&program.code);
	smlm_op_jmp(&program.code, next);
	smlm_asm_place(&program.code, next);
	for (i = 0; i < 7; i++)
		smlm_op_nop(&program.code);
	smlm_op_sub(&program.code, 0, 1);
	smlm_op_jnz(&program.code, 0, round);
	smlm_op_halt(&program.code, 0);
	sections = sections_of(&program);
	for (i = 0; i < 2; i++) {
		v = i == 0 ? run_against_reference(&in, "polls of a loop", 0,
		    &sections, 0, quanta, COUNT(quanta)) :
		    run_against_reference(&in, "polls of a loop", 0,
		    &sections, 0, short_quanta, COUNT(short_quanta));
		if (v.breach.promise != NULL)
			fprintf(stderr, "test_schedules: polls of a loop, "
			    "call %u, %s: %s\n", v.calls, v.breach.culprit,
			    v.breach.promise);
		SMLM_CHECK(unit, v.breach.promise == NULL && v.ended);
	}
}

/*
 * A window runs to its end and no further: a window of NOPs, as much again
 * and a HALT.  Each step is checked, and the first past each full window
 * draws and is checked twice.
 */
static void
test_steps_to_the_window_end(smlm_unit_t *unit)
{
	program_t program;
	smlm_call_t got;
	process_t p;
	interp_t in = { .run = honest };
	uint32_t i;

	begin(&program, 0);
	for (i = 0; i < 2 * SMLM_ISA_POLL; i++)
		smlm_op_nop(&program.code);
	smlm_op_halt(&program.code, 0);
	SMLM_CHECK(unit, open_program(&program, &p));
	got = call(&in, &p, 1000);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, got.left.raw, 1000 - (2 * SMLM_ISA_POLL + 1));
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.polls, 2);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.step_checks,
	    2 * SMLM_ISA_POLL + 1 + 2);
	SMLM_CHECK_EQ(unit, p.polls.at[0], SMLM_ISA_POLL);
	SMLM_CHECK_EQ(unit, p.polls.at[1], 2 * SMLM_ISA_POLL);
	close_process(&p);
}

/*
 * A step that a call cannot pay is out of fuel, and no poll is made for it:
 * a quantum of SMLM_ISA_POLL + 1, all but 2 of it spent, and a RET of no
 * word, price 3.  With one fuel more the call can pay it, polls once, at
 * the same fuel, and ends.
 */
static void
test_no_poll_for_a_step_too_dear(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	program_t program;
	smlm_call_t got;
	process_t p;
	uint32_t i, more;

	begin(&program, 1);
	for (i = 0; i < SMLM_ISA_POLL - 1; i++)
		smlm_op_nop(&program.code);
	smlm_op_ret(&program.code, 0, 0);
	for (more = 0; more < 2; more++) {
		SMLM_CHECK(unit, open_program(&program, &p));
		got = call(&in, &p, SMLM_ISA_POLL + 1 + more);
		if (more == 0) {
			SMLM_CHECK_EQ(unit, got.result,
			    SMLM_ISA_RESULT_OUT_OF_FUEL);
			SMLM_CHECK_EQ(unit, got.needed.raw, 3);
			SMLM_CHECK_EQ(unit, got.left.raw, 2);
		} else {
			SMLM_CHECK_EQ(unit, got.result,
			    SMLM_ISA_RESULT_RETURNED);
			SMLM_CHECK_EQ(unit, got.left.raw, 0);
			SMLM_CHECK_EQ(unit, p.polls.at[0], SMLM_ISA_POLL - 1);
		}
		SMLM_CHECK_EQ(unit, p.polls.count, more);
		SMLM_CHECK_EQ(unit, (intmax_t)p.work.polls, more);
		close_process(&p);
	}
}

/* The step of a boundary: a RET of two words, or a TAG of no object. */
static void
boundary_ret(smlm_asm_t *p)
{
	smlm_op_ret(p, 0, 2);
}

static void
boundary_tag(smlm_asm_t *p)
{
	smlm_op_tag(p, 0, 1);
}

/*
 * The boundaries of a charge: a step of price 5 that commits, and one of price
 * 2 that is paid, passes its work to other code and faults there, each pending
 * when the window holds one fuel less than its price.  A call that holds that
 * and no more is out of fuel, needing the price, and polls nothing.  With one
 * fuel more it draws: a flag set stops it with nothing paid and the step
 * pending, and a flag clear lets it pay the step once, from the new window.
 * more leaves a full window beyond the price, for which a step function draws
 * in place where nothing observes its polls.
 */
static void
test_boundaries_of_a_charge(smlm_unit_t *unit)
{
	static const struct {
		void			(*emit)(smlm_asm_t *p);
		uint32_t		price;
		smlm_isa_result_t	result;
	} steps[] = {
		{ boundary_ret, 5, SMLM_ISA_RESULT_RETURNED },
		{ boundary_tag, 2, SMLM_ISA_RESULT_FAULTED },
	};
	interp_t in = { .run = honest };
	program_t program;
	smlm_call_t got;
	process_t p;
	uint32_t i, more, price, run, s;

	for (s = 0; s < COUNT(steps); s++) {
		price = steps[s].price;
		/* The steps of price 1 before it. */
		run = SMLM_ISA_POLL - (price - 1);
		begin(&program, 1);
		for (i = 0; i < run; i++)
			smlm_op_nop(&program.code);
		steps[s].emit(&program.code);
		smlm_op_halt(&program.code, 0);

		SMLM_CHECK(unit, open_program(&program, &p));
		got = call(&in, &p, SMLM_ISA_POLL);
		SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_OUT_OF_FUEL);
		SMLM_CHECK_EQ(unit, got.needed.raw, price);
		SMLM_CHECK_EQ(unit, got.left.raw, price - 1);
		SMLM_CHECK_EQ(unit, (intmax_t)p.work.polls, 0);
		SMLM_CHECK_EQ(unit, smlm_process_pc(p.process).raw, run);
		close_process(&p);

		for (more = 0; more <= SMLM_ISA_POLL; more += SMLM_ISA_POLL) {
			SMLM_CHECK(unit, open_program(&program, &p));
			p.polls.stops = true;
			got = call(&in, &p, run + price + more);
			SMLM_CHECK_EQ(unit, got.result,
			    SMLM_ISA_RESULT_STOPPED);
			SMLM_CHECK_EQ(unit, got.left.raw, price + more);
			SMLM_CHECK_EQ(unit, smlm_process_pc(p.process).raw,
			    run);
			close_process(&p);

			for (i = 0; i < 2; i++) {
				SMLM_CHECK(unit, open_program(&program, &p));
				p.unobserved = i == 1;
				got = call(&in, &p, run + price + more);
				SMLM_CHECK_EQ(unit, got.result,
				    steps[s].result);
				SMLM_CHECK_EQ(unit, got.left.raw, more);
				SMLM_CHECK_EQ(unit, (intmax_t)p.work.polls, 1);
				SMLM_CHECK_EQ(unit,
				    smlm_process_pc(p.process).raw, run);
				close_process(&p);
			}
		}
	}
}

/*
 * A jump whose delta is its own length lands on the instruction after it.  That
 * one is as long as the jump, so a delta counted from the jump's end would land
 * on an instruction start too, one further, and skip the addition.
 */
static void
test_jump_of_its_own_length(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	program_t program;
	smlm_label_t next;
	smlm_call_t got;
	process_t p;
	uint32_t jump;

	begin(&program, 1);
	next = smlm_asm_label(&program.code);
	smlm_op_li(&program.code, 0, 2);
	smlm_op_li(&program.code, 1, 3);
	jump = smlm_asm_next_pc(&program.code);
	smlm_op_jmp(&program.code, next);
	smlm_asm_place(&program.code, next);
	jump = smlm_asm_next_pc(&program.code) - jump;
	smlm_op_add(&program.code, 0, 1);
	SMLM_CHECK_EQ(unit, smlm_asm_next_pc(&program.code),
	    smlm_asm_pc(&program.code, next) + jump);
	smlm_op_halt(&program.code, 0);
	SMLM_CHECK(unit, open_program(&program, &p));
	got = call(&in, &p, 100);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, got.value, 5);
	SMLM_CHECK_EQ(unit, got.left.raw, 95);
	close_process(&p);
}

/*
 * A jump at each end of the range of a delta: a JMP of 32,767 from byte 0 to
 * an LI, and after the LI a JMP of -32,768 to an ADDOI at byte 3 and a HALT.
 * NOPs fill the rest, so the first jump landing a byte early costs fuel.
 */
static void
test_jumps_at_the_ends_of_the_range(smlm_unit_t *unit)
{
	enum { FAR = 32767, BACK = 3 };
	static const uint8_t up[] = { SMLM_ISA_OPCODE_JMP, 0xFF, 0x7F };
	static const uint8_t near[] = { SMLM_ISA_OPCODE_ADDOI, 0, 0, 2, 0,
	    SMLM_ISA_OPCODE_HALT, 0 };
	static const uint8_t far[] = { SMLM_ISA_OPCODE_LI, 0, 3, 0,
	    SMLM_ISA_OPCODE_JMP, 0x00, 0x80 };
	static uint8_t code[FAR + sizeof(far)];
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	smlm_call_t got;
	process_t p;

	static_assert(sizeof(up) == BACK);
	static_assert(FAR + 4 - 32768 == BACK);
	memset(code, SMLM_ISA_OPCODE_NOP, sizeof(code));
	memcpy(code, up, sizeof(up));
	memcpy(code + BACK, near, sizeof(near));
	memcpy(code + FAR, far, sizeof(far));
	begin(&program, 0);
	sections = sections_of(&program);
	sections.code = code;
	sections.code_bytes = sizeof(code);
	SMLM_CHECK(unit, open_process(smlm_strategy(), SMLM_ISA_ROLE_TEST,
	    &sections, 0, 0, 0, false, &p));
	got = call(&in, &p, 100);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, got.value, 5);
	SMLM_CHECK_EQ(unit, got.left.raw, 95);
	close_process(&p);
}

/*
 * More steps than a window holds: LI and LIH load the largest int into slot
 * 1; then LONG_RUN steps ADDOI of price 1, each of which can fault, and a
 * YIELD.  A first call pays the prefix.  A quantum of 128 then draws after the
 * first SMLM_ISA_POLL steps.  The step at faulting adds 1 to slot 1 and
 * faults; the others add to slot 0.
 */
#define	LONG_RUN	(SMLM_ISA_POLL + 8)

static bool
open_long_run(uint32_t faulting, program_t *program, process_t *p)
{
	interp_t in = { .run = honest };
	uint32_t i;

	begin(program, 1);
	smlm_op_li(&program->code, 1, 0xFFFF);
	smlm_op_lih(&program->code, 1, 0x7FFF);
	for (i = 0; i < LONG_RUN; i++)
		smlm_op_addoi(&program->code, 0, i == faulting ? 1 : 0, 1);
	smlm_op_yield(&program->code);
	smlm_op_halt(&program->code, 0);
	return (open_program(program, p) && call(&in, p, 2).left.raw == 0);
}

static void
test_steps_past_a_window(smlm_unit_t *unit)
{
	const uint32_t none = LONG_RUN;
	interp_t in = { .run = honest };
	program_t program;
	smlm_call_t got;
	process_t p;
	uint32_t at;

	SMLM_CHECK(unit, open_long_run(none, &program, &p));
	got = call(&in, &p, 128);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_YIELDED);
	SMLM_CHECK_EQ(unit, got.left.raw, 128 - (LONG_RUN + 1));
	SMLM_CHECK_EQ(unit, p.polls.count, 1);
	SMLM_CHECK_EQ(unit, p.polls.at[0], SMLM_ISA_POLL);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.step_checks, LONG_RUN + 2);
	close_process(&p);

	/* A fault after the draw leaves what the steps before it left. */
	for (at = SMLM_ISA_POLL; at < LONG_RUN; at++) {
		SMLM_CHECK(unit, open_long_run(at, &program, &p));
		got = call(&in, &p, 128);
		SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_FAULTED);
		SMLM_CHECK_EQ(unit, got.left.raw, 128 - (at + 1));
		SMLM_CHECK_EQ(unit, p.polls.count, 1);
		close_process(&p);
	}

	/* The flag set at the draw: the pending step is not paid. */
	SMLM_CHECK(unit, open_long_run(none, &program, &p));
	p.polls.stops = true;
	got = call(&in, &p, 128);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_STOPPED);
	SMLM_CHECK_EQ(unit, got.left.raw, 128 - SMLM_ISA_POLL);
	SMLM_CHECK_EQ(unit, p.stack[0], SMLM_ISA_POLL);
	p.polls.stops = false;
	got = call(&in, &p, 128 - SMLM_ISA_POLL);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_YIELDED);
	SMLM_CHECK_EQ(unit, got.left.raw, 128 - (LONG_RUN + 1));
	SMLM_CHECK_EQ(unit, p.stack[0], LONG_RUN);
	close_process(&p);
}

/*
 * A stop asked for at every fuel count of a program: a loop of seven rounds
 * of steps of two prices, a round that does not divide a window.  The call is
 * stopped by its first poll at that fuel or later, if it makes one, and has
 * then spent what the uninterrupted call had spent at the same poll; its
 * process is as a call whose quantum was that fuel leaves it; and a call of
 * what it left, with the flag clear, ends as the uninterrupted call did, in
 * the same state, the fuel of the two adding up.
 */
static void
test_stop_at_every_fuel(smlm_unit_t *unit)
{
	const uint32_t quantum = 1000;
	interp_t in = { .run = honest };
	program_t program;
	smlm_label_t round;
	smlm_call_t cut, end, got;
	process_t bounded, p, whole;
	uint32_t at, i, k, stops;

	begin(&program, 3);
	smlm_op_li(&program.code, 0, 7);
	smlm_op_li(&program.code, 1, 1);
	round = smlm_asm_here(&program.code);
	smlm_op_enter(&program.code, 0);
	for (i = 0; i < 4; i++)
		smlm_op_addoi(&program.code, 2, 2, 1);
	smlm_op_leave(&program.code);
	smlm_op_addoi(&program.code, 3, 3, 5);
	smlm_op_sub(&program.code, 0, 1);
	smlm_op_jnz(&program.code, 0, round);
	smlm_op_halt(&program.code, 2);

	SMLM_CHECK(unit, open_program(&program, &whole));
	end = call(&in, &whole, quantum);
	SMLM_CHECK_EQ(unit, end.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, end.value, 7 * 4);
	SMLM_CHECK(unit, whole.polls.count >= 2);
	SMLM_CHECK(unit, smlm_polls_apart(&whole.polls,
	    quantum - end.left.raw));
	stops = 0;
	for (at = 0; at <= quantum - end.left.raw; at++) {
		for (k = 0; k < whole.polls.count && whole.polls.at[k] < at;
		    k++)
			continue;
		SMLM_CHECK(unit, open_program(&program, &p));
		p.polls.stops = true;
		p.polls.stop_from = at;
		cut = got = call(&in, &p, quantum);
		if (k < whole.polls.count) {
			stops++;
			SMLM_CHECK_EQ(unit, cut.result,
			    SMLM_ISA_RESULT_STOPPED);
			SMLM_CHECK_EQ(unit, quantum - cut.left.raw,
			    whole.polls.at[k]);
			SMLM_CHECK_EQ(unit, p.polls.count, k + 1);
			SMLM_CHECK(unit, open_program(&program, &bounded));
			(void)call(&in, &bounded, whole.polls.at[k]);
			SMLM_CHECK(unit, same_state(&p, &bounded));
			close_process(&bounded);
			p.polls.stops = false;
			got = call(&in, &p, cut.left.raw);
		}
		SMLM_CHECK(unit, smlm_same_answer(&got, &end));
		SMLM_CHECK(unit, same_state(&p, &whole));
		close_process(&p);
	}
	SMLM_CHECK_EQ(unit, stops, whole.polls.at[whole.polls.count - 1] + 1);
	close_process(&whole);
}

/* The tests of one process at a time, run under each strategy. */
static const smlm_unit_case_t each_strategy[] = {
	SMLM_UNIT_CASE(test_single_step),
	SMLM_UNIT_CASE(test_below_cost),
	SMLM_UNIT_CASE(test_golden_every_quantum),
	SMLM_UNIT_CASE(test_step_changes_nothing),
	SMLM_UNIT_CASE(test_fuel_work),
	SMLM_UNIT_CASE(test_fault_is_paid),
	SMLM_UNIT_CASE(test_tail_call_fault),
	SMLM_UNIT_CASE(test_compare_and_branch),
	SMLM_UNIT_CASE(test_steps_to_the_window_end),
	SMLM_UNIT_CASE(test_no_poll_for_a_step_too_dear),
	SMLM_UNIT_CASE(test_boundaries_of_a_charge),
	SMLM_UNIT_CASE(test_jump_of_its_own_length),
	SMLM_UNIT_CASE(test_jumps_at_the_ends_of_the_range),
	SMLM_UNIT_CASE(test_steps_past_a_window),
	SMLM_UNIT_CASE(test_stop_at_every_fuel),
};

/* The tests that run lineups, and the seeded failures of the harness. */
static const smlm_unit_case_t once[] = {
	SMLM_UNIT_CASE(test_single_step_seeded_failures),
	SMLM_UNIT_CASE(test_large_quanta),
	SMLM_UNIT_CASE(test_yield_and_fault),
	SMLM_UNIT_CASE(test_window_operands),
	SMLM_UNIT_CASE(test_equal_prefixes),
	SMLM_UNIT_CASE(test_equal_prefixes_seeded_failure),
	SMLM_UNIT_CASE(test_exact_work_seeded_failure),
	SMLM_UNIT_CASE(test_hostile_owner),
	SMLM_UNIT_CASE(test_fault_at_each_step),
	SMLM_UNIT_CASE(test_high_slot_steps),
	SMLM_UNIT_CASE(test_collection_steps),
	SMLM_UNIT_CASE(test_polls_of_a_loop),
};

int
main(int argc, char *argv[])
{
	return (smlm_strategies_main(each_strategy, COUNT(each_strategy), once,
	    COUNT(once), argc, argv));
}
