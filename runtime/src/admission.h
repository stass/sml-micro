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
#include "smlmicro.h"
#include "units.h"

/*
 * Admitted code: a role, a function table and a code section, with the
 * tables its instructions name.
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
	_Alignas(uint64_t) unsigned char	admission_only[32 +
	    10 * sizeof(void *)];
};

/*
 * The input of admission: the function table, the code section, the shape
 * section, the constant section, the root-map table, the quota section with
 * the header's count of process classes, and the schema section, each a run of
 * little-endian bytes at any address.  A shape section of no bytes holds no
 * shape, a constant section of no bytes no constant, a root-map table of no
 * bytes no map, a schema section of no bytes no message descriptor; a quota
 * section states the app's message limit always, and then the classes, if any;
 * settings says that it counts the app's settings too.
 * With them comes the storage the caller lends for the constant section's
 * start map, start_words words of it, lent as the storage of admitted code is:
 * admission writes it once the constants have passed, and admitted code reads
 * it from then on.
 * Beside them comes the table of kinds that the image is judged against,
 * kind_count entries at kinds, and storage, lent the same way, for the kind of
 * each need of a class, need_room of them at needs.
 */
typedef struct smlm_sections smlm_sections_t;

struct smlm_sections {
	const uint8_t	*table;
	const uint8_t	*code;
	const uint8_t	*shapes;
	const uint8_t	*constants;
	const uint8_t	*root_maps;
	const uint8_t	*quotas;
	const uint8_t	*schemas;
	size_t		 table_bytes;
	size_t		 code_bytes;
	size_t		 shapes_bytes;
	size_t		 constants_bytes;
	size_t		 root_maps_bytes;
	size_t		 quotas_bytes;
	size_t		 schemas_bytes;
	uint32_t	 class_count;
	bool		 settings;
	uint32_t	*starts;
	size_t		 start_words;
	const smlm_kind_t	*kinds;
	const smlm_kind_t	**needs;
	uint32_t	 kind_count;
	uint32_t	 need_room;
};

/*
 * The sections admission reads, taken from an accepted image: every
 * reader of an image hands admission the same seven, with what the header says
 * of the quota section.  The start map and the needs are
 * the caller's to lend, and the kinds the caller's to state: none is there.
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
	const smlm_container_section_t quotas = smlm_container_section(image,
	    SMLM_IMAGE_SECTION_KIND_NEEDS_QUOTAS_AND_PROCESS_CLASSES);
	const smlm_container_section_t schemas = smlm_container_section(image,
	    SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS);

	return ((smlm_sections_t){ .table = table.bytes, .code = code.bytes,
	    .shapes = shapes.bytes, .constants = constants.bytes,
	    .root_maps = root_maps.bytes, .table_bytes = table.size,
	    .code_bytes = code.size, .shapes_bytes = shapes.size,
	    .constants_bytes = constants.size,
	    .root_maps_bytes = root_maps.size, .quotas = quotas.bytes,
	    .quotas_bytes = quotas.size, .schemas = schemas.bytes,
	    .schemas_bytes = schemas.size,
	    .class_count = image->process_classes,
	    .settings = image->settings });
}

/*
 * The constant section of admitted code: its bytes, a whole number of
 * words, each object complete under an admissible shape, and its start map,
 * one bit per word, bit i of word i / 32, set exactly at the header of each
 * object.  A section of no words has no map.  Readers take it from
 * smlm_code_constants() and no function takes one as input, so a view
 * written from other bytes reaches no reader that trusts it.
 */
typedef struct smlm_constants smlm_constants_t;

struct smlm_constants {
	const uint8_t	*bytes;
	const uint32_t	*starts;
	uint32_t	 words;
};

/*
 * The message descriptors of admitted code: its schema section of words
 * words, whose head, count records and tables have passed admission
 * (schemas.h) under limit, the message limit of the app in bytes; no bytes
 * and no descriptor where the image has none.  Like the constants, it comes
 * from admitted code alone, by smlm_code_messages(), and no function takes
 * one as input.
 */
typedef struct smlm_messages smlm_messages_t;

struct smlm_messages {
	const uint8_t	*section;
	uint32_t	 words;
	uint32_t	 count;
	uint32_t	 limit;
};

typedef enum smlm_admission_outcome {
	/* The code is admitted; *code points to it. */
	SMLM_ADMITTED = 1,
	/* The code is refused; *refusal names the rule and its place. */
	SMLM_REFUSED,
	/*
	 * The scratch memory is smaller than smlm_admission_scratch_bytes asks
	 * for, or not aligned as it says.  This is an error of the call, not a
	 * verdict on the code: of the sections only the function table was
	 * read, and *refusal is not written.  So is a function table that
	 * changed during the call, when a function read again is none of those
	 * that the scratch was measured for; more was read and written then.
	 */
	SMLM_SCRATCH_TOO_SMALL,
	/*
	 * The storage lent for the start map has fewer words than
	 * smlm_admission_start_words asks for, or words but no address; as
	 * above, only the function table was read, and nothing was written.
	 */
	SMLM_STARTS_TOO_SMALL,
	/*
	 * The storage lent for the kinds of the needs has room for fewer than
	 * the image has, whose kinds are all known.  Nothing was written.
	 */
	SMLM_NEEDS_TOO_SMALL,
} smlm_admission_outcome_t;

/*
 * A refusal names a rule and the place the rule is about, and the kind of
 * rule fixes the kind of place: a rule on the form of the sections names
 * a function only where it concerns one; a shape rule names a shape only
 * where it concerns one, by its shape ID; a constant rule names the byte
 * offset of a constant's header in the section, except the rule on the
 * section's size; a root-map rule names the index of an entry of the table,
 * except the rule on the table's size; a quota rule names a process
 * class, or an entry of the table of restarts or of needs, by its index
 * where it is on one; a schema rule names a message
 * descriptor by its number and a word by its index in the section, each only
 * where it concerns one; and a class rule
 * always names one; an instruction rule names the
 * function and the PC of the
 * instruction, the place of its opcode, counted from the start of the code
 * section.
 */
typedef enum smlm_refusal_kind {
	SMLM_REFUSAL_FORM = 1,
	SMLM_REFUSAL_INSTRUCTION,
	SMLM_REFUSAL_SHAPE,
	SMLM_REFUSAL_CONSTANT,
	SMLM_REFUSAL_ROOT_MAP,
	SMLM_REFUSAL_QUOTA,
	SMLM_REFUSAL_CLASS,
	SMLM_REFUSAL_SCHEMA,
	SMLM_REFUSAL_ENDPOINT,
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
		/* kind SMLM_REFUSAL_QUOTA */
		struct {
			smlm_image_quota_rule_t rule;
			bool			 names_class;
			uint32_t		 class_index;
			bool			 names_restart;
			uint32_t		 restart_index;
			bool			 names_need;
			uint32_t		 need_index;
		} quota;
		/* kind SMLM_REFUSAL_CLASS */
		struct {
			smlm_isa_class_rule_t	 rule;
			uint32_t		 class_index;
		} class;
		/* kind SMLM_REFUSAL_ENDPOINT */
		struct {
			smlm_image_endpoint_rule_t rule;
			uint32_t		 class_index;
		} endpoint;
		/* kind SMLM_REFUSAL_SCHEMA */
		struct {
			smlm_image_schema_rule_t rule;
			bool			 names_descriptor;
			bool			 names_word;
			uint32_t		 descriptor;
			uint32_t		 word;
		} schema;
	};
};

/*
 * A process class as its entry of the class table states it: the function
 * its processes start at; the bytes of the stack, the heap space and the
 * scratch of each; start, the processes that start with the app, and slots, the
 * blocks reserved, equal for a started class, and start 0 for a spawned one;
 * memory, an smlm_image_process_memory_t once the table's rules have passed;
 * and needs, the devices its process is handed, which are its argument words.
 */
typedef struct smlm_class smlm_class_t;

struct smlm_class {
	uint32_t	entry;
	uint32_t	stack_bytes;
	uint32_t	heap_space_bytes;
	uint32_t	scratch_bytes;
	uint32_t	start;
	uint32_t	slots;
	uint32_t	memory;
	/* One more than the descriptor's number, or zero without a mailbox. */
	uint32_t	mailbox;
	uint32_t	mailbox_bytes;
	/* Registration slots of a process, a marker of the ring for each. */
	uint32_t	registrations;
	uint32_t	needs;
};

/*
 * What follows an end of the processes of a class that restarts, as its entry
 * of the table of restarts states it: an smlm_image_fault_policy_t and an
 * smlm_image_exit_policy_t once the section's rules have passed, at most
 * limit restarts of a slot in window_ms milliseconds of its time alive.  The
 * entries ascend by class, and a class without one stops.
 */
typedef struct smlm_restart smlm_restart_t;

struct smlm_restart {
	uint32_t	class_index;
	uint32_t	on_fault;
	uint32_t	on_exit;
	uint32_t	limit;
	uint32_t	window_ms;
};

/*
 * A device that a class's process is handed, or a setting of the app, as its
 * entry of the table of needs states it: the identification of the device's
 * kind, the name of the field that holds it or the setting's key, name_bytes
 * bytes at name, and the request, request_bytes bytes
 * at request, of none where the need carries none.  All lie in the section.  The
 * name is an image's bytes: no text until a sink escapes it.
 */
typedef struct smlm_need smlm_need_t;

struct smlm_need {
	const uint8_t	*kind;
	const uint8_t	*name;
	const uint8_t	*request;
	uint32_t	 name_bytes;
	uint32_t	 request_bytes;
};

/*
 * What a request asks for: an entry of the board's table, by the asked_bytes
 * bytes of its name at asked; value_count values, each a number of
 * SMLM_IMAGE_REQUEST_VALUE_SIZE bytes, from values on, or the length of a string
 * of bytes; the strings_bytes bytes of those strings, at strings; and an end
 * policy.  Whoever takes the strings reads their lengths again, so each is held to
 * what is left of strings_bytes.
 */
typedef struct smlm_request smlm_request_t;

struct smlm_request {
	const uint8_t	*strings;
	const uint8_t	*values;
	const uint8_t	*asked;
	uint32_t	 value_count;
	uint32_t	 end_policy;
	uint32_t	 asked_bytes;
	uint32_t	 strings_bytes;
};

/*
 * The message limit of an app in bytes, the entries of its restarts and of its
 * needs, how many of these, the last, are settings, and the bytes of the names
 * of the needs and of their requests.
 */
typedef struct smlm_app_figures smlm_app_figures_t;

struct smlm_app_figures {
	uint32_t	message_limit;
	uint32_t	restart_count;
	uint32_t	need_count;
	uint32_t	setting_count;
	uint32_t	names_bytes;
	uint32_t	requests_bytes;
};

/*
 * The rules on the quota section that need nothing but the section and the
 * count of classes, by rank, one on a class, a restart or a need at the least
 * that breaks it: a load judges them before it reserves anything, and smlm_admit()
 * before every other rule, those on the schema section among them.
 * Returns true with *app the figures of the app as a whole, the ones that were
 * judged: what derives the figures of a message descriptor from the limit, or
 * reads the tables of restarts and needs by their counts, takes them from here
 * and does not read the image for them again, whose bytes a host may have
 * changed.  A need whose kind the sections' table of kinds lacks is refused.
 * Returns false with *refusal set to the first broken.
 */
bool		smlm_quotas_stated(const smlm_sections_t *sections,
    smlm_app_figures_t *app, smlm_refusal_t *refusal);

/*
 * The rules of those on the needs, which come last, by the counts of *app: a
 * need that these count is judged whatever the bytes of its class say by now.
 */
bool		smlm_needs_stated(const smlm_sections_t *sections,
    const smlm_app_figures_t *app, smlm_refusal_t *refusal);

/*
 * The needs of the classes, which stand ahead of the settings.  They alone are
 * argument words of a process, and an instruction names one of them.
 */
static inline uint32_t
smlm_class_needs(const smlm_app_figures_t *app)
{
	return (app->need_count - app->setting_count);
}

/* The class at index, below the count of a table that passed those rules. */
smlm_class_t	smlm_class_at(const smlm_sections_t *sections,
    uint32_t index);

/* The restart at index, below the count that those rules passed. */
smlm_restart_t	smlm_restart_at(const smlm_sections_t *sections,
    uint32_t index);

/*
 * The need at index, below app->need_count, where app is what those rules
 * judged.  The name lies in the section whatever its entry says by now.
 */
smlm_need_t	smlm_need_at(const smlm_sections_t *sections,
    const smlm_app_figures_t *app, uint32_t index);

/*
 * The request that need carries; false for one that is not its header, its
 * values, its name and its strings, and for a need without one.
 */
bool		smlm_request_of(const smlm_need_t *need, smlm_request_t *out);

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
 * The bytes of scratch memory that admission of the sections needs: one bit for
 * each byte of the longest function, at most 2 MiB, which the function table
 * gives; and at least a fixed amount, aligned for a pointer, where the schema
 * section has bytes.  Sections whose code or function table admission refuses
 * by its form need none for their functions.  Reads the function table, and no
 * other byte of the sections.
 */
size_t		smlm_admission_scratch_bytes(const smlm_sections_t *sections);

/*
 * The words of the start map that admission of a constant section of
 * constants_bytes bytes needs: one bit for each whole word, and none for a
 * section larger than any constant section may be.
 */
size_t		smlm_admission_start_words(size_t constants_bytes);

/*
 * Admits the sections in the role.  Returns SMLM_ADMITTED with *code set to
 * the admitted code, written into *storage; SMLM_REFUSED with *refusal set to
 * the first rule the input breaks: the rules on the quota section by rank, one
 * on a class at the least class that breaks it, then the rules on form by
 * rank, then the shape rules by rank, each at the least shape ID that breaks
 * it, then the constant rules of admission by rank, each at the least offset
 * that breaks it, then the first schema rule that a forward pass over the
 * schema section finds broken, then the functions in table order, the first
 * pass before the second, the lowest PC and the instruction rule of lowest
 * rank, then the root-map rules by rank, then the classes in table order, each
 * by the class rule of lowest rank; or SMLM_SCRATCH_TOO_SMALL or
 * SMLM_STARTS_TOO_SMALL, in that order, or SMLM_NEEDS_TOO_SMALL once the quota
 * section has passed.  Admission writes the kinds of the needs into the
 * sections' needs and the start map of the constant section into their starts.
 * Nothing else is written, and a refusal leaves *storage alone and those two
 * as they were or filled, for no one to read.
 */
smlm_admission_outcome_t smlm_admit(smlm_isa_role_t role,
    const smlm_sections_t *sections, void *scratch, size_t scratch_bytes,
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
 * The bytes of the code section, for the interpreter, which reads an
 * instruction from them with the readers of load.h only where admission
 * found one.
 */
const uint8_t	*smlm_code_bytes(const smlm_code_t *code);

uint32_t	smlm_code_function_count(const smlm_code_t *code);

/*
 * The function table of the code, for the interpreter, which reads a
 * callee's word with smlm_function_word_at (load.h) after testing the ID
 * against the count.  The table borrows the bytes of the section, as the
 * code does.
 */
smlm_function_table_t smlm_code_functions(const smlm_code_t *code);

/* The constant section of the code and its start map. */
smlm_constants_t smlm_code_constants(const smlm_code_t *code);

/* The message descriptors of the code, with the limit they were judged under. */
smlm_messages_t smlm_code_messages(const smlm_code_t *code);

/*
 * The figures of the messages of a descriptor: the slots of one, the most
 * words of objects a decode creates and the most bytes one that a send of the
 * app admits encodes to, which the message limit cuts.  Returns false, with
 * *out unchanged, for a number that is no descriptor's.
 */
typedef struct smlm_message_figures smlm_message_figures_t;

struct smlm_message_figures {
	uint32_t	slots;
	uint32_t	words;
	uint32_t	largest;
};

bool		smlm_code_message(const smlm_code_t *code, uint32_t descriptor,
    smlm_message_figures_t *out);

/* The message limit that admission read, to which every walk is held. */
uint32_t	smlm_code_message_limit(const smlm_code_t *code);

/*
 * The kind of need number need of the image, and the fuel units of operation
 * number operation of it, for the two numbers that an instruction of code
 * names: admission has found both.
 */
const smlm_kind_t *smlm_code_need_kind(const smlm_code_t *code, uint32_t need);
uint32_t	smlm_code_operation_units(const smlm_code_t *code,
    uint32_t need, uint32_t operation);

/*
 * Whether class c has no mailbox at all, or one of a descriptor of code whose
 * ring holds the largest record.
 */
bool		smlm_mailbox_fits(const smlm_class_t *c, const smlm_code_t *code);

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
 * Fills *shape with the shape of ID id of the table of code and returns
 * true, or returns false when the table holds no such shape: a built-in
 * shape, which no table holds, or an ID past the table.
 */
bool		smlm_code_shape(const smlm_code_t *code, smlm_shape_id_t id,
    smlm_shape_t *shape);

/* The form of the elements of the array shape *array. */
static inline smlm_element_form_t
smlm_element_form(const smlm_shape_t *array)
{
	return ((smlm_element_form_t){ .width = array->width,
	    .slots = array->slots });
}

/*
 * The slots of one element of form: one for a packed element, else its run, 0
 * for an element of no slot.  The one rule that the spans admission derives,
 * the element price and the words an element step moves all read, so none of
 * them can disagree on an element's width.  spec/image keeps a run at most
 * SMLM_IMAGE_ELEMENT_WORDS.
 */
static inline uint32_t
smlm_form_slots(smlm_element_form_t form)
{
	return (form.width > 0 ? 1 : form.slots);
}

/* smlm_form_slots() of an element of the array shape *array. */
static inline uint32_t
smlm_element_slots(const smlm_shape_t *array)
{
	return (smlm_form_slots(smlm_element_form(array)));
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
 * Fills *d with the description of shape id of code: a built-in byte or bit
 * string, or a shape of its table; false for the records of a scope and an
 * ID past the table.
 */
bool		smlm_code_describe(const smlm_code_t *code, smlm_shape_id_t id,
    smlm_description_t *d);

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
 * Whether a process may start at function id of the code on a stack of
 * stack_words words, with argument_words words of arguments: fills *entry with
 * the function, or
 * returns false with *rule the class rule of lowest rank it breaks.  The
 * one judge of those rules, for a class in an image and for a start.
 */
bool		smlm_class_starts(const smlm_code_t *code, smlm_function_id_t id,
    smlm_words_t stack_words, uint32_t argument_words,
    smlm_function_t *entry, smlm_isa_class_rule_t *rule);

/*
 * Fills *function with the function whose code holds pc and returns true,
 * or returns false when pc lies past the code.  The functions of admitted
 * code tile it in the order of their IDs, so a binary search of the
 * function table finds it: at most log2 of the functions plus one probes.
 */
bool		smlm_code_function_at(const smlm_code_t *code,
    smlm_code_units_t pc, smlm_function_t *function);

/*
 * The slots an operand of this role spans: the more it reads or writes.  For
 * the value of a field step they are also the payload words that it moves, so
 * the words admission judged are the words the step moves.
 */
static inline uint32_t
smlm_operand_span(const smlm_isa_operand_info_t *info)
{
	return (info->reads > info->writes ? info->reads : info->writes);
}

/*
 * The form of the elements that the row states: such a row takes only arrays
 * and vectors of that element.  It is of no width and no slot for a row that
 * states none, as smlm_states_element() tells.
 */
static inline smlm_element_form_t
smlm_stated_element(const smlm_isa_opcode_info_t *row)
{
	smlm_isa_element_form_info_t form = { .width = 0 };

	/* Every member of the enumeration has its row. */
	(void)smlm_isa_element_form_lookup(row->stated_element, &form);
	return ((smlm_element_form_t){ .width = form.width,
	    .slots = form.words });
}

static inline bool
smlm_states_element(const smlm_isa_opcode_info_t *row)
{
	return (row->stated_element != SMLM_ISA_ELEMENT_FORM_UNSTATED);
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

/* The cost in the row of op.  With a constant op it folds to a constant. */
[[gnu::always_inline]] static inline uint32_t
smlm_row_cost(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return ((uint32_t)info.cost);
}

/*
 * Whether the price of op is smlm_row_cost() whatever its operands, so that
 * it is known before they are read.  With a constant op it folds to a
 * constant.  The seeded fault SMLM_ADMISSION_SEED_COUNT_IGNORED says so of
 * the kind that includes a count.
 */
[[gnu::always_inline]] static inline bool
smlm_price_ignores_operands(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .pricing = SMLM_ISA_PRICING_ELEMENT };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
#ifdef SMLM_ADMISSION_SEED_COUNT_IGNORED
	if (info.pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT)
		return (true);
#endif
	return (info.pricing == SMLM_ISA_PRICING_TABLE ||
	    info.pricing == SMLM_ISA_PRICING_MESSAGE);
}

/*
 * The price of a step of op whose operands are *o: the row's cost; plus B for
 * the kind that includes a count; plus words, for the kinds whose caller reads
 * a figure from the admitted tables: the words that the step of a creation
 * writes (smlm_code_creation_words()), or those that an element spans
 * (smlm_code_element_words()).  This is the one price function, but for a
 * receive, whose price the state of the ring sets.  The opcode, the operands
 * and the admitted tables give the price of every other kind, so it is one
 * figure per PC.  Admission keeps a count at most MAXSTEP less the cost,
 * spec/isa a creation's cost plus its chunk and an element row's cost plus the
 * element bound at most MAXSTEP, and spec/image an element at most that bound,
 * so the price is at most MAXSTEP.  Called with a constant op, it folds to the
 * cost, the cost plus B or the cost plus words.  It and the functions of a
 * price below are always inlined: in a loop that holds every step the compiler
 * otherwise calls them, and each step then looks its row up at run time.
 * The seeded fault SMLM_ADMISSION_SEED_ROW_PRICE (test/CMakeLists.txt)
 * prices a creation step by the row's cost alone.
 */
[[gnu::always_inline]] static inline uint32_t
smlm_price_with(smlm_isa_opcode_t op, const smlm_operands_t *o,
    uint32_t words)
{
	smlm_isa_opcode_info_t info = { .cost = 0 };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	switch (info.pricing) {
	case SMLM_ISA_PRICING_TABLE:
	/* A step of a walk pays for the most units that it may do. */
	case SMLM_ISA_PRICING_MESSAGE:
	/* The same, where a record is there to decode. */
	case SMLM_ISA_PRICING_RECORD:
		break;
	case SMLM_ISA_PRICING_TABLE_PLUS_COUNT:
		return ((uint32_t)info.cost + o->b);
	case SMLM_ISA_PRICING_CREATION:
#ifdef SMLM_ADMISSION_SEED_ROW_PRICE
		break;
#endif
	case SMLM_ISA_PRICING_ELEMENT:
	/* words is then the units that the kind states for the operation. */
	case SMLM_ISA_PRICING_OPERATION:
		return ((uint32_t)info.cost + words);
	}
	return ((uint32_t)info.cost);
}

/* How op is priced; with a constant op it folds to a constant. */
[[gnu::always_inline]] static inline smlm_isa_pricing_t
smlm_pricing(smlm_isa_opcode_t op)
{
	smlm_isa_opcode_info_t info = { .pricing = SMLM_ISA_PRICING_TABLE };

	(void)smlm_isa_opcode_lookup((uint8_t)op, &info);
	return (info.pricing);
}

/*
 * smlm_price_with() the words that the tables of code give.  The units of an
 * operation are not among them: the step of a call on a device adds them to the
 * row's cost out of line.
 */
[[gnu::always_inline]] static inline uint32_t
smlm_price(const smlm_code_t *code, smlm_isa_opcode_t op,
    const smlm_operands_t *o)
{
	uint32_t words = 0;

	if (smlm_pricing(op) == SMLM_ISA_PRICING_CREATION)
		words = smlm_code_creation_words(code, o);
	else if (smlm_pricing(op) == SMLM_ISA_PRICING_ELEMENT)
		words = smlm_code_element_words(code, o);
	return (smlm_price_with(op, o, words));
}

#endif
