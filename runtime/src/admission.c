/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Admission of code: the checked decoder.  The rules, their order
 * and the place each refusal names are those of spec/isa (`reason`, ranked)
 * and spec/image (`form_rule`, ranked), whose generated tables this file
 * reads.
 *
 * The input is untrusted. Admission first judges the form of the two
 * sections from their byte counts and the entries of the function table,
 * then the shape section by the shape rules of spec/image (`shape_rule`,
 * ranked; shapes_admitted), then the constant section by the constant rules
 * that admission runs (`constant_rule`, ranked; constants_admitted), then
 * the schema section (schemas.c), whose tables name shapes and constants, then
 * admits the functions in the order of the
 * table, each with its own code and its own frame, in two passes. The first
 * walks the function's bytes in order, ignoring control flow, decodes one
 * instruction after another and marks each start in the instruction-start
 * map, which holds one function at a time; the second checks every branch
 * target against that map, and the end of the code. Last come the root-map
 * table's rules (`root_map_rule`, ranked; root_maps_admitted). The refusal is the first rule broken in that
 * order: the first
 * function, then the first pass, then the lowest PC, and at one PC the rule
 * of lowest rank. At one PC every rule is judged and the one of least rank
 * is kept, so the order at a PC is the generated one.
 *
 * Once the constants have passed, admission derives their start map
 * (derive_starts), by which a schema's singleton is told from other words.
 *
 * Every field position, width, length, opcode, operand role, flow and bound
 * comes from the generated tables; an instruction and a function word are
 * read through the readers of load.h, so the sections may lie at any address.
 */

#define SMLM_ADMISSION

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "codec_table.h"
#include "devices.h"
#include "load.h"
#include "schemas.h"
#include "shape_table.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * Admitted code. Its counts were judged by the rules on form and shapes, so
 * the count of functions (up to 65,536, one more than a function ID) and the
 * count of code bytes (up to 2^24) both fit in 32 bits. The role is one of the
 * two. The shape table is shape_count entries after the head of the shape
 * section, then bitmap_words words of bitmaps (held at UINT32_MAX;
 * shapes_admitted).  The constant section is constant_words words (below
 * 2^29, its size judged first) and starts its start map, lent by the
 * caller of smlm_admit for as long as the code is used, NULL when the
 * section has no word.  The root-map table is root_map_count entries whose
 * keys ascend.
 */
struct smlm_code {
	smlm_function_table_t	 functions;
	const uint8_t		*code;
	const uint8_t		*shapes;
	const uint8_t		*constants;
	const uint32_t		*starts;	/* NULL: no constant */
	const uint8_t		*root_maps;
	const uint8_t		*schemas;
	const smlm_kind_t	*const *needs;	/* of the classes, the kinds */
	uint32_t		 need_count;
	uint32_t		 schema_words;
	uint32_t		 message_limit;
	uint32_t		 constant_words;
	uint32_t		 root_map_count;
	uint32_t		 shape_count;
	uint32_t		 bitmap_words;
	uint32_t		 bytes;
	smlm_isa_role_t		 role;
};

_Static_assert(sizeof(smlm_code_t) <= sizeof(smlm_code_storage_t),
    "smlm_code_storage_t is too small for admitted code");
_Static_assert(_Alignof(smlm_code_t) <= _Alignof(smlm_code_storage_t),
    "smlm_code_storage_t is too weakly aligned for admitted code");
_Static_assert(SMLM_IMAGE_MAX_CODE_BYTES <= UINT32_MAX &&
    SMLM_IMAGE_MAX_FUNCTIONS <= UINT32_MAX,
    "the counts of admitted code are held in 32 bits");

/*
 * No rule broken at an instruction.  The value of a rule is its rank,
 * since tools/gen keys the generated enumeration by spec/isa's rank, and
 * spec/isa ranks rules from 1, so no rule has the value 0.
 */
#define	NO_BREACH	((smlm_isa_reason_t)0)

/* No shape rule broken: spec/image ranks the shape rules from 1. */
#define	NO_SHAPE_BREACH	((smlm_image_shape_rule_t)0)

/*
 * No constant rule broken: the value of a constant rule is its rank, and
 * ranks start at 1.
 */
#define	NO_CONSTANT_BREACH	((smlm_image_constant_rule_t)0)

/*
 * What the rules ask of a row of the opcode table: columns of the row, named as
 * they are there, and three facts derived from it, the top of the range of its
 * immediate (immediate_high()), whether it branches and whether it takes a
 * one-word element.  A rule that asks for another column adds it here and in
 * decode().  A copy of the whole row would be code for each opcode, where these
 * are small constant tables.
 */
typedef struct smlm_row smlm_row_t;

struct smlm_row {
	smlm_isa_trailing_t	 trailing;
	smlm_isa_operand_t	 a;
	smlm_isa_operand_t	 b;
	smlm_isa_flow_t		 flow;
	uint32_t		 low;
	uint32_t		 high;
	uint32_t		 accepts;
	uint32_t		 length;
	bool			 test_only;
	bool			 branches;
	bool			 states_element;
	smlm_element_form_t	 element;
};

/*
 * An instruction as the passes decode it: its row, whose length is the bytes it
 * takes; its operands; its trailing unit, 0 without one; and the byte after the
 * unit, 0 for a kind without it: a field's word index, the slot of an element's
 * index or the number of an operation on a device.
 */
typedef struct smlm_decoded smlm_decoded_t;

struct smlm_decoded {
	smlm_row_t		 row;
	smlm_operands_t		 o;
	uint32_t		 unit;
	uint32_t		 after;
};

static bool	classes_admitted(const smlm_sections_t *sections,
    const smlm_code_t *code, smlm_refusal_t *refusal);
static bool	class_breaks(const smlm_class_t *c,
    smlm_image_quota_rule_t rule);
static smlm_image_constant_rule_t constant_breach(const smlm_code_t *code,
    uint32_t at, uint32_t *next);
static bool	section_breaks(const smlm_sections_t *sections,
    const smlm_app_figures_t *app, smlm_image_quota_rule_t rule);
static const uint8_t *settings_entry(const smlm_sections_t *sections,
    const smlm_app_figures_t *app);
static bool	restart_breaks(const smlm_sections_t *sections, uint32_t index,
    const smlm_restart_t *r, smlm_image_quota_rule_t rule);
static bool	size_stated(const smlm_sections_t *sections,
    smlm_app_figures_t *app);
static uint32_t	name_end(const smlm_sections_t *sections,
    const smlm_app_figures_t *app, uint32_t index);
static bool	mailboxes_admitted(const smlm_sections_t *sections,
    const smlm_code_t *code, smlm_refusal_t *refusal);
static uint32_t	constant_word(const smlm_code_t *code, uint32_t at);
static bool	constants_admitted(const smlm_sections_t *sections,
    smlm_code_t *code, smlm_refusal_t *refusal);
static void	derive_starts(const smlm_code_t *code, uint32_t *starts);
static uint32_t	root_map_key(const smlm_code_t *code, uint32_t entry);
static bool	root_maps_admitted(const smlm_sections_t *sections,
    smlm_code_t *code, smlm_refusal_t *refusal);
static void	refuse_constant(smlm_refusal_t *refusal,
    smlm_image_constant_rule_t rule, bool names_constant, uint32_t offset);
static bool	branch_lands(const smlm_function_t *function,
    const uint8_t *map, uint32_t pc, const smlm_decoded_t *decoded);
static void	breach(smlm_isa_reason_t *least, smlm_isa_reason_t rule);
static bool	decode(const smlm_code_t *code, uint32_t pc, uint32_t end,
    smlm_decoded_t *decoded, smlm_isa_reason_t *rule);
static bool	entry_tiles(uint32_t id, uint32_t entry, uint32_t previous,
    uint32_t bytes);
static bool	falls_through(const smlm_decoded_t *decoded);
static void	field_breach(smlm_isa_reason_t *least,
    const smlm_row_t *row, smlm_isa_operand_t use, uint32_t v,
    uint32_t count, uint32_t last_slot);
static bool	first_pass(const smlm_code_t *code,
    const smlm_function_t *function, uint8_t *map, uint32_t *pc,
    smlm_isa_reason_t *rule);
static bool	form_admitted(smlm_isa_role_t role,
    const smlm_sections_t *sections, smlm_code_t *code, uint32_t *longest,
    smlm_refusal_t *refusal);
static void	function_of(const smlm_code_t *code, uint32_t id,
    smlm_function_t *function);
static uint32_t	immediate_high(const smlm_isa_opcode_info_t *opcode);
static size_t	map_at(const smlm_function_t *function, uint32_t pc);
static size_t	map_bytes_of(uint32_t code_bytes);
static void	map_clear(uint8_t *map, size_t bytes);
static bool	map_has(const uint8_t *map, size_t at);
static void	map_set(uint8_t *map, size_t at);
static smlm_isa_reason_t operand_breach(const smlm_code_t *code,
    const smlm_decoded_t *decoded, uint32_t last_slot);
static void	refuse_form(smlm_refusal_t *refusal,
    smlm_image_form_rule_t rule, bool names_function,
    smlm_function_id_t function);
static void	refuse_instruction(smlm_refusal_t *refusal,
    smlm_isa_reason_t rule, smlm_function_id_t function,
    smlm_code_units_t pc);
static void	refuse_shape(smlm_refusal_t *refusal,
    smlm_image_shape_rule_t rule, bool names_shape, smlm_shape_id_t shape);
static smlm_image_shape_rule_t shape_breach(const smlm_code_t *code,
    uint32_t x);
static void	shape_operand_breach(smlm_isa_reason_t *least,
    const smlm_code_t *code, const smlm_decoded_t *decoded,
    uint32_t last_slot);
static void	message_operand_breach(smlm_isa_reason_t *least,
    const smlm_code_t *code, const smlm_decoded_t *decoded,
    uint32_t last_slot);
static bool	needs_identified(const smlm_sections_t *sections,
    const smlm_app_figures_t *app, smlm_code_t *code,
    smlm_refusal_t *refusal);
static void	operation_breach(smlm_isa_reason_t *least,
    const smlm_code_t *code, const smlm_decoded_t *decoded,
    uint32_t last_slot);
static void	refuse_need(smlm_refusal_t *refusal,
    smlm_image_quota_rule_t rule, uint32_t index);
static bool	shapes_admitted(const smlm_sections_t *sections,
    smlm_code_t *code, smlm_refusal_t *refusal);
static uint32_t	request_end(const smlm_sections_t *sections,
    const smlm_app_figures_t *app, uint32_t index);
static size_t	scratch_need(uint32_t longest, size_t schemas_bytes);
static bool	second_pass(const smlm_code_t *code,
    const smlm_function_t *function, const uint8_t *map, uint32_t *pc,
    smlm_isa_reason_t *rule);
static const smlm_code_t *store(smlm_code_storage_t *storage,
    const smlm_code_t *code);

size_t
smlm_admission_scratch_bytes(const smlm_sections_t *sections)
{
	smlm_refusal_t refusal;
	smlm_code_t code;
	uint32_t longest;

	(void)form_admitted(SMLM_ISA_ROLE_APP, sections, &code, &longest,
	    &refusal);
	return (scratch_need(longest, sections->schemas_bytes));
}

/*
 * The scratch memory of sections whose longest function has longest bytes: the
 * passes over the schemas and over the functions use it one after the other.
 */
static size_t
scratch_need(uint32_t longest, size_t schemas_bytes)
{
	const size_t map = map_bytes_of(longest);

	if (schemas_bytes > 0 && map < SMLM_SCHEMAS_SCRATCH_BYTES)
		return (SMLM_SCHEMAS_SCRATCH_BYTES);
	return (map);
}

smlm_admission_outcome_t
smlm_admit(smlm_isa_role_t role, const smlm_sections_t *sections, void *scratch,
    size_t scratch_bytes, smlm_code_storage_t *storage,
    const smlm_code_t **code, smlm_refusal_t *refusal)
{
	smlm_refusal_t form_refusal;
	smlm_function_t function;
	smlm_code_t candidate;
	smlm_isa_reason_t rule;
	uint8_t *map;
	smlm_app_figures_t app;
	uint32_t id, longest, pc;
	bool formed;

	/*
	 * The errors of the call come before any refusal.  The need of the
	 * scratch is known once the function table has been read, which the
	 * rules on form do; what they say is answered in its turn below.
	 */
	formed = form_admitted(role, sections, &candidate, &longest,
	    &form_refusal);
	if (scratch_bytes < scratch_need(longest, sections->schemas_bytes) ||
	    (sections->schemas_bytes > 0 &&
	    (uintptr_t)scratch % alignof(void *) != 0))
		return (SMLM_SCRATCH_TOO_SMALL);
	if (sections->start_words <
	    smlm_admission_start_words(sections->constants_bytes) ||
	    (sections->start_words > 0 && sections->starts == NULL))
		return (SMLM_STARTS_TOO_SMALL);

	if (!smlm_quotas_stated(sections, &app, refusal))
		return (SMLM_REFUSED);
	if (sections->need_room < smlm_class_needs(&app))
		return (SMLM_NEEDS_TOO_SMALL);
	if (!formed) {
		*refusal = form_refusal;
		return (SMLM_REFUSED);
	}
	if (!shapes_admitted(sections, &candidate, refusal) ||
	    !constants_admitted(sections, &candidate, refusal) ||
	    !needs_identified(sections, &app, &candidate, refusal))
		return (SMLM_REFUSED);
	if (candidate.constant_words > 0) {
		derive_starts(&candidate, sections->starts);
		candidate.starts = sections->starts;
	}
	/* The pass is done with the scratch before the functions use it. */
	if (!smlm_schemas_admitted(&candidate, sections->schemas,
	    sections->schemas_bytes, app.message_limit, scratch, refusal))
		return (SMLM_REFUSED);
	candidate.schemas = sections->schemas;
	candidate.schema_words = (uint32_t)(sections->schemas_bytes /
	    SMLM_IMAGE_WORD_BYTES);
	candidate.message_limit = app.message_limit;

	map = scratch;
	for (id = 0; id < candidate.functions.count; id++) {
		function_of(&candidate, id, &function);
		/*
		 * The form was judged by an earlier read of the table.  A
		 * function that it did not measure has no room in the map, or
		 * lies outside the code.
		 */
		if (function.end.raw <= function.entry.raw ||
		    function.end.raw > candidate.bytes ||
		    function.end.raw - function.entry.raw > longest)
			return (SMLM_SCRATCH_TOO_SMALL);
		map_clear(map, map_bytes_of(function.end.raw -
		    function.entry.raw));
		if (!first_pass(&candidate, &function, map, &pc, &rule)) {
			refuse_instruction(refusal, rule, smlm_function_id(id),
			    smlm_code_units(pc));
			return (SMLM_REFUSED);
		}
		if (!second_pass(&candidate, &function, map, &pc, &rule)) {
			refuse_instruction(refusal, rule, smlm_function_id(id),
			    smlm_code_units(pc));
			return (SMLM_REFUSED);
		}
	}

	if (!root_maps_admitted(sections, &candidate, refusal) ||
	    !classes_admitted(sections, &candidate, refusal) ||
	    !mailboxes_admitted(sections, &candidate, refusal))
		return (SMLM_REFUSED);

	*code = store(storage, &candidate);
	return (SMLM_ADMITTED);
}

size_t
smlm_admission_start_words(size_t constants_bytes)
{
	size_t words;

	/* A section too large is refused by its size alone. */
	if (constants_bytes > SMLM_IMAGE_MAX_CONSTANT_BYTES)
		return (0);
	words = constants_bytes / SMLM_IMAGE_WORD_BYTES;
	return (words / 32 + (words % 32 != 0));
}

smlm_constants_t
smlm_code_constants(const smlm_code_t *code)
{
	return ((smlm_constants_t){ .bytes = code->constants,
	    .starts = code->starts, .words = code->constant_words });
}

smlm_messages_t
smlm_code_messages(const smlm_code_t *code)
{
	return ((smlm_messages_t){ .section = code->schemas,
	    .words = code->schema_words,
	    .count = code->schema_words == 0 ? 0 : smlm_load_le(code->schemas +
	    SMLM_IMAGE_SCHEMA_HEAD_DESCRIPTORS_OFFSET,
	    SMLM_IMAGE_SCHEMA_HEAD_DESCRIPTORS_SIZE),
	    .limit = code->message_limit });
}

uint32_t
smlm_code_message_limit(const smlm_code_t *code)
{
	return (code->message_limit);
}

bool
smlm_code_message(const smlm_code_t *code, uint32_t descriptor,
    smlm_message_figures_t *out)
{
	const smlm_messages_t messages = smlm_code_messages(code);
	const uint8_t *record;
	uint32_t largest;

	if (descriptor >= messages.count)
		return (false);
	record = smlm_descriptor_record(&messages, descriptor);
	largest = smlm_load_le(record +
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_LARGEST_OFFSET,
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_LARGEST_SIZE);
	*out = (smlm_message_figures_t){
		.slots = smlm_load_le(record +
		    SMLM_IMAGE_MESSAGE_DESCRIPTOR_SLOTS_OFFSET,
		    SMLM_IMAGE_MESSAGE_DESCRIPTOR_SLOTS_SIZE),
		.words = smlm_load_le(record +
		    SMLM_IMAGE_MESSAGE_DESCRIPTOR_WORDS_OFFSET,
		    SMLM_IMAGE_MESSAGE_DESCRIPTOR_WORDS_SIZE),
		.largest = largest < code->message_limit ? largest :
		    code->message_limit,
	};
	return (true);
}

smlm_shapes_t
smlm_code_shapes(const smlm_code_t *code)
{
	return ((smlm_shapes_t){ .section = code->shapes,
	    .count = code->shape_count });
}

bool
smlm_code_shape(const smlm_code_t *code, smlm_shape_id_t id,
    smlm_shape_t *shape)
{
	return (smlm_shapes_find(smlm_code_shapes(code), id, shape));
}

bool
smlm_code_describe(const smlm_code_t *code, smlm_shape_id_t id,
    smlm_description_t *d)
{
	return (smlm_shapes_describe(smlm_code_shapes(code), id, d));
}

uint32_t
smlm_code_root_bits(const smlm_code_t *code, smlm_code_units_t pc,
    uint32_t window, uint32_t bound)
{
	smlm_image_word_field_info_t pc_field = { .width = 0 };
	smlm_image_word_field_info_t window_field = { .width = 0 };
	uint32_t below, key, low, high, middle, found;

	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_MAP_WINDOW,
	    &window_field);
	(void)smlm_image_word_field_lookup(SMLM_IMAGE_WORD_FIELD_MAP_PC,
	    &pc_field);
	/*
	 * A window wholly at or above the bound, or one the key cannot hold,
	 * lists no slot of the frame; a PC the key cannot hold names no entry,
	 * rather than another's.
	 */
	if (window >> window_field.width != 0 || pc.raw >> pc_field.width != 0 ||
	    bound <= window * 32)
		return (0);
	below = bound - window * 32 >= 32 ? UINT32_MAX :
	    (UINT32_C(1) << (bound - window * 32)) - 1;
	key = pc.raw << pc_field.shift | window << window_field.shift;
	low = 0;
	high = code->root_map_count;
	while (low < high) {
		middle = low + (high - low) / 2;
		found = root_map_key(code, middle);
		if (found == key)
			return (below & smlm_load_le(code->root_maps +
			    (size_t)middle * SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES +
			    SMLM_IMAGE_WORD_BYTES, SMLM_IMAGE_WORD_BYTES));
		if (found < key)
			low = middle + 1;
		else
			high = middle;
	}
	return (0);
}

/*
 * The rules of the root-map table, at every load, once the functions are
 * admitted: the table's size, a whole number of entries, then the order of
 * its keys, each above the key before it.  The refusal names the first
 * entry whose key is not above its predecessor's.  A directory record
 * states a section's size in 32 bits, so a table holds fewer than 2^29
 * entries; a larger size from another caller is refused by its size alone,
 * reading none of it.  On success *code holds the table.  Nothing here
 * reads the function table: a key's PC and a map's slots are bounded by
 * whoever reads them, at a frame.
 */
static bool
root_maps_admitted(const smlm_sections_t *sections, smlm_code_t *code,
    smlm_refusal_t *refusal)
{
	uint32_t count, entry, key, previous;

	if (sections->root_maps_bytes % SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES != 0 ||
	    (uint64_t)sections->root_maps_bytes > UINT32_MAX) {
		*refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_ROOT_MAP,
		    .root_map = { .rule =
		    SMLM_IMAGE_ROOT_MAP_RULE_ROOT_MAP_SECTION_SIZE } };
		return (false);
	}
	count = (uint32_t)(sections->root_maps_bytes /
	    SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES);
	code->root_maps = sections->root_maps;
	code->root_map_count = count;
	previous = 0;
	for (entry = 0; entry < count; entry++) {
		key = root_map_key(code, entry);
		if (entry > 0 && key <= previous) {
			*refusal = (smlm_refusal_t){
			    .kind = SMLM_REFUSAL_ROOT_MAP, .root_map = {
			    .rule = SMLM_IMAGE_ROOT_MAP_RULE_MAP_KEYS_NOT_ASCENDING,
			    .names_entry = true, .entry = entry } };
			return (false);
		}
		previous = key;
	}
	return (true);
}

bool
smlm_quotas_stated(const smlm_sections_t *sections, smlm_app_figures_t *app,
    smlm_refusal_t *refusal)
{
	smlm_app_figures_t stated = { 0 };
	uint32_t index;
	smlm_image_quota_rule_t rule;
	smlm_restart_t r;
	smlm_class_t c;

	if (!size_stated(sections, &stated)) {
		*refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_QUOTA,
		    .quota = { .rule =
		    SMLM_IMAGE_QUOTA_RULE_QUOTA_SECTION_SIZE } };
		return (false);
	}
	for (rule = SMLM_IMAGE_QUOTA_RULE_MESSAGE_LIMIT_OUT_OF_RANGE;
	    rule <= SMLM_IMAGE_QUOTA_RULE_COUNT; rule++) {
		if (section_breaks(sections, &stated, rule)) {
			*refusal = (smlm_refusal_t){
			    .kind = SMLM_REFUSAL_QUOTA,
			    .quota = { .rule = rule } };
			return (false);
		}
		for (index = 0; index < sections->class_count; index++) {
			c = smlm_class_at(sections, index);
			if (!class_breaks(&c, rule))
				continue;
			*refusal = (smlm_refusal_t){
			    .kind = SMLM_REFUSAL_QUOTA, .quota = {
			    .rule = rule, .names_class = true,
			    .class_index = index } };
			return (false);
		}
		for (index = 0; index < stated.restart_count; index++) {
			r = smlm_restart_at(sections, index);
			if (!restart_breaks(sections, index, &r, rule))
				continue;
			*refusal = (smlm_refusal_t){
			    .kind = SMLM_REFUSAL_QUOTA, .quota = {
			    .rule = rule, .names_restart = true,
			    .restart_index = index } };
			return (false);
		}
	}
	if (!smlm_needs_stated(sections, &stated, refusal))
		return (false);
	*app = stated;
	return (true);
}

/*
 * Whether the section holds its seven parts and nothing else, with *app what
 * says so.  Each count is read once, from a part that the section holds: the
 * bytes may change, and every later reader goes by these.
 */
static bool
size_stated(const smlm_sections_t *sections, smlm_app_figures_t *app)
{
	uint64_t left = sections->quotas_bytes, size;
	uint32_t index;

	/* A directory record states a section's size in 32 bits. */
	if (left < SMLM_IMAGE_APP_QUOTA_SIZE || left > UINT32_MAX)
		return (false);
	left -= SMLM_IMAGE_APP_QUOTA_SIZE;
	app->message_limit = smlm_load_le(sections->quotas +
	    SMLM_IMAGE_APP_QUOTA_MAX_MESSAGE_BYTES_OFFSET,
	    SMLM_IMAGE_APP_QUOTA_MAX_MESSAGE_BYTES_SIZE);
	app->restart_count = smlm_load_le(sections->quotas +
	    SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_OFFSET,
	    SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_SIZE);
	/* Both counts are below 2^16, so the sum does not wrap. */
	size = (uint64_t)sections->class_count * SMLM_IMAGE_PROCESS_CLASS_SIZE +
	    (uint64_t)app->restart_count * SMLM_IMAGE_CLASS_RESTART_SIZE;
	if (left < size)
		return (false);
	left -= size;
	/* At most 2^8 for each of 2^16 classes. */
	for (index = 0; index < sections->class_count; index++)
		app->need_count += smlm_class_at(sections, index).needs;
	if (sections->settings) {
		if (left < SMLM_IMAGE_APP_SETTINGS_SIZE)
			return (false);
		left -= SMLM_IMAGE_APP_SETTINGS_SIZE;
		app->setting_count = smlm_load_le(
		    settings_entry(sections, app) +
		    SMLM_IMAGE_APP_SETTINGS_COUNT_OFFSET,
		    SMLM_IMAGE_APP_SETTINGS_COUNT_SIZE);
	}
	size = ((uint64_t)app->need_count + app->setting_count) *
	    SMLM_IMAGE_PROCESS_NEED_SIZE;
	if (left < size)
		return (false);
	left -= size;
	/* The section holds an entry for each, so the sum does not wrap. */
	app->need_count += app->setting_count;
	if (app->need_count == 0)
		return (left == 0);
	app->names_bytes = name_end(sections, app, app->need_count - 1);
	app->requests_bytes = request_end(sections, app, app->need_count - 1);
	return (left == (uint64_t)app->names_bytes + app->requests_bytes);
}

/*
 * How many registration slots the words of an app's reply addresses tell
 * apart: its process slots times the most registrations of a class.  Both
 * counts of a class and the count of classes are below 2^16, so nothing here
 * nears the end of 64 bits.
 */
static uint64_t
slot_identities(const smlm_sections_t *sections)
{
	uint32_t index, registrations = 0;
	uint64_t slots = 0;
	smlm_class_t c;

	for (index = 0; index < sections->class_count; index++) {
		c = smlm_class_at(sections, index);
		slots += c.slots;
		if (c.registrations > registrations)
			registrations = c.registrations;
	}
	return (slots * registrations);
}

/*
 * Whether the section breaks rule as a whole, app the figures that it states;
 * false for a rule on one entry of it.
 */
static bool
section_breaks(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    smlm_image_quota_rule_t rule)
{
	if (rule == SMLM_IMAGE_QUOTA_RULE_MESSAGE_LIMIT_OUT_OF_RANGE)
		return (app->message_limit < SMLM_IMAGE_LEAST_MESSAGE_LIMIT ||
		    app->message_limit > SMLM_IMAGE_GREATEST_MESSAGE_LIMIT);
	if (rule == SMLM_IMAGE_QUOTA_RULE_SETTINGS_OUT_OF_RANGE)
		return (sections->settings && (app->setting_count == 0 ||
		    app->setting_count > SMLM_IMAGE_GREATEST_NEEDS));
	if (rule == SMLM_IMAGE_QUOTA_RULE_SLOT_IDENTITIES_EXCEED_WORD)
		return (slot_identities(sections) > (uint64_t)UINT32_MAX + 1);
	return (false);
}

/* Whether class c breaks rule; false for a rule that is not on a class. */
static bool
class_breaks(const smlm_class_t *c, smlm_image_quota_rule_t rule)
{
	switch (rule) {
	case SMLM_IMAGE_QUOTA_RULE_QUOTA_SECTION_SIZE:
	case SMLM_IMAGE_QUOTA_RULE_MESSAGE_LIMIT_OUT_OF_RANGE:
	case SMLM_IMAGE_QUOTA_RULE_SLOT_IDENTITIES_EXCEED_WORD:
	case SMLM_IMAGE_QUOTA_RULE_RESTART_CLASS_UNKNOWN:
	case SMLM_IMAGE_QUOTA_RULE_RESTART_CLASSES_NOT_ASCENDING:
	case SMLM_IMAGE_QUOTA_RULE_RESTART_POLICY_UNKNOWN:
	case SMLM_IMAGE_QUOTA_RULE_RESTART_NEVER:
	case SMLM_IMAGE_QUOTA_RULE_SPAWNED_CLASS_RESTARTS:
	case SMLM_IMAGE_QUOTA_RULE_RESTART_LIMIT_OUT_OF_RANGE:
	case SMLM_IMAGE_QUOTA_RULE_RESTART_WINDOW_ZERO:
	case SMLM_IMAGE_QUOTA_RULE_SETTINGS_OUT_OF_RANGE:
	case SMLM_IMAGE_QUOTA_RULE_NEED_NAME_EMPTY:
	case SMLM_IMAGE_QUOTA_RULE_NEED_NAME_REPEATED:
	case SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE:
	case SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_LENGTH:
	case SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_CHARACTER:
	case SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN:
		return (false);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_SIZE_MISALIGNED:
		return ((c->stack_bytes | c->heap_space_bytes |
		    c->scratch_bytes | c->mailbox_bytes) %
		    SMLM_IMAGE_WORD_BYTES != 0);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_SIZE_ZERO:
		return (c->stack_bytes == 0 || c->heap_space_bytes == 0);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_SLOTS_ZERO:
		return (c->slots == 0);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_STARTED_AND_SPAWNED:
		return (c->start != 0 && c->start != c->slots);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_MEMORY_UNKNOWN:
		return (c->memory != SMLM_IMAGE_PROCESS_MEMORY_FAST &&
		    c->memory != SMLM_IMAGE_PROCESS_MEMORY_NORMAL);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_MAILBOX_INCOMPLETE:
		return ((c->mailbox == 0) != (c->mailbox_bytes == 0));
	case SMLM_IMAGE_QUOTA_RULE_CLASS_REGISTRATIONS_WITHOUT_MAILBOX:
		return (c->mailbox == 0 && c->registrations != 0);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_NEEDS_TOO_MANY:
		return (c->needs > SMLM_IMAGE_GREATEST_NEEDS);
	case SMLM_IMAGE_QUOTA_RULE_CLASS_NEEDS_WITHOUT_ONE_PROCESS:
		return (c->needs > 0 && c->start != 1);
	}
	/* A rule this build does not know is broken. */
	return (true);
}

/*
 * Whether r, the restart at index, breaks rule; false for a rule that is not
 * on a restart.  A restart of no class breaks the rule on spawned ones too: r is
 * read for each rule, so what an earlier one judged says nothing of this copy.
 */
static bool
restart_breaks(const smlm_sections_t *sections, uint32_t index,
    const smlm_restart_t *r, smlm_image_quota_rule_t rule)
{
	switch (rule) {
	case SMLM_IMAGE_QUOTA_RULE_QUOTA_SECTION_SIZE:
	case SMLM_IMAGE_QUOTA_RULE_MESSAGE_LIMIT_OUT_OF_RANGE:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_SIZE_MISALIGNED:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_SIZE_ZERO:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_SLOTS_ZERO:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_STARTED_AND_SPAWNED:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_MEMORY_UNKNOWN:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_MAILBOX_INCOMPLETE:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_REGISTRATIONS_WITHOUT_MAILBOX:
	case SMLM_IMAGE_QUOTA_RULE_SLOT_IDENTITIES_EXCEED_WORD:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_NEEDS_TOO_MANY:
	case SMLM_IMAGE_QUOTA_RULE_CLASS_NEEDS_WITHOUT_ONE_PROCESS:
	case SMLM_IMAGE_QUOTA_RULE_SETTINGS_OUT_OF_RANGE:
	case SMLM_IMAGE_QUOTA_RULE_NEED_NAME_EMPTY:
	case SMLM_IMAGE_QUOTA_RULE_NEED_NAME_REPEATED:
	case SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE:
	case SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_LENGTH:
	case SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_CHARACTER:
	case SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN:
		return (false);
	case SMLM_IMAGE_QUOTA_RULE_RESTART_CLASS_UNKNOWN:
		return (r->class_index >= sections->class_count);
	case SMLM_IMAGE_QUOTA_RULE_RESTART_CLASSES_NOT_ASCENDING:
		return (index > 0 && r->class_index <=
		    smlm_restart_at(sections, index - 1).class_index);
	case SMLM_IMAGE_QUOTA_RULE_RESTART_POLICY_UNKNOWN:
		return (r->on_fault == 0 ||
		    r->on_fault > SMLM_IMAGE_FAULT_POLICY_COUNT ||
		    r->on_exit == 0 ||
		    r->on_exit > SMLM_IMAGE_EXIT_POLICY_COUNT);
	case SMLM_IMAGE_QUOTA_RULE_RESTART_NEVER:
		return (r->on_fault == SMLM_IMAGE_FAULT_POLICY_STOP &&
		    r->on_exit == SMLM_IMAGE_EXIT_POLICY_STOP);
	case SMLM_IMAGE_QUOTA_RULE_SPAWNED_CLASS_RESTARTS:
		return (r->class_index >= sections->class_count ||
		    smlm_class_at(sections, r->class_index).start == 0);
	case SMLM_IMAGE_QUOTA_RULE_RESTART_LIMIT_OUT_OF_RANGE:
		return (r->limit < SMLM_IMAGE_LEAST_RESTART_LIMIT ||
		    r->limit > SMLM_IMAGE_GREATEST_RESTART_LIMIT);
	case SMLM_IMAGE_QUOTA_RULE_RESTART_WINDOW_ZERO:
		return (r->window_ms == 0);
	}
	/* A rule this build does not know is broken. */
	return (true);
}

/*
 * Whether need at of the owner whose needs begin at first has the name of an
 * earlier one of them.
 */
static bool
name_repeated(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    uint32_t first, uint32_t at)
{
	const smlm_need_t need = smlm_need_at(sections, app, at);
	smlm_need_t other;
	uint32_t index;

	for (index = first; index < at; index++) {
		other = smlm_need_at(sections, app, index);
		if (other.name_bytes == need.name_bytes &&
		    __builtin_memcmp(other.name, need.name, need.name_bytes) == 0)
			return (true);
	}
	return (false);
}

/*
 * The least need that has the name of an earlier one of its owner, or
 * app->need_count where none has.  The needs of a class stand together, so the
 * classes are walked beside them, and the settings after them.  Classes that
 * count fewer needs by now than the size was judged by leave needs that belong
 * to none: the first of those is the answer, so no need goes unjudged.
 */
static uint32_t
repeated_name(const smlm_sections_t *sections, const smlm_app_figures_t *app)
{
	const uint32_t settings = smlm_class_needs(app);
	uint32_t at = 0, class_index, first, needs;

	for (class_index = 0; class_index < sections->class_count;
	    class_index++) {
		first = at;
		needs = smlm_class_at(sections, class_index).needs;
		for (; at - first < needs && at < settings; at++) {
			if (name_repeated(sections, app, first, at))
				return (at);
		}
	}
	while (at >= settings && at < app->need_count &&
	    !name_repeated(sections, app, settings, at))
		at++;
	return (at);
}

/* The least need without a name, or app->need_count where each has one. */
static uint32_t
empty_name(const smlm_sections_t *sections, const smlm_app_figures_t *app)
{
	uint32_t at;

	for (at = 0; at < app->need_count; at++) {
		if (smlm_need_at(sections, app, at).name_bytes == 0)
			break;
	}
	return (at);
}

/*
 * Whether the request of the need at index breaks rule, one of the three on a
 * request; what an earlier one judged says nothing of the bytes read here.
 */
static bool
request_breaks(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    uint32_t index, smlm_image_quota_rule_t rule)
{
	const smlm_need_t need = smlm_need_at(sections, app, index);
	smlm_request_t request;

	/* A request that ends before it starts, or past them all, has no place. */
	if (need.request == NULL)
		return (true);
	if (need.request_bytes == 0)
		return (false);
	if (!smlm_request_of(&need, &request))
		return (true);
	if (rule == SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_LENGTH)
		return (request.asked_bytes == 0 ||
		    request.asked_bytes > SMLM_IMAGE_GREATEST_DEVICE_NAME);
#ifndef SMLM_ADMISSION_SEED_REQUEST_NAME_ANY_BYTE
	/* Seeded fault: without this, a name holds any byte. */
	if (rule == SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_CHARACTER)
		for (uint32_t i = 0; i < request.asked_bytes; i++)
			if (request.asked[i] < SMLM_IMAGE_LEAST_NAME_BYTE ||
			    request.asked[i] > SMLM_IMAGE_GREATEST_NAME_BYTE)
				return (true);
#endif
	return (false);
}

/* The least need whose request breaks rule, or app->need_count for none. */
static uint32_t
bad_request(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    smlm_image_quota_rule_t rule)
{
	uint32_t at = 0;

	while (at < app->need_count && !request_breaks(sections, app, at, rule))
		at++;
	return (at);
}

/* The kind that the need at index states, or NULL for one that is not known. */
static const smlm_kind_t *
need_kind(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    uint32_t index)
{
	return (smlm_kind_identified(sections->kinds, sections->kind_count,
	    smlm_need_at(sections, app, index).kind));
}

/* The least need of no known kind, or app->need_count where there is none. */
static uint32_t
unknown_kind(const smlm_sections_t *sections, const smlm_app_figures_t *app)
{
	uint32_t at;

	for (at = 0; at < app->need_count; at++) {
		if (need_kind(sections, app, at) == NULL)
			break;
	}
	return (at);
}

bool
smlm_needs_stated(const smlm_sections_t *sections,
    const smlm_app_figures_t *app, smlm_refusal_t *refusal)
{
	smlm_image_quota_rule_t rule = SMLM_IMAGE_QUOTA_RULE_NEED_NAME_EMPTY;
	uint32_t index;

	if (app->need_count == 0)
		return (true);
	index = empty_name(sections, app);
	if (index == app->need_count) {
		rule = SMLM_IMAGE_QUOTA_RULE_NEED_NAME_REPEATED;
		index = repeated_name(sections, app);
	}
	for (smlm_image_quota_rule_t r = SMLM_IMAGE_QUOTA_RULE_REQUEST_SIZE;
	    index == app->need_count &&
	    r <= SMLM_IMAGE_QUOTA_RULE_REQUEST_NAME_CHARACTER; r++) {
		rule = r;
		index = bad_request(sections, app, r);
	}
	if (index == app->need_count) {
		rule = SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN;
		index = unknown_kind(sections, app);
	}
	if (index == app->need_count)
		return (true);
	refuse_need(refusal, rule, index);
	return (false);
}

static void
refuse_need(smlm_refusal_t *refusal, smlm_image_quota_rule_t rule,
    uint32_t index)
{
	*refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_QUOTA, .quota = {
	    .rule = rule, .names_need = true, .need_index = index } };
}

/*
 * Leaves the kind of each need of a class in the storage lent for them, for the
 * code that names these by their numbers; so none names a setting.  A need
 * whose kind is known no more, its bytes having changed since the rules passed,
 * is refused, so no entry is empty.
 */
static bool
needs_identified(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    smlm_code_t *code, smlm_refusal_t *refusal)
{
	const smlm_kind_t *kind;

	for (uint32_t at = 0; at < smlm_class_needs(app); at++) {
		kind = need_kind(sections, app, at);
		if (kind == NULL) {
			refuse_need(refusal,
			    SMLM_IMAGE_QUOTA_RULE_NEED_KIND_UNKNOWN, at);
			return (false);
		}
		sections->needs[at] = kind;
	}
	code->needs = sections->needs;
	code->need_count = smlm_class_needs(app);
	return (true);
}

const smlm_kind_t *
smlm_code_need_kind(const smlm_code_t *code, uint32_t need)
{
	return (code->needs[need]);
}

uint32_t
smlm_code_operation_units(const smlm_code_t *code, uint32_t need,
    uint32_t operation)
{
	return (code->needs[need]->operations[operation].units);
}

/* The count of the settings, behind the restarts that app states. */
static const uint8_t *
settings_entry(const smlm_sections_t *sections, const smlm_app_figures_t *app)
{
	return (sections->quotas + SMLM_IMAGE_APP_QUOTA_SIZE +
	    (size_t)sections->class_count * SMLM_IMAGE_PROCESS_CLASS_SIZE +
	    (size_t)app->restart_count * SMLM_IMAGE_CLASS_RESTART_SIZE);
}

/* The entry of the need at index, below the count that app states. */
static const uint8_t *
need_entry(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    uint32_t index)
{
	return (settings_entry(sections, app) +
	    (sections->settings ? SMLM_IMAGE_APP_SETTINGS_SIZE : 0) +
	    (size_t)index * SMLM_IMAGE_PROCESS_NEED_SIZE);
}

/* Where the name of the need at index ends, as its entry states it. */
static uint32_t
name_end(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    uint32_t index)
{
	return (smlm_load_le(need_entry(sections, app, index) +
	    SMLM_IMAGE_PROCESS_NEED_NAME_END_OFFSET, SMLM_IMAGE_WORD_BYTES));
}

/* Where the request of the need at index ends, as its entry states it. */
static uint32_t
request_end(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    uint32_t index)
{
	return (smlm_load_le(need_entry(sections, app, index) +
	    SMLM_IMAGE_PROCESS_NEED_REQUEST_END_OFFSET, SMLM_IMAGE_WORD_BYTES));
}

smlm_need_t
smlm_need_at(const smlm_sections_t *sections, const smlm_app_figures_t *app,
    uint32_t index)
{
	uint32_t end = name_end(sections, app, index);
	uint32_t start = index == 0 ? 0 : name_end(sections, app, index - 1);
	uint32_t to = request_end(sections, app, index);
	uint32_t from = index == 0 ? 0 : request_end(sections, app, index - 1);
	const uint8_t *names = need_entry(sections, app, app->need_count);
	const uint8_t *request = names + app->names_bytes;

	/* A name that ends before it starts, or past the names, has no byte. */
	if (end > app->names_bytes || start > end)
		start = end = 0;
	if (to > app->requests_bytes || from > to) {
		request = NULL;
		from = to = 0;
	}
	return ((smlm_need_t){
	    .kind = need_entry(sections, app, index) +
	    SMLM_IMAGE_PROCESS_NEED_KIND_OFFSET,
	    .name = names + start,
	    .name_bytes = end - start,
	    .request = request == NULL ? NULL : request + from,
	    .request_bytes = to - from });
}

bool
smlm_request_of(const smlm_need_t *need, smlm_request_t *out)
{
	const uint8_t *at = need->request, *value;
	uint32_t left;
#ifdef SMLM_ADMISSION_SEED_NARROW_STRINGS
	/* Seeded fault: the lengths are summed in 32 bits. */
	uint32_t strings = 0;
#else
	uint64_t strings = 0;
#endif

	if (need->request_bytes < SMLM_IMAGE_DEVICE_REQUEST_SIZE)
		return (false);
	left = need->request_bytes - SMLM_IMAGE_DEVICE_REQUEST_SIZE;
	*out = (smlm_request_t){
	    .values = at + SMLM_IMAGE_DEVICE_REQUEST_SIZE,
	    .value_count = smlm_load_le(at +
	    SMLM_IMAGE_DEVICE_REQUEST_VALUE_COUNT_OFFSET,
	    SMLM_IMAGE_DEVICE_REQUEST_VALUE_COUNT_SIZE),
	    .end_policy = at[SMLM_IMAGE_DEVICE_REQUEST_END_POLICY_OFFSET],
	    .asked_bytes = at[SMLM_IMAGE_DEVICE_REQUEST_NAME_BYTES_OFFSET] };
	if (left / SMLM_IMAGE_REQUEST_VALUE_SIZE < out->value_count)
		return (false);
	left -= out->value_count * SMLM_IMAGE_REQUEST_VALUE_SIZE;
	out->asked = out->values +
	    (size_t)out->value_count * SMLM_IMAGE_REQUEST_VALUE_SIZE;
	/* At most 2^16 lengths of 32 bits: the sum does not wrap. */
	for (uint32_t i = 0; i < out->value_count; i++) {
		value = out->values + (size_t)i * SMLM_IMAGE_REQUEST_VALUE_SIZE;
		if (smlm_load_le(value + SMLM_IMAGE_REQUEST_VALUE_HIGH_OFFSET,
		    SMLM_IMAGE_REQUEST_VALUE_HIGH_SIZE) ==
		    SMLM_IMAGE_STRING_VALUE)
			strings += smlm_load_le(value +
			    SMLM_IMAGE_REQUEST_VALUE_LOW_OFFSET,
			    SMLM_IMAGE_REQUEST_VALUE_LOW_SIZE);
	}
	if (left < out->asked_bytes || left - out->asked_bytes != strings)
		return (false);
	out->strings = out->asked + out->asked_bytes;
	out->strings_bytes = left - out->asked_bytes;
	return (true);
}

smlm_restart_t
smlm_restart_at(const smlm_sections_t *sections, uint32_t index)
{
	const uint8_t *at = sections->quotas + SMLM_IMAGE_APP_QUOTA_SIZE +
	    (size_t)sections->class_count * SMLM_IMAGE_PROCESS_CLASS_SIZE +
	    (size_t)index * SMLM_IMAGE_CLASS_RESTART_SIZE;

	return ((smlm_restart_t){
	    .class_index = smlm_load_le(at + SMLM_IMAGE_CLASS_RESTART_CLASS_OFFSET,
	    SMLM_IMAGE_CLASS_RESTART_CLASS_SIZE),
	    .on_fault = smlm_load_le(at +
	    SMLM_IMAGE_CLASS_RESTART_ON_FAULT_OFFSET,
	    SMLM_IMAGE_CLASS_RESTART_ON_FAULT_SIZE),
	    .on_exit = smlm_load_le(at + SMLM_IMAGE_CLASS_RESTART_ON_EXIT_OFFSET,
	    SMLM_IMAGE_CLASS_RESTART_ON_EXIT_SIZE),
	    .limit = smlm_load_le(at +
	    SMLM_IMAGE_CLASS_RESTART_RESTART_LIMIT_OFFSET, SMLM_IMAGE_WORD_BYTES),
	    .window_ms = smlm_load_le(at +
	    SMLM_IMAGE_CLASS_RESTART_RESTART_WINDOW_MS_OFFSET,
	    SMLM_IMAGE_WORD_BYTES) });
}

smlm_class_t
smlm_class_at(const smlm_sections_t *sections, uint32_t index)
{
	const uint8_t *at = sections->quotas + SMLM_IMAGE_APP_QUOTA_SIZE +
	    (size_t)index * SMLM_IMAGE_PROCESS_CLASS_SIZE;

	return ((smlm_class_t){
	    .entry = smlm_load_le(at + SMLM_IMAGE_PROCESS_CLASS_ENTRY_OFFSET,
	    SMLM_IMAGE_WORD_BYTES),
	    .stack_bytes = smlm_load_le(at +
	    SMLM_IMAGE_PROCESS_CLASS_STACK_BYTES_OFFSET, SMLM_IMAGE_WORD_BYTES),
	    .heap_space_bytes = smlm_load_le(at +
	    SMLM_IMAGE_PROCESS_CLASS_HEAP_SPACE_BYTES_OFFSET,
	    SMLM_IMAGE_WORD_BYTES),
	    .scratch_bytes = smlm_load_le(at +
	    SMLM_IMAGE_PROCESS_CLASS_SCRATCH_BYTES_OFFSET,
	    SMLM_IMAGE_WORD_BYTES),
	    .start = smlm_load_le(at + SMLM_IMAGE_PROCESS_CLASS_START_OFFSET,
	    SMLM_IMAGE_PROCESS_CLASS_START_SIZE),
	    .slots = smlm_load_le(at + SMLM_IMAGE_PROCESS_CLASS_SLOTS_OFFSET,
	    SMLM_IMAGE_PROCESS_CLASS_SLOTS_SIZE),
	    .memory = smlm_load_le(at + SMLM_IMAGE_PROCESS_CLASS_MEMORY_OFFSET,
	    SMLM_IMAGE_PROCESS_CLASS_MEMORY_SIZE),
	    .registrations = smlm_load_le(at +
	    SMLM_IMAGE_PROCESS_CLASS_REGISTRATIONS_OFFSET,
	    SMLM_IMAGE_PROCESS_CLASS_REGISTRATIONS_SIZE),
	    .needs = smlm_load_le(at + SMLM_IMAGE_PROCESS_CLASS_NEEDS_OFFSET,
	    SMLM_IMAGE_PROCESS_CLASS_NEEDS_SIZE),
	    .mailbox = smlm_load_le(at +
	    SMLM_IMAGE_PROCESS_CLASS_MAILBOX_OFFSET, SMLM_IMAGE_WORD_BYTES),
	    .mailbox_bytes = smlm_load_le(at +
	    SMLM_IMAGE_PROCESS_CLASS_MAILBOX_BYTES_OFFSET,
	    SMLM_IMAGE_WORD_BYTES) });
}

bool
smlm_mailbox_fits(const smlm_class_t *c, const smlm_code_t *code)
{
	smlm_message_figures_t message;

	if (c->mailbox == 0)
		return (c->mailbox_bytes == 0 && c->registrations == 0);
	/*
	 * The largest message and the registrations are u16, so the sum does
	 * not wrap.
	 */
	return (smlm_code_message(code, c->mailbox - 1, &message) &&
	    SMLM_IMAGE_RECORD_FRAMING_BYTES +
	    (message.largest + SMLM_IMAGE_WORD_BYTES - 1) /
	    SMLM_IMAGE_WORD_BYTES * SMLM_IMAGE_WORD_BYTES +
	    c->registrations * SMLM_IMAGE_MARKER_BYTES <= c->mailbox_bytes);
}

/*
 * Whether class c breaks rule, one of those on a mailbox, once the schemas
 * of code are admitted.
 */
static bool
mailbox_breaks(const smlm_class_t *c, const smlm_code_t *code,
    smlm_image_endpoint_rule_t rule)
{
	smlm_message_figures_t message;

	if (c->mailbox == 0 ||
	    rule == SMLM_IMAGE_ENDPOINT_RULE_ROUTE_DESCRIPTOR_UNKNOWN)
		return (false);
	if (rule == SMLM_IMAGE_ENDPOINT_RULE_MAILBOX_DESCRIPTOR_UNKNOWN)
		return (!smlm_code_message(code, c->mailbox - 1, &message));
	return (!smlm_mailbox_fits(c, code));
}

/*
 * The rules on the mailboxes of the classes, by rank, each at the least class
 * that breaks it.
 */
static bool
mailboxes_admitted(const smlm_sections_t *sections, const smlm_code_t *code,
    smlm_refusal_t *refusal)
{
	uint32_t index, rule;
	smlm_class_t c;

	for (rule = 1; rule <= SMLM_IMAGE_ENDPOINT_RULE_COUNT; rule++) {
		for (index = 0; index < sections->class_count; index++) {
			c = smlm_class_at(sections, index);
			if (!mailbox_breaks(&c, code,
			    (smlm_image_endpoint_rule_t)rule))
				continue;
			*refusal = (smlm_refusal_t){
			    .kind = SMLM_REFUSAL_ENDPOINT, .endpoint = {
			    .rule = (smlm_image_endpoint_rule_t)rule,
			    .class_index = index } };
			return (false);
		}
	}
	return (true);
}

/*
 * The class rules, once the code is admitted: the classes in the order of
 * their table, each by the rules in the order of their rank.
 */
static bool
classes_admitted(const smlm_sections_t *sections, const smlm_code_t *code,
    smlm_refusal_t *refusal)
{
	smlm_function_t entry;
	smlm_isa_class_rule_t rule;
	smlm_class_t c;
	uint32_t index;

	for (index = 0; index < sections->class_count; index++) {
		c = smlm_class_at(sections, index);
		if (!smlm_class_starts(code, smlm_function_id(c.entry),
		    smlm_words(c.stack_bytes / SMLM_IMAGE_WORD_BYTES), c.needs,
		    &entry, &rule)) {
			*refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_CLASS,
			    .class = { .rule = rule, .class_index = index } };
			return (false);
		}
	}
	return (true);
}

bool
smlm_class_starts(const smlm_code_t *code, smlm_function_id_t id,
    smlm_words_t stack_words, uint32_t argument_words,
    smlm_function_t *entry, smlm_isa_class_rule_t *rule)
{
	if (!smlm_code_function(code, id, entry)) {
		*rule = SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING;
		return (false);
	}
	/*
	 * The frame is slots 0 to last_slot, and last_slot is below
	 * SMLM_IMAGE_MAX_FRAME_SLOTS.
	 */
	if (entry->last_slot.raw >= stack_words.raw) {
		*rule = SMLM_ISA_CLASS_RULE_ENTRY_FRAME_EXCEEDS_STACK;
		return (false);
	}
#ifndef SMLM_ADMISSION_SEED_ANY_ARGUMENTS
	/* Seeded fault: without this, a device's word lies past the frame. */
	if (argument_words > entry->last_slot.raw + 1) {
		*rule = SMLM_ISA_CLASS_RULE_ENTRY_ARGUMENTS_EXCEED_FRAME;
		return (false);
	}
#else
	(void)argument_words;
#endif
	return (true);
}

/* The key word of entry, which is below the count of the table. */
static uint32_t
root_map_key(const smlm_code_t *code, uint32_t entry)
{
	return (smlm_load_le(code->root_maps + (size_t)entry *
	    SMLM_IMAGE_ROOT_MAP_ENTRY_BYTES, SMLM_IMAGE_WORD_BYTES));
}

bool
smlm_element_size(const smlm_description_t *d, uint32_t count,
    uint32_t *size)
{
	uint64_t words;

	/* At most 2^31 - 1 elements of at most 2^16 slots or bits. */
	if (count > (uint32_t)INT32_MAX)
		return (false);
	if (d->element_bits > 0)
		words = 1 + ((uint64_t)count * d->element_bits + 31) / 32;
	else if (d->count_word)
		words = 1;
	else
		words = (uint64_t)count * d->slots;
	if (words > SMLM_IMAGE_ELEMENT_PAYLOAD_WORDS)
		return (false);
	*size = (uint32_t)words;
	return (true);
}

/*
 * The constant rules that admission runs, at every load, once
 * the shapes are admitted, since they read them: the section's size, then
 * a walk of its objects from offset 0, each header's size giving the next
 * start.  The refusal is the rule of least rank at the least offset that
 * breaks it; the walk meets offsets in order, so the first object breaking
 * a rule is that rule's least offset.  A section past max_constant_bytes is
 * refused by its size alone, so every word offset of the walk is below
 * 2^29 and no sum of it wraps.  On success *code holds the section.  That
 * every reference names an object start is the verifier's rule, which no
 * step of admission relies on.
 */
static bool
constants_admitted(const smlm_sections_t *sections, smlm_code_t *code,
    smlm_refusal_t *refusal)
{
	smlm_image_constant_rule_t least, rule;
	uint32_t at, least_at, next;

	if (sections->constants_bytes % SMLM_IMAGE_WORD_BYTES != 0 ||
	    sections->constants_bytes > SMLM_IMAGE_MAX_CONSTANT_BYTES) {
		refuse_constant(refusal,
		    SMLM_IMAGE_CONSTANT_RULE_CONSTANT_SECTION_SIZE, false, 0);
		return (false);
	}
	code->constants = sections->constants;
	code->constant_words = (uint32_t)(sections->constants_bytes /
	    SMLM_IMAGE_WORD_BYTES);
	least = NO_CONSTANT_BREACH;
	least_at = 0;
	for (at = 0; at < code->constant_words; at = next) {
		rule = constant_breach(code, at, &next);
		if (rule != NO_CONSTANT_BREACH &&
		    (least == NO_CONSTANT_BREACH || rule < least)) {
			least = rule;
			least_at = at;
		}
	}
	if (least == NO_CONSTANT_BREACH)
		return (true);
	refuse_constant(refusal, least, true,
	    least_at * SMLM_IMAGE_WORD_BYTES);
	return (false);
}

/*
 * The rule of least rank that the constant whose header is word at of the
 * section breaks, or NO_CONSTANT_BREACH; *next is the word after its
 * payload, where the walk goes on.  The payload is read only once the
 * object is known complete, and the count word only of a payload that has
 * one.  The shape is every bit above the size, the clear bit included, so a
 * header with that bit set names no shape.  The seeded fault
 * SMLM_ADMISSION_SEED_EXTENT_ONE_PAST lets a payload run one word past the
 * section.
 */
static smlm_image_constant_rule_t
constant_breach(const smlm_code_t *code, uint32_t at, uint32_t *next)
{
	smlm_description_t d;
	uint32_t count, header, shape, size, want;
	bool fits;

	_Static_assert(SMLM_IMAGE_COUNT_WORD == 0,
	    "a count word lies in every payload of one word or more");
	header = constant_word(code, at);
	size = header & ((UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS) - 1);
	*next = at + 1 + size;
#ifdef SMLM_ADMISSION_SEED_EXTENT_ONE_PAST
	if (size > code->constant_words - at)
#else
	if (size > code->constant_words - at - 1)
#endif
		return (SMLM_IMAGE_CONSTANT_RULE_CONSTANT_INCOMPLETE);
	if (header >> SMLM_IMAGE_OBJECT_HEADER_CLEAR_BIT != 0)
		return (SMLM_IMAGE_CONSTANT_RULE_CONSTANT_SHAPE_UNKNOWN);
	shape = header >> SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT;
	/* Of the built-in shapes only the strings are constants. */
	if (shape < SMLM_IMAGE_BUILTIN_SHAPES &&
	    shape != SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING &&
	    shape != SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING)
		return (SMLM_IMAGE_CONSTANT_RULE_CONSTANT_SHAPE_MUTABLE);
	if (!smlm_code_describe(code, smlm_shape_id(shape), &d))
		return (SMLM_IMAGE_CONSTANT_RULE_CONSTANT_SHAPE_UNKNOWN);
	if (d.writable)
		return (SMLM_IMAGE_CONSTANT_RULE_CONSTANT_SHAPE_MUTABLE);
	if (!d.element)
		fits = size == d.shape.slots;
	else if (!d.count_word)
		/* A run of slots, which has a slot: whole elements. */
		fits = size % d.slots == 0;
	else if (size == 0)
		/* No room for the count word. */
		fits = false;
	else {
		count = constant_word(code, at + 1 + SMLM_IMAGE_COUNT_WORD);
		if (count > SMLM_IMAGE_MAX_COUNT)
			return (SMLM_IMAGE_CONSTANT_RULE_CONSTANT_COUNT_OUT_OF_RANGE);
		fits = smlm_element_size(&d, count, &want) && want == size;
	}
	return (fits ? NO_CONSTANT_BREACH :
	    SMLM_IMAGE_CONSTANT_RULE_CONSTANT_SIZE_MISMATCH);
}

/* Word at of the constant section, below its words. */
static uint32_t
constant_word(const smlm_code_t *code, uint32_t at)
{
	return (smlm_load_le(code->constants + (size_t)at *
	    SMLM_IMAGE_WORD_BYTES, SMLM_IMAGE_WORD_BYTES));
}

/*
 * Writes the start map of an admitted constant section into starts: a bit
 * at the header of each object of the walk from offset 0, every other bit
 * clear.  Every object is complete, so the walk ends at the section's end.
 */
static void
derive_starts(const smlm_code_t *code, uint32_t *starts)
{
	uint32_t at, words;

	words = (uint32_t)smlm_admission_start_words(
	    (size_t)code->constant_words * SMLM_IMAGE_WORD_BYTES);
	for (at = 0; at < words; at++)
		starts[at] = 0;
	for (at = 0; at < code->constant_words; at += 1 + (constant_word(code,
	    at) & ((UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS) - 1)))
		starts[at / 32] |= UINT32_C(1) << at % 32;
}

static void
refuse_constant(smlm_refusal_t *refusal, smlm_image_constant_rule_t rule,
    bool names_constant, uint32_t offset)
{
	*refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_CONSTANT,
	    .constant = { .rule = rule, .names_constant = names_constant,
	    .offset = offset } };
}

const smlm_code_t *
smlm_code_copy(const smlm_code_t *code, smlm_code_storage_t *storage)
{
	smlm_code_t value;

	/* Read whole before store() clears the storage: the two may be one. */
	value = *code;
	return (store(storage, &value));
}

smlm_isa_role_t
smlm_code_role(const smlm_code_t *code)
{
	return (code->role);
}

smlm_code_units_t
smlm_code_length(const smlm_code_t *code)
{
	return (smlm_code_units(code->bytes));
}

const uint8_t *
smlm_code_bytes(const smlm_code_t *code)
{
	return (code->code);
}

uint32_t
smlm_code_function_count(const smlm_code_t *code)
{
	return (code->functions.count);
}

smlm_function_table_t
smlm_code_functions(const smlm_code_t *code)
{
	return (code->functions);
}

bool
smlm_code_function(const smlm_code_t *code, smlm_function_id_t id,
    smlm_function_t *function)
{
	if (id.raw >= code->functions.count)
		return (false);
	function_of(code, id.raw, function);
	return (true);
}

bool
smlm_code_function_at(const smlm_code_t *code, smlm_code_units_t pc,
    smlm_function_t *function)
{
	uint32_t low, high, middle;

	if (code->functions.count == 0 || pc.raw >= code->bytes)
		return (false);
	/* The last function whose entry is at or below pc: function 0's is 0. */
	low = 0;
	high = code->functions.count - 1;
	while (low < high) {
		middle = high - (high - low) / 2;
		if (smlm_function_word_at(code->functions,
		    smlm_function_id(middle)).entry.raw <= pc.raw)
			low = middle;
		else
			high = middle - 1;
	}
	function_of(code, low, function);
	return (true);
}

/* The trailing unit, the shape ID, lies in the code: decode() admitted it. */
uint32_t
smlm_code_creation_words(const smlm_code_t *code, const smlm_operands_t *o)
{
	return (smlm_shapes_creation_words(smlm_code_shapes(code),
	    smlm_shape_id(smlm_trailing_unit(o))));
}

/* Its trailing unit, the shape ID, lies in the code: decode() admitted it. */
uint32_t
smlm_code_element_words(const smlm_code_t *code, const smlm_operands_t *o)
{
	return (smlm_form_slots(smlm_shapes_element(smlm_code_shapes(code),
	    smlm_shape_id(smlm_trailing_unit(o)))));
}

uint32_t
smlm_code_shape_bitmap(const smlm_code_t *code, smlm_shape_id_t id,
    uint32_t index)
{
	smlm_shape_t shape;
	uint32_t left, word;

	if (!smlm_code_shape(code, id, &shape) ||
	    index >= shape.slots / SMLM_IMAGE_BITMAP_WORD_BITS +
	    (shape.slots % SMLM_IMAGE_BITMAP_WORD_BITS != 0))
		return (0);
	/* Admission kept every bit of the shape's bitmap inside the section. */
	word = smlm_load_le(code->shapes + SMLM_IMAGE_SHAPE_HEAD_SIZE +
	    (size_t)code->shape_count * smlm_shape_entry_bytes() +
	    ((size_t)shape.bitmap_index + index) * SMLM_IMAGE_WORD_BYTES,
	    SMLM_IMAGE_WORD_BYTES);
	/* The last word's bits past the slots are no slots: clear them. */
	left = shape.slots - index * SMLM_IMAGE_BITMAP_WORD_BITS;
	if (left < SMLM_IMAGE_BITMAP_WORD_BITS)
		word &= (UINT32_C(1) << left) - 1;
	return (word);
}

/*
 * The three rules on the form of the two sections, in their order.  Each is
 * judged from byte counts and function entries alone, before any
 * instruction is read.  On success *code describes the sections, with a
 * role that is the test role or the app role: any other value is the app
 * role, so test-only code is refused it; and *longest is the bytes of the
 * longest function.  Sections that break a rule have no function to map, and
 * *longest is 0.
 */
static bool
form_admitted(smlm_isa_role_t role, const smlm_sections_t *sections,
    smlm_code_t *code, uint32_t *longest, smlm_refusal_t *refusal)
{
	uint32_t entry, id, most, previous, word_bytes;
	size_t functions;

	*longest = 0;
	if (sections->code_bytes > SMLM_IMAGE_MAX_CODE_BYTES) {
		refuse_form(refusal, SMLM_IMAGE_FORM_RULE_CODE_SECTION_SIZE,
		    false, smlm_function_id(0));
		return (false);
	}

	/* A word of no bytes comes only from a table without its row. */
	word_bytes = smlm_function_word_bytes();
	functions = word_bytes == 0 ? 0 : sections->table_bytes / word_bytes;
	if (word_bytes == 0 || sections->table_bytes % word_bytes != 0 ||
	    functions > SMLM_IMAGE_MAX_FUNCTIONS) {
		refuse_form(refusal, SMLM_IMAGE_FORM_RULE_FUNCTION_TABLE_SIZE,
		    false, smlm_function_id(0));
		return (false);
	}

	*code = (smlm_code_t){
		.functions = {
			.words = sections->table,
			.count = (uint32_t)functions,
		},
		.code = sections->code,
		.bytes = (uint32_t)sections->code_bytes,
		.role = role == SMLM_ISA_ROLE_TEST ? SMLM_ISA_ROLE_TEST :
		    SMLM_ISA_ROLE_APP,
	};

	/* Code with no function names no function. */
	if (code->functions.count == 0 && code->bytes > 0) {
		refuse_form(refusal, SMLM_IMAGE_FORM_RULE_FUNCTIONS_DO_NOT_TILE,
		    false, smlm_function_id(0));
		return (false);
	}
	most = 0;
	previous = 0;
	for (id = 0; id < code->functions.count; id++) {
		entry = smlm_function_word_at(code->functions,
		    smlm_function_id(id)).entry.raw;
		if (!entry_tiles(id, entry, previous, code->bytes)) {
			refuse_form(refusal,
			    SMLM_IMAGE_FORM_RULE_FUNCTIONS_DO_NOT_TILE, true,
			    smlm_function_id(id));
			return (false);
		}
		/* The function before this one ends here. */
		if (entry - previous > most)
			most = entry - previous;
		previous = entry;
	}
	*longest = code->bytes - previous > most ? code->bytes - previous :
	    most;
	return (true);
}

/*
 * Whether the entry of function id keeps the functions tiling the code
 * section: entry 0 is zero, every later entry is above the one before it,
 * and each is below the count of code bytes.  Tested in the order of the table,
 * the first that fails is the function a refusal names.
 */
static bool
entry_tiles(uint32_t id, uint32_t entry, uint32_t previous, uint32_t bytes)
{
	if (id == 0 && entry != 0)
		return (false);
	if (id > 0 && entry <= previous)
		return (false);
	return (entry < bytes);
}

/*
 * The first pass over one function: decodes every instruction in order and
 * marks its start, but for the two instructions behind an opening: a scoped
 * call is entered at its opening alone.  Stops at the first instruction that
 * breaks a rule of the pass, with its PC and the first rule it breaks.
 */
static bool
first_pass(const smlm_code_t *code, const smlm_function_t *function,
    uint8_t *map, uint32_t *pc, smlm_isa_reason_t *rule)
{
	smlm_decoded_t decoded;
	smlm_isa_reason_t least;
	uint32_t at, behind = 0;

	/* Every instruction is at least one byte long, so the loop ends. */
	for (at = function->entry.raw; at < function->end.raw;
	    at += decoded.row.length) {
		*pc = at;
		if (!decode(code, at, function->end.raw, &decoded, rule))
			return (false);
		least = operand_breach(code, &decoded,
		    function->last_slot.raw);
		if (least != NO_BREACH) {
			*rule = least;
			return (false);
		}
#ifndef SMLM_ADMISSION_SEED_SCOPE_ENTERED
		if (behind == 0)
#endif
			map_set(map, map_at(function, at));
		behind -= behind > 0 ? 1 : 0;
		if (decoded.row.flow == SMLM_ISA_FLOW_OPENING)
			behind = 2;
	}
	return (true);
}

/* No instruction of a code section stands here: the section is shorter. */
#define	NO_CLOSING	UINT32_MAX

/*
 * The place of the closing of the scoped call whose opening is at at, or
 * NO_CLOSING: the opening, a closure call of its A and a closing of its A, its
 * need and its operation stand one behind another in the function.  The role of
 * A tells what an instruction is: one row has that of a closure call that comes
 * back, and one that of a closing.
 */
static uint32_t
closing_of(const smlm_code_t *code, const smlm_function_t *function,
    uint32_t at, const smlm_decoded_t *opening)
{
	const uint32_t end = function->end.raw;
	const uint32_t callback = at + opening->row.length;
	smlm_isa_reason_t rule;
	smlm_decoded_t next;
	uint32_t close;

	if (callback >= end || !decode(code, callback, end, &next, &rule) ||
	    next.row.a != SMLM_ISA_OPERAND_RECORD_CLOSURE ||
	    next.o.a != opening->o.a)
		return (NO_CLOSING);
	close = callback + next.row.length;
	if (close >= end || !decode(code, close, end, &next, &rule) ||
	    next.row.a != SMLM_ISA_OPERAND_SCOPE_RESULT ||
	    next.o.a != opening->o.a || next.unit != opening->unit ||
	    next.after != opening->after)
		return (NO_CLOSING);
	return (close);
}

/*
 * The second pass over one function, whose instructions the first pass has
 * admitted: every branch lands on an instruction that the first pass marked,
 * the last instruction cannot fall through, and the three instructions of each
 * scoped call stand together (closing_of()), so that a scope is closed by the
 * closing of its own operation.  Unreachable code is checked as well.
 */
static bool
second_pass(const smlm_code_t *code, const smlm_function_t *function,
    const uint8_t *map, uint32_t *pc, smlm_isa_reason_t *rule)
{
	smlm_decoded_t decoded;
	smlm_isa_reason_t least;
	uint32_t at, closing = NO_CLOSING;
	bool apart;

	for (at = function->entry.raw; at < function->end.raw;
	    at += decoded.row.length) {
		*pc = at;
		/* The first pass decoded this instruction; it decodes again. */
		if (!decode(code, at, function->end.raw, &decoded, rule))
			return (false);
		least = NO_BREACH;
		if (!branch_lands(function, map, at, &decoded))
			breach(&least, SMLM_ISA_REASON_BRANCH_TARGET_NOT_START);
		if (at + decoded.row.length == function->end.raw &&
		    falls_through(&decoded))
			breach(&least, SMLM_ISA_REASON_RUNS_OFF_END);
		apart = decoded.row.a == SMLM_ISA_OPERAND_SCOPE_RESULT &&
		    at != closing;
		if (decoded.row.flow == SMLM_ISA_FLOW_OPENING) {
			closing = closing_of(code, function, at, &decoded);
			apart = closing == NO_CLOSING;
		}
#ifdef SMLM_ADMISSION_SEED_SCOPE_APART
		apart = false;
#endif
		if (apart)
			breach(&least, SMLM_ISA_REASON_SCOPED_CALL_APART);
		if (least != NO_BREACH) {
			*rule = least;
			return (false);
		}
	}
	return (true);
}

/*
 * Whether a decoded instruction, if it branches, lands on an instruction
 * start of its function.  Its target comes from the one calculation that
 * the interpreter's branch steps use (load.h), taken modulo 2^32.  A delta
 * lies in [-2^15, 2^15), and a PC is below SMLM_IMAGE_MAX_CODE_BYTES, so two
 * things hold while that count plus the whole range of a unit, 2^16, stays
 * below 2^32: a target that would lie below zero wraps to at least
 * 2^32 - 2^15, beyond the end of every function, so the bound refuses it as
 * any other target outside the function; and no target at or above zero
 * wraps.
 */
static_assert((uint64_t)SMLM_IMAGE_MAX_CODE_BYTES +
    (UINT64_C(1) << (8 * SMLM_ISA_TRAILING_UNIT_BYTES)) <= UINT32_MAX,
    "a branch target could wrap into the code, or past 2^32");

static bool
branch_lands(const smlm_function_t *function, const uint8_t *map,
    uint32_t pc, const smlm_decoded_t *decoded)
{
	uint32_t target;

	if (!decoded->row.branches)
		return (true);
	target = smlm_branch_target(pc, decoded->unit);
	return (target >= function->entry.raw && target < function->end.raw &&
	    map_has(map, map_at(function, target)));
}

/* Whether the next instruction in the code can follow this one. */
static bool
falls_through(const smlm_decoded_t *decoded)
{
	smlm_isa_flow_info_t flow = { .falls_through = true };

	/* Every opcode names a row of the flow table. */
	(void)smlm_isa_flow_lookup(decoded->row.flow, &flow);
	return (flow.falls_through);
}

/*
 * Decodes the instruction that starts at pc, below end, in code that ends at
 * end.  Returns false with *rule set when it breaks one of the two rules that
 * leave no instruction to judge: undefined_opcode, or
 * truncated_instruction.  Their order needs no rank: where the opcode is
 * undefined, nothing says how long the instruction is.
 */
static bool
decode(const smlm_code_t *code, uint32_t pc, uint32_t end,
    smlm_decoded_t *decoded, smlm_isa_reason_t *rule)
{
	smlm_isa_opcode_info_t info = { .length = 0 };

	if (!smlm_isa_opcode_lookup(smlm_opcode_at(code->code, pc), &info)) {
		*rule = SMLM_ISA_REASON_UNDEFINED_OPCODE;
		return (false);
	}
	/* Every byte read below lies within the row's length. */
	if (end - pc < info.length) {
		*rule = SMLM_ISA_REASON_TRUNCATED_INSTRUCTION;
		return (false);
	}
	*decoded = (smlm_decoded_t){ .row = {
		.trailing = info.trailing,
		.a = info.a,
		.b = info.b,
		.flow = info.flow,
		.low = info.low,
		.high = immediate_high(&info),
		.accepts = info.accepts,
		.length = info.length,
		.test_only = info.test_only,
		.branches = smlm_branches(&info),
		.states_element = smlm_states_element(&info),
		.element = smlm_stated_element(&info),
	} };
	/* The reader that the interpreter's steps use (load.h). */
	smlm_operands_at(code->code + pc, &info, &decoded->o);
	switch (decoded->row.trailing) {
	case SMLM_ISA_TRAILING_NONE:
		break;
	case SMLM_ISA_TRAILING_FIELD:
	case SMLM_ISA_TRAILING_FIELD_ADDEND:
	case SMLM_ISA_TRAILING_INDEXED:
	case SMLM_ISA_TRAILING_INDEXED_ADDEND:
	case SMLM_ISA_TRAILING_OPERATION:
		decoded->after = smlm_trailing_byte(&decoded->o);
		[[fallthrough]];
	case SMLM_ISA_TRAILING_K:
	case SMLM_ISA_TRAILING_FN:
	case SMLM_ISA_TRAILING_SHAPE:
	case SMLM_ISA_TRAILING_WINDOW:
	case SMLM_ISA_TRAILING_DESCRIPTOR:
	case SMLM_ISA_TRAILING_BYTE_AT:
	case SMLM_ISA_TRAILING_S:
		decoded->unit = smlm_trailing_unit(&decoded->o);
		break;
	}
	return (true);
}

/*
 * The rules of the first pass that judge a decoded instruction of code: those on
 * each operand field (field_breach), on a function ID, on a shape operand
 * (shape_operand_breach), on a message (message_operand_breach), on a call on a
 * device (operation_breach), on a window's second slot and on an instruction for
 * tests alone.  Returns the one of least rank that it breaks, or NO_BREACH.
 */
static smlm_isa_reason_t
operand_breach(const smlm_code_t *code, const smlm_decoded_t *decoded,
    uint32_t last_slot)
{
	smlm_isa_reason_t least;

	least = NO_BREACH;

	field_breach(&least, &decoded->row, decoded->row.a, decoded->o.a,
	    decoded->o.b, last_slot);
	field_breach(&least, &decoded->row, decoded->row.b, decoded->o.b,
	    decoded->o.b, last_slot);

	/* A function ID names a function of the code. */
	if (decoded->row.trailing == SMLM_ISA_TRAILING_FN &&
	    decoded->unit >= code->functions.count)
		breach(&least, SMLM_ISA_REASON_FUNCTION_ID_OUT_OF_RANGE);

	shape_operand_breach(&least, code, decoded, last_slot);
	message_operand_breach(&least, code, decoded, last_slot);
	operation_breach(&least, code, decoded, last_slot);

	/*
	 * A window's value fills one slot or two by its width; field_breach
	 * judged its first slot as any write's, so the second of a window
	 * wider than a slot lies in the frame too (slot_out_of_frame).
	 */
	if (decoded->row.a == SMLM_ISA_OPERAND_WINDOW_OUT &&
	    decoded->o.a + smlm_window_slots(decoded->unit) - 1 >
	    last_slot)
		breach(&least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);

	if (decoded->row.test_only && code->role != SMLM_ISA_ROLE_TEST)
		breach(&least, SMLM_ISA_REASON_TEST_ONLY_IN_APP);

	return (least);
}

/*
 * The two rules of a shape operand,
 * judged against the shape table of code, which admission has checked by
 * the time any function is judged: the shape the instruction names is a
 * shape of the table of a kind its row accepts (shape_not_accepted), a
 * built-in shape and an ID past the table being of none; then, for a field,
 * the words the row moves, the span of its value operand A, lie from the
 * field's word index inside the shape's payload (field_outside_shape); and
 * an allocation's inputs from B (creation_inputs()) lie in the frame
 * (slot_out_of_frame; its first slot field_breach judges as any read's), so
 * no step reads a word past the frame; inputs of no words name no slot, so
 * their B is zero (unused_field_nonzero); an element row's value A spans
 * the element's slots (smlm_element_slots() of the array shape, a vector
 * read through the array it names), which lie in the frame, and an element
 * of no slot names none, so its A is zero.  A row names a shape exactly
 * when it accepts a kind, which spec/isa checks both ways, so the generated
 * mask of accepted kinds decides it.  The mask has bit n for the kind
 * numbered n in a shape entry, as the decoded kind is.  The index is a byte
 * and a span at most the most words of a field step, so their sum is exact.
 * The seeded faults of the admission tests (test/CMakeLists.txt) drop one
 * rule each: SMLM_ADMISSION_SEED_ANY_KIND skips the row's kinds,
 * SMLM_ADMISSION_SEED_NO_FIELD_RULE the field's extent, and
 * SMLM_ADMISSION_SEED_NARROW_SUM sums the extent in 8 bits, and
 * SMLM_ADMISSION_SEED_NO_PAYLOAD_RULE drops the inputs' span, and
 * SMLM_ADMISSION_SEED_NO_LENGTH_SLOT leaves the length slot out of an
 * allocation of computed length's span, and
 * SMLM_ADMISSION_SEED_NO_ELEMENT_RULE drops the element's span and
 * SMLM_ADMISSION_SEED_NO_INDEX_RULE the slot of its index, and
 * SMLM_ADMISSION_SEED_ANY_STATED_ELEMENT the form that a row states.  A and B
 * are below SMLM_ISA_OPERAND_VALUES and a span at most one more than the 16-bit
 * slots field, so each sum is exact.
 */
static_assert(SMLM_IMAGE_SHAPE_KIND_COUNT <=
    8 * sizeof(((smlm_isa_opcode_info_t *)0)->accepts),
    "the mask of accepted kinds has no bit for some kind");

/*
 * The span of an allocation's inputs from B, from the shape the row accepted:
 * a bitmap shape's payload
 * words, for an allocation of fixed payload; for an array, which only an
 * allocation of computed length accepts, the length slot and one element,
 * a packed element one slot, so one more than the element's slots.
 */
static uint32_t
creation_inputs(const smlm_shape_t *shape)
{
	if (shape->kind != SMLM_IMAGE_SHAPE_KIND_ARRAY)
		return (shape->slots);
#ifdef SMLM_ADMISSION_SEED_NO_LENGTH_SLOT
	return (smlm_element_slots(shape));
#else
	return (1 + smlm_element_slots(shape));
#endif
}

/* Its trailing unit, the shape ID, lies in the code: decode() admitted it. */
uint32_t
smlm_code_creation_inputs(const smlm_code_t *code, const smlm_operands_t *o)
{
	smlm_shape_t shape;

	if (!smlm_code_shape(code,
	    smlm_shape_id(smlm_trailing_unit(o)), &shape))
		return (0);
	return (creation_inputs(&shape));
}

static void
shape_operand_breach(smlm_isa_reason_t *least, const smlm_code_t *code,
    const smlm_decoded_t *decoded, uint32_t last_slot)
{
	smlm_isa_operand_info_t value = { .reads = 0 };
	smlm_shape_t shape;
	smlm_element_form_t form;
	uint32_t inputs, element;
	bool accepted;

	/* The index's slot is judged whatever the shape is, and with none. */
#ifndef SMLM_ADMISSION_SEED_NO_INDEX_RULE
	if (decoded->row.trailing == SMLM_ISA_TRAILING_BYTE_AT &&
	    smlm_byte_slot(&decoded->o) > last_slot)
		breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
#endif
	if (decoded->row.accepts == 0)
		return;
#ifndef SMLM_ADMISSION_SEED_NO_INDEX_RULE
	if ((decoded->row.trailing == SMLM_ISA_TRAILING_INDEXED ||
	    decoded->row.trailing == SMLM_ISA_TRAILING_INDEXED_ADDEND) &&
	    decoded->after > last_slot)
		breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
#endif
	accepted = smlm_code_shape(code,
	    smlm_shape_id(decoded->unit), &shape);
#ifndef SMLM_ADMISSION_SEED_ANY_KIND
	accepted = accepted && (decoded->row.accepts >> shape.kind & 1) != 0;
#endif
	if (!accepted) {
		breach(least, SMLM_ISA_REASON_SHAPE_NOT_ACCEPTED);
		return;
	}
	inputs = creation_inputs(&shape);
	if (decoded->row.b == SMLM_ISA_OPERAND_PAYLOAD && inputs == 0 &&
	    decoded->o.b != 0)
		breach(least, SMLM_ISA_REASON_UNUSED_FIELD_NONZERO);
#ifndef SMLM_ADMISSION_SEED_NO_PAYLOAD_RULE
	if (decoded->row.b == SMLM_ISA_OPERAND_PAYLOAD && inputs > 0 &&
	    decoded->o.b + inputs - 1 > last_slot)
		breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
#endif
	if ((decoded->row.a == SMLM_ISA_OPERAND_ELEMENT_IN ||
	    decoded->row.a == SMLM_ISA_OPERAND_ELEMENT_OUT) &&
	    smlm_shapes_find_element(smlm_code_shapes(code),
	    smlm_shape_id(decoded->unit), &form)) {
		element = smlm_form_slots(form);
		if (element == 0 && decoded->o.a != 0)
			breach(least, SMLM_ISA_REASON_UNUSED_FIELD_NONZERO);
#ifndef SMLM_ADMISSION_SEED_NO_ELEMENT_RULE
		if (element > 0 && decoded->o.a + element - 1 > last_slot)
			breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
#endif
	}
#ifndef SMLM_ADMISSION_SEED_ANY_STATED_ELEMENT
	if (decoded->row.states_element &&
	    (!smlm_shapes_find_element(smlm_code_shapes(code),
	    smlm_shape_id(decoded->unit), &form) ||
	    form.width != decoded->row.element.width ||
	    form.slots != decoded->row.element.slots))
		breach(least, SMLM_ISA_REASON_SHAPE_NOT_ACCEPTED);
#endif
	if (decoded->row.trailing != SMLM_ISA_TRAILING_FIELD &&
	    decoded->row.trailing != SMLM_ISA_TRAILING_FIELD_ADDEND)
		return;
	(void)smlm_isa_operand_lookup(decoded->row.a, &value);
#if defined(SMLM_ADMISSION_SEED_NARROW_SUM)
	if ((uint8_t)(decoded->after + smlm_operand_span(&value)) > shape.slots)
		breach(least, SMLM_ISA_REASON_FIELD_OUTSIDE_SHAPE);
#elif !defined(SMLM_ADMISSION_SEED_NO_FIELD_RULE)
	if (decoded->after + smlm_operand_span(&value) > shape.slots)
		breach(least, SMLM_ISA_REASON_FIELD_OUTSIDE_SHAPE);
#endif
}

/*
 * The rules of a descriptor operand, judged against the schemas of code, which
 * admission has checked by the time any function is judged: the number is a
 * descriptor's (descriptor_out_of_range), and the slots of its message, which a
 * receive follows with the words of the origin, and one with a deadline
 * precedes with its outcome, lie in the frame (slot_out_of_frame); a message of
 * no slot that a send reads names none, so its B is zero
 * (unused_field_nonzero).  The slots are a byte, so the sums are exact.  The
 * seeded faults SMLM_ADMISSION_SEED_NO_ORIGIN and
 * SMLM_ADMISSION_SEED_NO_OUTCOME leave the origin and the outcome out.
 */
static void
message_operand_breach(smlm_isa_reason_t *least, const smlm_code_t *code,
    const smlm_decoded_t *decoded, uint32_t last_slot)
{
	smlm_message_figures_t message;

	if (decoded->row.trailing != SMLM_ISA_TRAILING_DESCRIPTOR)
		return;
	if (!smlm_code_message(code, decoded->unit, &message)) {
		breach(least, SMLM_ISA_REASON_DESCRIPTOR_OUT_OF_RANGE);
		return;
	}
	if (decoded->row.a == SMLM_ISA_OPERAND_MESSAGE_OUT ||
	    decoded->row.a == SMLM_ISA_OPERAND_MESSAGE_BY) {
#ifndef SMLM_ADMISSION_SEED_NO_ORIGIN
		message.slots += SMLM_ISA_ORIGIN_WORDS;
#endif
#ifndef SMLM_ADMISSION_SEED_NO_OUTCOME
		message.slots += decoded->row.a ==
		    SMLM_ISA_OPERAND_MESSAGE_BY;
#endif
		if (decoded->o.a + message.slots > last_slot + 1)
			breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
	} else if (message.slots == 0) {
		if (decoded->o.b != 0)
			breach(least, SMLM_ISA_REASON_UNUSED_FIELD_NONZERO);
	} else if (decoded->o.b + message.slots > last_slot + 1) {
		breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
	}
}

/*
 * Whether an instruction whose A has the role runs operations of the form.  A
 * role that is not here runs none.
 */
static bool
runs_form(smlm_isa_operand_t role, uint32_t form)
{
#ifdef SMLM_ADMISSION_SEED_ANY_FORM
	/* The seeded fault: every instruction runs every form. */
	if (form < SMLM_FORM_COUNT)
		return (true);
#endif
	if (role == SMLM_ISA_OPERAND_DEVICE_VALUES)
		return (form == SMLM_FORM_CALL);
	return ((role == SMLM_ISA_OPERAND_SCOPE ||
	    role == SMLM_ISA_OPERAND_SCOPE_RESULT) &&
	    form != SMLM_FORM_CALL);
}

/*
 * The rules of a call on a device, judged against the kinds of the needs: the
 * trailing unit names a need of the image (need_out_of_range) and the byte
 * after it an operation of its kind (operation_out_of_range) of a form that the
 * instruction runs (operation_of_other_form).  The ends of a scoped call have
 * their spans in their rows.  A call's arguments and results, whichever are
 * more, lie in the frame from A (slot_out_of_frame), and an operation of neither
 * names no slot, so its A is zero (unused_field_nonzero).  The seeded fault
 * SMLM_ADMISSION_SEED_NO_OPERATION_SPAN leaves the span out, and
 * SMLM_ADMISSION_SEED_ANY_FORM the form.
 */
static void
operation_breach(smlm_isa_reason_t *least, const smlm_code_t *code,
    const smlm_decoded_t *decoded, uint32_t last_slot)
{
	const smlm_operation_t *operation;
	const smlm_kind_t *kind;
	uint32_t slots;

	if (decoded->row.trailing != SMLM_ISA_TRAILING_OPERATION)
		return;
	if (decoded->unit >= code->need_count) {
		breach(least, SMLM_ISA_REASON_NEED_OUT_OF_RANGE);
		return;
	}
	kind = code->needs[decoded->unit];
	if (decoded->after >= kind->operation_count) {
		breach(least, SMLM_ISA_REASON_OPERATION_OUT_OF_RANGE);
		return;
	}
	operation = &kind->operations[decoded->after];
	if (!runs_form(decoded->row.a, operation->form))
		breach(least, SMLM_ISA_REASON_OPERATION_OF_OTHER_FORM);
	if (decoded->row.a != SMLM_ISA_OPERAND_DEVICE_VALUES)
		return;
	slots = operation->arguments > operation->results ?
	    operation->arguments : operation->results;
	if (slots == 0 && decoded->o.a != 0)
		breach(least, SMLM_ISA_REASON_UNUSED_FIELD_NONZERO);
#ifndef SMLM_ADMISSION_SEED_NO_OPERATION_SPAN
	if (slots > 0 && decoded->o.a + slots - 1 > last_slot)
		breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
#else
	(void)last_slot;
#endif
}

/* An operand plus a span, in field_breach below. */
static_assert((uint64_t)SMLM_ISA_OPERAND_VALUES * 2 <= UINT32_MAX,
    "an operand and a span do not fit a uint32_t");

/*
 * The rules on one operand field of an instruction of the row, whose value
 * is v and whose operand role is use: a
 * field that names no slot, of a counted operand whose count is 0, is zero
 * (unused_field_nonzero); an immediate lies in the range of
 * the row (immediate_out_of_range); every slot of a slot operand's
 * span, the longer of the slots the step reads and writes, lies in the
 * frame (slot_out_of_frame).  The span of a counted operand is count, the
 * instruction's B, once that count lies in its range, and with a count of
 * 0 the operand names no slot and is unused.  The row names no opcode here,
 * so a new instruction brings a role and a range and no case.  v is below
 * SMLM_ISA_OPERAND_VALUES and so is a span (count is a B operand, and a row's
 * reads and writes are bytes), so v + span is below their sum, which the
 * assertion before this comment keeps in a uint32_t.
 */
static void
field_breach(smlm_isa_reason_t *least, const smlm_row_t *row,
    smlm_isa_operand_t use, uint32_t v, uint32_t count, uint32_t last_slot)
{
	smlm_isa_operand_info_t info = { .immediate = false };
	uint32_t span;

	/* Every use has its row. */
	(void)smlm_isa_operand_lookup(use, &info);
	span = smlm_operand_span(&info);
	if (info.counted)
		span = count;
	if (span == 0 && !info.immediate && v != 0)
		breach(least, SMLM_ISA_REASON_UNUSED_FIELD_NONZERO);
	if (info.immediate && (v < row->low || v > row->high))
		breach(least, SMLM_ISA_REASON_IMMEDIATE_OUT_OF_RANGE);
	/*
	 * A count outside its range spans nothing: immediate_out_of_range
	 * refuses it alone, and no span is derived from it.
	 */
	if (info.counted && (count < row->low || count > row->high))
		span = 0;
	if (span > 0 && v + span - 1 > last_slot)
		breach(least, SMLM_ISA_REASON_SLOT_OUT_OF_FRAME);
}

/*
 * The top of the range of the immediate of opcode: MAXSTEP less the row's cost
 * for a count that the
 * price includes, which the row does not state, and otherwise the row's.
 * spec/isa keeps every cost between 1 and MAXSTEP, so this does not wrap.
 */
static uint32_t
immediate_high(const smlm_isa_opcode_info_t *opcode)
{
	if (opcode->pricing == SMLM_ISA_PRICING_TABLE_PLUS_COUNT)
		return (SMLM_ISA_MAXSTEP - (uint32_t)opcode->cost);
	return ((uint32_t)opcode->high);
}

/*
 * Notes that an instruction breaks rule: *least, the rule of least rank it
 * breaks so far or NO_BREACH, becomes rule when rule ranks lower.  The value
 * of a rule is its rank, so the comparison is the generated order.
 */
static void
breach(smlm_isa_reason_t *least, smlm_isa_reason_t rule)
{
	if (*least == NO_BREACH || rule < *least)
		*least = rule;
}

/*
 * Admitted code is written into storage whose bytes are zero first, so its
 * padding holds no residue of the stack.  This is the one place the caller's
 * storage becomes admitted code; the runtime's build without strict aliasing
 * lets it, whatever type the caller declared the storage with.
 */
static const smlm_code_t *
store(smlm_code_storage_t *storage, const smlm_code_t *code)
{
	smlm_code_t *stored;
	size_t i;

	for (i = 0; i < sizeof(storage->admission_only); i++)
		storage->admission_only[i] = 0;
	stored = (smlm_code_t *)(void *)storage;
	/* Whole: a field added to smlm_code_t cannot be left behind. */
	*stored = *code;
	return (stored);
}

static void
refuse_form(smlm_refusal_t *refusal, smlm_image_form_rule_t rule,
    bool names_function, smlm_function_id_t function)
{
	*refusal = (smlm_refusal_t){
		.kind = SMLM_REFUSAL_FORM,
		.form = {
			.rule = rule,
			.names_function = names_function,
			.function = function,
		},
	};
}

static void
refuse_instruction(smlm_refusal_t *refusal, smlm_isa_reason_t rule,
    smlm_function_id_t function, smlm_code_units_t pc)
{
	*refusal = (smlm_refusal_t){
		.kind = SMLM_REFUSAL_INSTRUCTION,
		.instruction = {
			.rule = rule,
			.function = function,
			.pc = pc,
		},
	};
}

/* The function id: its entry, its end and its last slot. */
static void
function_of(const smlm_code_t *code, uint32_t id, smlm_function_t *function)
{
	smlm_function_word_t word;

	word = smlm_function_word_at(code->functions, smlm_function_id(id));
	function->entry = word.entry;
	function->end = id + 1 < code->functions.count ?
	    smlm_function_word_at(code->functions,
	    smlm_function_id(id + 1)).entry : smlm_code_units(code->bytes);
	function->last_slot = word.last_slot;
}

/*
 * The instruction-start map of one function: a bit for each of its bytes, bit
 * 0 its first.  map_at() is the bit of the byte at pc of function, a PC from
 * its entry to below its end, so it lies in a map of the function's bytes.  The
 * seeded fault SMLM_ADMISSION_SEED_SECTION_MAP counts it from the start of the
 * code section, so the starts of a later function lie past the scratch memory.
 */
static size_t
map_at(const smlm_function_t *function, uint32_t pc)
{
#ifdef SMLM_ADMISSION_SEED_SECTION_MAP
	(void)function;
	return (pc);
#else
	return (pc - function->entry.raw);
#endif
}

/* The bytes of the map of a function of code_bytes bytes: at most 2 MiB. */
static size_t
map_bytes_of(uint32_t code_bytes)
{
	return (((size_t)code_bytes + 7) / 8);
}

static void
map_clear(uint8_t *map, size_t bytes)
{
	size_t i;

	for (i = 0; i < bytes; i++)
		map[i] = 0;
}

static void
map_set(uint8_t *map, size_t at)
{
	map[at / 8] = (uint8_t)(map[at / 8] | 1u << at % 8);
}

static bool
map_has(const uint8_t *map, size_t at)
{
	return ((map[at / 8] >> at % 8 & 1u) != 0);
}

/*
 * The shape rules of spec/image, in one pass over the shape
 * section, once the rules on form have passed and before any function is
 * admitted, since the closure rule reads the count of functions.  The
 * section's size is judged first, from its byte count and the count in its
 * head alone; then each entry is read once, in table order, and the rule
 * of least rank it breaks is kept when it ranks below every rule an entry
 * before it broke, so the refusal is the first rule by rank at the least
 * shape ID that breaks it.  The one other read is the kind of the shape a
 * vector names.  On success *code holds the table.
 */
static bool
shapes_admitted(const smlm_sections_t *sections, smlm_code_t *code,
    smlm_refusal_t *refusal)
{
	smlm_image_shape_rule_t least, rule;
	uint32_t at, count, x;
	size_t bytes, end;

	bytes = sections->shapes_bytes;
	code->shapes = sections->shapes;
	code->shape_count = 0;
	code->bitmap_words = 0;
	if (bytes == 0)
		return (true);
	if (bytes < SMLM_IMAGE_SHAPE_HEAD_SIZE ||
	    bytes % SMLM_IMAGE_WORD_BYTES != 0) {
		refuse_shape(refusal, SMLM_IMAGE_SHAPE_RULE_SHAPE_SECTION_SIZE,
		    false, smlm_shape_id(0));
		return (false);
	}
	count = smlm_load_le(sections->shapes +
	    SMLM_IMAGE_SHAPE_HEAD_SHAPE_COUNT_OFFSET,
	    SMLM_IMAGE_SHAPE_HEAD_SHAPE_COUNT_SIZE);
	/* The count is tested against its bound before the end is computed. */
	end = count > SMLM_IMAGE_MAX_TABLE_SHAPES ? 0 :
	    SMLM_IMAGE_SHAPE_HEAD_SIZE + (size_t)count * smlm_shape_entry_bytes();
	if (count > SMLM_IMAGE_MAX_TABLE_SHAPES || end > bytes) {
		refuse_shape(refusal, SMLM_IMAGE_SHAPE_RULE_SHAPE_SECTION_SIZE,
		    false, smlm_shape_id(0));
		return (false);
	}
	code->shape_count = count;
	/*
	 * Every bitmap a shape can name ends below 2^27 + 2^11 words, so a
	 * count of bitmap words held at UINT32_MAX gives the verdict that the
	 * true count of a larger section gives.
	 */
	code->bitmap_words = (bytes - end) / SMLM_IMAGE_WORD_BYTES > UINT32_MAX ?
	    UINT32_MAX : (uint32_t)((bytes - end) / SMLM_IMAGE_WORD_BYTES);

	least = NO_SHAPE_BREACH;
	at = 0;
	for (x = 0; x < count; x++) {
		rule = shape_breach(code, x);
		if (rule != NO_SHAPE_BREACH &&
		    (least == NO_SHAPE_BREACH || rule < least)) {
			least = rule;
			at = x;
		}
	}
	if (least != NO_SHAPE_BREACH) {
		refuse_shape(refusal, least, true,
		    smlm_shape_id(at + SMLM_IMAGE_BUILTIN_SHAPES));
		return (false);
	}
	return (true);
}

/*
 * The rule of least rank that the entry at index x breaks, or
 * NO_SHAPE_BREACH: the shape rules of spec/image that are about one shape,
 * each as its rule there states it, tried from the least rank.
 */
static smlm_image_shape_rule_t
shape_breach(const smlm_code_t *code, uint32_t x)
{
	smlm_image_kind_fields_info_t uses = { .width = false };
	smlm_image_shape_kind_info_t kind = { .writable = false };
	smlm_shape_t s = { .slots = 0 }, target;

	(void)smlm_shapes_find(smlm_code_shapes(code),
	    smlm_shape_id(x + SMLM_IMAGE_BUILTIN_SHAPES), &s);
	if (!smlm_image_shape_kind_lookup((uint8_t)s.kind, &kind) ||
	    !smlm_image_kind_fields_lookup((uint8_t)s.kind, &uses))
		return (SMLM_IMAGE_SHAPE_RULE_SHAPE_KIND_UNKNOWN);
	if (s.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY &&
	    s.width > SMLM_IMAGE_MAX_PACKED_WIDTH)
		return (SMLM_IMAGE_SHAPE_RULE_SHAPE_WIDTH_UNKNOWN);
	/*
	 * A field the kind does not use, slots of a packed array, or a bitmap
	 * index where no bitmap is read.
	 */
	if ((!uses.width && s.width != 0) || (!uses.slots && s.slots != 0) ||
	    (!uses.bitmap_index && s.bitmap_index != 0) ||
	    (!uses.link && s.link != 0) || (s.width > 0 && s.slots != 0) ||
	    (s.slots == 0 && s.bitmap_index != 0))
		return (SMLM_IMAGE_SHAPE_RULE_SHAPE_FIELD_UNUSED);
	/*
	 * A bitmap shape's payload over its limit, or an array's element run
	 * over the element bound, which keeps an element row's price within
	 * MAXSTEP.
	 */
	if ((kind.described == SMLM_IMAGE_DESCRIPTION_BITMAP &&
	    s.slots > SMLM_IMAGE_OBJECT_PAYLOAD_WORDS) ||
	    (s.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY &&
	    s.slots > SMLM_IMAGE_ELEMENT_WORDS))
		return (SMLM_IMAGE_SHAPE_RULE_SHAPE_TOO_LARGE);
	/* At most 2^27 - 1 plus 2^11: no overflow in 32 bits. */
	if (s.slots > 0 && s.bitmap_index + (s.slots +
	    SMLM_IMAGE_BITMAP_WORD_BITS - 1) / SMLM_IMAGE_BITMAP_WORD_BITS >
	    code->bitmap_words)
		return (SMLM_IMAGE_SHAPE_RULE_SHAPE_BITMAP_OUTSIDE);
	if (s.kind == SMLM_IMAGE_SHAPE_KIND_CLOSURE &&
	    s.link >= code->functions.count)
		return (SMLM_IMAGE_SHAPE_RULE_CLOSURE_FUNCTION_MISSING);
	if (s.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR) {
		if (!smlm_shapes_find(smlm_code_shapes(code),
		    smlm_shape_id(s.link), &target) ||
		    target.kind != SMLM_IMAGE_SHAPE_KIND_ARRAY)
			return (SMLM_IMAGE_SHAPE_RULE_VECTOR_NAMES_NO_ARRAY);
	}
	return (NO_SHAPE_BREACH);
}

static void
refuse_shape(smlm_refusal_t *refusal, smlm_image_shape_rule_t rule,
    bool names_shape, smlm_shape_id_t shape)
{
	*refusal = (smlm_refusal_t){
		.kind = SMLM_REFUSAL_SHAPE,
		.shape = {
			.rule = rule,
			.names_shape = names_shape,
			.shape = shape,
		},
	};
}
