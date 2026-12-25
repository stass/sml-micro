/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A line is its tag and then its fields, each after a space, as the format's
 * tables list them.  The first field is the check: the CRC-32 of the line
 * without that field and its space.
 */

#include "loader_line.h"
#include "run_line.h"

#define	CHECK_DIGITS	8
#define	NO_DIGIT	64

/* The field of kind at position, or false when it has none. */
static bool
field_at(smlm_slot_loader_line_t kind, uint32_t position,
    smlm_slot_loader_line_field_info_t *info)
{
#define	MEMBER(member, name)	member,
	static const smlm_slot_loader_line_field_t fields[] = {
		SMLM_SLOT_LOADER_LINE_FIELD_LIST(MEMBER)
	};
#undef MEMBER

	for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); i++)
		if (smlm_slot_loader_line_field_lookup(fields[i], info) &&
		    info->line == kind && info->position == position)
			return (true);
	return (false);
}

/* ---- reading ------------------------------------------------------------ */

/* Whether the count bytes at at are the string text. */
static bool
is_text(const uint8_t *at, size_t count, const char *text)
{
	for (size_t i = 0; i < count; i++)
		if (text[i] == '\0' || at[i] != (uint8_t)text[i])
			return (false);
	return (text[count] == '\0');
}

/* The value of a digit of base 16 or 64, or NO_DIGIT. */
static uint32_t
hex_digit(uint8_t c)
{
	if (c >= '0' && c <= '9')
		return ((uint32_t)(c - '0'));
	if (c >= 'a' && c <= 'f')
		return ((uint32_t)(c - 'a') + 10);
	return (NO_DIGIT);
}

static uint32_t
base64_digit(uint8_t c)
{
	if (c >= 'A' && c <= 'Z')
		return ((uint32_t)(c - 'A'));
	if (c >= 'a' && c <= 'z')
		return ((uint32_t)(c - 'a') + 26);
	if (c >= '0' && c <= '9')
		return ((uint32_t)(c - '0') + 52);
	if (c == '+')
		return (62);
	return (c == '/' ? 63 : NO_DIGIT);
}

/* Reads count hex digits, at most eight. */
static bool
read_word(const uint8_t *at, size_t count, uint32_t *out)
{
	uint32_t value = 0;

	for (size_t i = 0; i < count; i++) {
		uint32_t digit = hex_digit(at[i]);

		if (digit == NO_DIGIT)
			return (false);
		value = value << 4 | digit;
	}
	*out = value;
	return (true);
}

static bool
read_digest(const uint8_t *at, size_t count,
    uint8_t digest[SMLM_SLOT_HEADER_DIGEST_SIZE])
{
	uint32_t byte;

	if (count != 2 * SMLM_SLOT_HEADER_DIGEST_SIZE)
		return (false);
	for (size_t i = 0; i < SMLM_SLOT_HEADER_DIGEST_SIZE; i++) {
		if (!read_word(at + 2 * i, 2, &byte))
			return (false);
		digest[i] = (uint8_t)byte;
	}
	return (true);
}

/*
 * Reads count characters of base64 to out, which may lie before them in the same
 * line.  A run of bytes has one spelling: whole groups of four, padding at the
 * end alone, and zero in the bits that the padding leaves over.
 */
static bool
read_base64(const uint8_t *at, size_t count, uint8_t *out, size_t *bytes)
{
	size_t length = 0;

	if (count == 0 || count % 4 != 0)
		return (false);
	for (size_t i = 0; i < count; i += 4) {
		uint32_t padding = 0, group = 0;

		if (i + 4 == count && at[i + 3] == '=')
			padding = at[i + 2] == '=' ? 2 : 1;
		for (uint32_t j = 0; j < 4 - padding; j++) {
			uint32_t digit = base64_digit(at[i + j]);

			if (digit == NO_DIGIT)
				return (false);
			group |= digit << (18 - 6 * j);
		}
		if ((group & ((1u << 8 * padding) - 1)) != 0)
			return (false);
		for (uint32_t j = 0; j < 3 - padding; j++)
			out[length++] = (uint8_t)(group >> (16 - 8 * j));
	}
	*bytes = length;
	return (true);
}

static bool
is_printable(const uint8_t *at, size_t count, uint8_t lowest)
{
	for (size_t i = 0; i < count; i++)
		if (at[i] < lowest || at[i] > '~')
			return (false);
	return (true);
}

/* Reads a word of the closed set of shape into the line. */
static bool
read_member(smlm_slot_shape_t shape, const uint8_t *at, size_t count,
    smlm_loader_line_t *line)
{
	if (shape == SMLM_SLOT_SHAPE_BROUGHT_BY) {
#define	MATCH(member, name)						\
		if (is_text(at, count, #name)) {			\
			line->brought_by = (member);			\
			return (true);					\
		}
		SMLM_SLOT_BROUGHT_BY_LIST(MATCH)
#undef MATCH
	} else if (shape == SMLM_SLOT_SHAPE_REFUSAL) {
#define	MATCH(member, name)						\
		if (is_text(at, count, #name)) {			\
			line->rule = (member);				\
			return (true);					\
		}
		SMLM_SLOT_REFUSAL_LIST(MATCH)
#undef MATCH
	}
	return (false);
}

/* The number that a field of this name states, or null. */
static uint32_t *
number_of(smlm_loader_line_t *line, smlm_slot_field_name_t name)
{
	if (name == SMLM_SLOT_FIELD_NAME_NUMBER)
		return (&line->number);
	if (name == SMLM_SLOT_FIELD_NAME_LENGTH)
		return (&line->length);
	if (name == SMLM_SLOT_FIELD_NAME_OFFSET)
		return (&line->offset);
	return (name == SMLM_SLOT_FIELD_NAME_FORMAT ? &line->format : NULL);
}

/* Reads the count bytes at at as the field; room is as for read_fields(). */
static bool
read_field(const smlm_slot_loader_line_field_info_t *field, uint8_t *room,
    const uint8_t *at, size_t count, smlm_loader_line_t *line)
{
	smlm_slot_shape_info_t shape;
	smlm_loader_span_t *text;
	uint32_t *number;

	if (!smlm_slot_shape_lookup(field->shape, &shape) ||
	    count < shape.least || count > shape.most)
		return (false);
	switch (shape.alphabet) {
	case SMLM_SLOT_LOADER_ALPHABET_HEX:
		if (field->shape == SMLM_SLOT_SHAPE_DIGEST)
			return (read_digest(at, count, line->digest));
		number = number_of(line, field->name);
		return (number != NULL && read_word(at, count, number));
	case SMLM_SLOT_LOADER_ALPHABET_BASE64:
		line->bytes.untrusted = room;
		return (room != NULL &&
		    read_base64(at, count, room, &line->bytes.count));
	case SMLM_SLOT_LOADER_ALPHABET_WORD:
		return (read_member(field->shape, at, count, line));
	case SMLM_SLOT_LOADER_ALPHABET_VISIBLE:
	case SMLM_SLOT_LOADER_ALPHABET_PRINTABLE:
		text = field->name == SMLM_SLOT_FIELD_NAME_VERSION ?
		    &line->version : &line->board;
		*text = (smlm_loader_span_t){ .untrusted = at, .count = count };
		return (is_printable(at, count, shape.alphabet ==
		    SMLM_SLOT_LOADER_ALPHABET_VISIBLE ? '!' : ' '));
	}
	return (false);
}

/* Where the word that starts at at ends: at a space or at count. */
static size_t
word_end(const uint8_t *line, size_t at, size_t count)
{
	while (at < count && line[at] != ' ')
		at++;
	return (at);
}

/* The kind of that side whose tag is the count bytes at at, or 0. */
static smlm_slot_loader_line_t
kind_of_tag(const uint8_t *at, size_t count, smlm_slot_side_t side)
{
#define	MEMBER(member, name)	member,
	static const smlm_slot_loader_line_t kinds[] = {
		SMLM_SLOT_LOADER_LINE_LIST(MEMBER)
	};
#undef MEMBER
	smlm_slot_loader_line_info_t info;

	for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); i++)
		if (smlm_slot_loader_line_lookup(kinds[i], &info) &&
		    info.side == side && is_text(at, count, info.tag))
			return (kinds[i]);
	return ((smlm_slot_loader_line_t)0);
}

/*
 * The check of a line whose tag has tag bytes: over the line without the check's
 * digits and the space before them.
 */
static uint32_t
check_of(const uint8_t *line, size_t count, size_t tag)
{
	const size_t rest = tag + 1 + CHECK_DIGITS;
	smlm_run_crc_t crc = smlm_run_crc_add(smlm_run_crc_begin(), line, tag);

	return (smlm_run_crc_end(smlm_run_crc_add(crc, line + rest,
	    count - rest)));
}

/* Whether the bytes behind the tag are the line's check, up to the next field. */
static bool
check_holds(const uint8_t *line, size_t count, size_t tag)
{
	const size_t rest = tag + 1 + CHECK_DIGITS;
	uint32_t check;

	return (count > rest && line[rest] == ' ' &&
	    read_word(line + tag + 1, CHECK_DIGITS, &check)
#ifndef SMLM_LOADER_SEED_CHECK
	    /* Seeded fault: without this, a damaged line is a line. */
	    && check == check_of(line, count, tag)
#endif
	    );
}

/*
 * Reads the fields of the line's kind from position on, in the bytes from at,
 * where the space before the first of them stands, to count, which they fill.
 * room is where the bytes of a data frame go, or null for a line without them.
 */
static bool
read_fields(const uint8_t *text, size_t at, size_t count, uint32_t position,
    uint8_t *room, smlm_loader_line_t *line)
{
	smlm_slot_loader_line_field_info_t field;
	smlm_slot_shape_info_t shape;

	for (; field_at(line->kind, position, &field); position++) {
		size_t end;

		if (at == count || !smlm_slot_shape_lookup(field.shape, &shape))
			return (false);
		at++;
		end = shape.alphabet == SMLM_SLOT_LOADER_ALPHABET_PRINTABLE ?
		    count : word_end(text, at, count);
		if (!read_field(&field, room, text + at, end - at, line))
			return (false);
		at = end;
	}
	return (at == count);
}

bool
smlm_loader_line_read(uint8_t *line, size_t count, smlm_slot_side_t side,
    smlm_loader_line_t *out)
{
	const size_t tag = word_end(line, 0, count);
	smlm_loader_line_t read = { .kind = kind_of_tag(line, tag, side) };

	if (read.kind == 0 || !check_holds(line, count, tag) ||
	    !read_fields(line, tag + 1 + CHECK_DIGITS, count, 2, line, &read))
		return (false);
	*out = read;
	return (true);
}

/* ---- writing ------------------------------------------------------------ */

/* A line as it grows; one that found no room has a length past room. */
typedef struct writer writer_t;

struct writer {
	uint8_t	*out;
	size_t	 room;
	size_t	 length;
};

static void
put(writer_t *w, char c)
{
	if (w->length < w->room)
		w->out[w->length++] = (uint8_t)c;
	else
		w->length = SIZE_MAX;
}

static void
put_text(writer_t *w, const char *text)
{
	for (; *text != '\0'; text++)
		put(w, *text);
}

static void
put_hex(writer_t *w, uint32_t value, uint32_t digits)
{
	while (digits-- > 0)
		put(w, "0123456789abcdef"[value >> 4 * digits & 0xF]);
}

static void
put_span(writer_t *w, const smlm_loader_span_t *span)
{
	for (size_t i = 0; i < span->count; i++)
		put(w, (char)span->untrusted[i]);
}

static void
put_base64(writer_t *w, const smlm_loader_span_t *bytes)
{
	static const char digits[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	    "abcdefghijklmnopqrstuvwxyz0123456789+/";

	for (size_t i = 0; i < bytes->count; i += 3) {
		const size_t left = bytes->count - i;
		uint32_t group = (uint32_t)bytes->untrusted[i] << 16;

		if (left > 1)
			group |= (uint32_t)bytes->untrusted[i + 1] << 8;
		if (left > 2)
			group |= bytes->untrusted[i + 2];
		for (uint32_t j = 0; j < 4; j++)
			put(w, j > left ? '=' :
			    digits[group >> (18 - 6 * j) & 63]);
	}
}

static void
put_member(writer_t *w, smlm_slot_shape_t shape, const smlm_loader_line_t *line)
{
#define	WRITE(member, name)						\
	if (shape == SMLM_SLOT_SHAPE_BROUGHT_BY && line->brought_by == (member)) \
		put_text(w, #name);
	SMLM_SLOT_BROUGHT_BY_LIST(WRITE)
#undef WRITE
#define	WRITE(member, name)						\
	if (shape == SMLM_SLOT_SHAPE_REFUSAL && line->rule == (member))	\
		put_text(w, #name);
	SMLM_SLOT_REFUSAL_LIST(WRITE)
#undef WRITE
}

static void
put_field(writer_t *w, const smlm_slot_loader_line_field_info_t *field,
    smlm_loader_line_t *line)
{
	const uint32_t *number = number_of(line, field->name);
	smlm_slot_shape_info_t shape;

	put(w, ' ');
	if (number != NULL) {
		put_hex(w, *number, 8);
		return;
	}
	if (!smlm_slot_shape_lookup(field->shape, &shape))
		return;
	switch (shape.alphabet) {
	case SMLM_SLOT_LOADER_ALPHABET_HEX:
		for (size_t i = 0; i < sizeof(line->digest); i++)
			put_hex(w, line->digest[i], 2);
		return;
	case SMLM_SLOT_LOADER_ALPHABET_BASE64:
		put_base64(w, &line->bytes);
		return;
	case SMLM_SLOT_LOADER_ALPHABET_WORD:
		put_member(w, field->shape, line);
		return;
	case SMLM_SLOT_LOADER_ALPHABET_VISIBLE:
	case SMLM_SLOT_LOADER_ALPHABET_PRINTABLE:
		put_span(w, field->name == SMLM_SLOT_FIELD_NAME_VERSION ?
		    &line->version : &line->board);
		return;
	}
}

size_t
smlm_loader_line_write(const smlm_loader_line_t *line, uint8_t *out, size_t room)
{
	writer_t w = { .out = out, .room = room }, check;
	smlm_loader_line_t from = *line;
	smlm_slot_loader_line_field_info_t field;
	smlm_slot_loader_line_info_t info;
	size_t tag;

	if (!smlm_slot_loader_line_lookup(line->kind, &info))
		return (0);
	put_text(&w, info.tag);
	tag = w.length;
	put(&w, ' ');
	check = w;
	put_hex(&w, 0, CHECK_DIGITS);
	for (uint32_t position = 2; field_at(line->kind, position, &field);
	    position++)
		put_field(&w, &field, &from);
	put(&w, '\n');
	if (w.length > room)
		return (0);
	put_hex(&check, check_of(out, w.length - 1, tag), CHECK_DIGITS);
	return (w.length);
}

/* ---- the board ---------------------------------------------------------- */

/* The position from which on a result's line has the identity line's fields. */
static uint32_t
identity_position(void)
{
	smlm_slot_loader_line_field_info_t field;
	uint32_t position = 1;

	while (field_at(SMLM_SLOT_LOADER_LINE_RESULT, position, &field) &&
	    field.name != SMLM_SLOT_FIELD_NAME_FORMAT)
		position++;
	return (position);
}

bool
smlm_loader_line_name_board(smlm_loader_line_t *out, const char *identity)
{
	const uint8_t *text = (const uint8_t *)identity;
	smlm_loader_line_t read = { .kind = SMLM_SLOT_LOADER_LINE_RESULT };
	smlm_slot_line_kind_info_t info;
	size_t count = 0, tag;

	while (identity[count] != '\0' && identity[count] != '\n')
		count++;
	tag = word_end(text, 0, count);
	if (!smlm_slot_line_kind_lookup(SMLM_SLOT_LINE_KIND_IDENTITY, &info) ||
	    !is_text(text, tag, info.tag) ||
	    !read_fields(text, tag, count, identity_position(), NULL, &read))
		return (false);
	out->format = read.format;
	out->version = read.version;
	out->board = read.board;
	return (true);
}
