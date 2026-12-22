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
 * the need is checked against the cost that the generated opcode table gives
 * for the instruction at the saved PC.  Its steps, each with the fuel that the
 * call under test has spent before it, also give the polls that call must
 * make: one before each step that a window of SMLM_ISA_POLL no longer holds
 * and the call can pay.  The fuel of each of its points is
 * therefore a sum of the table's costs, not a figure of the interpreter's own,
 * and its calls cross a call boundary after every step, each with no fuel left
 * that a step could misspend, where the run under test crosses one at arbitrary
 * places with fuel to spare.  What the instructions compute is not this file's
 * question: test_process.c checks it against the model of spec/isa, and a
 * second model of the instructions here would be a second copy of their meaning
 * to keep in step with the first.
 *
 * The reference runs in one fixed mode, the switch strategy with every step
 * paying for itself (support.h), whatever is under test.  Every test that
 * compares calls with the reference runs its program in a lineup: one
 * process in each of the six modes (each dispatch strategy with block fuel
 * charging off and on) under the same quanta, all compared with
 * each other and with the reference after every call.  So the strategies
 * and the two charging settings are compared call by call, against a
 * reference whose mode is that of the first process but whose schedule, a
 * single step per call, is independent of every quantum under test.  Those
 * tests run once; the tests that check one
 * process at a time run in each mode (modes.h).  Code is admitted only by
 * open_process(), which derives the advances when the mode it is given has
 * block charging on.
 *
 * A seeded failure of a check is an edited program, or an adapter put around
 * the interpreter that breaks the contract; none needs an option in the
 * runtime.  The interpreter is called only through an interp_t, and the
 * saved state is read through the readers of interp.h; the bytes of a
 * process's storage are compared, never written, where the contract asks
 * that a call leave them byte-identical.  So a build of the runtime that
 * dispatches steps another way runs these tests unchanged.  Every call is
 * watched (support.h): one that escapes its fuel and never returns aborts
 * the test, naming the program, the seed, the mode and the call.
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
#include "defs.h"
#include "instr.h"
#include "interp.h"
#include "memory.h"
#include "modes.h"
#include "smlm_admission_vectors.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_process_vectors.h"
#include "support.h"
#include "unit.h"
#include "units.h"
#include "vectors.h"

#define	PROCESS_COUNT \
	(sizeof(smlm_process_vectors) / sizeof(smlm_process_vectors[0]))

/*
 * The bounds of the random tests, each independent of the others: the
 * code units of a random program, the size of a quantum, the count of
 * calls, and the fuel of a run.  Fuel spent does not bound the calls, since
 * a call can spend nothing.  SEEDS is the count of seeds each random test
 * runs, from 1.
 */
#define	MAX_UNITS	64
#define	MAX_QUANTUM	(4 * SMLM_ISA_POLL)
#define	MAX_CALLS	256
#define	MAX_FUEL	4096
#define	SEEDS		2000

/*
 * The code units a program of this file can hold, room for a run longer
 * than an entry of the advances holds, and the largest frame.
 */
#define	CODE_ROOM	512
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
 * bytes (load.h reads a word of at most four), its code units, and its last
 * slot.
 */
typedef struct program program_t;

struct program {
	uint8_t		table[sizeof(uint32_t)];
	uint8_t		code[CODE_ROOM * SMLM_ISA_CODE_UNIT_BYTES];
	size_t		table_bytes;
	size_t		units;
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

/* Places value in field f of a code unit (spec/isa, the instruction word). */
static uint32_t
field(smlm_isa_word_field_t f, uint32_t value)
{
	smlm_isa_word_field_info_t info = { .width = 0 };

	(void)smlm_isa_word_field_lookup(f, &info);
	return ((value & ((1u << info.width) - 1)) << info.shift);
}

static uint32_t
field_width(smlm_isa_word_field_t f)
{
	smlm_isa_word_field_info_t info = { .width = 0 };

	(void)smlm_isa_word_field_lookup(f, &info);
	return (info.width);
}

static smlm_isa_opcode_info_t
opcode_of(uint32_t op)
{
	smlm_isa_opcode_info_t opcode = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &opcode);
	return (opcode);
}

/* The count of trailing units of an instruction of op. */
static uint32_t
trailing_units(uint32_t op)
{
	smlm_isa_trailing_info_t trailing = { .unit = 0 };

	(void)smlm_isa_trailing_lookup(opcode_of(op).trailing, &trailing);
	return (trailing.unit);
}

/*
 * Whether an instruction with operands a and b needs a WIDE prefix: one of
 * them is past the field of the instruction word.
 */
static bool
wide(uint32_t a, uint32_t b)
{
	return ((a >> field_width(SMLM_ISA_WORD_FIELD_A)) != 0 ||
	    (b >> field_width(SMLM_ISA_WORD_FIELD_B)) != 0);
}

/* The code units of an instruction of op with operands a and b. */
static uint32_t
instr_units(uint32_t op, uint32_t a, uint32_t b)
{
	return ((wide(a, b) ? 1 : 0) + 1 + trailing_units(op));
}

static void
emit_unit(program_t *p, uint32_t unit)
{
	uint32_t b;

	if (p->units >= CODE_ROOM) {
		fprintf(stderr, "test_schedules: a program past %d units\n",
		    CODE_ROOM);
		exit(1);
	}
	/* Code units are little-endian, as smlm_code_unit_at reads them. */
	for (b = 0; b < SMLM_ISA_CODE_UNIT_BYTES; b++)
		p->code[p->units * SMLM_ISA_CODE_UNIT_BYTES + b] =
		    (uint8_t)(unit >> 8 * b);
	p->units++;
}

/*
 * Appends an instruction of op in its normal form: a WIDE prefix holding
 * the high nibbles of a and b when it needs one, the instruction word, and
 * the trailing unit k when its form has one, then a zero for each further
 * unit of its kind.
 */
static void
emit(program_t *p, uint32_t op, uint32_t a, uint32_t b, uint32_t k)
{
	uint32_t i, wa, wb;

	wa = field_width(SMLM_ISA_WORD_FIELD_A);
	wb = field_width(SMLM_ISA_WORD_FIELD_B);
	if (wide(a, b))
		emit_unit(p, field(SMLM_ISA_WORD_FIELD_OP,
		    SMLM_ISA_WIDE_PREFIX) | field(SMLM_ISA_WORD_FIELD_A,
		    a >> wa) | field(SMLM_ISA_WORD_FIELD_B, b >> wb));
	emit_unit(p, field(SMLM_ISA_WORD_FIELD_OP, op) |
	    field(SMLM_ISA_WORD_FIELD_A, a) | field(SMLM_ISA_WORD_FIELD_B, b));
	for (i = 0; i < trailing_units(op); i++)
		emit_unit(p, i == 0 ? k : 0);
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
sections_of(const program_t *p)
{
	return ((smlm_sections_t){
		.table = p->table,
		.code = p->code,
		.table_bytes = p->table_bytes,
		.code_bytes = p->units * SMLM_ISA_CODE_UNIT_BYTES,
		.constants = p->constants,
		.constants_bytes = sizeof(p->constants),
	});
}

/*
 * A process and what it is lent: the storage of its admitted code, which
 * this file keeps to read instructions from, the advances of that code when
 * its mode has block charging on (else NULL), its process storage and a
 * stack of exactly its entry function's frame.  The advances and the stack
 * are allocations of exactly their size, so that an access past one is a
 * sanitizer report.  watch holds its mode and names its next call for the
 * watchdog (support.h); call() counts the calls, and keeps the fuel work of
 * the last in work and its polls, which it can stop, in polls.  A process
 * that has opened stays where it is: watch points at its polls.
 */
typedef struct process process_t;

struct process {
	smlm_code_storage_t	 code_storage;
	smlm_process_storage_t	 storage;
	const smlm_code_t	*code;
	smlm_advance_t		*advances;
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
	free(p->advances);
	free(p->memory);
	free(p->stack);
	p->advances = NULL;
	p->memory = NULL;
	p->stack = NULL;
}

/*
 * Admits the sections in the role, with advances when the mode has block
 * charging on, makes the object memory of code with a constant section
 * (memory.h), whose heap holds a byte string of owner_bytes when heap
 * is set, and starts the entry function on a stack of its frame, with the
 * scratch size given, to run in the mode.  Returns false, holding nothing
 * to close, if admission, the object memory or the start refuses, or if
 * the frame is larger than MAX_FRAME.  The sections must outlive the
 * process.  This is the one place this file admits code.
 */
static bool
open_process(smlm_mode_t mode, smlm_isa_role_t role,
    const smlm_sections_t *sections, uint32_t entry, uint32_t stack_words,
    uint32_t scratch, bool heap, process_t *p)
{
	smlm_function_t function;
	smlm_refusal_t refusal;
	smlm_sections_t lent;
	uint8_t *map;
	size_t count, map_bytes;
	uint32_t owner;
	bool admitted;

	p->polls = (smlm_polls_t){ .count = 0 };
	p->unobserved = false;
	p->watch = (smlm_watch_t){ .mode = mode, .polls = &p->polls };
	map_bytes = smlm_admission_scratch_bytes(sections->code_bytes);
	map = smlm_unit_alloc(map_bytes);
	/* Every bit set: admission must clear the map it is lent. */
	memset(map, 0xFF, map_bytes);
	p->advances = NULL;
	count = smlm_admission_advance_count(sections->code_bytes);
	if (mode.block_charging) {
		p->advances = smlm_unit_alloc(count * sizeof(*p->advances));
	}
	p->memory = smlm_unit_alloc(sizeof(*p->memory));
	lent = *sections;
	admitted = smlm_memory_lend(p->memory, &lent) &&
	    smlm_admit(role, &lent, map, map_bytes, p->advances,
	    count, &p->code_storage, &p->code, &refusal) == SMLM_ADMITTED &&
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
		.table = program->table,
		.code = program->code,
		.constants = program->constants,
		.table_bytes = program->table_bytes,
		.code_bytes = program->code_bytes,
		.constants_bytes = program->constants_bytes,
	});
}

/* A process of spec/isa in the mode being run, named for the watchdog. */
static bool
open_vector(const smlm_process_vector_t *v, const smlm_vector_t *program,
    process_t *p)
{
	smlm_sections_t sections;

	sections = vector_sections(program);
	if (!open_process(smlm_mode(), program->role, &sections, v->entry,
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
 * A call of p in its mode, its fuel work kept in p->work.  With p->unobserved
 * set nothing is told of its polls, so its steps draw where nothing observes
 * them; its work still counts the polls, and p->polls holds none.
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
 * A seeded failure in one mode: under the tail strategy with block charging
 * on, a call that spent fuel reports one more fuel left than it did.
 */
static smlm_call_t
tail_charged_one_more_left(interp_t *self, const smlm_watch_t *watch,
    smlm_process_t *process, smlm_fuel_t quantum, smlm_call_work_t *work)
{
	if (watch->mode.strategy == SMLM_DISPATCH_TAIL &&
	    watch->mode.block_charging)
		return (one_more_left(self, watch, process, quantum, work));
	return (smlm_watched_interpret(watch, process, quantum, work,
	    NULL));
}

/*
 * A seeded failure in one mode: under the goto strategy with block charging
 * on, a call reports one more charge of a run than it made.
 */
static smlm_call_t
goto_charged_one_more_charge(interp_t *self SMLM_UNUSED,
    const smlm_watch_t *watch, smlm_process_t *process, smlm_fuel_t quantum,
    smlm_call_work_t *work)
{
	smlm_call_t got;

	got = smlm_watched_interpret(watch, process, quantum, work,
	    NULL);
	if (watch->mode.strategy == SMLM_DISPATCH_GOTO &&
	    watch->mode.block_charging)
		work->run_charges++;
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
 * The price of the instruction at the saved PC, or 0 if none starts there:
 * its opcode's cost, plus its B for the pricing kind that counts it.
 */
static uint32_t
pending_cost(const process_t *p, const costs_t *costs)
{
	smlm_test_instr_t instr;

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
 * Walks a process of spec/isa under the single-step schedule and, at every
 * point, makes a call of every quantum below the pending step's cost
 * (below_cost).  Returns NULL, or the promise broken, with the fuel spent
 * in *spent.
 */
static const char *
below_cost_at_every_point(const smlm_process_vector_t *v,
    const costs_t *costs, uint32_t *spent)
{
	interp_t in = { .run = honest };
	process_t p;
	stepper_t s;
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
		for (q = 0; broken == NULL && q < cost; q++)
			broken = below_cost(&in, &p, q, cost);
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
	/* The trailing unit of LI r2,1. */
	static const smlm_vector_edit_t edit = { 5, 0x0001, 0x0003 };
	const smlm_process_vector_t *v;
	smlm_vector_t seeded;
	interp_t in = { .run = honest };
	smlm_call_t got;
	process_t p;
	uint32_t q, spent;
	uint8_t code[64];

	v = smlm_process_vector_named("isa/golden/golden");
	seeded = smlm_vector_edited(v->program, code, sizeof(code), &edit, 1);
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
	SMLM_CHECK_EQ(unit, pc, 2);
	SMLM_CHECK(unit, jumps_in_place(0, &pc) == NULL);
	SMLM_CHECK_EQ(unit, pc, 0);
}

/*
 * An instruction of a random program, drawn before the PCs are known: its
 * opcode, its operands, and its trailing unit, which a branch replaces with
 * its offset once they are.
 */
typedef struct draft draft_t;

struct draft {
	uint32_t	op;
	uint32_t	a;
	uint32_t	b;
	uint32_t	k;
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
 * it faults in most states a random program is in, LDW on a base of
 * random words, LEAVE with no region open, a write or a seal with no build
 * open, a reserve of a build of a random count and TAG, which reaches a
 * constructor object only if a random word names one.  Such an opcode is
 * drawn a quarter as often as the others, so that runs last.
 */
static bool
mostly_ends(uint32_t op)
{
	smlm_isa_opcode_info_t opcode = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &opcode);
	return (opcode.flow == SMLM_ISA_FLOW_END ||
	    opcode.flow == SMLM_ISA_FLOW_RETURN ||
	    op == SMLM_ISA_OPCODE_LDW || op == SMLM_ISA_OPCODE_LEAVE ||
	    op == SMLM_ISA_OPCODE_BUILD || op == SMLM_ISA_OPCODE_BUILDR ||
	    op == SMLM_ISA_OPCODE_PUT || op == SMLM_ISA_OPCODE_PUT64 ||
	    op == SMLM_ISA_OPCODE_SEAL || op == SMLM_ISA_OPCODE_TAG);
}

/*
 * An opcode of the table: among those a straight-line program may hold,
 * which are no branch and no call (a random program has one function, so
 * its tail calls loop and its calls recurse, each level costing its prefix
 * of the function, until the stack runs out, which MAX_UNITS quanta of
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
		if (n == SMLM_ISA_WIDE_PREFIX ||
		    !smlm_isa_opcode_lookup((uint8_t)n, &info))
			continue;
		/* A random program has no shape table to name. */
		if (info.accepts != 0 ||
		    (!loops && (branches(n) || calls(n))) ||
		    (last && falls_through(n)) ||
		    (mostly_ends(n) && draw(r, 4) != 0))
			continue;
		return (n);
	}
}

/*
 * The trailing unit of a window load naming a window of width bits (1 to
 * 64) at displacement bits, packed by the generated window fields.
 */
static uint32_t
window_unit(uint32_t width, uint32_t displacement)
{
	smlm_isa_window_field_info_t d = { .width = 0 }, w = { .width = 0 };

	(void)smlm_isa_window_field_lookup(SMLM_ISA_WINDOW_FIELD_WIDTH, &w);
	(void)smlm_isa_window_field_lookup(SMLM_ISA_WINDOW_FIELD_DISPLACEMENT,
	    &d);
	return (((width - 1) << w.shift) | (displacement << d.shift));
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
	/* A window's value lies in the frame: one slot below the last. */
	if (opcode.a == SMLM_ISA_OPERAND_WINDOW_OUT &&
	    d.a + smlm_window_slots(d.k) - 1 > last_slot)
		d.a = last_slot - 1;
	return (d);
}

/*
 * A random program of at most MAX_UNITS units, from the rows of the
 * generated opcode table, which admission must admit in the test role.  A
 * straight-line program has no branch and no call, and ends with an
 * instruction that does not fall through and is no branch: HALT.  A loop
 * program has branches to any instruction, forward or back, and ends with any
 * instruction that does not fall through.  Its frame is 3 to 32 slots, or
 * sometimes 256, so that operands past 15 take a WIDE prefix.  Half the
 * window loads that fit are led by LI and LIH, which put the reference word
 * OWNER in the first base slot, and LI of a bit offset of 0 to 31, and name a
 * window of 1 to 64 bits at a displacement of 0 to 31, so that some window
 * loads read their window.
 */
static void
random_program(rng_t *r, bool loops, program_t *out)
{
	draft_t drafts[MAX_UNITS], d;
	uint32_t pc[MAX_UNITS + 1];
	uint32_t base[3], budget, count, i, last_slot, used;

	last_slot = draw(r, 8) == 0 ? MAX_FRAME - 1 : 2 + draw(r, 30);
	budget = 4 + draw(r, MAX_UNITS - 3);
	count = 0;
	used = 0;
	/* Every instruction is at most three units: a prefix, a word, k. */
	while (used + 3 + 3 <= budget) {
		d = draw_operands(r, draw_opcode(r, loops, false), last_slot);
		if (d.op == SMLM_ISA_OPCODE_LDW && draw(r, 2) == 0 &&
		    used + 4 * 3 + 3 <= budget) {
			/* LI and LIH of OWNER, LI of the offset. */
			base[0] = OWNER & 0xFFFF;
			base[1] = OWNER >> 16;
			base[2] = draw(r, 32);
			d.k = window_unit(1 + draw(r, 64), draw(r, 32));
			if (d.a + smlm_window_slots(d.k) - 1 > last_slot)
				d.a = last_slot - 1;
			for (i = 0; i < 3; i++) {
				drafts[count] = (draft_t){
					.op = i == 1 ? SMLM_ISA_OPCODE_LIH :
					    SMLM_ISA_OPCODE_LI,
					.a = d.b + (i == 2),
					.k = base[i],
				};
				used += instr_units(drafts[count].op,
				    drafts[count].a, 0);
				count++;
			}
		}
		drafts[count] = d;
		used += instr_units(d.op, d.a, d.b);
		count++;
	}
	drafts[count] = draw_operands(r, draw_opcode(r, loops, true),
	    last_slot);
	count++;

	pc[0] = 0;
	for (i = 0; i < count; i++)
		pc[i + 1] = pc[i] + instr_units(drafts[i].op, drafts[i].a,
		    drafts[i].b);
	begin(out, last_slot);
	for (i = 0; i < count; i++) {
		/* A branch's s counts from the PC just past it. */
		if (branches(drafts[i].op))
			drafts[i].k = pc[draw(r, count)] - pc[i + 1];
		emit(out, drafts[i].op, drafts[i].a, drafts[i].b,
		    drafts[i].k);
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
 * named for a report: a mode of a lineup, the reference, or the lineup when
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
 * window; and
 * whether the process ended.
 */
typedef struct verdict verdict_t;

struct verdict {
	breach_t	 breach;
	uint32_t	 calls;
	uint32_t	 results;
	uint32_t	 reads;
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
    "the answer differs from the first mode's";
static const char not_the_first_polls[] =
    "the polls differ from the first mode's";

/*
 * A program run in every mode against one reference: under_test holds a
 * process in each mode, in the order of smlm_mode_number(), all under the
 * same quanta, and reference a process of the same program in the
 * reference mode (support.h) under the single-step schedule, which
 * reference_steps drives.  The processes under test are called through
 * in, which a seeded failure replaces and which must keep no state from
 * one call to the next, since all six share it; the reference is always
 * called through honest.  spent is the fuel each process under test has
 * spent, and end the end they returned once ended is set.
 * reference_steps points into the lineup, so an open lineup is never
 * copied.  A run stops at MAX_FUEL, so neither the modes nor the reference
 * are compared past it.
 */
typedef struct lineup lineup_t;

struct lineup {
	interp_t	*in;
	interp_t	 honest;
	costs_t		 costs;
	process_t	 under_test[SMLM_MODES];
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
		    "%s, block charging %s",
		    smlm_strategy_name(p->watch.mode.strategy),
		    p->watch.mode.block_charging ? "on" : "off");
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
	if (!open_process(smlm_reference_mode, SMLM_ISA_ROLE_TEST, sections,
	    entry, stack_words, scratch, heap, &l->reference))
		return (false);
	l->reference.watch.what = what;
	l->reference.watch.seed = seed;
	for (opened = 0; opened < SMLM_MODES; opened++) {
		if (!open_process(smlm_mode_number(opened), SMLM_ISA_ROLE_TEST,
		    sections, entry, stack_words, scratch, heap,
		    &l->under_test[opened]))
			break;
		l->under_test[opened].watch.what = what;
		l->under_test[opened].watch.seed = seed;
	}
	if (opened < SMLM_MODES) {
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

	for (i = 0; i < SMLM_MODES; i++)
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
call_every_mode(lineup_t *l, uint32_t quantum, smlm_call_t *got)
{
	smlm_call_t answers[SMLM_MODES];
	snapshot_t before;
	process_t *p;
	uint32_t cost;
	size_t i;
	const char *promise;

	for (i = 0; i < SMLM_MODES; i++) {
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
 * Tells each mode's model of l the reference's pending step, before which
 * the call has spent spent; stopped, that the call was stopped at it.
 */
static void
work_steps(const lineup_t *l, smlm_work_model_t *models, uint32_t spent,
    bool stopped)
{
	smlm_work_pending_t s = {
		.pc = smlm_process_pc(l->reference.process).raw,
		.op = pending_op(&l->reference),
		.price = pending_cost(&l->reference, &l->costs),
		.spent = spent,
		.stopped = stopped,
	};
	size_t i;

	for (i = 0; i < SMLM_MODES; i++)
		smlm_work_step(&models[i], &s);
}

/*
 * The second stage of a lineup's call of quantum, whose answer was got:
 * the reference is stepped to the fuel the processes under test have now
 * spent, which it must reach exactly, and each of them must be in its
 * saved state and have done the fuel work and made the polls that the
 * reference's steps imply in its mode (support.h); a first end must be the
 * reference's end.
 */
static breach_t
catch_up_reference(lineup_t *l, uint32_t quantum, const smlm_call_t *got)
{
	smlm_work_model_t models[SMLM_MODES];
	stepper_t *s;
	uint32_t begun;
	size_t i;
	const char *promise;

	for (i = 0; i < SMLM_MODES; i++)
		models[i] = smlm_work_begin(l->under_test[i].advances, quantum);
	s = &l->reference_steps;
	begun = s->spent;
	while (!s->ended && s->spent < l->spent) {
		work_steps(l, models, s->spent - begun, false);
		promise = single_step(s);
		if (promise != NULL)
			return (breach(l, &l->reference, promise));
	}
	/* The processes under test agree, so a fuel no step ends is theirs. */
	if (s->spent != l->spent)
		return (breach(l, NULL, not_the_reference));
	for (i = 0; i < SMLM_MODES; i++)
		if (!same_state(&l->under_test[i], &l->reference))
			return (breach(l, &l->under_test[i],
			    not_the_reference));
	if (got->result == SMLM_ISA_RESULT_OUT_OF_FUEL ||
	    got->result == SMLM_ISA_RESULT_STOPPED)
		work_steps(l, models, s->spent - begun,
		    got->result == SMLM_ISA_RESULT_STOPPED);
	for (i = 0; i < SMLM_MODES; i++)
		if (!l->under_test[i].unobserved &&
		    !smlm_same_polls(&l->under_test[i].polls, &models[i].polls))
			return (breach(l, &l->under_test[i],
			    not_the_reference_polls));
	for (i = 0; i < SMLM_MODES; i++)
		if (!smlm_same_work(&l->under_test[i].work, &models[i].work))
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

	b = call_every_mode(l, quantum, got);
	if (b.promise != NULL)
		return (b);
	l->spent += quantum - got->left.raw;
	return (catch_up_reference(l, quantum, got));
}

/*
 * Runs function 0 of a program in a lineup, admitted in the test role and
 * started with the scratch size given, under count quanta
 * through in, the calls named what with the seed for the watchdog.  Unless
 * stops is NULL, the first poll of call i at stops[i] or more fuel finds the
 * stop flag set.  The run ends at the first promise broken, when the quanta
 * run out, or when the fuel reaches MAX_FUEL.
 */
static verdict_t
run_with_stops(interp_t *in, const char *what, uint64_t seed,
    const smlm_sections_t *sections, uint32_t scratch,
    const uint32_t *quanta, const uint32_t *stops, uint32_t count)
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
	while (v.breach.promise == NULL && v.calls < count &&
	    l.spent < MAX_FUEL) {
		for (i = 0; stops != NULL && i < SMLM_MODES; i++) {
			l.under_test[i].polls.stops = true;
			l.under_test[i].polls.stop_from = stops[v.calls];
		}
		v.breach = lineup_call(&l, quanta[v.calls], &got);
		v.results |= 1u << got.result;
		if (v.breach.promise == NULL)
			v.calls++;
	}
	v.reads = l.reference_steps.reads;
	v.ended = l.ended;
	close_lineup(&l);
	return (v);
}

/*
 * run_with_stops() with no stop of an observed call: only the calls whose polls
 * nothing observes are stopped, every fourth at its first poll.
 */
static verdict_t
run_against_reference(interp_t *in, const char *what, uint64_t seed,
    const smlm_sections_t *sections, uint32_t scratch,
    const uint32_t *quanta, uint32_t count)
{
	return (run_with_stops(in, what, seed, sections, scratch, quanta, NULL,
	    count));
}

/*
 * Equal prefixes: random straight-line and loop programs under random
 * schedules, each run in a lineup, compared with each other and with the
 * reference after every call by the answer, the fuel spent and the saved
 * state, never by waiting for an end.  Even seeds draw a straight-line
 * program and odd ones a loop program, and in every other pair of seeds each
 * call is stopped by its first poll at or past a random fuel.  A
 * straight-line program has at most MAX_UNITS steps and each call that can
 * pay for one runs one, so after its random quanta it must end within
 * MAX_UNITS more quanta of MAXSTEP (progress under a schedule that funds the
 * pending step).  Over the seeds the calls return every result and some
 * window loads read, so the programs reach the boundaries of YIELD and of
 * faults as well as those of the quanta.
 */
static void
test_equal_prefixes(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	rng_t r;
	verdict_t v;
	uint64_t first, last, seed;
	uint32_t count, i, quanta[MAX_CALLS + MAX_UNITS], reads, results;
	uint32_t stops[MAX_CALLS + MAX_UNITS];
	bool fixed, loops;

	reads = 0;
	results = 0;
	fixed = seed_range(&first, &last);
	for (seed = first; seed <= last; seed++) {
		r = (rng_t){ .state = seed };
		loops = seed % 2 == 1;
		random_program(&r, loops, &program);
		count = random_schedule(&r, quanta);
		for (i = 0; !loops && i < MAX_UNITS; i++)
			quanta[count++] = SMLM_ISA_MAXSTEP;
		for (i = 0; i < count; i++)
			stops[i] = draw(&r, MAX_QUANTUM);
		sections = sections_of(&program);
		v = run_with_stops(&in, "equal prefixes", seed, &sections,
		    SCRATCH, quanta, seed / 2 % 2 == 1 ? stops : NULL, count);
		if (v.breach.promise == NULL && !loops && !v.ended)
			v.breach = breach(NULL, NULL, "a straight-line "
			    "program did not end under quanta of MAXSTEP");
		if (v.breach.promise != NULL) {
			fprintf(stderr, "test_schedules: seed %llu (%s "
			    "program of %zu units), call %u, %s: %s; rerun "
			    "with SMLM_SEED=%llu\n", (unsigned long long)seed,
			    loops ? "loop" : "straight-line", program.units,
			    v.calls, v.breach.culprit, v.breach.promise,
			    (unsigned long long)seed);
			SMLM_CHECK(unit, false);
		}
		reads += v.reads;
		results |= v.results;
	}
	SMLM_CHECK(unit, !fixed || (reads > 0 && results == (1u <<
	    SMLM_ISA_RESULT_OUT_OF_FUEL | 1u << SMLM_ISA_RESULT_YIELDED |
	    1u << SMLM_ISA_RESULT_HALTED | 1u << SMLM_ISA_RESULT_FAULTED |
	    1u << SMLM_ISA_RESULT_RETURNED |
	    1u << SMLM_ISA_RESULT_STOPPED)));
}

/*
 * The seeded failure of equal prefixes: around the golden
 * program, whose state differs at every two neighboring fuel counts, an
 * adapter that reports one more fuel left than a call returned claims a
 * fuel at which the reference is in another state: the call of 16 halts
 * after 13, and the adapter claims 12, at which the reference is ready at
 * the HALT.  The same lie told in one mode alone, tail with block charging
 * on, is an answer that differs from the first mode's, and a charge of a
 * run more told by goto with block charging on is fuel work that the
 * reference's steps do not imply; both name the mode that lied.  Honest,
 * the same schedule passes.
 */
static void
test_equal_prefixes_seeded_failure(smlm_unit_t *unit)
{
	static const uint32_t quanta[] = { 16 };
	smlm_sections_t sections;
	interp_t in = { .run = honest }, liar = { .run = one_more_left },
	    tail_liar = { .run = tail_charged_one_more_left },
	    goto_liar = { .run = goto_charged_one_more_charge };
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
	SMLM_CHECK(unit, strcmp(got.breach.culprit,
	    "tail, block charging on") == 0);

	got = run_against_reference(&goto_liar, "golden", 0, &sections, 0, quanta, 1);
	SMLM_CHECK(unit, got.breach.promise == not_the_reference_work);
	SMLM_CHECK(unit, strcmp(got.breach.culprit,
	    "goto, block charging on") == 0);
}

/*
 * A seeded failure in every mode with block charging on: a call that ends
 * out of fuel reports one more check of a single step than it made.
 */
static smlm_call_t
charged_one_more_check(interp_t *self SMLM_UNUSED,
    const smlm_watch_t *watch, smlm_process_t *process, smlm_fuel_t quantum,
    smlm_call_work_t *work)
{
	smlm_call_t got;

	got = smlm_watched_interpret(watch, process, quantum, work,
	    NULL);
	if (watch->mode.block_charging &&
	    got.result == SMLM_ISA_RESULT_OUT_OF_FUEL)
		work->step_checks++;
	return (got);
}

/*
 * The fuel work of every call is exact, the calls that end out of fuel
 * included: the golden program under quanta of 5 runs out of fuel at the
 * first check point, whose advance of 6 does not fit, and goes on step by
 * step.  An adapter that adds a check to each such call with block
 * charging on, the same in every strategy, is fuel work the reference's
 * steps do not imply, and the first such mode is named.  Honest, the same
 * schedule passes.
 */
static void
test_exact_work_seeded_failure(smlm_unit_t *unit)
{
	static const uint32_t quanta[] = { 5, 5, 5, 5 };
	smlm_sections_t sections;
	interp_t in = { .run = honest },
	    liar = { .run = charged_one_more_check };
	verdict_t got;

	sections = vector_sections(
	    smlm_process_vector_named("isa/golden/golden")->program);
	got = run_against_reference(&in, "golden", 0, &sections, 0,
	    quanta, COUNT(quanta));
	SMLM_CHECK(unit, got.breach.promise == NULL);

	got = run_against_reference(&liar, "golden", 0, &sections, 0,
	    quanta, COUNT(quanta));
	SMLM_CHECK(unit, got.breach.promise == not_the_reference_work);
	SMLM_CHECK(unit, strcmp(got.breach.culprit,
	    "switch, block charging on") == 0);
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
	uint32_t		 pc;
	uint32_t		 r0;
	bool			 check_r0;
};

/*
 * A process of spec/isa, its program edited, and the calls it must answer
 * as expected.  An edit whose was equals its now ends the edits, and a
 * call whose result is 0 ends the calls.
 */
typedef struct case_run case_run_t;

struct case_run {
	const char		*what;
	const char		*process;
	smlm_vector_edit_t	 edits[2];
	expected_call_t		 calls[3];
};

static bool
call_is(const process_t *p, const smlm_call_t *got,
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
	case SMLM_ISA_RESULT_STOPPED:
		payload = 0;
		break;
	}
	return (got->result == want->result && payload == want->payload &&
	    got->left.raw == want->left &&
	    smlm_process_pc(p->process).raw == want->pc &&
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
	uint8_t code[CODE_ROOM * SMLM_ISA_CODE_UNIT_BYTES];
	size_t i;

	v = smlm_process_vector_named(c->process);
	for (i = 0; i < COUNT(c->edits) && c->edits[i].was != c->edits[i].now;
	    i++)
		continue;
	program = smlm_vector_edited(v->program, code, sizeof(code), c->edits,
	    i);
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
		if (b.promise == NULL && !call_is(first, &got, want))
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
 * 12 leaves the golden program ready at PC 10, its HALT.
 */
static void
test_large_quanta(smlm_unit_t *unit)
{
	static const case_run_t cases[] = {
		{ "golden under 2^32 - 1", "isa/golden/golden", { { 0 } }, {
			{ .quantum = UINT32_MAX,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 6,
			    .left = UINT32_MAX - 13, .pc = 10 },
		} },
		{ "golden under 2^31", "isa/golden/golden", { { 0 } }, {
			{ .quantum = UINT32_C(1) << 31,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 6,
			    .left = (UINT32_C(1) << 31) - 13, .pc = 10 },
		} },
		{ "enter_first under 2^32 - 1", "isa/enter_first/enter_first",
		    { { 0 } }, {
			{ .quantum = UINT32_MAX,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 0,
			    .left = UINT32_MAX - 5, .pc = 2 },
		} },
		{ "enter_first under 2^31", "isa/enter_first/enter_first",
		    { { 0 } }, {
			{ .quantum = UINT32_C(1) << 31,
			    .result = SMLM_ISA_RESULT_HALTED, .payload = 0,
			    .left = (UINT32_C(1) << 31) - 5, .pc = 2 },
		} },
		{ "golden under 12, the seeded failure", "isa/golden/golden",
		    { { 0 } }, {
			{ .quantum = 12, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 1, .left = 0, .pc = 10 },
		} },
	};

	SMLM_CHECK(unit, cases_hold(cases, COUNT(cases)));
}

/*
 * The boundaries of YIELD and of a fault, with their seeded failures.  The
 * yield program (LI r0,7; YIELD; HALT r0) under 16 yields with 14 left at PC
 * 3; it is ready there, and the next call spends 1 and halts.  Under 1 and
 * then 0 the YIELD is pending, out of fuel needing 1, not yielded.  With the
 * YIELD changed to a NOP the first call halts.  The full program's
 * seventeenth ENTER, at PC 16 after 32 fuel, is out of fuel needing 2 under
 * 33, and a call of 2 pays for it and faults with RegionLimit, leaving the
 * saved state but the status as it was.  With HALT r0 in place of that ENTER
 * the program halts with 0 after 33.
 */
static void
test_yield_and_fault(smlm_unit_t *unit)
{
	static const case_run_t cases[] = {
		{ "yield under 16 and 16", "isa/yield/yield", { { 0 } }, {
			{ .quantum = 16, .result = SMLM_ISA_RESULT_YIELDED,
			    .left = 14, .pc = 3 },
			{ .quantum = 16, .result = SMLM_ISA_RESULT_HALTED,
			    .payload = 7, .left = 15, .pc = 3 },
		} },
		{ "yield under 1 and 0", "isa/yield/yield", { { 0 } }, {
			{ .quantum = 1, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 1, .left = 0, .pc = 2 },
			{ .quantum = 0, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 1, .left = 0, .pc = 2 },
		} },
		{ "yield with a NOP for its YIELD", "isa/yield/yield",
		    { { 2, 0x0800, 0x0000 } }, {
			{ .quantum = 16, .result = SMLM_ISA_RESULT_HALTED,
			    .payload = 7, .left = 13, .pc = 3 },
		} },
		{ "full under 33 and 2", "isa/region_marks_full/full",
		    { { 0 } }, {
			{ .quantum = 33, .result = SMLM_ISA_RESULT_OUT_OF_FUEL,
			    .payload = 2, .left = 1, .pc = 16 },
			{ .quantum = 2, .result = SMLM_ISA_RESULT_FAULTED,
			    .payload = SMLM_ISA_FAULT_REGION_LIMIT, .left = 0,
			    .pc = 16 },
		} },
		{ "full with sixteen ENTERs", "isa/region_marks_full/full",
		    { { 16, 0x0900, 0x0700 } }, {
			{ .quantum = 64, .result = SMLM_ISA_RESULT_HALTED,
			    .payload = 0, .left = 31, .pc = 16 },
		} },
	};

	SMLM_CHECK(unit, cases_hold(cases, COUNT(cases)));
}

/*
 * LDW: edits of the window program of spec/isa, whose constant section
 * holds the byte strings 11 22 33 44 55 66 77 88 99 at word 0 and 01 02 03
 * 04 at word 5.  Function 0 is LI r1,0 and LIH r1,8000 hex (the string at
 * word 0); LI r2,0; LDW r0,r1,8,0 at PC 6; LDW r3,r1,8,24 at PC 8; LDW
 * r4,r1,64,4 at PC 10; ADD r0,r3; HALT r0 at PC 13.  Functions 1 and 2 are
 * the same code from PC 14 and PC 28 over the string at word 5 and over the
 * count word at word 1.  Where a load faults, a first call stops before it,
 * showing what the loads before it gave in r0, and a call of 2 pays for
 * the fault alone.  Unedited, function 0 halts with 55 hex.  A window that
 * ends at the string's last bit reads, one a bit longer faults; the 64-bit
 * window overruns the string of four bytes though constant words follow
 * it; a word that names no string (an interior word, null, the word 4,
 * the first word of an empty heap) faults; an offset negative
 * as an int faults rather than wrapping onto the bytes; a 64-bit window
 * whose A is B + 1 reads its base before writing.
 */
static void
test_window_edits(smlm_unit_t *unit)
{
#define	WINDOW_STOPS(r0_before, pc_at, spent_before) \
	{ .quantum = (spent_before), \
	    .result = SMLM_ISA_RESULT_OUT_OF_FUEL, .payload = 2, .left = 0, \
	    .pc = (pc_at), .r0 = (r0_before), .check_r0 = true }, \
	{ .quantum = 2, .result = SMLM_ISA_RESULT_FAULTED, \
	    .payload = SMLM_ISA_FAULT_BOUNDS, .left = 0, .pc = (pc_at) }
#define	WINDOW_HALTS(value) \
	{ .quantum = 64, .result = SMLM_ISA_RESULT_HALTED, \
	    .payload = (value), .left = 53, .pc = 13 }
	static const case_run_t cases[] = {
		{ "window unedited", "isa/window/window", { { 0 } },
		    { WINDOW_HALTS(0x55) } },
		{ "one bit, bit 3", "isa/window/window",
		    { { 7, 0x0007, 0x00C0 } }, { WINDOW_HALTS(0x45) } },
		{ "32 bits from bit 0", "isa/window/window",
		    { { 7, 0x0007, 0x001F } }, { WINDOW_HALTS(0x11223388) } },
		{ "an offset of 1 bit", "isa/window/window",
		    { { 5, 0x0000, 0x0001 } }, { WINDOW_HALTS(0xAA) } },
		{ "64 bits ending at the last bit", "isa/window/window",
		    { { 11, 0x013F, 0x023F } }, { WINDOW_HALTS(0x55) } },
		{ "64 bits one bit past the end", "isa/window/window",
		    { { 11, 0x013F, 0x027F } }, { WINDOW_STOPS(0x11, 10, 7) } },
		{ "64 bits past the string of four", "isa/window/window_other",
		    { { 0 } }, { WINDOW_STOPS(0x01, 24, 7) } },
		{ "the count word", "isa/window/window_none", { { 0 } },
		    { WINDOW_STOPS(0, 34, 3) } },
		{ "an interior word", "isa/window/window",
		    { { 1, 0x0000, 0x0008 } }, { WINDOW_STOPS(0, 6, 3) } },
		{ "owner word 0", "isa/window/window",
		    { { 3, 0x8000, 0x0000 } }, { WINDOW_STOPS(0, 6, 3) } },
		{ "owner word 4", "isa/window/window",
		    { { 3, 0x8000, 0x0000 }, { 1, 0x0000, 0x0004 } },
		    { WINDOW_STOPS(0, 6, 3) } },
		{ "offset FFFF0000", "isa/window/window",
		    { { 4, 0x0120, 0xC620 }, { 5, 0x0000, 0xFFFF } },
		    { WINDOW_STOPS(0, 6, 3) } },
		{ "64 bits into B + 1", "isa/window/window",
		    { { 10, 0x4041, 0x4021 } }, { WINDOW_HALTS(0x12233456) } },
	};
#undef WINDOW_STOPS
#undef WINDOW_HALTS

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

	emit(p, SMLM_ISA_OPCODE_LI, slot, 0, word >> 16);
	for (i = 0; i < 16; i++)
		emit(p, SMLM_ISA_OPCODE_ADD, slot, slot, 0);
	emit(p, SMLM_ISA_OPCODE_LI, temp, 0, word & 0xFFFF);
	emit(p, SMLM_ISA_OPCODE_OR, slot, temp, 0);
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
 * Bounds at its PC.  The lineup's comparison makes every mode and the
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
	ldw_pc = (uint32_t)program.units;
	emit(&program, SMLM_ISA_OPCODE_LDW, 5, 1,
	    window_unit(base->width, base->displacement));
	if (base->high && base->width > 32)
		emit(&program, SMLM_ISA_OPCODE_MOV, 5, 6, 0);
	emit(&program, SMLM_ISA_OPCODE_HALT, 5, 0, 0);
	sections = sections_of(&program);
	quantum = 2 * SMLM_ISA_MAXSTEP * (uint32_t)program.units;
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
 * The counting test of block fuel charging: the golden program, run with one
 * quantum of 13, halts with 6.  With advances it pays 6 at PC 0, 3 at PC 6
 * twice and 1 at PC 10, four charges, and checks the fuel of no single step;
 * without them it checks each of its thirteen steps and pays no run.
 */
static void
test_fuel_work(smlm_unit_t *unit)
{
	const smlm_process_vector_t *v;
	interp_t in = { .run = honest };
	smlm_call_t got;
	process_t p;
	bool charging;

	charging = smlm_mode().block_charging;
	v = smlm_process_vector_named("isa/golden/golden");
	SMLM_CHECK(unit, open_vector(v, v->program, &p));
	got = call(&in, &p, 13);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, got.value, 6);
	SMLM_CHECK_EQ(unit, got.left.raw, 0);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.run_charges, charging ? 4 : 0);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.step_checks, charging ? 0 : 13);
	close_process(&p);

	/*
	 * A function whose last run
	 * ends in a RET of one word (LI r0,4; RET r0,1, price 1 + 4) is paid
	 * by one charge, the price plus a count being fixed.
	 */
	v = smlm_process_vector_named("isa/ret/ret_in_place");
	SMLM_CHECK(unit, open_vector(v, v->program, &p));
	got = call(&in, &p, 5);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, got.left.raw, 0);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.run_charges, charging ? 1 : 0);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.step_checks, charging ? 0 : 2);
	close_process(&p);

	/*
	 * A CALL and a RET below the entry frame each end their run: LI, LI
	 * and CALL (5), ADD and RET in the callee (5), RET in the caller (4).
	 */
	v = smlm_process_vector_named("isa/calls/call_sum");
	SMLM_CHECK(unit, open_vector(v, v->program, &p));
	got = call(&in, &p, 14);
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK_EQ(unit, got.left.raw, 0);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.run_charges, charging ? 3 : 0);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.step_checks, charging ? 0 : 6);
	close_process(&p);
}

/*
 * A process of a program of this file in the mode being run: admitted in
 * the test role, started at function 0 with no heap string and no scratch.
 */
static bool
open_program(const program_t *program, process_t *p)
{
	smlm_sections_t sections;

	sections = sections_of(program);
	return (open_process(smlm_mode(), SMLM_ISA_ROLE_TEST, &sections, 0, 0, 0,
	    false, p));
}

/*
 * One call of quantum q on a fresh process of the program (open_program),
 * its answer in *got and its fuel work in *work.
 */
static bool
one_call(const program_t *program, uint32_t q, smlm_call_t *got,
    smlm_call_work_t *work)
{
	interp_t in = { .run = honest };
	process_t p;

	if (!open_program(program, &p))
		return (false);
	*got = call(&in, &p, q);
	*work = p.work;
	close_process(&p);
	return (true);
}

/*
 * Two LIs,
 * then a TAILCALL of thirteen words, price 16, to a function whose frame
 * does not fit the stack.  A quantum of the LIs' prices plus 15 commits the
 * LIs and runs out of fuel needing 16; plus 16, the TAILCALL faults with
 * StackLimit, leaving no fuel and the stack as the LIs left it.  With
 * block charging on, the second is a paid run of 18 whose last step
 * faults and gives nothing back: a give-back of the row's cost alone
 * leaves 13.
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
 * A quantum below a run's advance but at least the price of its first step:
 * LEAVE then HALT, with no region
 * open, has an advance of 3.  Quanta of 0 and 1 are out of fuel needing 2;
 * quanta of 2, 3 and 4 fault with RegionLimit, leaving 0, 1 and 2.  A check
 * point that answered out of fuel with the advance as the need would fail
 * at a quantum of 2.
 */
static void
test_run_that_does_not_fit(smlm_unit_t *unit)
{
	program_t program;
	smlm_call_t got;
	smlm_call_work_t work;
	uint32_t q;

	begin(&program, 0);
	emit(&program, SMLM_ISA_OPCODE_LEAVE, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_HALT, 0, 0, 0);
	for (q = 0; q <= 4; q++) {
		SMLM_CHECK(unit, one_call(&program, q, &got, &work));
		if (q < 2) {
			SMLM_CHECK_EQ(unit, got.result,
			    SMLM_ISA_RESULT_OUT_OF_FUEL);
			SMLM_CHECK_EQ(unit, got.needed.raw, 2);
			SMLM_CHECK_EQ(unit, got.left.raw, q);
		} else {
			SMLM_CHECK_EQ(unit, got.result,
			    SMLM_ISA_RESULT_FAULTED);
			SMLM_CHECK_EQ(unit, got.fault,
			    SMLM_ISA_FAULT_REGION_LIMIT);
			SMLM_CHECK_EQ(unit, got.left.raw, q - 2);
		}
	}
}

/*
 * A fault at each position of a run: a run of
 * four steps, one of which faults, the others NOP, then HALT.  The step
 * that faults is LEAVE with no region open, LDW of a base with a null
 * owner, ENTER with every mark in use, or ADDOI of 1 to the largest int.  A
 * prefix of REGION_MARKS ENTERs fills the marks, and one of LI and LIH loads
 * slot 1; a JMP to the next instruction ends the prefix's run, and the first
 * call pays exactly the prefix.  Under every second
 * quantum from below the run's advance to above it, then quanta of
 * MAXSTEP, every call in every mode of a lineup agrees with the single-step
 * reference, the fuel left at the fault included.  A give-back that also
 * returned the faulting step's price would leave that much more.
 */
static void
test_fault_in_run(smlm_unit_t *unit)
{
	static const uint32_t faulting[] = {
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
					emit(&program, SMLM_ISA_OPCODE_ENTER, 0,
					    0, 0);
				emit(&program, SMLM_ISA_OPCODE_JMP, 0, 0, 0);
				prefix = 2 * SMLM_ISA_REGION_MARKS + 1;
			}
			if (faulting[f] == SMLM_ISA_OPCODE_ADDOI) {
				emit(&program, SMLM_ISA_OPCODE_LI, 1, 0,
				    0xFFFF);
				emit(&program, SMLM_ISA_OPCODE_LIH, 1, 0,
				    0x7FFF);
				emit(&program, SMLM_ISA_OPCODE_JMP, 0, 0, 0);
				prefix = 3;
			}
			for (i = 0; i < 4; i++)
				if (i != at)
					emit(&program, SMLM_ISA_OPCODE_NOP,
					    0, 0, 0);
				else
					emit(&program, faulting[f], 0, base,
					    faulting[f] == SMLM_ISA_OPCODE_ADDOI);
			emit(&program, SMLM_ISA_OPCODE_HALT, 0, 0, 0);
			sections = sections_of(&program);
			for (q = 0; q <= 8; q++) {
				quanta[0] = prefix;
				quanta[1] = q;
				for (i = 2; i < COUNT(quanta); i++)
					quanta[i] = SMLM_ISA_MAXSTEP;
				v = run_against_reference(&in, "fault in a run",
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
 * A run that ends in each row that compares and branches, taken and not: LI
 * and ADDOI, then the branch, a run of the price RUN; then LI, which a taken
 * branch skips, and HALT.  Slot 0 is 1 or 2 at the branch and what it is
 * compared with is 2: slot 1, which the LI loads, or a number.  Under every
 * first quantum up to RUN and 3 more, past the HALT, then quanta of MAXSTEP,
 * every call in every mode of a lineup agrees with the single-step reference.
 * With advances, a first quantum of RUN pays the run by one charge and stops
 * at the check point after the branch, whichever way it went.  A branch taken
 * for a plain step would carry the advance on to the HALT: a quantum of RUN
 * would not pay it.
 */
static void
test_run_ends_in_branch(smlm_unit_t *unit)
{
	enum { RUN = 1 + 1 + 2 };	/* LI, ADDOI and the branch */
	static const struct {
		uint32_t	op, b, k;
		bool		taken;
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
	uint32_t e, i, q, quanta[5];

	for (e = 0; e < COUNT(ends); e++) {
		begin(&program, 2);
		emit(&program, SMLM_ISA_OPCODE_LI, 1, 0, 2);
		emit(&program, SMLM_ISA_OPCODE_ADDOI, 0, 0, ends[e].k);
		emit(&program, ends[e].op, 0, ends[e].b, 2);
		emit(&program, SMLM_ISA_OPCODE_LI, 2, 0, 7);
		emit(&program, SMLM_ISA_OPCODE_HALT, 2, 0, 0);
		sections = sections_of(&program);
		for (q = 0; q <= RUN + 3; q++) {
			quanta[0] = q;
			for (i = 1; i < COUNT(quanta); i++)
				quanta[i] = SMLM_ISA_MAXSTEP;
			v = run_against_reference(&in, "run ends in a branch",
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
		got = call(&in, &p, RUN);
		SMLM_CHECK(unit, got.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    got.needed.raw == 1 && got.left.raw == 0);
		SMLM_CHECK_EQ(unit, (intmax_t)p.work.run_charges,
		    smlm_mode().block_charging ? 1 : 0);
		got = call(&in, &p, SMLM_ISA_MAXSTEP);
		SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
		SMLM_CHECK_EQ(unit, got.value, ends[e].taken ? 0 : 7);
		close_process(&p);
	}
}

/*
 * Prefixed steps in paid runs: a frame of 256 slots, so that every operand
 * naming slot 200 takes a WIDE prefix, and a loop of three rounds.  LI
 * r200,3 (prefixed, the first step at the entry's check point) and LI r1,1;
 * then NOP, SUB r200,r1 (prefixed, inside the run) and JNZ r200 back to the
 * NOP (prefixed, the run's last step); then HALT r200 (prefixed): twelve
 * steps of price 1.  Under every first quantum from 0 to 13, the price plus
 * one, so that the last first call ends the program, then quanta of
 * MAXSTEP, every call in every mode of a lineup agrees with the single-step
 * reference by the fuel left and by the fuel work.  A prefix entry of a
 * paid table that led to the per-step steps would charge the prefixed
 * step, and every step after it in the call, once more.
 */
static void
test_wide_in_paid_run(smlm_unit_t *unit)
{
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	verdict_t v;
	uint32_t i, q, quanta[5];

	begin(&program, MAX_FRAME - 1);
	emit(&program, SMLM_ISA_OPCODE_LI, 200, 0, 3);
	emit(&program, SMLM_ISA_OPCODE_LI, 1, 0, 1);
	/* The NOP is at PC 5, and the JNZ of three units ends at PC 11. */
	emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_SUB, 200, 1, 0);
	emit(&program, SMLM_ISA_OPCODE_JNZ, 200, 0, (uint32_t)(5 - 11));
	emit(&program, SMLM_ISA_OPCODE_HALT, 200, 0, 0);
	sections = sections_of(&program);
	for (q = 0; q <= 13; q++) {
		quanta[0] = q;
		for (i = 1; i < COUNT(quanta); i++)
			quanta[i] = SMLM_ISA_MAXSTEP;
		v = run_against_reference(&in, "prefixed steps in paid runs", 0,
		    &sections, 0, quanta, COUNT(quanta));
		if (v.breach.promise == NULL && !v.ended)
			v.breach = breach(NULL, NULL, "the program did not end");
		if (v.breach.promise != NULL) {
			fprintf(stderr, "test_schedules: prefixed steps, first "
			    "quantum %u, call %u, %s: %s\n", q, v.calls,
			    v.breach.culprit, v.breach.promise);
			SMLM_CHECK(unit, false);
		}
	}
}

/*
 * The polls of a loop, in every mode at once: rounds of a run of 11 and one
 * of 9, so that a window ends inside each at one time or another, some of
 * the runs fitting what the call has left and not the window.  Each mode
 * must poll where the reference's steps put the polls, and so where every
 * other mode does, under quanta that end inside a window and at its end.
 */
static void
test_polls_of_a_loop(smlm_unit_t *unit)
{
	static const uint32_t quanta[] = { 1000 };
	static const uint32_t short_quanta[] = { 33, 64, 65, 100, 31, 97, 200 };
	interp_t in = { .run = honest };
	smlm_sections_t sections;
	program_t program;
	verdict_t v;
	uint32_t i;

	begin(&program, 1);
	emit(&program, SMLM_ISA_OPCODE_LI, 0, 0, 12);
	emit(&program, SMLM_ISA_OPCODE_LI, 1, 0, 1);
	/* The round begins at PC 4. */
	for (i = 0; i < 10; i++)
		emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_JMP, 0, 0, 0);
	for (i = 0; i < 7; i++)
		emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_SUB, 0, 1, 0);
	emit(&program, SMLM_ISA_OPCODE_JNZ, 0, 0,
	    (uint32_t)(4 - (int32_t)(program.units + 2)));
	emit(&program, SMLM_ISA_OPCODE_HALT, 0, 0, 0);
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
 * A run whose advance exceeds what an entry holds: 44 NOPs, ENTER r0 and
 * LEAVE (2 each), 252 NOPs and a
 * HALT cost 301.  The advance at the LEAVE is 255, the most an entry
 * holds, and is kept; none before it is: the one at the ENTER would be
 * 257.  The admitted entries are read themselves, since a window pays no
 * advance above SMLM_ISA_POLL and so no answer shows one that saturated at
 * 255 or wrapped (257 is 1 modulo 256).  A call of 1,000 halts leaving 699,
 * and one of 300 runs out of fuel at the HALT, needing 1 with none left.
 */
static void
test_advance_beyond_entry(smlm_unit_t *unit)
{
	program_t program;
	smlm_call_t got;
	smlm_call_work_t work;
	process_t p;
	uint32_t i;

	begin(&program, 0);
	for (i = 0; i < 44; i++)
		emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_ENTER, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_LEAVE, 0, 0, 0);
	for (i = 0; i < 252; i++)
		emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_HALT, 0, 0, 0);
	SMLM_CHECK(unit, one_call(&program, 1000, &got, &work));
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, got.left.raw, 699);
	SMLM_CHECK(unit, one_call(&program, 300, &got, &work));
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_OUT_OF_FUEL);
	SMLM_CHECK_EQ(unit, got.needed.raw, 1);
	SMLM_CHECK_EQ(unit, got.left.raw, 0);

	SMLM_CHECK(unit, open_program(&program, &p));
	for (i = 0; p.advances != NULL && i < 45; i++)
		SMLM_CHECK_EQ(unit, p.advances[i], 0);
	if (p.advances != NULL)
		SMLM_CHECK_EQ(unit, p.advances[45], 255);
	close_process(&p);
}

/*
 * The per-step path runs to the end of its window and no further:
 * half a window of NOPs and a JMP to the next instruction, then a window of
 * NOPs and a HALT.  The first run is paid at once.  The second does not fit
 * what the window has left, so the steps that do are paid one by one, half - 1
 * of them, and the next is checked and draws; what is left of the run fits
 * the new window, whose check point pays it at once.  Without advances each
 * step is checked, the one that draws twice.
 */
static void
test_per_step_to_the_window_end(smlm_unit_t *unit)
{
	const uint32_t half = SMLM_ISA_POLL / 2;
	bool charging = smlm_mode().block_charging;
	program_t program;
	smlm_call_t got;
	smlm_call_work_t work;
	uint32_t i;

	begin(&program, 0);
	for (i = 0; i < half; i++)
		emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_JMP, 0, 0, 0);
	for (i = 0; i < SMLM_ISA_POLL; i++)
		emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_HALT, 0, 0, 0);
	SMLM_CHECK(unit, one_call(&program, 1000, &got, &work));
	SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_HALTED);
	SMLM_CHECK_EQ(unit, got.left.raw, 1000 - (half + SMLM_ISA_POLL + 2));
	SMLM_CHECK_EQ(unit, (intmax_t)work.polls, 1);
	SMLM_CHECK_EQ(unit, (intmax_t)work.run_charges, charging ? 2 : 0);
	SMLM_CHECK_EQ(unit, (intmax_t)work.step_checks, charging ? half :
	    half + SMLM_ISA_POLL + 3);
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
		emit(&program, SMLM_ISA_OPCODE_NOP, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_RET, 0, 0, 0);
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

/*
 * A run longer than a window: LI and LIH load the largest int into slot 1
 * and a JMP ends their run; then LONG_RUN steps ADDOI of price 1, each of
 * which can fault, and a YIELD.  A first call pays the prefix.  A quantum of
 * 128 then pays the first SMLM_ISA_POLL steps one by one, draws there, and
 * pays the rest and the YIELD by one advance.  The step at faulting adds 1 to
 * slot 1 and faults; the others add to slot 0.
 */
#define	LONG_RUN	(SMLM_ISA_POLL + 8)

static bool
open_long_run(uint32_t faulting, program_t *program, process_t *p)
{
	interp_t in = { .run = honest };
	uint32_t i;

	begin(program, 1);
	emit(program, SMLM_ISA_OPCODE_LI, 1, 0, 0xFFFF);
	emit(program, SMLM_ISA_OPCODE_LIH, 1, 0, 0x7FFF);
	emit(program, SMLM_ISA_OPCODE_JMP, 0, 0, 0);
	for (i = 0; i < LONG_RUN; i++)
		emit(program, SMLM_ISA_OPCODE_ADDOI, 0, i == faulting ? 1 : 0,
		    1);
	emit(program, SMLM_ISA_OPCODE_YIELD, 0, 0, 0);
	emit(program, SMLM_ISA_OPCODE_HALT, 0, 0, 0);
	return (open_program(program, p) && call(&in, p, 3).left.raw == 0);
}

static void
test_run_longer_than_a_window(smlm_unit_t *unit)
{
	const uint32_t none = LONG_RUN;
	bool charging = smlm_mode().block_charging;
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
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.run_charges, charging ? 1 : 0);
	SMLM_CHECK_EQ(unit, (intmax_t)p.work.step_checks, charging ?
	    SMLM_ISA_POLL + 1 : LONG_RUN + 2);
	close_process(&p);

	/* A fault after the draw gives back what the advance held past it. */
	for (at = SMLM_ISA_POLL; at < LONG_RUN; at++) {
		SMLM_CHECK(unit, open_long_run(at, &program, &p));
		got = call(&in, &p, 128);
		SMLM_CHECK_EQ(unit, got.result, SMLM_ISA_RESULT_FAULTED);
		SMLM_CHECK_EQ(unit, got.left.raw, 128 - (at + 1));
		SMLM_CHECK_EQ(unit, p.polls.count, 1);
		close_process(&p);
	}

	/* The flag set at the draw: nothing is paid ahead. */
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
 * of steps of two prices, whose runs do not divide a window.  The call is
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
	smlm_call_t cut, end, got;
	process_t bounded, p, whole;
	uint32_t at, i, k, stops;

	begin(&program, 3);
	emit(&program, SMLM_ISA_OPCODE_LI, 0, 0, 7);
	emit(&program, SMLM_ISA_OPCODE_LI, 1, 0, 1);
	/* The round begins at PC 4 and its JNZ, of two units, ends it. */
	emit(&program, SMLM_ISA_OPCODE_ENTER, 0, 0, 0);
	for (i = 0; i < 4; i++)
		emit(&program, SMLM_ISA_OPCODE_ADDOI, 2, 2, 1);
	emit(&program, SMLM_ISA_OPCODE_LEAVE, 0, 0, 0);
	emit(&program, SMLM_ISA_OPCODE_ADDOI, 3, 3, 5);
	emit(&program, SMLM_ISA_OPCODE_SUB, 0, 1, 0);
	emit(&program, SMLM_ISA_OPCODE_JNZ, 0, 0,
	    (uint32_t)(4 - (int32_t)(program.units + 2)));
	emit(&program, SMLM_ISA_OPCODE_HALT, 2, 0, 0);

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

/* The tests of one process at a time, run in each mode. */
static const smlm_unit_case_t each_mode[] = {
	SMLM_UNIT_CASE(test_single_step),
	SMLM_UNIT_CASE(test_below_cost),
	SMLM_UNIT_CASE(test_golden_every_quantum),
	SMLM_UNIT_CASE(test_step_changes_nothing),
	SMLM_UNIT_CASE(test_fuel_work),
	SMLM_UNIT_CASE(test_tail_call_fault),
	SMLM_UNIT_CASE(test_run_that_does_not_fit),
	SMLM_UNIT_CASE(test_run_ends_in_branch),
	SMLM_UNIT_CASE(test_advance_beyond_entry),
	SMLM_UNIT_CASE(test_per_step_to_the_window_end),
	SMLM_UNIT_CASE(test_no_poll_for_a_step_too_dear),
	SMLM_UNIT_CASE(test_run_longer_than_a_window),
	SMLM_UNIT_CASE(test_stop_at_every_fuel),
};

/* The tests that run lineups, and the seeded failures of the harness. */
static const smlm_unit_case_t once[] = {
	SMLM_UNIT_CASE(test_single_step_seeded_failures),
	SMLM_UNIT_CASE(test_large_quanta),
	SMLM_UNIT_CASE(test_yield_and_fault),
	SMLM_UNIT_CASE(test_window_edits),
	SMLM_UNIT_CASE(test_equal_prefixes),
	SMLM_UNIT_CASE(test_equal_prefixes_seeded_failure),
	SMLM_UNIT_CASE(test_exact_work_seeded_failure),
	SMLM_UNIT_CASE(test_hostile_owner),
	SMLM_UNIT_CASE(test_fault_in_run),
	SMLM_UNIT_CASE(test_wide_in_paid_run),
	SMLM_UNIT_CASE(test_polls_of_a_loop),
};

int
main(int argc, char *argv[])
{
	return (smlm_modes_main(each_mode, COUNT(each_mode), once, COUNT(once),
	    argc, argv));
}
