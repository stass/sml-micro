/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The text form's parser and printer (trace_text.h).  Both walk the
 * fields smlm_trace_text_field() gives a kind's line, in order: the parser
 * reads each from a cursor over the line and stores it at its offset in
 * the record, the printer reads it from its offset and writes its text.
 * A field's value has one spelling in its form (spec/trace, value_form):
 * decimal digits with no leading zero; for an enumerated field the name of
 * its code, or the decimal of a code with no name; two lowercase hex
 * digits a byte, for octets (a hex field of fixed size) exactly its size,
 * for carried bytes as many as the record carries.
 */

#include "trace_text.h"

#include <stdbool.h>

static_assert(SMLM_TRACE_RECORD_BYTES_MAX ==
    SMLM_TRACE_HEADER_SIZE + UINT16_MAX, "a record's length is a u16");

/* The bytes of a line not yet read. */
typedef struct cursor {
	const uint8_t	*line;
	size_t		 size;
	size_t		 at;
} cursor_t;

/* Whether the size bytes at p are those of s, a NUL-terminated name. */
static bool
spells(const uint8_t *p, size_t size, const char *s)
{
	size_t i;

	for (i = 0; i < size; i++)
		if (s[i] == '\0' || (uint8_t)s[i] != p[i])
			return (false);
	return (s[i] == '\0');
}

/*
 * The bytes from the cursor to the next separator or the end of the line,
 * in *start; the cursor moves past them.
 */
static size_t
token(cursor_t *c, const uint8_t **start)
{
	size_t from = c->at;

	while (c->at < c->size && c->line[c->at] != SMLM_TRACE_TEXT_MARK_SEPARATOR)
		c->at++;
	*start = c->line + from;
	return (c->at - from);
}

/* Reads the bytes of s at the cursor, or reads nothing and gives false. */
static bool
expect(cursor_t *c, const char *s)
{
	size_t i;

	for (i = 0; s[i] != '\0'; i++)
		if (c->at + i >= c->size || c->line[c->at + i] != (uint8_t)s[i])
			return (false);
	c->at += i;
	return (true);
}

static bool
mark(cursor_t *c, smlm_trace_text_mark_t mark)
{
	if (c->at >= c->size || c->line[c->at] != mark)
		return (false);
	c->at++;
	return (true);
}

static bool
digit(uint8_t b)
{
	return (b >= '0' && b <= '9');
}

/* The value of a hex digit, or -1 for any other byte (an uppercase one too). */
static int
nibble(uint8_t b)
{
	if (digit(b))
		return (b - '0');
	if (b >= 'a' && b <= 'f')
		return (b - 'a' + 10);
	return (-1);
}

/*
 * The decimal of size bytes at p as a value of a field of width bytes:
 * digits only, at least one, the first not 0 unless it is the only one,
 * and a value the width holds; false otherwise.
 */
static bool
decimal(const uint8_t *p, size_t size, size_t width, uint64_t *value)
{
	uint64_t max = width >= 8 ? UINT64_MAX : (UINT64_C(1) << (8 * width)) - 1;
	uint64_t v = 0;

	if (size == 0 || (p[0] == '0' && size > 1))
		return (false);
	for (size_t i = 0; i < size; i++) {
		uint64_t d = (uint64_t)p[i] - '0';

		if (!digit(p[i]) || v > (max - d) / 10)
			return (false);
		v = v * 10 + d;
	}
	*value = v;
	return (true);
}

/*
 * The code of an enumerated field: the code a name names, or the decimal
 * of a code with no name, which is the only spelling such a code has.
 */
static bool
enumerated(const uint8_t *p, size_t size, uint8_t code, size_t position,
    const smlm_trace_text_field_t *f, uint64_t *value)
{
	const char *name;

	if (size > 0 && digit(p[0]))
		return (decimal(p, size, f->size, value) &&
		    smlm_trace_text_code(code, position, *value) == NULL);
	for (uint32_t v = 0; v < f->codes; v++) {
		name = smlm_trace_text_code(code, position, v);
		if (name != NULL && spells(p, size, name)) {
			*value = v;
			return (true);
		}
	}
	return (false);
}

/*
 * The carried bytes of size hex digits at p, stored at payload + offset:
 * an even count, at most max_carry bytes, lowercase; *length becomes the
 * payload's length, the fixed bytes before them and the bytes themselves.
 */
static bool
carried(const uint8_t *p, size_t size, const smlm_trace_text_field_t *f,
    uint8_t *payload, size_t *length)
{
	size_t count = size / 2;

	if (size % 2 != 0 || count > f->max_carry ||
	    count > UINT16_MAX - (size_t)f->offset)
		return (false);
	for (size_t i = 0; i < count; i++) {
		int high = nibble(p[2 * i]);
		int low = nibble(p[2 * i + 1]);

		if (high < 0 || low < 0)
			return (false);
		payload[f->offset + i] = (uint8_t)(high << 4 | low);
	}
	*length = f->offset + count;
	return (true);
}

/*
 * The bytes of a field of fixed size f->size that are not a number, such
 * as a digest, as exactly two lowercase hex digits a byte at p, stored at
 * at + f->offset in their order.
 */
static bool
octets(const uint8_t *p, size_t size, const smlm_trace_text_field_t *f,
    uint8_t *at)
{
	if (size != 2 * (size_t)f->size)
		return (false);
	for (size_t i = 0; i < f->size; i++) {
		int high = nibble(p[2 * i]);
		int low = nibble(p[2 * i + 1]);

		if (high < 0 || low < 0)
			return (false);
		at[f->offset + i] = (uint8_t)(high << 4 | low);
	}
	return (true);
}

/*
 * Reads the field f at position of a line of the kind with this code into
 * record: the separator, its name, the assign mark and its value.
 */
static bool
field(cursor_t *c, uint8_t code, size_t position,
    const smlm_trace_text_field_t *f, uint8_t *record, size_t *length)
{
	uint8_t *at = record + (f->header ? 0 : SMLM_TRACE_HEADER_SIZE);
	const uint8_t *p;
	size_t size;
	uint64_t v;

	if (!mark(c, SMLM_TRACE_TEXT_MARK_SEPARATOR) || !expect(c, f->name) ||
	    !mark(c, SMLM_TRACE_TEXT_MARK_ASSIGN))
		return (false);
	size = token(c, &p);
	switch (f->form) {
	case SMLM_TRACE_VALUE_FORM_DECIMAL:
		if (!decimal(p, size, f->size, &v))
			return (false);
		break;
	case SMLM_TRACE_VALUE_FORM_ENUMERATED:
		if (!enumerated(p, size, code, position, f, &v))
			return (false);
		break;
	case SMLM_TRACE_VALUE_FORM_HEX:
		/* A hex field of fixed size is octets; else carried bytes. */
		if (f->size != 0)
			return (octets(p, size, f, at));
		return (carried(p, size, f, at, length));
	default:
		return (false);
	}
	smlm_trace_put_le(at + f->offset, v, f->size);
	return (true);
}

/* The closed kind whose name the size bytes at word are. */
static bool
closed_kind(const uint8_t *word, size_t size, uint8_t *code,
    smlm_trace_kind_info_t *info)
{
	for (unsigned k = 0; k <= UINT8_MAX; k++) {
		if (smlm_trace_kind_lookup((uint8_t)k, info) &&
		    !info->open_layout && spells(word, size, info->name)) {
			*code = (uint8_t)k;
			return (true);
		}
	}
	return (false);
}

smlm_trace_line_t
smlm_trace_text_parse(const uint8_t *line, size_t size, uint32_t sequence,
    uint8_t *record)
{
	cursor_t c = { .line = line, .size = size };
	smlm_trace_kind_info_t info;
	smlm_trace_text_field_t f;
	const uint8_t *word;
	size_t length = token(&c, &word);
	uint8_t code;

	if (!closed_kind(word, length, &code, &info))
		return (SMLM_TRACE_LINE_UNKNOWN_KIND);
	/* The toolchain or the port supplies memset. */
	__builtin_memset(record, 0, SMLM_TRACE_HEADER_SIZE + info.fixed_bytes);
	length = info.fixed_bytes;
	for (size_t i = 0; smlm_trace_text_field(code, i, &f); i++)
		if (!field(&c, code, i, &f, record, &length))
			return (SMLM_TRACE_LINE_MALFORMED);
	if (c.at != c.size)
		return (SMLM_TRACE_LINE_MALFORMED);
	/* The header's fields a line does not write (text_derived). */
	smlm_trace_put_le(record + SMLM_TRACE_HEADER_KIND_OFFSET, code,
	    SMLM_TRACE_HEADER_KIND_SIZE);
	smlm_trace_put_le(record + SMLM_TRACE_HEADER_LENGTH_OFFSET, length,
	    SMLM_TRACE_HEADER_LENGTH_SIZE);
	smlm_trace_put_le(record + SMLM_TRACE_HEADER_SEQUENCE_OFFSET, sequence,
	    SMLM_TRACE_HEADER_SEQUENCE_SIZE);
	return (SMLM_TRACE_LINE_RECORD);
}

/*
 * The text being printed: bytes go to out while they fit in cap, and n
 * counts them all.  A line is at most a few times a record's bytes, so n
 * does not wrap.
 */
typedef struct text {
	uint8_t	*out;
	size_t	 cap;
	size_t	 n;
} text_t;

static void
put(text_t *t, uint8_t b)
{
	if (t->n < t->cap)
		t->out[t->n] = b;
	t->n++;
}

static void
put_name(text_t *t, const char *s)
{
	for (size_t i = 0; s[i] != '\0'; i++)
		put(t, (uint8_t)s[i]);
}

static void
put_decimal(text_t *t, uint64_t v)
{
	uint8_t digits[20];
	size_t n = 0;

	do {
		digits[n++] = (uint8_t)('0' + v % 10);
		v /= 10;
	} while (v != 0);
	while (n > 0)
		put(t, digits[--n]);
}

static void
put_hex(text_t *t, const uint8_t *p, size_t size)
{
	for (size_t i = 0; i < size; i++) {
		put(t, (uint8_t)"0123456789abcdef"[p[i] >> 4]);
		put(t, (uint8_t)"0123456789abcdef"[p[i] & 0xF]);
	}
}

size_t
smlm_trace_text_print(const smlm_trace_record_t *rec, uint8_t *out,
    size_t cap)
{
	text_t t = { .out = out, .cap = cap };
	uint8_t header[SMLM_TRACE_HEADER_SIZE];
	/* The header's bytes, read by smlm_trace_field() as a payload is. */
	smlm_trace_record_t head = {
		.payload = header,
		.length = SMLM_TRACE_HEADER_SIZE,
	};
	smlm_trace_kind_info_t info;
	smlm_trace_text_field_t f;
	const char *name;
	uint64_t v;

	if (!smlm_trace_kind_lookup((uint8_t)rec->kind, &info) ||
	    !smlm_trace_text_field((uint8_t)rec->kind, 0, &f))
		return (0);
	smlm_trace_put_header(header, &(smlm_trace_header_fields_t){
		.kind = (uint8_t)rec->kind,
		.length = rec->length,
		.sequence = rec->sequence,
		.fuel = rec->fuel,
	});
	put_name(&t, info.name);
	for (size_t i = 0; smlm_trace_text_field((uint8_t)rec->kind, i, &f);
	    i++) {
		put(&t, SMLM_TRACE_TEXT_MARK_SEPARATOR);
		put_name(&t, f.name);
		put(&t, SMLM_TRACE_TEXT_MARK_ASSIGN);
		if (f.form == SMLM_TRACE_VALUE_FORM_HEX && f.size != 0) {
			if ((size_t)f.offset + f.size <= rec->length)
				put_hex(&t, rec->payload + f.offset, f.size);
			continue;
		}
		if (f.form == SMLM_TRACE_VALUE_FORM_HEX) {
			if (f.offset < rec->length)
				put_hex(&t, rec->payload + f.offset,
				    rec->length - f.offset);
			continue;
		}
		v = smlm_trace_field(f.header ? &head : rec, f.offset, f.size);
		name = f.form == SMLM_TRACE_VALUE_FORM_ENUMERATED ?
		    smlm_trace_text_code((uint8_t)rec->kind, i, v) :
		    NULL;
		if (name != NULL)
			put_name(&t, name);
		else
			put_decimal(&t, v);
	}
	put(&t, SMLM_TRACE_TEXT_MARK_NEWLINE);
	return (t.n);
}
