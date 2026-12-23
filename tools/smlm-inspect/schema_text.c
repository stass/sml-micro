/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of the schema section (schema_text.h).
 *
 * take() is the one place that loads a word of a table, and it bounds the
 * index first.  A level is an entry whose runs are being read: a vector with
 * its element's run, or a datatype with the runs of its alternatives.  Each
 * run ends at an end mark, which closes the level or moves it to its next
 * alternative with a run.
 */

#include "schema_text.h"

#include <inttypes.h>

#include "load.h"
#include "smlm_codec.h"
#include "smlm_image.h"

/* An entry of a table is inside at most this many others. */
#define	LEVELS_MAX	SMLM_CODEC_TABLE_LEVELS

enum { WORD = SMLM_IMAGE_WORD_BYTES };

typedef struct level level_t;

struct level {
	uint32_t	entry;		/* the entry's word, by its index */
	uint32_t	next;		/* the index the entry says follows it */
	uint32_t	alternative;	/* the next alternative to read */
	uint32_t	alternatives;	/* the end of the alternatives */
	uint32_t	number;		/* that alternative's constructor */
	uint32_t	null;		/* 1 + the constructor null is, or 0 */
	uint32_t	run;		/* the first word of the open run */
	smlm_image_table_representation_t representation;
	smlm_image_table_leaving_t leaving;	/* of the open run */
};

typedef struct reader reader_t;

struct reader {
	const uint8_t	*section;
	FILE		*out;
	schema_fault_t	*fault;
	uint32_t	 start;		/* the table's first word */
	uint32_t	 stop;		/* the word after its last */
	uint32_t	 at;		/* the next word */
	uint32_t	 depth;
	level_t		 levels[LEVELS_MAX];
};

static bool		 refused(reader_t *r, const char *what);
static bool		 refused_at(reader_t *r, uint32_t word, const char *what);
static uint32_t		 field(uint32_t word, smlm_image_word_field_t name);
static uint32_t		 word_at(const reader_t *r, uint32_t index);
static bool		 take(reader_t *r, uint32_t *word);
static uint32_t		 here(const reader_t *r);
static void		 indent(const reader_t *r, uint32_t more);
static bool		 run_word(reader_t *r, uint32_t *word);
static bool		 object(reader_t *r);
static bool		 open_level(reader_t *r, uint32_t word, level_t **level);
static bool		 open_vector(reader_t *r, uint32_t word);
static bool		 open_datatype(reader_t *r, uint32_t word);
static bool		 flat_layout(reader_t *r, uint32_t slots);
static bool		 next_run(reader_t *r);
static bool		 end_run(reader_t *r, uint32_t word);
static bool		 table(reader_t *r);

/* Refuses the section for the last word read. */
static bool
refused(reader_t *r, const char *what)
{
	return (refused_at(r, r->at == 0 ? 0 : r->at - 1, what));
}

/* Refuses the section for the word at index word of it. */
static bool
refused_at(reader_t *r, uint32_t word, const char *what)
{
	*r->fault = (schema_fault_t){ .what = what, .word = word };
	return (false);
}

static uint32_t
field(uint32_t word, smlm_image_word_field_t name)
{
	smlm_image_word_field_info_t info = { .width = 0 };

	(void)smlm_image_word_field_lookup(name, &info);
	return (smlm_bits(word, info.shift, info.width));
}

/* The word at index of the section, which the caller has bounded. */
static uint32_t
word_at(const reader_t *r, uint32_t index)
{
	return (smlm_load_le(r->section + (size_t)index * WORD, WORD));
}

/* The next word of the table. */
static bool
take(reader_t *r, uint32_t *word)
{
	if (r->at >= r->stop)
		return (refused(r, "the table ends inside an entry"));
	*word = word_at(r, r->at++);
	return (true);
}

/* The index of the next word in its table. */
static uint32_t
here(const reader_t *r)
{
	return (r->at - r->start);
}

/* The start of a line, below the levels that are open and more. */
static void
indent(const reader_t *r, uint32_t more)
{
	fprintf(r->out, "%*s", (int)(2 + 4 * r->depth + 2 * more), "");
}

/*
 * The next word, which is one of a run, with every field its kind does not
 * use zero.
 */
static bool
run_word(reader_t *r, uint32_t *word)
{
	smlm_image_run_fields_info_t uses;

	if (!take(r, word))
		return (false);
	if (!smlm_image_run_fields_lookup(
	    (uint8_t)field(*word, SMLM_IMAGE_WORD_FIELD_RUN_KIND), &uses))
		return (refused(r, "a word of no kind"));
	if ((!uses.representation &&
	    field(*word, SMLM_IMAGE_WORD_FIELD_REPRESENTATION) != 0) ||
	    (!uses.leaves && field(*word, SMLM_IMAGE_WORD_FIELD_LEAVES) != 0) ||
	    (!uses.unused_slots &&
	    field(*word, SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS) != 0))
		return (refused(r, "an unused field that is not zero"));
	return (true);
}

/*
 * The word of the object that a run fills, which ends the line of the
 * vector or the alternative that opens it.
 */
static bool
object(reader_t *r)
{
	uint32_t word;

	if (!run_word(r, &word))
		return (false);
	if (field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND) !=
	    SMLM_IMAGE_RUN_KIND_OBJECT)
		return (refused(r, "a run that does not name its object"));
	if (r->out != NULL)
		fprintf(r->out, "object, shape %" PRIu32 "\n",
		    field(word, SMLM_IMAGE_WORD_FIELD_NAMES));
	return (true);
}

/* Opens the level of the entry whose word was the last one read. */
static bool
open_level(reader_t *r, uint32_t word, level_t **level)
{
	if (r->depth == LEVELS_MAX)
		return (refused(r, "more levels than a table may have"));
	*level = &r->levels[r->depth];
	**level = (level_t){ .entry = here(r) - 1,
	    .next = field(word, SMLM_IMAGE_WORD_FIELD_NAMES) };
	return (true);
}

static bool
open_vector(reader_t *r, uint32_t word)
{
	level_t *level;

	if (!open_level(r, word, &level))
		return (false);
	level->leaving = SMLM_IMAGE_TABLE_LEAVING_ELEMENT;
	if (r->out != NULL) {
		indent(r, 0);
		fputs("vector: ", r->out);
	}
	if (!object(r))
		return (false);
	level->run = here(r);
	r->depth++;
	return (true);
}

/* The layout of a flat datatype, a bit for each slot. */
static bool
flat_layout(reader_t *r, uint32_t slots)
{
	const uint32_t bits = SMLM_IMAGE_BITMAP_WORD_BITS;
	uint32_t word;

	for (uint32_t slot = 0; slot < slots; slot += bits) {
		if (!take(r, &word))
			return (false);
		if (slots - slot < bits && word >> (slots - slot) != 0)
			return (refused(r, "a layout with bits past its slots"));
		for (uint32_t i = 0;
		    r->out != NULL && i < bits && i < slots - slot; i++)
			fputc((word >> i & 1u) != 0 ? 'n' : 's', r->out);
	}
	return (true);
}

static bool
open_datatype(reader_t *r, uint32_t word)
{
	smlm_image_table_representation_info_t representation;
	uint32_t size, size_at, constructors, slots;
	bool flat;
	level_t *level;

	if (!open_level(r, word, &level))
		return (false);
	if (!smlm_image_table_representation_lookup(
	    (uint8_t)field(word, SMLM_IMAGE_WORD_FIELD_REPRESENTATION),
	    &representation))
		return (refused(r, "a datatype of no representation"));
	level->representation =
	    (smlm_image_table_representation_t)representation.id;
	flat = level->representation == SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;
	size_at = r->at;
	if (!take(r, &size))
		return (false);
	constructors = field(size, SMLM_IMAGE_WORD_FIELD_CONSTRUCTORS);
	slots = field(size, SMLM_IMAGE_WORD_FIELD_SLOTS_OR_NULL);
	if (flat && slots == 0)
		return (refused(r, "a flat datatype without its tag"));
	if (!flat) {
		if (slots > constructors)
			return (refused(r, "a null constructor past the last"));
		level->null = slots;
		slots = 0;
	}
	if (r->out != NULL) {
		indent(r, 0);
		fprintf(r->out, "%s datatype, constructors: %" PRIu32 "%s",
		    representation.name, constructors, flat ? ", slots " : "");
	}
	if (!flat_layout(r, slots))
		return (false);
	if (r->out != NULL)
		fputc('\n', r->out);
	if (constructors > r->stop - r->at)
		return (refused_at(r, size_at,
		    "more constructors than the table has words"));
	level->alternative = r->at;
	r->at += constructors;
	level->alternatives = r->at;
	r->depth++;
	return (next_run(r));
}

/*
 * Reads the alternatives of the innermost level up to the next one with a
 * run, which it opens; or closes the level, and the entry ends here.
 */
static bool
next_run(reader_t *r)
{
	level_t *level = &r->levels[r->depth - 1];
	const bool flat = level->representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_FLAT;
	const bool boxed = level->representation ==
	    SMLM_IMAGE_TABLE_REPRESENTATION_BOXED;

	while (level->alternative < level->alternatives) {
		const uint32_t at = level->alternative++;
		uint32_t word = word_at(r, at);
		uint32_t operand = field(word, SMLM_IMAGE_WORD_FIELD_OPERAND);

		if (r->out != NULL)
			fprintf(r->out, "%*s%" PRIu32 ": ", (int)(4 * r->depth),
			    "", level->number);
		level->number++;
		if (!flat && (level->number == level->null) != (field(word,
		    SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND) ==
		    SMLM_IMAGE_TABLE_ALTERNATIVE_NULL))
			return (refused_at(r, at, "a null constructor other than "
			    "the null alternative"));
		switch (field(word, SMLM_IMAGE_WORD_FIELD_ALTERNATIVE_KIND)) {
		case SMLM_IMAGE_TABLE_ALTERNATIVE_NULL:
			if (flat)
				return (refused_at(r, at,
				    "null in a flat datatype"));
			if (operand != 0)
				return (refused_at(r, at,
				    "an unused field that is not zero"));
			if (r->out != NULL)
				fputs("null\n", r->out);
			break;
		case SMLM_IMAGE_TABLE_ALTERNATIVE_SINGLETON:
			if (!boxed)
				return (refused_at(r, at, "a singleton in a datatype "
				    "that is not boxed"));
			if (r->out != NULL)
				fprintf(r->out, "singleton, constant word %"
				    PRIu32 "\n", operand);
			break;
		case SMLM_IMAGE_TABLE_ALTERNATIVE_EMPTY:
			if (!flat)
				return (refused_at(r, at, "an empty alternative in a "
				    "datatype that is not flat"));
			if (r->out != NULL)
				fprintf(r->out, "empty, slots unused: %" PRIu32
				    "\n", operand);
			break;
		case SMLM_IMAGE_TABLE_ALTERNATIVE_RUN:
			if (operand != here(r))
				return (refused_at(r, at, "a run that does not start "
				    "where the one before it ends"));
			level->leaving = boxed ?
			    SMLM_IMAGE_TABLE_LEAVING_OBJECT :
			    SMLM_IMAGE_TABLE_LEAVING_INLINE;
			if (boxed && !object(r))
				return (false);
			if (!boxed && r->out != NULL)
				fputs("in place\n", r->out);
			level->run = here(r);
			return (true);
		default:
			return (refused_at(r, at, "an alternative of no kind"));
		}
	}
	if (level->next != here(r))
		return (refused_at(r, r->start + level->entry,
		    "an entry that ends elsewhere"));
	r->depth--;
	return (true);
}

/* The end mark word, of the innermost level's open run. */
static bool
end_run(reader_t *r, uint32_t word)
{
	uint32_t unused = field(word, SMLM_IMAGE_WORD_FIELD_UNUSED_SLOTS);
	level_t *level;

	if (r->depth == 0)
		return (refused(r, "an end mark in the root run"));
	level = &r->levels[r->depth - 1];
	if (field(word, SMLM_IMAGE_WORD_FIELD_NAMES) != level->entry ||
	    field(word, SMLM_IMAGE_WORD_FIELD_LEAVES) != level->leaving)
		return (refused(r, "an end mark of another run"));
	if (level->leaving != SMLM_IMAGE_TABLE_LEAVING_ELEMENT &&
	    level->run == here(r) - 1)
		return (refused(r, "a constructor's run without an entry"));
	if (unused != 0) {
		if (level->representation !=
		    SMLM_IMAGE_TABLE_REPRESENTATION_FLAT)
			return (refused(r, "an unused field that is not zero"));
		if (r->out != NULL) {
			indent(r, 0);
			fprintf(r->out, "slots unused: %" PRIu32 "\n", unused);
		}
	}
	/* A vector's level has no alternative left, so this closes it. */
	return (next_run(r));
}

/* The table from r->start to r->stop. */
static bool
table(reader_t *r)
{
	smlm_image_table_leaf_info_t leaf;
	uint32_t word;

	r->depth = 0;
	while (r->depth > 0 || r->at < r->stop) {
		bool read = true;

		if (!run_word(r, &word))
			return (false);
		switch (field(word, SMLM_IMAGE_WORD_FIELD_RUN_KIND)) {
		case SMLM_IMAGE_RUN_KIND_LEAF:
			if (!smlm_image_table_leaf_lookup((uint16_t)field(word,
			    SMLM_IMAGE_WORD_FIELD_NAMES), &leaf))
				return (refused(r, "a leaf of no type"));
			if (r->out != NULL) {
				indent(r, 0);
				fprintf(r->out, "%s\n", leaf.name);
			}
			break;
		case SMLM_IMAGE_RUN_KIND_VECTOR:
			read = open_vector(r, word);
			break;
		case SMLM_IMAGE_RUN_KIND_DATATYPE:
			read = open_datatype(r, word);
			break;
		case SMLM_IMAGE_RUN_KIND_END:
			read = end_run(r, word);
			break;
		case SMLM_IMAGE_RUN_KIND_OBJECT:
		default:
			return (refused(r, "an object that no entry opens"));
		}
		if (!read)
			return (false);
	}
	return (true);
}

bool
schema_text(const uint8_t *section, size_t size, FILE *out,
    schema_fault_t *fault)
{
	reader_t r = { .section = section, .out = out, .fault = fault };
	const size_t head = SMLM_IMAGE_SCHEMA_HEAD_SIZE;
	const size_t record = SMLM_IMAGE_MESSAGE_DESCRIPTOR_SIZE;
	uint32_t count, words;

#define	FIGURE(row, name)						\
	smlm_load_le((row) + SMLM_IMAGE_MESSAGE_DESCRIPTOR_##name##_OFFSET, \
	    SMLM_IMAGE_MESSAGE_DESCRIPTOR_##name##_SIZE)

	if (size == 0) {
		if (out != NULL)
			fputs("message descriptors: 0\n", out);
		return (true);
	}
	if (size < head || size % WORD != 0 || size / WORD > UINT32_MAX)
		return (refused(&r, "a section of part of a word or a head"));
	words = (uint32_t)(size / WORD);
	count = smlm_load_le(section + SMLM_IMAGE_SCHEMA_HEAD_DESCRIPTORS_OFFSET,
	    SMLM_IMAGE_SCHEMA_HEAD_DESCRIPTORS_SIZE);
	if (count == 0 || count > SMLM_IMAGE_MAX_DESCRIPTORS ||
	    count > (size - head) / record)
		return (refused(&r, "a count of descriptors that the section "
		    "does not hold"));
	if (out != NULL)
		fprintf(out, "message descriptors: %" PRIu32 "\n", count);
	r.at = (uint32_t)((head + count * record) / WORD);
	for (uint32_t n = 0; n < count; n++) {
		const uint8_t *row = section + head + n * record;

		r.start = r.at;
		if (FIGURE(row, TABLE) != r.start)
			return (refused_at(&r, (uint32_t)((head + n * record) /
			    WORD), "a table that does not start where "
			    "the one before it ends"));
		r.stop = n + 1 < count ? FIGURE(row + record, TABLE) : words;
		if (r.stop < r.start || r.stop > words)
			return (refused_at(&r, (uint32_t)((head +
			    (n + 1) * record) / WORD),
			    "a table past the section"));
		if (out != NULL)
			fprintf(out, "descriptor %" PRIu32 ": %" PRIu32
			    " slots, %" PRIu32 " objects, %" PRIu32 " words, %"
			    PRIu32 " to %" PRIu32 " bytes\n", n,
			    FIGURE(row, SLOTS), FIGURE(row, OBJECTS),
			    FIGURE(row, WORDS), FIGURE(row, SMALLEST),
			    FIGURE(row, LARGEST));
		if (!table(&r))
			return (false);
	}
#undef	FIGURE
	return (true);
}
