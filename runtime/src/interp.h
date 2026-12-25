/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter and its process.  A process is what it started with and
 * its saved state, and the interpreter runs it one call at a time, each on
 * a quantum of fuel (smlm_interpret).  It starts from
 * admitted code and one of its functions, and nothing it started with
 * changes while it lives.  Its type is complete in the interpreter alone
 * (interp.c and its own header steps.h), so no other code can declare a
 * process, fill one in or name a field of one;
 * the saved state is read through the functions below.
 *
 * A process lives in storage that its caller lends: the process storage,
 * which holds the saved state and a copy of the admitted code, and the
 * stack, an array of 32-bit words whose first words are the frame of the
 * entry function.  Both are the process's alone from a successful start
 * until the caller discards the process, the time between two calls
 * included: the start and the interpreter's calls on the process write
 * them, and everything else only reads them.  Neither overlaps any other
 * storage that is lent at the same time.  Nothing checks this; it is the
 * caller's obligation, as the loans of admitted code are.
 *
 * The caller of the start states the entry function, the stack and the
 * scratch size, and the start applies to them the rules that class
 * admission applies where a class table exists.  A process may be given
 * its object memory (object.h), which the steps of the object family and
 * the window load reach through the one resolver; the window load reads
 * nothing in a process without one.
 */

#ifndef SMLM_INTERP_H
#define SMLM_INTERP_H

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "object.h"
#include "smlm_isa.h"
#include "stop_poll.h"
#include "units.h"

typedef struct smlm_process smlm_process_t;
/* The processes of an app, which one of them reaches (peers.h). */
typedef struct smlm_peers smlm_peers_t;

/*
 * Storage for one process's saved state and its copy of the admitted code,
 * of a size and alignment that hold them on every host: two words and a half for
 * each region mark and room for the rest on a 64-bit host.  The caller provides
 * it and leaves its bytes alone, and does not move it: the start writes it,
 * and the process it returns points into it.
 */
typedef struct smlm_process_storage smlm_process_storage_t;

struct smlm_process_storage {
	_Alignas(uint64_t) unsigned char	interpreter_only[104 +
	    sizeof(smlm_code_storage_t) + 10 * SMLM_ISA_REGION_MARKS];
};

/*
 * What a process starts with: admitted code and the ID of its entry
 * function; a stack of stack_words words, which the start clears; the size
 * of its scratch reservation in bytes, the region state's first ceiling,
 * lowered to the object memory's scratch when there is one (the region
 * allocations create there; without one it is a number with no memory behind it);
 * and the object memory of the process, made for the same admitted code
 * (smlm_objects_init; the start refuses one made for other code, and binds
 * it to its own copy of the code, so a second start with it is refused and
 * it is used only while the process's storage lives),
 * or NULL, under which no reference names an object; and the app's processes
 * with the number of the process's own slot among them, or NULL for a process
 * that is alone: no address names it, and no word it holds names another.  One
 * without object memory is alone whatever it is given.  devices is how many
 * devices the slot holds, whose words, 0 upward, are the first of the entry's
 * frame.
 * The object memory is the process's alone, as its stack is, from a
 * successful start until the caller discards the process.  None of what
 * the request names lies in the storage or the stack it lends.
 */
typedef struct smlm_start smlm_start_t;

struct smlm_start {
	const smlm_code_t		*code;
	smlm_objects_t			*objects;
	uint32_t			*stack;
	smlm_function_id_t		 entry;
	smlm_words_t			 stack_words;
	uint32_t			 scratch_bytes;
	const smlm_peers_t		*peers;
	uint32_t			 slot;
	uint32_t			 devices;
};

/*
 * The outcome of a start: started, or refused by a class rule of spec/isa,
 * which names no place: the request
 * states the entry function, the stack and the devices itself.  The rules are
 * SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING when the code has no function
 * with the entry ID, and SMLM_ISA_CLASS_RULE_ENTRY_FRAME_EXCEEDS_STACK when
 * the entry function's frame has more slots than the stack words, and
 * SMLM_ISA_CLASS_RULE_ENTRY_ARGUMENTS_EXCEED_FRAME when it has fewer than the
 * devices.  Before
 * them the start refuses an object memory made for other code than the
 * request's (smlm_objects_for), whose shape table the steps would read in
 * place of the one admission judged them against: objects_of_other_code.
 */
typedef struct smlm_start_outcome smlm_start_outcome_t;

struct smlm_start_outcome {
	/* The process is ready at the entry of its entry function. */
	bool			 started;
	/* When not started: the object memory is for other code. */
	bool			 objects_of_other_code;
	/*
	 * When not started and the object memory is the code's: the first
	 * class rule the request breaks.
	 */
	smlm_isa_class_rule_t	 refused;
};

/*
 * What a call of the interpreter returns: its result (the enumeration
 * smlm_isa_result_t), its
 * payload, and the fuel the call left of its quantum, from 0 to the
 * quantum.  The result's payload is the fuel the pending step needs, more
 * than the fuel left, for out of fuel; the value of the HALT's slot for
 * halted; the fault for faulted; the count of words for returned; and
 * nothing for yielded, for waiting and for stopped.
 */
typedef struct smlm_call smlm_call_t;

struct smlm_call {
	smlm_isa_result_t	 result;
	union {
		/* result SMLM_ISA_RESULT_OUT_OF_FUEL */
		smlm_fuel_t		 needed;
		/* result SMLM_ISA_RESULT_HALTED */
		uint32_t		 value;
		/* result SMLM_ISA_RESULT_FAULTED */
		smlm_isa_fault_t	 fault;
		/*
		 * result SMLM_ISA_RESULT_RETURNED: the count of words that
		 * the RET of the entry frame returned, the first words of the
		 * process's stack, which stay as they are until the caller
		 * discards the process
		 */
		uint32_t		 words;
	};
	smlm_fuel_t		 left;
};

/*
 * Starts a process.  Returns an outcome that started, with *process set to
 * a ready process written into *storage: the PC at the entry of the entry
 * function, every word of the stack zero after the devices', no region open, a
 * bump offset of zero and a ceiling equal to the scratch size.  Otherwise
 * returns the first class rule the request breaks, in the order of their ranks,
 * and writes nothing.
 */
smlm_start_outcome_t smlm_process_start(const smlm_start_t *start,
    smlm_process_storage_t *storage, smlm_process_t **process);

/*
 * Makes p, which has ended, a process that has run nothing, as its start did but
 * for the stack: every word of that is to be cleared by smlm_process_clear_stack()
 * before p is run.  Its object memory is as smlm_objects_reset() left it.  The
 * work is constant.
 */
void	smlm_process_again(smlm_process_t *p);

/*
 * Writes the words from to to - 1 of p's stack, at most its count, as a process
 * finds them: the number of a device in each word that names one, else zero.
 */
void	smlm_process_clear_stack(smlm_process_t *p, uint32_t from, uint32_t to);

/* The words of p's stack. */
uint32_t	smlm_process_stack_words(const smlm_process_t *p);

/*
 * Runs a process on a quantum of fuel.  Each step is charged its cost before
 * it has any effect, and
 * runs only if the cost fits the fuel left.  The call returns when the
 * pending step does not fit (out of fuel; the process is as the last
 * committed step left it), when a poll finds the stop flag set (stopped;
 * the process likewise), after a YIELD (yielded; the PC past it), at a receive
 * that finds no message (waiting; the process as the step found it), at a
 * HALT (halted; the process ends with the PC at the HALT), at a RET in the
 * entry frame (returned; the PC at the RET) or at a step that
 * cannot commit (faulted; the step is paid for, the process ends with the
 * PC at the step and its slots and region state as before it).  A call on
 * a process that has ended returns that end again and spends nothing.
 * Nothing but the saved state of the process and its stack is written.
 *
 * The call polls through stop after each SMLM_ISA_POLL of its fuel or less,
 * counting from its start, at the boundary before a step that it can pay and
 * runs next if the flag is clear; so a call of at most SMLM_ISA_POLL makes
 * no poll, and its caller polls before it.  Stopping changes nothing else:
 * the next call goes on as after a quantum of what this one spent.
 *
 * A call lent further turns (smlm_turns_t) asks for one before it answers out of
 * fuel, and goes on with the quantum it gets, whose first poll its lender has
 * made; the fuel left that it returns is of the quantum it had last.  The saved
 * state is written at the end of the call alone.
 */
smlm_call_t	smlm_interpret(smlm_process_t *process, smlm_fuel_t quantum,
    const smlm_stop_reader_t *stop);

/* Complete types only where smlm_interpret_by is declared. */
typedef struct smlm_pc_counts smlm_pc_counts_t;
typedef struct smlm_call_work smlm_call_work_t;

#ifdef SMLM_EVERY_DISPATCH
/*
 * The dispatch strategies of the interpreter.  A build compiles one, which
 * smlm_interpret uses; the host
 * test build compiles all three, and smlm_interpret_by runs a call under
 * the one it names, so that one test run compares them call by call.
 */
typedef enum smlm_dispatch {
	SMLM_DISPATCH_SWITCH = 1,
	SMLM_DISPATCH_GOTO,
	SMLM_DISPATCH_TAIL,
} smlm_dispatch_t;

/*
 * The work of one call of the interpreter, which the counting tests read.
 * Its fuel work: the fuel checks of steps, the check that finds a step too
 * dear for the window included, and the polls.  Its work on window loads,
 * which the counting tests of binary data read: the window loads
 * started, the owner resolutions and the range tests they made and the
 * bytes of an owner that held the windows they read; and of the last load,
 * the index in its owner of the first and the last byte that holds its
 * window and how many they are (all three zero when it read none).  Only
 * the host test build counts it, and only smlm_interpret_by reports it, so
 * no other build carries a counter or spends a step on one.  Every step
 * costs at least 1 and a poll follows a paid step, so a call makes at most
 * three times its quantum of fuel work and one check more, and at most one
 * load, resolution and range test for each step and nine reads for each
 * load: a count wider than the fuel holds it.
 */
struct smlm_call_work {
	uint64_t	step_checks;
	uint64_t	polls;
	uint64_t	window_loads;
	uint64_t	owner_resolutions;
	uint64_t	range_tests;
	uint64_t	bytes_read;
	uint32_t	first_byte;
	uint32_t	last_byte;
	uint32_t	last_reads;
};

static_assert(sizeof(((smlm_call_work_t){}).step_checks) >
    sizeof(((smlm_fuel_t){}).raw) &&
    sizeof(((smlm_call_work_t){}).bytes_read) >
    sizeof(((smlm_fuel_t){}).raw),
    "a call's work can exceed its quantum: count it wider");

/*
 * How many times each instruction of a process's code has run: counts
 * holds one count for each of the code's bytes, indexed by PC, and only
 * the count at an instruction's start ever grows.  An instruction counts
 * once, at its first paid step; a step that resumes it, as a later step of
 * a collection or a construction it owns does, and a step too dear to run
 * count nothing.  resuming is the interpreter's record of whether the
 * process's next paid step resumes the instruction at its PC.  For
 * completed runs of one program with the same inputs and outcome, the
 * counts are the same under every dispatch strategy, payment and schedule;
 * for a correctly compiled program, also under the stress mode that
 * collects at every collection point.  The caller owns the whole and keeps
 * it across the calls of a run, zeroed at its start.  started, unless NULL,
 * is called with the PC of each instruction counted and the slots of its
 * function, before the instruction changes anything.
 */
struct smlm_pc_counts {
	uint64_t	*counts;
	uint32_t	 units;
	bool		 resuming;
	void		(*started)(uint32_t pc, const uint32_t *slots);
};

/*
 * smlm_interpret, under the dispatch strategy dispatch, which also writes
 * the call's work to *work and, unless pc_counts is NULL, adds the
 * instructions the call starts to pc_counts->counts.  pc_counts->units
 * must be the length of the process's code in bytes.
 */
smlm_call_t	smlm_interpret_by(smlm_dispatch_t dispatch,
    smlm_process_t *process, smlm_fuel_t quantum,
    const smlm_stop_reader_t *stop, smlm_call_work_t *work,
    smlm_pc_counts_t *pc_counts);
#endif

/* The saved state of a process. */
smlm_isa_status_t smlm_process_status(const smlm_process_t *process);
/*
 * The PC: that of the pending step of a ready process, and that of the
 * instruction that ended an ended one.
 */
smlm_code_units_t smlm_process_pc(const smlm_process_t *process);
/*
 * The frame base: the word of the stack that slot 0 of the running frame
 * is, 0 in the entry frame.  A CALL
 * raises it and a RET below the entry frame lowers it.
 */
smlm_words_t	smlm_process_base(const smlm_process_t *process);
smlm_region_state_t smlm_process_region(const smlm_process_t *process);
/* The count of region marks in use, from 0 to SMLM_ISA_REGION_MARKS. */
uint32_t	smlm_process_depth(const smlm_process_t *process);

/*
 * Fills *saved with what the region mark at level saved and returns true,
 * or returns false if no mark is in use at level.  Levels count from 1,
 * the outermost, to the depth.
 */
bool		smlm_process_mark(const smlm_process_t *process, uint32_t level,
    smlm_region_state_t *saved);

#endif
