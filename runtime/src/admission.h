/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Admission of code. Admission takes a role, the bytes of a function table,
 * of a code section and of a shape section, and scratch memory for the
 * instruction-start map, and gives admitted code or one refusal: the rule
 * and the place it is about. Admitted code is the only thing the interpreter
 * runs, and only admission makes it: its type is complete in admission.c
 * alone, so no other code can declare one, fill one in or name a field of
 * one.
 *
 * Admitted code borrows its storage.  The bytes of the three sections are not
 * written from the call of smlm_admit until the last use of the admitted
 * code.  The storage that admitted code is written into is the caller's,
 * as a process's storage is: the caller lends it for as long and leaves its
 * bytes alone, and nothing checks that.  The scratch memory is lent for one
 * call.
 *
 * Admission also derives the advances of block fuel charging, when its caller
 * lends storage for
 * them: one entry for each code unit, the advance of the run at that PC, or
 * zero where none is kept.  That storage is lent as the storage of admitted
 * code is, and admission writes it only once every function has been
 * admitted.  Code admitted without that storage has no advances, and the
 * interpreter charges each of its steps by itself: that is the off switch.
 */

#ifndef SMLM_ADMISSION_H
#define SMLM_ADMISSION_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "container.h"
#include "load.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * Admitted code: a role, a function table, a code section and, when block
 * charging is on, the advances derived from them.
 *
 * The role (smlm_isa_role_t, generated from spec/isa) says how the caller
 * will use the code.  Test-only instructions such as HALT are admitted in
 * the test role alone; nothing in the code states the role.
 */
typedef struct smlm_code smlm_code_t;

/*
 * Storage for one admitted code, of a size and alignment that hold it on
 * every host.  The caller provides it and leaves its bytes alone;
 * smlm_admit or smlm_code_copy writes it once, and the admitted code it
 * returns points into it.
 */
typedef struct smlm_code_storage smlm_code_storage_t;

struct smlm_code_storage {
	_Alignas(uint64_t) unsigned char	admission_only[96];
};

/*
 * The input of admission: the function table, the code section, the shape
 * section, the constant section and the root-map table, each a run of
 * little-endian bytes at any address.  A shape section of no bytes holds no
 * shape, a constant section of no bytes no constant, a root-map table of no
 * bytes no map.  With them comes the storage the caller
 * lends for the constant section's start map, start_words words of it,
 * lent as the storage of admitted code is: admission writes it only once
 * the image is admitted, and admitted code reads it from then on.
 */
typedef struct smlm_sections smlm_sections_t;

/*
 * An entry of the advances: the fuel of a run, from 1 to SMLM_ADVANCE_MAX,
 * or zero where no advance is kept: where the sum is too large for an
 * entry, and where the run would reach a step whose price the table does
 * not fix, which belongs to no run.  An entry must hold every advance up to
 * POLL, the most fuel the engine hands out in one call, so that an advance
 * too large for an entry could not be paid under the engine either; a build
 * whose POLL an entry cannot hold fails here instead of breaking that bound.
 */
typedef uint8_t smlm_advance_t;

/* The largest advance an entry holds: every bit of its unsigned type set. */
#define	SMLM_ADVANCE_MAX	((smlm_advance_t)-1)

static_assert(SMLM_ADVANCE_MAX > 0, "smlm_advance_t must be unsigned");

static_assert(SMLM_ISA_POLL <= SMLM_ADVANCE_MAX,
    "an entry of the advances cannot hold POLL: widen smlm_advance_t");

struct smlm_sections {
	const uint8_t	*table;
	const uint8_t	*code;
	const uint8_t	*shapes;
	const uint8_t	*constants;
	const uint8_t	*root_maps;
	size_t		 table_bytes;
	size_t		 code_bytes;
	size_t		 shapes_bytes;
	size_t		 constants_bytes;
	size_t		 root_maps_bytes;
	uint32_t	*starts;
	size_t		 start_words;
};

/*
 * The sections admission reads, taken from an accepted image: every
 * reader of an image hands admission the same five.  The start map is
 * the caller's to lend: starts is NULL and start_words zero.
 */
static inline smlm_sections_t
smlm_image_sections(const smlm_container_t *image)
{
	const smlm_container_section_t table = smlm_container_section(image,
	    SMLM_IMAGE_SECTION_KIND_FUNCTIONS);
	const smlm_container_section_t code = smlm_container_section(image,
	    SMLM_IMAGE_SECTION_KIND_CODE);
	const smlm_container_section_t shapes = smlm_container_section(image,
	    SMLM_IMAGE_SECTION_KIND_SHAPES);
	const smlm_container_section_t constants =
	    smlm_container_section(image, SMLM_IMAGE_SECTION_KIND_CONSTANTS);
	const smlm_container_section_t root_maps =
	    smlm_container_section(image, SMLM_IMAGE_SECTION_KIND_ROOT_MAPS);

	return ((smlm_sections_t){ .table = table.bytes, .code = code.bytes,
	    .shapes = shapes.bytes, .constants = constants.bytes,
	    .root_maps = root_maps.bytes, .table_bytes = table.size,
	    .code_bytes = code.size, .shapes_bytes = shapes.size,
	    .constants_bytes = constants.size,
	    .root_maps_bytes = root_maps.size });
}

/*
 * The constant section of admitted code: its bytes, a whole number of
 * words, each object complete under an admissible shape, and its start map,
 * one bit per word, bit i of word i / 32, set exactly at the header of each
 * object.  A section of no words has no map.
 */
typedef struct smlm_constants smlm_constants_t;

struct smlm_constants {
	const uint8_t	*bytes;
	const uint32_t	*starts;
	uint32_t	 words;
};

typedef enum smlm_admission_outcome {
	/* The code is admitted; *code points to it. */
	SMLM_ADMITTED = 1,
	/* The code is refused; *refusal names the rule and its place. */
	SMLM_REFUSED,
	/*
	 * The scratch memory is smaller than smlm_admission_scratch_bytes
	 * asks for.  This is an error of the call, not a verdict on the code:
	 * no byte of the sections was read.  The need is bounded: a code
	 * section too large for any map is refused by its size alone.
	 */
	SMLM_SCRATCH_TOO_SMALL,
	/*
	 * Storage for the advances was lent, with fewer entries than
	 * smlm_admission_advance_count asks for.  Like the error above, no
	 * byte of the sections was read, and nothing was written.
	 */
	SMLM_ADVANCES_TOO_SMALL,
	/*
	 * The storage lent for the start map has fewer words than
	 * smlm_admission_start_words asks for, or words but no address; as
	 * above, nothing was read or written.
	 */
	SMLM_STARTS_TOO_SMALL,
} smlm_admission_outcome_t;

/*
 * A refusal names a rule and the place the rule is about, and the kind of
 * rule fixes the kind of place: a rule on the form of the sections names
 * a function only where it concerns one; a shape rule names a shape only
 * where it concerns one, by its shape ID; a constant rule names the byte
 * offset of a constant's header in the section, except the rule on the
 * section's size; a root-map rule names the index of an entry of the table,
 * except the rule on the table's size; an instruction rule names the
 * function and the PC of the
 * instruction, which is its prefix when it has one, counted from the start
 * of the code section.
 */
typedef enum smlm_refusal_kind {
	SMLM_REFUSAL_FORM = 1,
	SMLM_REFUSAL_INSTRUCTION,
	SMLM_REFUSAL_SHAPE,
	SMLM_REFUSAL_CONSTANT,
	SMLM_REFUSAL_ROOT_MAP,
} smlm_refusal_kind_t;

typedef struct smlm_refusal smlm_refusal_t;

struct smlm_refusal {
	smlm_refusal_kind_t	 kind;
	union {
		/* kind SMLM_REFUSAL_FORM */
		struct {
			smlm_image_form_rule_t	 rule;
			bool			 names_function;
			smlm_function_id_t	 function;
		} form;
		/* kind SMLM_REFUSAL_INSTRUCTION */
		struct {
			smlm_isa_reason_t	 rule;
			smlm_function_id_t	 function;
			smlm_code_units_t	 pc;
		} instruction;
		/* kind SMLM_REFUSAL_SHAPE */
		struct {
			smlm_image_shape_rule_t	 rule;
			bool			 names_shape;
			smlm_shape_id_t		 shape;
		} shape;
		/* kind SMLM_REFUSAL_CONSTANT */
		struct {
			smlm_image_constant_rule_t rule;
			bool			 names_constant;
			uint32_t		 offset;
		} constant;
		/* kind SMLM_REFUSAL_ROOT_MAP */
		struct {
			smlm_image_root_map_rule_t rule;
			bool			 names_entry;
			uint32_t		 entry;
		} root_map;
	};
};

/*
 * A function of admitted code, from its word in the function table: the PC
 * of its first code unit, the PC just past its last code unit, and its last
 * slot (its frame is slots 0 to last_slot).
 */
typedef struct smlm_function smlm_function_t;

struct smlm_function {
	smlm_code_units_t	entry;
	smlm_code_units_t	end;
	smlm_words_t		last_slot;
};

/*
 * The bytes of scratch memory that admission of a code section of
 * code_bytes bytes needs: one bit for each whole code unit, and none for a
 * section of more units than any code section may hold.
 */
size_t		smlm_admission_scratch_bytes(size_t code_bytes);

/*
 * The entries of the advances that admission of a code section of
 * code_bytes bytes needs: one for each whole code unit, and none for a
 * section of more units than any code section may hold.
 */
size_t		smlm_admission_advance_count(size_t code_bytes);

/*
 * The words of the start map that admission of a constant section of
 * constants_bytes bytes needs: one bit for each whole word, and none for a
 * section larger than any constant section may be.
 */
size_t		smlm_admission_start_words(size_t constants_bytes);

/*
 * Admits the sections in the role.  Returns SMLM_ADMITTED with *code set
 * to the admitted code, written into *storage; SMLM_REFUSED with *refusal
 * set to the first rule the input breaks: the rules on form by rank, then
 * the shape rules by rank, each at the least shape ID that breaks it, then
 * the constant rules of admission by rank, each at the least offset that
 * breaks it, then the functions in table order, the first pass before the
 * second, the lowest PC and the instruction rule of lowest rank; or
 * SMLM_SCRATCH_TOO_SMALL, SMLM_ADVANCES_TOO_SMALL or SMLM_STARTS_TOO_SMALL,
 * in that order.  Admitted code has advances, written into the
 * advance_count entries at advances, exactly when advances is not NULL, and
 * the start map of its constant section, written into the sections' starts.
 * Nothing else is written, and a refusal leaves nothing behind: neither
 * *storage nor the advances nor the start map.
 */
smlm_admission_outcome_t smlm_admit(smlm_isa_role_t role,
    const smlm_sections_t *sections, void *scratch, size_t scratch_bytes,
    smlm_advance_t *advances, size_t advance_count,
    smlm_code_storage_t *storage, const smlm_code_t **code,
    smlm_refusal_t *refusal);

/*
 * Copies admitted code into *storage and returns the copy, which is the same
 * admitted code: it borrows the same sections under the same loan. The start
 * of a process keeps its code this way, so that the storage of the admitted
 * code it was given need not outlive the start. Only admitted code can be
 * copied, so the copy, like the original, is made by admission alone.
 */
const smlm_code_t *smlm_code_copy(const smlm_code_t *code,
    smlm_code_storage_t *storage);

smlm_isa_role_t smlm_code_role(const smlm_code_t *code);
smlm_code_units_t smlm_code_length(const smlm_code_t *code);

/*
 * The bytes of the code section, for the interpreter, which reads a code
 * unit from them with smlm_code_unit_at (load.h) only where admission
 * found an instruction, and the trailing unit within it.
 */
const uint8_t	*smlm_code_bytes(const smlm_code_t *code);

/*
 * The advances of the code, one entry for each code unit, indexed by the
 * PC; NULL for code admitted without them.
 */
const smlm_advance_t *smlm_code_advances(const smlm_code_t *code);
uint32_t	smlm_code_function_count(const smlm_code_t *code);

/* The constant section of the code and its start map. */
smlm_constants_t smlm_code_constants(const smlm_code_t *code);

/*
 * The root map at pc, one window of it, for a frame whose bound is bound
 * slots: bit j of the result marks slot window * 32 + j, below bound, as a
 * slot that holds a reference live on entry to the instruction at pc.  Zero
 * where the table has no entry for pc and window.  Bits the table holds at
 * or above bound, which an image can set, are never returned, so a reader
 * cannot take a slot outside its frame for a root.  A binary search of the
 * admitted table, whose keys ascend: at most log2 of its entries plus one
 * probes.
 */
uint32_t	smlm_code_root_bits(const smlm_code_t *code,
		    smlm_code_units_t pc, uint32_t window, uint32_t bound);

/*
 * A shape of the table of admitted code, decoded: its kind, and the fields
 * spec/image says the kind uses (every other field is zero): the packed
 * width of an array in bytes, or 0 for a run of slots; the payload words
 * of a bitmap shape or the slots of one element of a run; the index of its
 * first bitmap word; and its link, the tag of a constructor, the function
 * of a closure or the array shape of a vector.  Admission has checked each
 * against spec/image's shape rules, so a closure names a function of the
 * code, a vector a mutable array shape of the table, and every bit of a
 * bitmap lies inside the section.
 */
typedef struct smlm_shape smlm_shape_t;

struct smlm_shape {
	smlm_image_shape_kind_t	kind;
	uint32_t		width;
	uint32_t		slots;
	uint32_t		bitmap_index;
	uint32_t		link;
};

/*
 * The shape table of admitted code: the shape section's bytes and the
 * count of its entries, each one admitted.  Callers take it from
 * smlm_code_shapes() and from nowhere else: the decoder trusts its count
 * to bound the section.  The decoder below is inline, so that the object memory describes
 * the shape of an access, an element access above all, without a call into
 * admission.
 */
typedef struct smlm_shapes smlm_shapes_t;

struct smlm_shapes {
	const uint8_t	*section;
	uint32_t	 count;
};

smlm_shapes_t	smlm_code_shapes(const smlm_code_t *code);

/* The bytes of the shape word word, a constant for a constant word. */
static inline uint32_t
smlm_shape_word_bytes(smlm_image_word_t word)
{
	smlm_image_word_info_t info = { .bytes = 0 };

	(void)smlm_image_word_lookup(word, &info);
	return (info.bytes);
}

/* The bytes of an entry of the table: its form word and its names word. */
static inline uint32_t
smlm_shape_entry_bytes(void)
{
	return (smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_FORM) +
	    smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_NAMES));
}

/* The field field of the shape word word. */
static inline uint32_t
smlm_shape_field(uint32_t word, smlm_image_word_field_t field)
{
	smlm_image_word_field_info_t info = { .width = 0 };

	(void)smlm_image_word_field_lookup(field, &info);
	return (smlm_bits(word, info.shift, info.width));
}

/*
 * Fills *shape with the shape of ID id of the table and returns true, or
 * returns false when the table holds no such shape: a built-in shape,
 * which no table holds, or an ID past the table.  The one reader of an
 * entry: no entry is read before its ID is bounded by the count.
 */
static inline bool
smlm_shapes_find(smlm_shapes_t table, smlm_shape_id_t id,
    smlm_shape_t *shape)
{
	const uint8_t *entry;
	uint32_t form, form_bytes, names;

	if (id.raw < SMLM_IMAGE_BUILTIN_SHAPES ||
	    id.raw - SMLM_IMAGE_BUILTIN_SHAPES >= table.count)
		return (false);
	form_bytes = smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_FORM);
	entry = table.section + SMLM_IMAGE_SHAPE_HEAD_SIZE +
	    (size_t)(id.raw - SMLM_IMAGE_BUILTIN_SHAPES) *
	    smlm_shape_entry_bytes();
	form = smlm_load_le(entry, form_bytes);
	names = smlm_load_le(entry + form_bytes,
	    smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_NAMES));
	*shape = (smlm_shape_t){
		.kind = (smlm_image_shape_kind_t)smlm_shape_field(form,
		    SMLM_IMAGE_WORD_FIELD_KIND),
		.width = smlm_shape_field(form, SMLM_IMAGE_WORD_FIELD_WIDTH),
		.bitmap_index = smlm_shape_field(form,
		    SMLM_IMAGE_WORD_FIELD_BITMAP_INDEX),
		.slots = smlm_shape_field(names, SMLM_IMAGE_WORD_FIELD_SLOTS),
		.link = smlm_shape_field(names, SMLM_IMAGE_WORD_FIELD_LINK),
	};
	return (true);
}

/* smlm_shapes_find() in the shape table of code. */
static inline bool
smlm_code_shape(const smlm_code_t *code, smlm_shape_id_t id,
    smlm_shape_t *shape)
{
	return (smlm_shapes_find(smlm_code_shapes(code), id, shape));
}

/*
 * The slots of one element of the array shape *array: one for a packed
 * element, else its run, 0 for an
 * element of no slot.  The one rule that the spans admission derives, the
 * element price and the words an element step moves all read, so none of
 * them can disagree on an element's width.  spec/image keeps a run at most
 * SMLM_IMAGE_ELEMENT_WORDS.
 */
static inline uint32_t
smlm_element_slots(const smlm_shape_t *array)
{
	return (array->width > 0 ? 1 : array->slots);
}

/*
 * Word index of the reference bitmap of the shape of ID id: bit i is set
 * when slot 32 * index + i holds a reference.  A slot past the shape's
 * slots, an index past its bitmap and an ID the table does not hold give
 * clear bits, so every ID and index may be asked.
 */
uint32_t	smlm_code_shape_bitmap(const smlm_code_t *code,
    smlm_shape_id_t id, uint32_t index);

/*
 * How an object of a shape is laid out: the table shape that states it (for
 * a vector, the array it names) and that shape's ID, whether the shape is a
 * table shape, whether its kind is writable, and the layout: a bitmap
 * shape's payload of shape.slots words, or an element description, packed
 * (element_bits) or a run of slots, and whether the payload starts with a
 * count word.  Admission, the verifier and the object memory read objects
 * through this one description, so none of them can disagree on a layout.
 */
typedef struct smlm_description smlm_description_t;

struct smlm_description {
	smlm_shape_t	shape;
	smlm_shape_id_t	stated_by;
	bool		table;
	bool		element;
	bool		count_word;
	bool		writable;
	uint32_t	element_bits;
	uint32_t	slots;
};

/*
 * Fills *d with the description of shape id: a built-in byte or bit string,
 * or a shape of the table; false for the records of a scope and an ID past
 * the table.  Inline, as the object memory describes a shape on every
 * element access, from the table it took once from its code.
 */
static inline bool
smlm_shapes_describe(smlm_shapes_t table, smlm_shape_id_t id,
    smlm_description_t *d)
{
	smlm_image_shape_kind_info_t kind = { .writable = false };
	smlm_shape_t shape;
	smlm_shape_id_t stated_by = id;

	if (id.raw == SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING ||
	    id.raw == SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING) {
		*d = (smlm_description_t){ .element = true, .count_word = true,
		    .element_bits = id.raw ==
		    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING ? 8 : 1 };
		return (true);
	}
	if (!smlm_shapes_find(table, id, &shape))
		return (false);
	(void)smlm_image_shape_kind_lookup((uint8_t)shape.kind, &kind);
	/* Admission: a vector names an array shape of the table. */
	if (shape.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR) {
		stated_by = smlm_shape_id(shape.link);
		if (!smlm_shapes_find(table, stated_by, &shape))
			return (false);
	}
	*d = (smlm_description_t){
		.shape = shape,
		.stated_by = stated_by,
		.table = true,
		.element = shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY,
		.writable = kind.writable,
		.slots = shape.slots,
	};
	if (d->element) {
		d->element_bits = 8 * shape.width;
		/* A packed array, or one whose elements occupy no slot. */
		d->count_word = shape.width > 0 || shape.slots == 0;
	}
	return (true);
}

/* smlm_shapes_describe() in the shape table of code. */
static inline bool
smlm_code_describe(const smlm_code_t *code, smlm_shape_id_t id,
    smlm_description_t *d)
{
	return (smlm_shapes_describe(smlm_code_shapes(code), id, d));
}

/*
 * The payload size of an object of the element description d holding count
 * elements, the one size such an object has: a count word and the whole
 * words the packed elements fill, the count word alone where the elements
 * occupy no slot, or the slots of each element of a run.  False past the
 * element payload limit, or for a count above 2^31 - 1, which is no int.
 */
bool		smlm_element_size(const smlm_description_t *d, uint32_t count,
    uint32_t *size);

/*
 * Fills *function with function id and returns true, or returns false if
 * the code has no function id.
 */
bool		smlm_code_function(const smlm_code_t *code,
    smlm_function_id_t id, smlm_function_t *function);

/*
 * Fills *function with the function whose code holds pc and returns true,
 * or returns false when pc lies past the code.  The functions of admitted
 * code tile it in the order of their IDs, so a binary search of the
 * function table finds it: at most log2 of the functions plus one probes.
 */
bool		smlm_code_function_at(const smlm_code_t *code,
    smlm_code_units_t pc, smlm_function_t *function);

/*
 * Whether a step of op is plain: its price is fixed, it goes on to the
 * next instruction unless it faults, it takes no intake and it does not
 * resume (a step of it can leave a pending operation and continue at the
 * same PC, so it moves its own PC).  A collection point resumes, as the
 * opcode table requires of every row that is one, since the collection it
 * begins is such an operation.  Every row of the
 * generated table states each of these facts.  Every pricing kind of the
 * table is fixed (smlm_price() below), whose assertion stops the build when
 * a kind is added, so that this function, smlm_price() and admission's
 * derive_advances() learn whether a step of it is fixed.  A run is the plain
 * steps from an instruction start up to and including the first step that
 * is not plain, when that step's price is fixed.  Admission derives the
 * advances from this and the interpreter ends a paid run by it, so the two
 * cannot disagree on where a run ends.  Called with a constant op, it
 * folds to a constant.
 */
static inline bool
smlm_plain(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .flow = SMLM_ISA_FLOW_END };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.flow == SMLM_ISA_FLOW_SEQ && !info.intake &&
	    !info.resumes);
}

/*
 * Whether an instruction of the row info has an edge: a target that its
 * trailing unit names as a delta, where
 * it continues other than at the next instruction.  Admission checks that
 * each lands on an instruction start of its function, and the verifier
 * marks each as a place where no reservation reaches.
 */
static inline bool
smlm_branches(const smlm_isa_opcode_info_t *info)
{
	return (info->trailing == SMLM_ISA_TRAILING_S);
}

/*
 * The words that one step of the creation of the instruction whose
 * operands are *o is priced for, in code: for
 * a bitmap shape, the words of the object, header included, up to
 * SMLM_ISA_CREATION_CHUNK; for an array, which only an allocation of
 * computed length names, the whole chunk, whatever the length.  The shape
 * table is admitted and immutable, so the figure is one per PC.  An ID that names no shape of the table, which
 * admission refuses, gives a whole chunk, so a price never falls short of
 * the words a step writes.
 */
uint32_t	smlm_code_creation_words(const smlm_code_t *code,
    const smlm_operands_t *o);

/*
 * The words of one element of the shape that the element instruction whose
 * operands are *o names, in code:
 * smlm_element_slots() of its array shape.  An ID that names no array or
 * vector, which admission refuses, gives the element bound, so a price
 * never falls short of the words a step moves.
 */
uint32_t	smlm_code_element_words(const smlm_code_t *code,
    const smlm_operands_t *o);

/*
 * The slots from B that the allocation whose operands are *o reads, in
 * code, *o an admitted instruction of a row whose B is a payload, so its
 * trailing shape unit lies in the code: a bitmap shape's payload words, for
 * an allocation of fixed payload; for an array, the length slot and one
 * element, so one more than the element's slots.  Zero for a payload of no
 * words, whose B names no slot, and for an ID that names no shape, which
 * admission refuses.  It is the rule of the span that admission keeps in
 * the frame; the steps that create count their reads apart (tracker
 * creation_span_two_copies).
 */
uint32_t	smlm_code_creation_inputs(const smlm_code_t *code,
    const smlm_operands_t *o);

/*
 * The price of a step of op whose operands are *o, in code: the row's cost;
 * plus B for the kind that includes a count;
 * plus smlm_code_creation_words() for a creation; plus
 * smlm_code_element_words() for an element.  This is the one price
 * function: admission sums it into the advances, the per-step path charges
 * it and a fault inside a paid run gives back the advance less it, so no
 * two of them can price a step differently.  Every kind of spec/isa is
 * fixed, the opcode, the operands and the admitted shape table giving the
 * price; the assertion fails the build when a kind is added, so that this
 * function and smlm_plain() learn whether it is.  Admission keeps a count
 * at most MAXSTEP less the cost, spec/isa a creation's cost plus its
 * chunk and an element row's cost plus the element bound at most MAXSTEP,
 * and spec/image an element at most that bound, so the price is at most
 * MAXSTEP.  Called with a constant op, it folds to the cost, the cost plus
 * B, the creation call or the element call.
 * The seeded fault SMLM_ADMISSION_SEED_ROW_PRICE (test/CMakeLists.txt)
 * prices a creation step by the row's cost alone.
 */
static_assert(SMLM_ISA_PRICING_COUNT == 4,
    "smlm_price(), smlm_plain() and derive_advances() know the fixed "
    "kinds table, table_plus_count, creation and element only; a kind the "
    "state sets belongs to no run");

static inline uint32_t
smlm_price(const smlm_code_t *code, smlm_isa_opcode_t op,
    const smlm_operands_t *o)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	switch (info.pricing) {
	case SMLM_ISA_PRICING_TABLE:
		break;
	case SMLM_ISA_PRICING_TABLE_PLUS_COUNT:
		return ((uint32_t)info.cost + o->b);
	case SMLM_ISA_PRICING_CREATION:
#ifndef SMLM_ADMISSION_SEED_ROW_PRICE
		return ((uint32_t)info.cost + smlm_code_creation_words(code, o));
#else
		(void)code;
		break;
#endif
	case SMLM_ISA_PRICING_ELEMENT:
		return ((uint32_t)info.cost + smlm_code_element_words(code, o));
	}
	return ((uint32_t)info.cost);
}

#endif
