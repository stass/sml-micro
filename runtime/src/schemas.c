/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Admission of the schema section (schemas.h).
 *
 * One forward pass judges a table.  It keeps a level for each entry that is
 * open, a datatype or a vector, with the one run of it being read; the root
 * run is the level below them all.  Each slot an entry takes is held, as the
 * pass meets it, to the place it lands in: the message, a flat datatype's
 * layout, the one reference of a nullable datatype, or the shape of an object
 * or of a vector's element.
 *
 * The pass derives the figures as it goes.  A choice is one constructor for
 * every datatype a value passes through.  The figures are the most or the
 * fewest over all choices, and none of them needs the choices one by one:
 * each is the most of a sum over the entries of a run, so the most of a run is
 * the sum of the most of its entries, and of a datatype the most of its
 * alternatives.
 *
 * The bytes a message has left under the limit go to one counted object,
 * whose elements add words at some rate: its growth.  For one growth, what a
 * choice comes to is again a sum over its entries, once it is multiplied by
 * the growth's bytes, so one pass finds the most of the choices that hold an
 * object of that growth.  The same holds for the words left and the bytes of
 * the largest encoding.  A table is therefore passed over once, and once more
 * for each growth it has, in the order of the growths, so none is listed.
 */

#include "schemas.h"

#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"
#include "units.h"

enum {
	WORD = SMLM_IMAGE_WORD_BYTES,
	LEVELS = SMLM_CODEC_TABLE_LEVELS,
	BITMAP_BITS = SMLM_IMAGE_BITMAP_WORD_BITS,
	TAG_SLOTS = 1,	/* of a flat datatype */
	LAYOUT_WORDS = (SMLM_CODEC_TABLE_SLOTS + BITMAP_BITS - 1) / BITMAP_BITS,
	/* The object of a byte string, a packed vector or elements of no slot. */
	COUNTED_WORDS = SMLM_CODEC_OBJECT_HEADER_WORDS + SMLM_CODEC_COUNT_WORDS,
};

/* No choice, in place of a weight. */
#define	NONE	INT32_MIN

/*
 * Weights fit in 32 bits.  The first pass multiplies by no growth and adds at
 * most the objects of SMLM_CODEC_TABLE_NODES entries.  The later ones follow
 * only a table whose choices all keep within the bounds on objects and words, so a
 * choice fills at most the words and slots below, each from at most eight
 * bytes (a tag and a count or a wide tag), and an element from four a slot.
 */
enum {
	CHOICE_SLOTS = SMLM_CODEC_TABLE_SLOTS + SMLM_CODEC_SENDABLE_SLOTS,
	ELEMENT_BYTES = SMLM_CODEC_SLOT_BYTES * SMLM_CODEC_TABLE_SLOTS,
};
static_assert((int64_t)8 * CHOICE_SLOTS * ELEMENT_BYTES < INT32_MAX / 4,
    "a weight fits in 32 bits");

/*
 * How a counted object grows: words more for each least to most bytes more.
 * An object that does not grow has none, all zero.
 */
typedef struct growth growth_t;

struct growth {
	uint32_t	words;
	uint32_t	least;
	uint32_t	most;
};

/* What an entry takes itself, with every count zero. */
typedef struct amounts amounts_t;

struct amounts {
	uint32_t	words;		/* of its objects, headers included */
	uint32_t	part_filled;	/* its objects whose last word may be */
	uint32_t	objects;
	uint32_t	bytes;
};

/*
 * The most any choice weighs, and the most of those that hold an object of the
 * growth the pass is for, or NONE.
 */
typedef struct heaviest heaviest_t;

struct heaviest {
	int32_t	any;
	int32_t	growing;
};

/* The most and the fewest over the choices of a run, a datatype or an entry. */
typedef struct extremes extremes_t;

struct extremes {
	uint32_t	objects;
	uint32_t	words;		/* with the part-filled ones */
	uint32_t	least;		/* bytes */
	uint32_t	most;
	heaviest_t	grown_words;	/* times the growth's least bytes */
	heaviest_t	grown_bytes;	/* times the growth's words */
};

/* Where the slots of a run land. */
typedef enum place {
	IN_MESSAGE = 1,
	IN_LAYOUT,	/* of a flat datatype, behind its tag */
	IN_REFERENCE,	/* the slot of a nullable datatype */
	IN_BOX,		/* the payload of a constructor's object */
	IN_ELEMENT,	/* an element of a vector */
} place_t;

typedef struct level level_t;

struct level {
	/* The entry.  Every index is one of the section's words. */
	uint32_t	entry;
	uint32_t	next;		/* where it says the entry after it is */
	uint32_t	alternative;	/* the next one to judge */
	uint32_t	alternatives;	/* the end of its alternatives */
	uint32_t	constructor;	/* the number of the next one */
	uint32_t	tag;		/* the bytes of its tag */
	uint32_t	layout[LAYOUT_WORDS];
	extremes_t	choices;	/* of the alternatives judged */
	uint32_t	flat_slots;	/* of its layout */
	uint8_t		representation;
	bool		has_run;
	bool		has_nullary;

	/* The open run. */
	uint8_t		place;
	uint8_t		width;		/* of a packed element, or 0 */
	uint8_t		leaf_bytes;	/* of the last entry, a number, or 0 */
	smlm_shape_id_t	shape;		/* whose bitmap the slots follow */
	uint32_t	slots;		/* there are to fill */
	uint32_t	filled;
	uint32_t	entries;
	extremes_t	run;
};

/*
 * The pass over a table, in the memory that admission is lent: a level for
 * each run that may be open, and one for a datatype without a run in the last.
 */
typedef struct pass pass_t;

struct pass {
	const smlm_code_t	*code;
	const uint8_t		*section;
	smlm_refusal_t		*refusal;
	uint32_t		 descriptor;
	uint32_t		 start;		/* the table's first word */
	uint32_t		 stop;		/* the word after its last */
	uint32_t		 at;		/* the next word */
	uint32_t		 nodes;
	uint32_t		 depth;		/* of the innermost level */
	growth_t		 growth;	/* the pass is for */
	growth_t		 next;		/* the least one above it */
	level_t			 levels[LEVELS + 1];
};

/* No rule broken: a rule's value is its rank, and ranks start at 1. */
#define	NO_BREACH	((smlm_image_schema_rule_t)0)

static_assert(sizeof(pass_t) <= SMLM_SCHEMAS_SCRATCH_BYTES,
    "SMLM_SCHEMAS_SCRATCH_BYTES is too small for a pass");

static const extremes_t no_entry = { .grown_words = { .growing = NONE },
    .grown_bytes = { .growing = NONE } };
static const extremes_t no_choice = { .least = UINT32_MAX,
    .grown_words = { .any = NONE, .growing = NONE },
    .grown_bytes = { .any = NONE, .growing = NONE } };

static bool	close_entry(pass_t *p, const extremes_t *entry);
static bool	next_run(pass_t *p);

/* The order of the growths, none first. */
static bool
before(growth_t a, growth_t b)
{
	if (a.words != b.words)
		return (a.words < b.words);
	return (a.least != b.least ? a.least < b.least : a.most < b.most);
}

/* An entry that takes own and grows as growth. */
static extremes_t
weighed(pass_t *p, amounts_t own, growth_t growth)
{
	const growth_t g = p->growth;
	const uint32_t words = own.words + own.part_filled;
	extremes_t e = { .objects = own.objects, .words = words,
	    .least = own.bytes, .most = own.bytes,
	    .grown_words = { .any = (int32_t)(words * g.least) -
	    (int32_t)(own.bytes * g.words), .growing = NONE },
	    .grown_bytes = { .any = (int32_t)(own.bytes * g.words) -
	    (int32_t)(own.words * g.most), .growing = NONE } };

	if (growth.words == 0)
		return (e);
	if (before(g, growth)) {
		if (p->next.words == 0 || before(growth, p->next))
			p->next = growth;
	} else if (!before(growth, g)) {
		e.grown_words.growing = e.grown_words.any;
		e.grown_bytes.growing = e.grown_bytes.any;
	}
	return (e);
}

/*
 * The one object of a byte string or a vector of packed elements, whose count
 * takes bytes bytes: each word of it after the count holds four.
 */
static extremes_t
packed_object(pass_t *p, uint32_t bytes)
{
	return (weighed(p, (amounts_t){ .words = COUNTED_WORDS,
	    .part_filled = 1, .objects = 1, .bytes = bytes },
	    (growth_t){ .words = 1, .least = SMLM_CODEC_SLOT_BYTES,
	    .most = SMLM_CODEC_SLOT_BYTES }));
}

static int32_t
heavier(int32_t a, int32_t b)
{
	return (a > b ? a : b);
}

/* Two in a row: where one of them must grow, the other is any choice. */
static heaviest_t
joined(heaviest_t a, heaviest_t b)
{
	return ((heaviest_t){ .any = a.any + b.any, .growing = heavier(
	    a.growing == NONE ? NONE : a.growing + b.any,
	    b.growing == NONE ? NONE : a.any + b.growing) });
}

static extremes_t
beside(const extremes_t *a, const extremes_t *b)
{
	return ((extremes_t){ .objects = a->objects + b->objects,
	    .words = a->words + b->words, .least = a->least + b->least,
	    .most = a->most + b->most,
	    .grown_words = joined(a->grown_words, b->grown_words),
	    .grown_bytes = joined(a->grown_bytes, b->grown_bytes) });
}

static uint32_t
larger(uint32_t a, uint32_t b)
{
	return (a > b ? a : b);
}

static heaviest_t
either(heaviest_t a, heaviest_t b)
{
	return ((heaviest_t){ .any = heavier(a.any, b.any),
	    .growing = heavier(a.growing, b.growing) });
}

/* One more choice of a datatype. */
static void
choose(extremes_t *of, const extremes_t *c)
{
	*of = (extremes_t){ .objects = larger(of->objects, c->objects),
	    .words = larger(of->words, c->words),
	    .least = of->least < c->least ? of->least : c->least,
	    .most = larger(of->most, c->most),
	    .grown_words = either(of->grown_words, c->grown_words),
	    .grown_bytes = either(of->grown_bytes, c->grown_bytes) };
}

static uint32_t
field(uint32_t word, smlm_image_word_field_t name)
{
	smlm_image_word_field_info_t info = { .width = 0 };

	(void)smlm_image_word_field_lookup(name, &info);
	return (smlm_bits(word, info.shift, info.width));
}

/* Refuses the table for the word at index word of the section. */
static bool
refused(const pass_t *p, smlm_image_schema_rule_t rule, uint32_t word)
{
	*p->refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_SCHEMA,
	    .schema = { .rule = rule, .names_descriptor = true,
	    .descriptor = p->descriptor, .names_word = true, .word = word } };
	return (false);
}

/* The next word of the table; next_run() loads the alternatives it passes. */
static bool
take(pass_t *p, uint32_t *word)
{
	if (p->at >= p->stop)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_TABLE_CUT_SHORT,
		    p->at));
	*word = smlm_load_le(p->section + (size_t)p->at * WORD, WORD);
	p->at++;
	return (true);
}

/* The next word, one of a run, with every field its kind does not use zero. */
static bool
take_run_word(pass_t *p, uint32_t *word)
{
	smlm_image_run_fields_info_t uses;

	if (!take(p, word))
		return (false);
	if (!smlm_image_run_fields_lookup((uint8_t)field(*word,
	    SMLM_IMAGE_WORD_FIELD_RUN_KIND), &uses) ||
	    (!uses.representation && field(*word,
	    SMLM_IMAGE_WORD_FIELD_REPRESENTATION) != 0) ||
	    (!uses.leaves && field(*word,
	    SMLM_IMAGE_WORD_FIELD_LEAVES) != 0) ||
	    (!uses.unused_slots && field(*word,
	    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS) != 0))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MALFORMED,
		    p->at - 1));
	return (true);
}

/* The word of the object that a run fills, by its shape. */
static bool
take_object(pass_t *p, smlm_shape_id_t *shape)
{
	uint32_t word;

	if (!take_run_word(p, &word))
		return (false);
	if (field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND) !=
	    SMLM_IMAGE_RUN_KIND_OBJECT)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MISPLACED,
		    p->at - 1));
	*shape = smlm_shape_id(field(word,
	    SMLM_IMAGE_WORD_FIELD_NAMES));
	return (true);
}

/* The index of the next word in its table. */
static uint32_t
here(const pass_t *p)
{
	return (p->at - p->start);
}

/* Counts entries and alternatives, which a table has a bounded number of. */
static bool
count_nodes(pass_t *p, uint32_t nodes, uint32_t word)
{
	p->nodes += nodes;
	return (p->nodes <= SMLM_CODEC_TABLE_NODES || refused(p,
	    SMLM_IMAGE_SCHEMA_RULE_TABLE_TOO_LARGE, word));
}

/* Whether slot index of the flat datatype of level may hold a reference. */
static bool
layout_marks(const level_t *level, uint32_t index)
{
	return ((level->layout[index / BITMAP_BITS] >>
	    index % BITMAP_BITS & 1) != 0);
}

/*
 * Opens a run of the innermost level, for the entry or the alternative at
 * word.  A level's number is that of the runs around its own.
 */
static bool
open_run(pass_t *p, uint32_t word, place_t place, uint32_t slots)
{
	level_t *level = &p->levels[p->depth];

	if (p->depth >= LEVELS)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_TABLE_TOO_DEEP, word));
	level->place = (uint8_t)place;
	level->slots = slots;
	level->filled = 0;
	level->entries = 0;
	level->run = no_entry;
	return (true);
}

/* Whether slot index of the shape that the open run fills is a reference. */
static bool
shape_marks(const pass_t *p, const level_t *level, uint32_t index)
{
	return ((smlm_code_shape_bitmap(p->code, level->shape,
	    index / BITMAP_BITS) >> index % BITMAP_BITS & 1) != 0);
}

/*
 * The next slot of the open run, which the entry at word takes, against the
 * place it lands in: a scalar or a reference, which may be null if nullable.
 */
static bool
fill(pass_t *p, uint32_t word, bool reference, bool nullable)
{
	level_t *level = &p->levels[p->depth];
	const uint32_t index = level->filled++;

	switch ((place_t)level->place) {
	case IN_MESSAGE:
		if (index >= level->slots)
			return (refused(p, SMLM_IMAGE_SCHEMA_RULE_TOO_MANY_SLOTS,
			    word));
		break;
	case IN_LAYOUT:
		if (index >= level->slots)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_ALTERNATIVE_SLOTS_DIFFER, word));
		if (layout_marks(level, index + TAG_SLOTS) != reference)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_SLOT_KIND_DIFFERS, word));
		break;
	case IN_REFERENCE:
		if (index >= level->slots)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_ALTERNATIVE_SLOTS_DIFFER, word));
		if (!reference)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_SLOT_KIND_DIFFERS, word));
		if (nullable)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_NULLABLE_PAYLOAD_NULLABLE, word));
		break;
	case IN_BOX:
		if (index >= level->slots ||
		    shape_marks(p, level, index) != reference)
			return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SHAPE_DIFFERS,
			    word));
		break;
	case IN_ELEMENT:
		if (reference)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_ELEMENT_HOLDS_OBJECT, word));
		if (index >= level->slots || shape_marks(p, level, index))
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_VECTOR_SHAPE_DIFFERS, word));
		break;
	}
	return (true);
}

/* Adds an entry whose slots are filled to the open run. */
static void
add_entry(pass_t *p, const extremes_t *entry, uint32_t leaf_bytes)
{
	level_t *level = &p->levels[p->depth];

	level->run = beside(&level->run, entry);
	level->leaf_bytes = (uint8_t)leaf_bytes;
	level->entries++;
}

/* What a leaf that a word of a table names is on the wire and in slots. */
static bool
leaf_of(uint32_t names, smlm_codec_leaf_info_t *info)
{
	static_assert(SMLM_IMAGE_TABLE_LEAF_COUNT + 2 == SMLM_CODEC_LEAF_COUNT,
	    "a table names every leaf but unit and the vector");
#define	LEAF(name)							\
	case SMLM_IMAGE_TABLE_LEAF_##name:				\
		return (smlm_codec_leaf_lookup(SMLM_CODEC_LEAF_##name, info))

	switch (names) {
	LEAF(U8);
	LEAF(I8);
	LEAF(CHAR);
	LEAF(U16);
	LEAF(I16);
	LEAF(U32);
	LEAF(I32);
	LEAF(U64);
	LEAF(I64);
	LEAF(F32);
	LEAF(REAL);
	LEAF(PID);
	LEAF(SERVICE);
	LEAF(REPLY_TO);
	LEAF(BYTES);
	LEAF(STRING);
	default:
		return (false);
	}
#undef	LEAF
}

static bool
leaf(pass_t *p, uint32_t word, uint32_t names)
{
	smlm_codec_leaf_info_t info;
	extremes_t e;
	bool object = false;

	if (!leaf_of(names, &info))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_ENTRY_TYPE_UNKNOWN,
		    word));
	if (!count_nodes(p, 1, word))
		return (false);
	for (const char *slot = info.slots; *slot != '\0'; slot++) {
		object = object || *slot == 'r';
		if (!fill(p, word, *slot == 'r', false))
			return (false);
	}
	/* The leaf that takes a reference is a string of bytes. */
	e = object ? packed_object(p, (uint32_t)info.bytes) :
	    weighed(p, (amounts_t){ .bytes = (uint32_t)info.bytes },
	    (growth_t){ .words = 0 });
	add_entry(p, &e, (uint32_t)info.bytes);
	return (true);
}

/*
 * The level of the entry at word, for the caller to enter once the slots the
 * entry takes in the open run are filled.
 */
static level_t *
level_for(pass_t *p, uint32_t word, uint32_t next)
{
	level_t *level = &p->levels[p->depth + 1];

	*level = (level_t){ .entry = word, .next = next, .choices = no_choice };
	return (level);
}

static bool
open_vector(pass_t *p, uint32_t word, uint32_t names)
{
	smlm_shape_t array, vector;
	smlm_shape_id_t shape;
	level_t *level;

	if (!count_nodes(p, 1, word) || !fill(p, word, true, false))
		return (false);
	level = level_for(p, word, names);
	p->depth++;
	if (!take_object(p, &shape) || !open_run(p, word, IN_ELEMENT, 0))
		return (false);
	if (!smlm_code_shape(p->code, shape, &vector) ||
	    vector.kind != SMLM_IMAGE_SHAPE_KIND_VECTOR ||
	    !smlm_code_shape(p->code, smlm_shape_id(vector.link), &array))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_VECTOR_SHAPE_DIFFERS,
		    p->at - 1));
	level->shape = smlm_shape_id(vector.link);
	level->width = (uint8_t)array.width;
	level->slots = smlm_element_slots(&array);
	return (true);
}

/* The vector whose element's run ended at the end mark word. */
static bool
close_vector(pass_t *p, uint32_t word)
{
	const level_t *level = &p->levels[p->depth];
	const uint32_t slots = level->slots;
	smlm_codec_leaf_info_t vector = { .bytes = 0 };
	uint32_t bytes;
	extremes_t e;

	(void)smlm_codec_leaf_lookup(SMLM_CODEC_LEAF_VECTOR, &vector);
	bytes = (uint32_t)vector.bytes;
	if (level->filled != slots || (level->width > 0 &&
	    (level->entries != 1 || level->leaf_bytes != level->width)))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_VECTOR_SHAPE_DIFFERS,
		    word));
	if (level->width > 0)
		e = packed_object(p, bytes);
	else if (slots == 0)
		e = weighed(p, (amounts_t){ .words = COUNTED_WORDS,
		    .objects = 1, .bytes = bytes }, (growth_t){ .words = 0 });
	else
		/* An entry with a slot reads a byte, so least is not zero. */
		e = weighed(p, (amounts_t){
		    .words = SMLM_CODEC_OBJECT_HEADER_WORDS, .objects = 1,
		    .bytes = bytes }, (growth_t){ .words = slots,
		    .least = level->run.least, .most = level->run.most });
	return (close_entry(p, &e));
}

/* The entry of the innermost level, which ends before the next word. */
static bool
close_entry(pass_t *p, const extremes_t *entry)
{
	const level_t *level = &p->levels[p->depth];

	if (level->next != here(p))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_RUN_MISPLACED,
		    level->entry));
	p->depth--;
	add_entry(p, entry, 0);
	return (true);
}

/* The layout of a flat datatype of slots slots, a bit for each. */
static bool
take_layout(pass_t *p, level_t *level, uint32_t slots)
{
	for (uint32_t slot = 0; slot < slots; slot += BITMAP_BITS) {
		uint32_t *bits = &level->layout[slot / BITMAP_BITS];

		if (!take(p, bits))
			return (false);
		if (slots - slot < BITMAP_BITS && *bits >> (slots - slot) != 0)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MALFORMED,
			    p->at - 1));
	}
	return (true);
}

static bool
open_datatype(pass_t *p, uint32_t word, uint32_t value)
{
	const uint32_t representation = field(value,
	    SMLM_IMAGE_WORD_FIELD_REPRESENTATION);
	const bool flat = representation == SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;
	const bool nullable = representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_NULLABLE;
	uint32_t constructors, size, slots;
	level_t *level;

	if (!take(p, &size))
		return (false);
	constructors = field(size,
	    SMLM_IMAGE_WORD_FIELD_CONSTRUCTORS);
	slots = field(size, SMLM_IMAGE_WORD_FIELD_FLAT_SLOTS);
	if ((!flat && !nullable &&
	    representation != SMLM_IMAGE_TABLE_REPRESENTATION_BOXED) ||
	    (!flat && slots != 0))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MALFORMED,
		    flat ? word : p->at - 1));
	if (!count_nodes(p, 1 + constructors, word))
		return (false);
	if (constructors == 0)
		return (refused(p,
		    SMLM_IMAGE_SCHEMA_RULE_DATATYPE_WITHOUT_CONSTRUCTOR, word));
	/* One constructor has no tag, so only its object is on the wire. */
	if (constructors == 1 && (flat || nullable))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_ENTRY_READS_NOTHING,
		    word));
	if (slots > SMLM_CODEC_TABLE_SLOTS)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_TABLE_TOO_WIDE, word));
	if (nullable && constructors != 2)
		return (refused(p,
		    SMLM_IMAGE_SCHEMA_RULE_NULLABLE_CTORS_DIFFER, word));

	level = level_for(p, word, field(value,
	    SMLM_IMAGE_WORD_FIELD_NAMES));
	level->representation = (uint8_t)representation;
	level->flat_slots = slots;
	level->tag = constructors == 1 ? 0 : constructors <= 256 ? 1 : 2;
	if (!take_layout(p, level, slots))
		return (false);
	if (flat && layout_marks(level, 0))
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SLOT_KIND_DIFFERS,
		    word));
	/*
	 * A boxed datatype's reference is null only where an alternative is,
	 * which alternative() holds against a nullable datatype around it.
	 */
	for (uint32_t slot = 0; slot < (flat ? slots : 1); slot++)
		if (!fill(p, word, !flat || layout_marks(level, slot),
		    flat || nullable))
			return (false);
	if (constructors > p->stop - p->at)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_TABLE_CUT_SHORT,
		    p->stop));
	level->alternative = p->at;
	p->at += constructors;
	level->alternatives = p->at;
	p->depth++;
	return (next_run(p));
}

/*
 * Whether the word constant of the constant section starts an object of the
 * constructor's shape without a payload.
 */
static bool
is_singleton(const pass_t *p, uint32_t constructor, uint32_t constant)
{
	const smlm_constants_t constants = smlm_code_constants(p->code);
	smlm_shape_t shape;
	uint32_t header;

	if (constant >= constants.words ||
	    (constants.starts[constant / 32] >> constant % 32 & 1) == 0)
		return (false);
	header = smlm_load_le(constants.bytes + (size_t)constant * WORD, WORD);
	return (smlm_code_shape(p->code, smlm_shape_id(header >>
	    SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT), &shape) &&
	    shape.kind == SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR &&
	    shape.link == constructor && shape.slots == 0);
}

/*
 * The rule that an alternative without a run breaks, or 0: null, the first
 * constructor without a payload, a singleton, any later one, or a flat
 * datatype's tag alone.
 */
static smlm_image_schema_rule_t
nullary_breach(const pass_t *p, const level_t *level, uint32_t constructor,
    uint32_t kind, uint32_t operand)
{
	const bool boxed = level->representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_BOXED;
	const bool flat = level->representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;

	if (level->tag == 0)
		return (SMLM_IMAGE_SCHEMA_RULE_ENTRY_READS_NOTHING);
	switch (kind) {
	case SMLM_IMAGE_TABLE_ALTERNATIVE_EMPTY:
		if (!flat)
			return (SMLM_IMAGE_SCHEMA_RULE_ALTERNATIVE_UNWRITTEN);
		if (operand != level->flat_slots - TAG_SLOTS)
			return (SMLM_IMAGE_SCHEMA_RULE_ALTERNATIVE_SLOTS_DIFFER);
		return (NO_BREACH);
	case SMLM_IMAGE_TABLE_ALTERNATIVE_NULL:
		if (operand != 0)
			return (SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MALFORMED);
		if (flat)
			return (SMLM_IMAGE_SCHEMA_RULE_ALTERNATIVE_UNWRITTEN);
		if (level->has_nullary)
			return (boxed ?
			    SMLM_IMAGE_SCHEMA_RULE_NULL_CONSTRUCTOR_DIFFERS :
			    SMLM_IMAGE_SCHEMA_RULE_NULLABLE_CTORS_DIFFER);
		if (boxed && p->levels[p->depth - 1].place == IN_REFERENCE)
			return (
			    SMLM_IMAGE_SCHEMA_RULE_NULLABLE_PAYLOAD_NULLABLE);
		return (NO_BREACH);
	case SMLM_IMAGE_TABLE_ALTERNATIVE_SINGLETON:
		if (!boxed || !level->has_nullary ||
		    !is_singleton(p, constructor, operand))
			return (SMLM_IMAGE_SCHEMA_RULE_SINGLETON_DIFFERS);
		return (NO_BREACH);
	default:
		return (SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MALFORMED);
	}
}

/* The run of the constructor's alternative at word, into its object if boxed. */
static bool
open_payload(pass_t *p, level_t *level, uint32_t word, uint32_t constructor)
{
	smlm_shape_t shape;

	switch (level->representation) {
	case SMLM_IMAGE_TABLE_REPRESENTATION_FLAT:
		return (open_run(p, word, IN_LAYOUT,
		    level->flat_slots > 0 ? level->flat_slots - TAG_SLOTS : 0));
	case SMLM_IMAGE_TABLE_REPRESENTATION_NULLABLE:
		if (level->has_run)
			return (refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_NULLABLE_CTORS_DIFFER, word));
		level->has_run = true;
		return (open_run(p, word, IN_REFERENCE, 1));
	default:
		break;
	}
	if (!take_object(p, &level->shape) || !open_run(p, word, IN_BOX, 0))
		return (false);
	if (!smlm_code_shape(p->code, level->shape, &shape) ||
	    shape.kind != SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR ||
	    shape.link != constructor)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SHAPE_DIFFERS,
		    p->at - 1));
	if (shape.slots > SMLM_CODEC_TABLE_SLOTS)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_TABLE_TOO_WIDE,
		    p->at - 1));
	level->slots = shape.slots;
	return (true);
}

/*
 * Judges the alternatives of the innermost level, a datatype, up to the next
 * one with a run, which it opens; or closes the level.
 */
static bool
next_run(pass_t *p)
{
	level_t *level = &p->levels[p->depth];

	while (level->alternative < level->alternatives) {
		const uint32_t at = level->alternative++;
		const uint32_t constructor = level->constructor++;
		const uint32_t value = smlm_load_le(p->section +
		    (size_t)at * WORD, WORD);
		const uint32_t operand = field(value,
		    SMLM_IMAGE_WORD_FIELD_OPERAND);
		const uint32_t kind = field(value,
		    SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND);
		smlm_image_schema_rule_t rule;
		extremes_t tag;

		if (kind == SMLM_IMAGE_TABLE_ALTERNATIVE_RUN) {
			if (operand != here(p))
				return (refused(p,
				    SMLM_IMAGE_SCHEMA_RULE_RUN_MISPLACED, at));
			return (open_payload(p, level, at, constructor));
		}
		rule = nullary_breach(p, level, constructor, kind, operand);
		if (rule != NO_BREACH)
			return (refused(p, rule, at));
		level->has_nullary = true;
		tag = weighed(p, (amounts_t){ .bytes = level->tag },
		    (growth_t){ .words = 0 });
		choose(&level->choices, &tag);
	}
	return (close_entry(p, &level->choices));
}

/* The end mark at word, of the innermost level's open run. */
static bool
end_run(pass_t *p, uint32_t word, uint32_t value)
{
	level_t *level = &p->levels[p->depth];
	const uint32_t unused = field(value,
	    SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS);
	const uint32_t leaves = field(value,
	    SMLM_IMAGE_WORD_FIELD_LEAVES);
	const uint32_t want = level->place == IN_ELEMENT ?
	    SMLM_IMAGE_TABLE_LEAVING_ELEMENT : level->place == IN_BOX ?
	    SMLM_IMAGE_TABLE_LEAVING_OBJECT : SMLM_IMAGE_TABLE_LEAVING_INLINE;
	amounts_t own = { .bytes = level->tag };
	extremes_t choice;

	if (p->depth == 0)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MISPLACED,
		    word));
	if (unused != 0 && level->place != IN_LAYOUT)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MALFORMED,
		    word));
	if (field(value, SMLM_IMAGE_WORD_FIELD_NAMES) !=
	    level->entry - p->start)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_RUN_MISPLACED, word));
	if (leaves != want)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_END_ACTION_DIFFERS,
		    word));
	if (level->place == IN_ELEMENT)
		return (close_vector(p, word));
	if (level->entries == 0)
		return (refused(p, SMLM_IMAGE_SCHEMA_RULE_EMPTY_RUN, word));
	if (level->filled + unused != level->slots)
		return (refused(p, level->place == IN_BOX ?
		    SMLM_IMAGE_SCHEMA_RULE_SHAPE_DIFFERS :
		    SMLM_IMAGE_SCHEMA_RULE_ALTERNATIVE_SLOTS_DIFFER, word));
	if (level->place == IN_BOX) {
		own.words = SMLM_CODEC_OBJECT_HEADER_WORDS + level->slots;
		own.objects = 1;
	}
	choice = weighed(p, own, (growth_t){ .words = 0 });
	choice = beside(&choice, &level->run);
	choose(&level->choices, &choice);
	return (next_run(p));
}

/* One pass over the table, for the growth growth. */
static bool
table(pass_t *p, growth_t growth)
{
	uint32_t at, names, word;
	bool passes = true;

	p->at = p->start;
	p->nodes = 0;
	p->growth = growth;
	p->next = (growth_t){ .words = 0 };
	p->depth = 0;
	p->levels[0] = (level_t){ .place = IN_MESSAGE,
	    .slots = SMLM_CODEC_SENDABLE_SLOTS, .run = no_entry };
	while (passes && (p->depth > 0 || p->at < p->stop)) {
		if (!take_run_word(p, &word))
			return (false);
		at = p->at - 1;
		names = field(word, SMLM_IMAGE_WORD_FIELD_NAMES);
		switch (field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND)) {
		case SMLM_IMAGE_RUN_KIND_LEAF:
			passes = leaf(p, at, names);
			break;
		case SMLM_IMAGE_RUN_KIND_VECTOR:
			passes = open_vector(p, at, names);
			break;
		case SMLM_IMAGE_RUN_KIND_DATATYPE:
			passes = open_datatype(p, at, word);
			break;
		case SMLM_IMAGE_RUN_KIND_END:
			passes = end_run(p, at, word);
			break;
		default:
			passes = refused(p,
			    SMLM_IMAGE_SCHEMA_RULE_SCHEMA_WORD_MISPLACED, at);
			break;
		}
	}
	return (passes);
}

static bool
refused_whole(const pass_t *p, smlm_image_schema_rule_t rule)
{
	(void)refused(p, rule, 0);
	p->refusal->schema.names_word = false;
	return (false);
}

/*
 * What the choices that hold an object of the growth reach: the units that
 * the heaviest takes itself and those that the room it leaves adds, at gain
 * units for each cost of the room.  A choice past the room comes to less than
 * its own units, which the pass for no growth has counted.
 */
static uint32_t
reached(int32_t growing, uint32_t room, uint32_t gain, uint32_t cost)
{
	const int32_t all = growing == NONE ? 0 :
	    growing + (int32_t)(room * gain);

	return (all < 0 ? 0 : (uint32_t)all / cost);
}

/* The table and the figures of the descriptor whose record is at record. */
static bool
descriptor_admitted(pass_t *p, const uint8_t *record, uint32_t message_limit)
{
	const extremes_t *root = &p->levels[0].run;
	uint32_t largest, least, objects, words;

#define	FIGURE(name)							\
	smlm_load_le(record + SMLM_IMAGE_MESSAGE_DESCRIPTOR_##name##_OFFSET, \
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_##name##_SIZE)

	if (!table(p, (growth_t){ .words = 0 }))
		return (false);
	objects = root->objects;
	words = root->words;
	least = root->least;
	largest = root->most;
	/* The later passes rest on these two bounds (CHOICE_SLOTS). */
	if (objects > SMLM_CODEC_DECODED_OBJECTS)
		return (refused_whole(p,
		    SMLM_IMAGE_SCHEMA_RULE_TOO_MANY_OBJECTS));
	while (words <= SMLM_CODEC_TABLE_SLOTS && p->next.words > 0) {
		const growth_t g = p->next;

		if (!table(p, g))
			return (false);
		words = larger(words, reached(root->grown_words.growing,
		    message_limit, g.words, g.least));
		largest = larger(largest, reached(root->grown_bytes.growing,
		    SMLM_CODEC_TABLE_SLOTS, g.most, g.words));
	}
	if (words > SMLM_CODEC_TABLE_SLOTS)
		return (refused_whole(p, SMLM_IMAGE_SCHEMA_RULE_TOO_MANY_WORDS));
	if (least > message_limit)
		return (refused_whole(p,
		    SMLM_IMAGE_SCHEMA_RULE_NO_VALUE_WITHIN_LIMIT));
	if (FIGURE(SLOTS) != p->levels[0].filled || FIGURE(OBJECTS) != objects ||
	    FIGURE(WORDS) != words || FIGURE(SMALLEST) != least ||
	    FIGURE(LARGEST) != largest)
		return (refused_whole(p, SMLM_IMAGE_SCHEMA_RULE_FIGURE_DIFFERS));
#undef	FIGURE
	return (true);
}

/* The index that the record at record states for its table's first word. */
static uint32_t
table_of(const uint8_t *record)
{
	return (smlm_load_le(record + SMLM_IMAGE_MESSAGE_DESCRIPTOR_TABLE_OFFSET,
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_TABLE_SIZE));
}

/* Refuses the section as a whole. */
static bool
refused_section(smlm_refusal_t *refusal, smlm_image_schema_rule_t rule)
{
	*refusal = (smlm_refusal_t){ .kind = SMLM_REFUSAL_SCHEMA,
	    .schema = { .rule = rule } };
	return (false);
}

bool
smlm_schemas_admitted(const smlm_code_t *code, const uint8_t *section,
    size_t bytes, uint32_t message_limit, void *scratch,
    smlm_refusal_t *refusal)
{
	const size_t head = SMLM_IMAGE_SCHEMA_HEAD_SIZE;
	const size_t record = SMLM_IMAGE_MESSAGE_DESCRIPTOR_SIZE;
	pass_t *p = scratch;
	uint32_t count, words;

	if (bytes == 0)
		return (true);
	if (bytes < head || bytes % WORD != 0 || bytes / WORD > UINT32_MAX)
		return (refused_section(refusal,
		    SMLM_IMAGE_SCHEMA_RULE_SCHEMA_SECTION_SIZE));
	words = (uint32_t)(bytes / WORD);
	count = smlm_load_le(section + SMLM_IMAGE_SCHEMA_HEAD_DESCRIPTORS_OFFSET,
	    SMLM_IMAGE_SCHEMA_HEAD_DESCRIPTORS_SIZE);
	if (count == 0 || count > SMLM_IMAGE_MAX_DESCRIPTORS ||
	    count > (bytes - head) / record)
		return (refused_section(refusal,
		    SMLM_IMAGE_SCHEMA_RULE_DESCRIPTOR_COUNT_DIFFERS));

	p->code = code;
	p->section = section;
	p->refusal = refusal;
	p->stop = (uint32_t)((head + count * record) / WORD);
	if (table_of(section + head) != p->stop) {
		p->descriptor = 0;
		return (refused_whole(p, SMLM_IMAGE_SCHEMA_RULE_TABLE_MISPLACED));
	}
	for (uint32_t n = 0; n < count; n++) {
		const uint8_t *row = section + head + n * record;

		/*
		 * A table ends where the next one says it starts, which is
		 * loaded once for the two.
		 */
		p->descriptor = n;
		p->start = p->stop;
		p->stop = n + 1 < count ? table_of(row + record) : words;
		if (p->stop < p->start || p->stop > words)
			return (refused_whole(p,
			    SMLM_IMAGE_SCHEMA_RULE_TABLE_MISPLACED));
		if (!descriptor_admitted(p, row, message_limit))
			return (false);
	}
	return (true);
}
