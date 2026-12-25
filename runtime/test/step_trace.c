/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The trace of a run (see the header).  An instruction is handled twice:
 * before() it changes anything, for the slots it reads, and after() it, when
 * the next one starts, for the results that then stand in its slots.
 *
 * Values are numbered: a move keeps a number, a load gives the number that
 * was stored, and in one call the same operation on the same numbers gives the
 * same number.  Equal numbers hold equal bits, which every read of a slot is
 * checked for.
 *
 * What a call found is a fact: a kind of question and the numbers it is about,
 * with the step that last asked.  A fact is near when that step is not before
 * the last run but one, in the call, of the instruction that asks now: within
 * one round, where the instruction is in a loop.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "instr.h"
#include "step_trace.h"

/* The classes, in the order that step_trace_print() lists them. */
enum {
	DEAD,		/* nothing needed the result */
	KNOWN,		/* the result was loaded or computed near */
	SETTLED,	/* constants or a near test had fixed the outcome */
	TESTED,		/* the object was made or tested near */
	CONSTANT,	/* the constant was loaded near */
	CLASSES,
	NEAR,		/* no class: the fault of a build where all is near */
};

/* A test build has one fault, named by the class that it puts steps into. */
#ifndef STEP_TRACE_FAULT
#define	STEP_TRACE_FAULT	CLASSES
#endif
#define	FAULT_IN(class)	(STEP_TRACE_FAULT == (class))

/* What an instruction does, as far as the trace follows it. */
typedef enum {
	CONSTANTS,	/* loads a constant, or the high half of one */
	MOVE,
	COMPUTE,	/* its result depends on the words it reads alone */
	HEADER,		/* computes from the tag or length of an object */
	TEST,		/* goes on, elsewhere or faults by the words it reads */
	CONTROL,	/* reads no slot and is needed */
	LOAD,		/* a field or an element */
	STORE,
	UPDATE,		/* a field that becomes a sum, which a slot gets too */
	CREATE,		/* an object of fields, or an array */
	FROZEN,		/* gives an array for good, in place */
	CALL,
	CALL_CLOSURE,
	TAIL_CALL,
	TAIL_CALL_CLOSURE,
	RETURN,
	UNKNOWN,	/* reads and writes bits, which are not followed */
	REFUSED,	/* reaches what the trace does not follow */
} effect_t;

[[noreturn]] static void	stop(const char *why);

/*
 * The effect of an opcode.  There is no default, so that a new opcode is
 * given its effect here before the tracer compiles.
 */
static effect_t
effect_of(smlm_isa_opcode_t opcode)
{
	switch (opcode) {
#define	OP(name)	case SMLM_ISA_OPCODE_##name
	OP(LI): OP(LIH):
		return (CONSTANTS);
	OP(MOV):
		return (MOVE);
	OP(ADD): OP(SUB): OP(MUL): OP(AND): OP(OR): OP(XOR): OP(EQ): OP(LT):
	OP(LTU): OP(ADDO): OP(SUBO): OP(MULO): OP(ADDOI): OP(QUOT): OP(REM):
	OP(DIV): OP(MOD): OP(DIVU): OP(REMU): OP(SHL): OP(SHR): OP(SAR):
	OP(SHLV): OP(SHRV): OP(SARV): OP(SEXT): OP(ZEXT): OP(REV): OP(REV64):
	OP(ADD64): OP(SUB64): OP(MUL64): OP(ADDO64): OP(SUBO64): OP(MULO64):
	OP(QUOT64): OP(REM64): OP(DIV64): OP(MOD64): OP(DIVU64): OP(REMU64):
	OP(SHL64): OP(SHR64): OP(SAR64): OP(SHLV64): OP(SHRV64): OP(SARV64):
	OP(EQ64): OP(LT64): OP(LTU64): OP(FADD): OP(FSUB): OP(FMUL): OP(FDIV):
	OP(FSQRT): OP(FEQ): OP(FLT): OP(FLE): OP(FADD64): OP(FSUB64):
	OP(FMUL64): OP(FDIV64): OP(FSQRT64): OP(FEQ64): OP(FLT64): OP(FLE64):
	OP(F2D): OP(D2F): OP(I2F): OP(I2D): OP(L2F): OP(L2D): OP(UL2F):
	OP(UL2D): OP(F2IM): OP(F2IP): OP(F2IZ): OP(F2IN): OP(D2IM): OP(D2IP):
	OP(D2IZ): OP(D2IN): OP(F2LM): OP(F2LP): OP(F2LZ): OP(F2LN): OP(D2LM):
	OP(D2LP): OP(D2LZ): OP(D2LN): OP(FRIM): OP(FRIP): OP(FRIZ): OP(FRIN):
	OP(FRIM64): OP(FRIP64): OP(FRIZ64): OP(FRIN64):
		return (COMPUTE);
	OP(FITS): OP(FITU): OP(FITS64): OP(FITU64): OP(JNZ): OP(JEQ): OP(JLT):
	OP(JEQI): OP(JLTI):
		return (TEST);
	OP(NOP): OP(JMP): OP(YIELD): OP(RESERVE): OP(LEAVE):
		return (CONTROL);
	OP(TAG): OP(LEN):
		return (HEADER);
	OP(LDF): OP(LDF2): OP(LDF3): OP(LDE): OP(LDEW): OP(LDED): OP(LDEB):
	OP(LDEH): OP(LDEHS):
		return (LOAD);
	OP(STF): OP(STF2): OP(STF3): OP(STE): OP(STEW): OP(STED): OP(STEB):
	OP(STEH):
		return (STORE);
	OP(ADDOF):
		return (UPDATE);
	OP(ALLOC): OP(ALLOCR): OP(ALLOCN): OP(ALLOCRN):
		return (CREATE);
	OP(FREEZE):
		return (FROZEN);
	OP(CALL):
		return (CALL);
	OP(CALLC):
		return (CALL_CLOSURE);
	OP(TAILCALL):
		return (TAIL_CALL);
	OP(TAILCALLC):
		return (TAIL_CALL_CLOSURE);
	OP(RET):
		return (RETURN);
	OP(LDW): OP(LDBY): OP(ENTER): OP(HALT): OP(FAULT): OP(BUILD): OP(BUILDR):
	OP(BUILDW): OP(PUT): OP(PUT64): OP(PUTV): OP(PUTZ): OP(SEAL): OP(TRUNCW):
		return (UNKNOWN);
	OP(TRYALLOCRN): OP(SEND): OP(SENDS): OP(RECV): OP(RECVR): OP(RECVBY): OP(SELF):
	OP(WHEREIS): OP(DUE): OP(TIMER): OP(WATCH): OP(CANCEL): OP(DEVICE): OP(OPEN): OP(CLOSE):
	OP(EXPECT): OP(REPLY): OP(SLEEP):
		return (REFUSED);
#undef OP
	}
	stop("an opcode of no effect");
}

/* An instruction, read at its first step, and the counts of its steps. */
typedef struct {
	smlm_test_instr_t	 instr;
	smlm_isa_operand_info_t	 a, b;
	effect_t		 effect;
	uint32_t		 in[CLASSES];
} code_t;

typedef struct {
	uint32_t	bits;
	bool		constant;	/* the call that meets it loaded it */
} value_t;

/*
 * What a slot or a place of object memory holds, 0 where no step was seen to
 * write it, and the step that computed or loaded it, 0 before any.
 */
typedef struct {
	uint32_t	value;
	uint32_t	maker;
} cell_t;

/* The kinds of fact beside the opcodes, and what each is about. */
enum {
	A_CONSTANT = 1 << 8,	/* a constant loaded: its bits */
	A_WORD,			/* a word: its object, address, value and maker */
	AN_OBJECT,		/* an object made or tested */
	A_RUN,			/* an instruction started: its PC */
	A_SECOND_RESULT,	/* added to an opcode, for the second word it gives */
};

/* The most slots that one operand of a traced instruction reads. */
#define	OPERAND_WORDS	3

/* The first step of the call that asked, the kind, and what it is about. */
typedef struct {
	uint32_t	call, kind, of[2 * OPERAND_WORDS], number;
} key_t;

typedef struct {
	key_t		key;
	uint32_t	step;		/* that last asked */
	uint32_t	value;		/* that the operation gave */
} fact_t;

/*
 * Facts share places by their hash, and a new one takes the place over.  A
 * step may then be put into a class wrongly or left out of it, which among so
 * many places is rare for what is near.
 */
#define	FACTS		(UINT32_C(1) << 23)
#define	VALUES		(UINT32_C(1) << 28)
/* Most steps read fewer slots and words together; READS bounds a whole run. */
#define	READS		((size_t)STEP_TRACE_STEPS * 4)

/* A step that read what an earlier one made. */
typedef struct {
	uint32_t	reader, maker;
} read_t;

static const smlm_code_t	*code;
static const uint32_t		*stack;
static uint32_t			 heap_bytes, memory_bytes;

static code_t		*instructions;	/* by PC */
static cell_t		*slots;		/* by word of the stack */
static uint32_t		*entered;	/* the first step of the call there */
static cell_t		*memory;	/* by byte: the heap, then the image */
static fact_t		*facts;
static value_t		*values;
static uint32_t		 value_count = 1;
static read_t		*reads;
static size_t		 read_count;
static uint32_t		*pcs;		/* by step */
static bool		*live;		/* by step: needed */

/* The step under way, 0 before the first, and where its call has its slots. */
static uint32_t		 step, base;
static code_t		*now;
static uint32_t		 near_from;	/* the last run but one of now */

/*
 * What before() keeps of the step for after(): the operands of a constant, a
 * move and a computation, and the place of a load or a store.
 */
static uint32_t		 in[2 * OPERAND_WORDS];	/* the values read */
static bool		 literals;	/* the call loaded them as constants */

/* Words of an object, or elements. */
static struct {
	uint32_t	object;		/* the value of the reference */
	uint32_t	address;	/* of the first */
	uint32_t	width;		/* the bytes of each */
	uint32_t	count;
} used;

[[noreturn]] static void
stop(const char *why)
{
	fprintf(stderr, "bench_tracer: step %lu, PC %lu: %s\n",
	    (unsigned long)step, (unsigned long)pcs[step], why);
	exit(1);
}

/* Room for n members, all zero, given pages as they are touched. */
static void *
room_for(size_t n, size_t size)
{
	void *at = calloc(n, size);

	if (at == NULL) {
		fputs("bench_tracer: out of memory\n", stderr);
		exit(1);
	}
	return (at);
}

/* -------------------------------------------------------- facts and values */

/* The fact that the present call has of key, or a new one. */
static fact_t *
fact_of(key_t key)
{
	uint32_t hash;
	fact_t *found;

	/* The seeded fault: a constant loaded in another call counts. */
	key.call = FAULT_IN(CONSTANT) && key.kind == A_CONSTANT ? 0 :
	    entered[base];
	hash = key.call;
	for (unsigned i = 0; i < 2 * OPERAND_WORDS; i++)
		hash = (hash ^ hash >> 15 ^ key.of[i]) * 0x45d9f3bu;
	hash = (hash ^ hash >> 15 ^ key.kind << 16 ^ key.number) * 0x45d9f3bu;
	found = &facts[(hash ^ hash >> 15) % FACTS];
	if (memcmp(&found->key, &key, sizeof(key)) != 0)
		*found = (fact_t){ .key = key };
	return (found);
}

/* The present step asks for found; whether an earlier one did near. */
static bool
again(fact_t *found)
{
	const bool was_near = found->step != 0 && found->step >= near_from;

	found->step = step;
	return (was_near);
}

static void
put_in_if(unsigned class, bool belongs)
{
	now->in[class] += belongs;
}

static uint32_t
new_value(uint32_t bits)
{
	if (value_count == VALUES)
		stop("too many values");
	values[value_count] = (value_t){ .bits = bits };
	return (value_count++);
}

/*
 * The number of value where another call or a load meets it.  A constant
 * gets a new one there, which is no constant: the code that meets it does not
 * show it, and two flags that hold one constant are not one value.
 */
static uint32_t
handed_on(uint32_t value)
{
	return (values[value].constant ? new_value(values[value].bits) : value);
}

/* ------------------------------------------------------ slots and memory */

/* The present step reads what the step maker computed or loaded. */
static void
reads_step(uint32_t maker)
{
	if (maker == 0)
		return;
	if (read_count == READS)
		stop("too many reads");
	reads[read_count++] = (read_t){ .reader = step, .maker = maker };
}

/* The present step reads the slot at word s of the stack; gives its value. */
static uint32_t
read_slot(uint32_t s)
{
	cell_t *slot = &slots[s];

	if (slot->value == 0)
		slot->value = new_value(stack[s]);
	/* What the caller put there. */
	if (slot->maker < entered[base])
		slot->value = handed_on(slot->value);
	if (values[slot->value].bits != stack[s])
		stop("a slot does not hold the value that was traced");
	reads_step(slot->maker);
	return (slot->value);
}

static void
write_slot(uint32_t s, uint32_t value)
{
	slots[s] = (cell_t){ .value = value, .maker = step };
}

/* The cell of the byte at of object memory. */
static cell_t *
memory_at(uint32_t at)
{
	const uint32_t image = UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT;
	const uint32_t offset = at & image ? (at & ~image) + heap_bytes : at;

	if (offset >= memory_bytes)
		stop("an address outside the object memory");
	return (&memory[offset]);
}

/*
 * The present step finds in object what the cell at at holds; whether again.
 * What one step stored is not what another did, though the values be equal.
 */
static bool
finds_word(uint32_t object, uint32_t at)
{
	/* The seeded fault: a store does not end what was known. */
	const cell_t cell = FAULT_IN(KNOWN) ? (cell_t){ .value = 0 } :
	    *memory_at(at);

	return (again(fact_of((key_t){ .kind = A_WORD,
	    .of = { object, at, cell.value, cell.maker } })));
}

static void
store_word(uint32_t object, uint32_t at, uint32_t value, uint32_t maker)
{
	*memory_at(at) = (cell_t){ .value = handed_on(value), .maker = maker };
	(void)finds_word(object, at);
}

/*
 * The value of the cell at at, whose bits the present step loaded: a new one
 * where no traced step stored it or the store cut it to a packed element.
 */
static uint32_t
load_word(uint32_t at, uint32_t bits)
{
	cell_t *cell = memory_at(at);

	if (cell->value == 0 || values[cell->value].bits != bits)
		cell->value = new_value(bits);
	reads_step(cell->maker);
	return (cell->value);
}

/* ------------------------------------------------------ an instruction */

/* The payload of an object of the shape that the instruction names. */
typedef struct {
	uint32_t	first;		/* the byte where its words start */
	uint32_t	width;		/* the bytes of a word or packed element */
	uint32_t	count;		/* the words of the object, or an element */
	bool		array;
} layout_t;

static layout_t
named_layout(void)
{
	const uint32_t word = sizeof(uint32_t);
	smlm_description_t shape;
	bool packed;

	if (!smlm_code_describe(code, smlm_shape_id((uint32_t)now->instr.imm),
	    &shape) || shape.element_bits % 8 != 0)
		stop("a shape that the trace does not follow");
	packed = shape.element_bits > 0;
	return ((layout_t){ .first = shape.count_word ? 2 * word : word,
	    .width = packed ? shape.element_bits / 8 : word,
	    .count = packed ? 1 : shape.slots, .array = shape.element });
}

/* The present step tests the object that value refers to. */
static void
test_object(uint32_t value)
{
	/* The seeded fault: one object stands for all. */
	const uint32_t object = FAULT_IN(TESTED) ? 0 : value;

	put_in_if(TESTED, again(fact_of((key_t){ .kind = AN_OBJECT,
	    .of = { object } })));
}

/* The present step loads or stores the field or element it names of b's. */
static void
use_object(uint32_t b)
{
	const layout_t layout = named_layout();
	uint32_t first = now->instr.field;

	used.object = read_slot(b);
	used.width = layout.width;
	used.count = now->a.reads + now->a.writes;
	if (layout.array) {
		used.count = layout.count;
		first = values[read_slot(base + first)].bits * layout.count;
	}
	used.address = values[used.object].bits + layout.first +
	    first * layout.width;
	test_object(used.object);
}

/* Reads the slots of the operands: A's to in, and B's behind them. */
static void
read_operands(uint32_t a, uint32_t b)
{
	memset(in, 0, sizeof(in));
	literals = true;
	for (uint32_t i = 0; i < now->a.reads; i++) {
		in[i] = read_slot(a + i);
		literals = literals && values[in[i]].constant;
	}
	for (uint32_t i = 0; i < now->b.reads; i++) {
		in[OPERAND_WORDS + i] = read_slot(b + i);
		literals = literals && values[in[OPERAND_WORDS + i]].constant;
	}
}

/*
 * The fact of the word result, 0 or 1, that the instruction gives for the
 * operands that it read; a test gives the word 0.
 */
static fact_t *
operation(uint32_t result)
{
	key_t key = { .kind = now->instr.opcode.number +
	    result * A_SECOND_RESULT };

	if (now->b.immediate)
		key.number = now->instr.b;
	else if (now->effect != TEST)	/* whose number is where it goes */
		key.number = (uint32_t)now->instr.imm;
	/* The seeded fault: a test is remembered without its values. */
	if (!(FAULT_IN(SETTLED) && now->effect == TEST))
		memcpy(key.of, in, sizeof(in));
	return (fact_of(key));
}

/* The instruction now starts: takes up the slots that it reads. */
static void
before(void)
{
	const uint32_t a = base + now->instr.a, b = base + now->instr.b;

	switch (now->effect) {
	case CONSTANTS:
	case MOVE:
	case COMPUTE:
		read_operands(a, b);
		return;
	case HEADER:
		read_operands(a, b);
		/* No loop counts from an object, so a constant one is kept. */
		literals = false;
		test_object(in[OPERAND_WORDS]);
		return;
	case LOAD:
	case STORE:
	case UPDATE:
		use_object(b);
		return;
	case CREATE:
		return;
	case TEST:
		read_operands(a, b);
		put_in_if(SETTLED, again(operation(0)) || literals);
		break;
	case FROZEN:
	case TAIL_CALL_CLOSURE:
		test_object(read_slot(a));
		break;
	case CALL_CLOSURE:
		/* The slot of a call's record is before its closure's. */
		test_object(read_slot(a + 1));
		break;
	case UNKNOWN:
		read_operands(a, b);
		/* A window of bits is of a string, as is a byte. */
		if (now->instr.opcode.number == SMLM_ISA_OPCODE_LDW ||
		    now->instr.opcode.number == SMLM_ISA_OPCODE_LDBY)
			test_object(in[OPERAND_WORDS]);
		break;
	case REFUSED:
		stop("an instruction that the trace does not follow");
	case CONTROL:
	case CALL:
	case TAIL_CALL:
	case RETURN:
		break;
	}
	/* What comes this far is needed whether or not its result is read. */
	live[step] = true;
}

/* Gives the slot a to the object just made there, of the slots at b. */
static void
created(uint32_t a, uint32_t b)
{
	const layout_t layout = named_layout();
	const uint32_t made = new_value(stack[a]);
	uint32_t at = stack[a] + layout.first, elements = 1;

	/* An array's length is before the one element for all of it. */
	if (layout.array) {
		elements = values[slots[b].value].bits;
		reads_step(slots[b].maker);
		b++;
	}
	for (uint32_t k = 0; k < elements; k++)
		for (uint32_t i = 0; i < layout.count; i++, at += layout.width)
			store_word(made, at, slots[b + i].value,
			    slots[b + i].maker);
	(void)again(fact_of((key_t){ .kind = AN_OBJECT, .of = { made } }));
	write_slot(a, made);
}

/* Moves the arguments or results at from to the first slots of the call. */
static void
hand_over(uint32_t from)
{
	for (uint32_t i = 0; i < now->instr.b; i++)
		slots[base + i] = (cell_t){ .maker = slots[from + i].maker,
		    .value = handed_on(slots[from + i].value) };
}

/* The next instruction starts at next_base: takes up what this one did. */
static void
after(uint32_t next_base)
{
	const uint32_t a = base + now->instr.a, b = base + now->instr.b;
	fact_t *found;
	uint32_t n, sum;
	bool known;

	switch (now->effect) {
	case CONSTANTS:
		found = fact_of((key_t){ .kind = A_CONSTANT,
		    .of = { stack[a] } });
		if (found->value == 0)
			found->value = new_value(stack[a]);
		values[found->value].constant = true;
		put_in_if(CONSTANT, again(found));
		write_slot(a, found->value);
		break;
	case MOVE:
		write_slot(a, in[OPERAND_WORDS]);
		break;
	case COMPUTE:
	case HEADER:
		for (uint32_t i = 0; i < now->a.writes; i++) {
			found = operation(i);
			known = again(found) && !literals;
			/* A loop's counter starts at a constant, and is none. */
			if (found->value == 0 || literals)
				found->value = new_value(stack[a + i]);
			put_in_if(KNOWN, known && i == 0);
			write_slot(a + i, found->value);
		}
		break;
	case LOAD:
		known = used.count > 0;
		for (uint32_t i = 0; i < used.count; i++) {
			const uint32_t at = used.address + i * used.width;

			write_slot(a + i, load_word(at, stack[a + i]));
			known = finds_word(used.object, at) && known;
		}
		put_in_if(KNOWN, known);
		break;
	case STORE:
		for (uint32_t i = 0; i < used.count; i++)
			store_word(used.object, used.address + i * used.width,
			    read_slot(a + i), step);
		break;
	case UPDATE:
		(void)load_word(used.address, stack[a] - (uint32_t)now->instr.addend);
		sum = new_value(stack[a]);
		write_slot(a, sum);
		store_word(used.object, used.address, sum, step);
		break;
	case CREATE:
		created(a, b);
		break;
	case CALL:
	case CALL_CLOSURE:
		entered[next_base] = step + 1;
		break;
	case TAIL_CALL:
	case TAIL_CALL_CLOSURE:
		hand_over(a);
		entered[base] = step + 1;
		break;
	case RETURN:
		hand_over(a);
		break;
	case UNKNOWN:
		/* A window of bits fills a second slot where it is wide. */
		n = now->instr.opcode.number == SMLM_ISA_OPCODE_LDW &&
		    ((uint32_t)now->instr.imm & 63) >= 32 ? 2 : now->a.writes;
		for (uint32_t i = 0; i < n; i++)
			write_slot(a + i, new_value(stack[a + i]));
		break;
	case TEST:
	case CONTROL:
	case FROZEN:
	case REFUSED:
		break;
	}
	base = next_base;
}

/* ----------------------------------------------------------- interface */

void
step_trace_start(const smlm_code_t *traced, uint32_t units,
    const uint32_t *words, uint32_t stack_words, uint32_t heap_words)
{
	const size_t steps = (size_t)STEP_TRACE_STEPS + 1;

	code = traced;
	stack = words;
	heap_bytes = heap_words * (uint32_t)sizeof(uint32_t);
	memory_bytes = heap_bytes +
	    smlm_code_constants(traced).words * (uint32_t)sizeof(uint32_t);
	instructions = room_for(units, sizeof(*instructions));
	slots = room_for(stack_words, sizeof(*slots));
	entered = room_for(stack_words, sizeof(*entered));
	memory = room_for(memory_bytes, sizeof(*memory));
	facts = room_for(FACTS, sizeof(*facts));
	values = room_for(VALUES, sizeof(*values));
	reads = room_for(READS, sizeof(*reads));
	pcs = room_for(steps, sizeof(*pcs));
	live = room_for(steps, sizeof(*live));
}

/* The instruction at pc, read when it first starts. */
static code_t *
instruction_at(uint32_t pc)
{
	code_t *found = &instructions[pc];

	if (found->instr.units > 0)
		return (found);
	if (!smlm_test_instr_at(code, pc, &found->instr))
		stop("no instruction where one starts");
	(void)smlm_isa_operand_lookup(found->instr.opcode.a, &found->a);
	(void)smlm_isa_operand_lookup(found->instr.opcode.b, &found->b);
	found->effect = effect_of(
	    (smlm_isa_opcode_t)found->instr.opcode.number);
	return (found);
}

void
step_trace_step(uint32_t pc, const uint32_t *frame)
{
	const uint32_t next_base = (uint32_t)(frame - stack);
	fact_t *run;

	if (step == 0) {
		base = next_base;
		entered[base] = 1;
	} else
		after(next_base);
	if (step == STEP_TRACE_STEPS)
		stop("more steps than a trace holds");
	pcs[++step] = pc;
	now = instruction_at(pc);
	/* The value of a run is the step of the run before it. */
	run = fact_of((key_t){ .kind = A_RUN, .number = pc });
	near_from = FAULT_IN(NEAR) ? 0 : run->value;
	run->value = run->step;
	run->step = step;
	before();
}

void
step_trace_end(void)
{
	/* The program's result is needed. */
	if (now->effect == RETURN)
		for (uint32_t i = 0; i < now->instr.b; i++)
			reads_step(slots[base + now->instr.a + i].maker);
	/* A step is after those it reads, so none is needed by a later pair. */
	while (read_count-- > 0)
		/* The seeded fault: what any step reads is needed. */
		if (live[reads[read_count].reader] || FAULT_IN(DEAD))
			live[reads[read_count].maker] = true;
	for (uint32_t s = 1; s <= step; s++)
		instructions[pcs[s]].in[DEAD] += !live[s];
}

void
step_trace_print(uint32_t pc)
{
	for (uint32_t class = 0; class < CLASSES; class++)
		printf(" %lu", (unsigned long)instructions[pc].in[class]);
}
