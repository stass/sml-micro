/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root-map check of the host tests: the shadow of each
 * stack word follows the writes of every committed step, and the maps of
 * the frames are compared with it when a step begins a collection.
 *
 * The seeded fault SMLM_SHADOW_SEED_FORGET_WRITE has the shadow forget the
 * reference a creation writes, so a listed slot keeps the kind of its
 * earlier value: a check that never reports could not tell.
 */

#include <string.h>

#include "frame.h"
#include "load.h"
#include "shadow.h"
#include "unstopped.h"

/* The instruction a run is in: where it began, and its frame's base. */
typedef struct instruction {
	uint32_t	pc;
	uint32_t	base;
} instruction_t;

static bool	commit(const smlm_shadow_run_t *run, instruction_t at,
		    bool committed, smlm_shadow_report_t *report);
static bool	compare_frames(const smlm_shadow_run_t *run,
		    smlm_shadow_report_t *report);
static uint32_t	function_id(const smlm_code_t *code, uint32_t pc);
static bool	names_heap_object(const smlm_objects_t *objects,
		    uint32_t word);
static bool	read_span(const smlm_shadow_run_t *run, instruction_t at,
		    uint32_t first, uint32_t count,
		    smlm_shadow_report_t *report);
static uint8_t	written_kind(const smlm_shadow_run_t *run,
		    const smlm_operands_t *o, const smlm_isa_opcode_info_t *info,
		    uint32_t base, uint32_t j);

/* The ID of the function whose code holds pc; admission keeps one. */
static uint32_t
function_id(const smlm_code_t *code, uint32_t pc)
{
	smlm_function_t at, f;
	uint32_t id;

	if (!smlm_code_function_at(code, smlm_code_units(pc), &at))
		return (UINT32_MAX);
	for (id = 0; id < smlm_code_function_count(code); id++)
		if (smlm_code_function(code, smlm_function_id(id), &f) &&
		    f.entry.raw == at.entry.raw)
			return (id);
	return (UINT32_MAX);
}

/* Whether word names an object of the heap, which a collection may move. */
static bool
names_heap_object(const smlm_objects_t *objects, uint32_t word)
{
	const smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	smlm_object_t object;

	return (smlm_resolve(objects, word, &any, &object) &&
	    object.space == SMLM_SPACE_HEAP);
}

/*
 * Compares the root map of every frame with the shadow, as a collection
 * begins: reports a listed scalar, and marks stale every unlisted slot
 * that holds a reference to a heap object.  False with *report filled on
 * a disagreement.
 */
static bool
compare_frames(const smlm_shadow_run_t *run, smlm_shadow_report_t *report)
{
	smlm_function_t function;
	smlm_frame_record_t record;
	smlm_shadow_word_t *w;
	uint32_t pc, base, bound, bits, slot, id;

	pc = smlm_process_pc(run->process).raw;
	base = smlm_process_base(run->process).raw;
	if (!smlm_code_function_at(run->code, smlm_code_units(pc), &function))
		return (true);
	bound = function.last_slot.raw + 1;
	for (;;) {
		id = function_id(run->code, pc);
		bits = 0;
		for (slot = 0; slot < bound &&
		    base + slot < run->stack_words; slot++) {
			if (slot % 32 == 0)
				bits = smlm_code_root_bits(run->code,
				    smlm_code_units(pc), slot / 32, bound);
			w = &run->words[base + slot];
			if ((bits >> slot % 32 & 1) != 0 &&
			    w->kind == SMLM_SHADOW_SCALAR) {
				*report = (smlm_shadow_report_t){
				    .finding = SMLM_SHADOW_LISTED_SCALAR,
				    .function = id, .pc = pc, .slot = slot };
				return (false);
			}
			if ((bits >> slot % 32 & 1) == 0 &&
			    w->kind == SMLM_SHADOW_REFERENCE &&
			    names_heap_object(run->objects,
			    run->stack[base + slot]))
				*w = (smlm_shadow_word_t){ .kind = w->kind,
				    .stale = true, .map_slot = (uint16_t)slot,
				    .map_function = id, .map_pc = pc };
		}
		if (base == 0 || base > run->stack_words)
			return (true);
		record = smlm_frame_record_read(run->stack[base - 1]);
		if (record.slot >= base)
			return (true);
		base -= 1 + record.slot;
		pc = record.pc;
		bound = record.slot;
	}
}

/*
 * Checks the count slots from first of the instruction's frame, which its
 * step reads: false with *report filled when one is stale.
 */
static bool
read_span(const smlm_shadow_run_t *run, instruction_t at, uint32_t first,
    uint32_t count, smlm_shadow_report_t *report)
{
	const smlm_shadow_word_t *w;

	for (uint32_t j = 0; j < count; j++) {
		if (at.base + first + j >= run->stack_words)
			return (true);
		w = &run->words[at.base + first + j];
		if (w->stale) {
			*report = (smlm_shadow_report_t){
			    .finding = SMLM_SHADOW_OMITTED_LIVE,
			    .function = w->map_function, .pc = w->map_pc,
			    .slot = w->map_slot, .read_pc = at.pc };
			return (false);
		}
	}
	return (true);
}

/*
 * The kind of word j that operand A of the instruction *o writes in the
 * frame at base: a creation's result is a reference; MOV copies its
 * source's kind; LI and LIH write a constant; a field or element load writes
 * what its shape marks; a seal writes a view, whose first word is its
 * owner's reference; every other write is a scalar.
 */
static uint8_t
written_kind(const smlm_shadow_run_t *run, const smlm_operands_t *o,
    const smlm_isa_opcode_info_t *info, uint32_t base, uint32_t j)
{
	const uint8_t *bytes = smlm_code_bytes(run->code);
	smlm_description_t d;
	uint32_t shape, index;

	if (info->b == SMLM_ISA_OPERAND_PAYLOAD) {
#ifdef SMLM_SHADOW_SEED_FORGET_WRITE
		return (run->words[base + o->a + j].kind);
#else
		return (SMLM_SHADOW_REFERENCE);
#endif
	}
	if (info->number == SMLM_ISA_OPCODE_MOV)
		return (base + o->b < run->stack_words ?
		    run->words[base + o->b].kind : SMLM_SHADOW_UNWRITTEN);
	if (info->number == SMLM_ISA_OPCODE_LI ||
	    info->number == SMLM_ISA_OPCODE_LIH)
		return (SMLM_SHADOW_CONSTANT);
	if (info->trailing == SMLM_ISA_TRAILING_FIELD) {
		shape = smlm_code_unit_at(bytes, o->word_at + 1);
		index = smlm_code_unit_at(bytes, o->word_at + 2) + j;
		return ((smlm_code_shape_bitmap(run->code,
		    smlm_shape_id(shape), index / 32) >> index % 32 & 1) != 0 ?
		    SMLM_SHADOW_REFERENCE : SMLM_SHADOW_SCALAR);
	}
	if (info->a == SMLM_ISA_OPERAND_VIEW_OUT)
		return (j == 0 ? SMLM_SHADOW_REFERENCE : SMLM_SHADOW_SCALAR);
	if (info->a == SMLM_ISA_OPERAND_ELEMENT_OUT ||
	    smlm_takes_word_element(info)) {
		shape = smlm_code_unit_at(bytes, o->word_at + 1);
		if (!smlm_code_describe(run->code, smlm_shape_id(shape), &d) ||
		    d.element_bits != 0)
			return (SMLM_SHADOW_SCALAR);
		return ((smlm_code_shape_bitmap(run->code, d.stated_by,
		    j / 32) >> j % 32 & 1) != 0 ?
		    SMLM_SHADOW_REFERENCE : SMLM_SHADOW_SCALAR);
	}
	return (SMLM_SHADOW_SCALAR);
}

/*
 * The instruction at.pc has committed, or faulted (committed false): checks
 * the slots its step read, then, unless it faulted, gives the slots it
 * wrote their kinds.  False with *report filled on a stale read.
 */
static bool
commit(const smlm_shadow_run_t *run, instruction_t at, bool committed,
    smlm_shadow_report_t *report)
{
	smlm_isa_operand_info_t roles[2] = { { .reads = 0 }, { .reads = 0 } };
	smlm_isa_operand_t role[2];
	smlm_isa_opcode_info_t info;
	smlm_operands_t o;
	smlm_shadow_word_t *w;
	uint32_t values[2], first, count, elements, f;

	smlm_operands_at(smlm_code_bytes(run->code), at.pc, &o);
	if (!smlm_isa_opcode_lookup((uint8_t)o.op, &info))
		return (true);
	role[0] = info.a;
	role[1] = info.b;
	(void)smlm_isa_operand_lookup(info.a, &roles[0]);
	(void)smlm_isa_operand_lookup(info.b, &roles[1]);
	values[0] = o.a;
	values[1] = o.b;
	elements = info.a == SMLM_ISA_OPERAND_ELEMENT_IN ||
	    info.a == SMLM_ISA_OPERAND_ELEMENT_OUT ?
	    smlm_code_element_words(run->code, &o) : 0;
	for (f = 0; f < 2; f++) {
		first = values[f];
		count = roles[f].immediate ? 0 : roles[f].reads;
		if (role[f] == SMLM_ISA_OPERAND_MOVED)
			count = o.b;
		else if (role[f] == SMLM_ISA_OPERAND_PAYLOAD)
			count = smlm_code_creation_inputs(run->code, &o);
		else if (role[f] == SMLM_ISA_OPERAND_RECORD_CLOSURE) {
			first = values[f] + 1;
			count = 1;
		} else if (role[f] == SMLM_ISA_OPERAND_ELEMENT_IN)
			count = elements;
		if (!read_span(run, at, first, count, report))
			return (false);
	}
	if (info.trailing == SMLM_ISA_TRAILING_INDEXED &&
	    !read_span(run, at, smlm_code_unit_at(smlm_code_bytes(run->code),
	    o.word_at + 2), 1, report))
		return (false);
	if (!committed)
		return (true);
	if (info.a == SMLM_ISA_OPERAND_MOVED) {
		if (at.base + o.a + o.b <= run->stack_words)
			memmove(&run->words[at.base], &run->words[at.base + o.a],
			    (size_t)o.b * sizeof(*run->words));
		return (true);
	}
	count = roles[0].writes;
	if (info.a == SMLM_ISA_OPERAND_ELEMENT_OUT)
		count = elements;
	else if (info.a == SMLM_ISA_OPERAND_WINDOW_OUT)
		count = smlm_window_slots(smlm_code_unit_at(
		    smlm_code_bytes(run->code), o.word_at + 1));
	for (uint32_t j = 0; j < count; j++) {
		if (at.base + o.a + j >= run->stack_words)
			break;
		w = &run->words[at.base + o.a + j];
		*w = (smlm_shadow_word_t){
		    .kind = written_kind(run, &o, &info, at.base, j) };
	}
	return (true);
}

smlm_call_t
smlm_shadow_check(const smlm_shadow_run_t *run, uint64_t *spent,
    smlm_shadow_report_t *report)
{
	instruction_t at = { .pc = UINT32_MAX };
	smlm_call_t call;
#ifdef SMLM_EVERY_DISPATCH
	smlm_call_work_t work;
#endif
	uint32_t quantum;
	bool collecting, ended;

	*spent = 0;
	*report = (smlm_shadow_report_t){ .finding = SMLM_SHADOW_AGREES };
	for (;;) {
		collecting = smlm_collection_pending(run->objects);
		if (at.pc == UINT32_MAX)
			at = (instruction_t){
			    .pc = smlm_process_pc(run->process).raw,
			    .base = smlm_process_base(run->process).raw };
		/*
		 * Fuel for one step: one unit, or what the step asks when
		 * it costs more, so no call commits two.
		 */
		quantum = 1;
		for (;;) {
			if (quantum > run->fuel_cap - *spent)
				return ((smlm_call_t){
				    .result = SMLM_ISA_RESULT_OUT_OF_FUEL });
#ifdef SMLM_EVERY_DISPATCH
			if (run->pc_counts != NULL)
				call = smlm_interpret_by(SMLM_DISPATCH_SWITCH,
				    run->process, smlm_fuel(quantum),
				    &smlm_unstopped, &work,
				    run->pc_counts);
			else
#endif
				call = smlm_interpret(run->process,
				    smlm_fuel(quantum), &smlm_unstopped);
			*spent += quantum - call.left.raw;
			if (call.result != SMLM_ISA_RESULT_OUT_OF_FUEL ||
			    call.left.raw != quantum)
				break;
			quantum = call.needed.raw;
		}
		if (!collecting && smlm_collection_pending(run->objects) &&
		    !compare_frames(run, report))
			return (call);
		ended = call.result != SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    call.result != SMLM_ISA_RESULT_YIELDED;
		/*
		 * The instruction has run its last step when the run ended
		 * or the PC or the frame is another: a collection or a
		 * creation it began keeps both until then, and a RET that
		 * is its own continuation in the frame below keeps the PC
		 * alone.
		 */
		if (ended || smlm_process_pc(run->process).raw != at.pc ||
		    smlm_process_base(run->process).raw != at.base) {
			if (!commit(run, at, call.result !=
			    SMLM_ISA_RESULT_FAULTED, report))
				return (call);
			at.pc = UINT32_MAX;
		}
		if (ended)
			return (call);
	}
}

void
smlm_shadow_print(FILE *out, const smlm_shadow_report_t *report)
{
	switch (report->finding) {
	case SMLM_SHADOW_AGREES:
		fputs("the root maps agree with the shadow", out);
		return;
	case SMLM_SHADOW_OMITTED_LIVE:
		fprintf(out, "the root map of function %lu at PC %lu omits "
		    "slot %lu, which holds a heap reference that the step at "
		    "PC %lu reads after the collection",
		    (unsigned long)report->function, (unsigned long)report->pc,
		    (unsigned long)report->slot,
		    (unsigned long)report->read_pc);
		return;
	case SMLM_SHADOW_LISTED_SCALAR:
		fprintf(out, "the root map of function %lu at PC %lu lists "
		    "slot %lu, whose last write was a scalar",
		    (unsigned long)report->function, (unsigned long)report->pc,
		    (unsigned long)report->slot);
		return;
	}
	fputs("an unknown finding", out);
}
