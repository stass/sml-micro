/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The writer of the lines a board's firmware sends.  Each line is built
 * from the run format's tables: the kind's tag, then each field in the
 * order the tables give, parted by one space and of the form they name,
 * then the newline.  A field given out of order, of another kind, or with
 * a value its form cannot spell marks the line not well formed, and such a
 * line is never handed back, so a firmware sends only lines the runners'
 * reader parses.  Sending is the port's: the writer only fills the
 * caller's text.
 */

#include "run_line.h"

/* The line being built into text. */
typedef struct line {
	smlm_run_text_t		*text;
	smlm_run_line_kind_t	kind;
	uint8_t			fields;
	bool			ok;
} line_t;

static const char hex_digits[] = "0123456789abcdef";

static void
put(line_t *line, char c)
{
	smlm_run_text_t *text = line->text;

	if (text->length < sizeof(text->bytes))
		text->bytes[text->length++] = c;
	else
		line->ok = false;
}

/* Starts a line of kind in text: its tag. */
static line_t
line_open(smlm_run_text_t *text, smlm_run_line_kind_t kind)
{
	smlm_run_line_kind_info_t info;
	line_t line = { .text = text, .kind = kind,
		.ok = smlm_run_line_kind_lookup(kind, &info) };

	text->length = 0;
	if (line.ok)
		for (const char *c = info.tag; *c != '\0'; c++)
			put(&line, *c);
	return (line);
}

/*
 * The field's form, when it is the next field of the line being built;
 * else the line is marked not well formed.  A space parts the field from
 * what is before it; an untagged line's first field starts the line.
 */
static smlm_run_form_info_t
open_field(line_t *line, smlm_run_line_field_t field, smlm_run_form_t *form)
{
	smlm_run_line_field_info_t info;
	smlm_run_form_info_t form_info = { 0 };

	if (!smlm_run_line_field_lookup(field, &info) ||
	    info.kind != line->kind || info.position != line->fields + 1 ||
	    !smlm_run_form_lookup(info.form, &form_info)) {
		line->ok = false;
		return (form_info);
	}
	line->fields++;
	*form = info.form;
	if (line->text->length > 0)
		put(line, ' ');
	return (form_info);
}

/* Appends value as count lower-case hex digits. */
static void
put_hex(line_t *line, uint64_t value, uint8_t count)
{
	if (count == 0 || count > 16) {
		line->ok = false;
		return;
	}
	for (int shift = 4 * (count - 1); shift >= 0; shift -= 4)
		put(line, hex_digits[(value >> shift) & 0xfu]);
}

/* A field of a hex form, at its form's count of digits, or a flag. */
static void
put_value(line_t *line, smlm_run_line_field_t field, uint64_t value)
{
	smlm_run_form_t form = 0;
	smlm_run_form_info_t info = open_field(line, field, &form);

	if (!line->ok)
		return;
	if (form == SMLM_RUN_FORM_FLAG)
		put(line, value != 0 ? '1' : '0');
	else
		put_hex(line, value, info.digits);
}

/* A field of a word's form (a result or a refusal): the word itself. */
static void
put_word(line_t *line, smlm_run_line_field_t field, smlm_run_form_t want,
    const char *word)
{
	smlm_run_form_t form = 0;

	(void)open_field(line, field, &form);
	if (!line->ok || form != want) {
		line->ok = false;
		return;
	}
	for (const char *c = word; *c != '\0'; c++)
		put(line, *c);
}

/* A field of the text form: printable ASCII, at least one byte. */
static void
put_text(line_t *line, smlm_run_line_field_t field, const char *message)
{
	smlm_run_form_t form = 0;

	(void)open_field(line, field, &form);
	if (!line->ok || form != SMLM_RUN_FORM_TEXT || *message == '\0') {
		line->ok = false;
		return;
	}
	for (const char *c = message; line->ok && *c != '\0'; c++) {
		if (*c < 0x20 || *c > 0x7e)
			line->ok = false;
		put(line, *c);
	}
}

/* Whether kind has a field past position. */
static bool
field_after(smlm_run_line_kind_t kind, uint8_t position)
{
	static const smlm_run_line_field_t fields[] = {
#define	FIELD(id, name)	id,
		SMLM_RUN_LINE_FIELD_LIST(FIELD)
#undef	FIELD
	};
	smlm_run_line_field_info_t info;

	for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); i++)
		if (smlm_run_line_field_lookup(fields[i], &info) &&
		    info.kind == kind && info.position > position)
			return (true);
	return (false);
}

/*
 * Ends the line with its newline; whether it is well formed and holds
 * every field of its kind, so a field the tables gained and the writer
 * does not give is never left out.  A line that is not leaves text empty.
 */
static bool
line_close(line_t *line)
{
	put(line, '\n');
	if (!line->ok || field_after(line->kind, line->fields)) {
		line->text->length = 0;
		return (false);
	}
	return (true);
}

bool
smlm_run_make_ready(smlm_run_text_t *text, uint32_t build, uint32_t reasons,
    bool watchdog, uint64_t token)
{
	line_t line = line_open(text, SMLM_RUN_LINE_KIND_READY);

	put_value(&line, SMLM_RUN_LINE_FIELD_READY_BUILD, build);
	put_value(&line, SMLM_RUN_LINE_FIELD_READY_REASONS, reasons);
	put_value(&line, SMLM_RUN_LINE_FIELD_READY_WATCHDOG, watchdog);
	put_value(&line, SMLM_RUN_LINE_FIELD_READY_TOKEN, token);
	return (line_close(&line));
}

bool
smlm_run_make_ack(smlm_run_text_t *text, uint64_t reset_value)
{
	line_t line = line_open(text, SMLM_RUN_LINE_KIND_ACK);

	put_value(&line, SMLM_RUN_LINE_FIELD_ACK_RESET_VALUE, reset_value);
	return (line_close(&line));
}

bool
smlm_run_make_refused(smlm_run_text_t *text, smlm_run_refusal_t why)
{
	smlm_run_refusal_info_t info;
	line_t line = line_open(text, SMLM_RUN_LINE_KIND_REFUSED);

	if (!smlm_run_refusal_lookup(why, &info))
		line.ok = false;
	else
		put_word(&line, SMLM_RUN_LINE_FIELD_REFUSED_WHY,
		    SMLM_RUN_FORM_REFUSAL, info.word);
	return (line_close(&line));
}

bool
smlm_run_make_begin(smlm_run_text_t *text, uint32_t build, uint64_t execution,
    uint32_t reasons)
{
	line_t line = line_open(text, SMLM_RUN_LINE_KIND_BEGIN);

	put_value(&line, SMLM_RUN_LINE_FIELD_BEGIN_BUILD, build);
	put_value(&line, SMLM_RUN_LINE_FIELD_BEGIN_EXECUTION, execution);
	put_value(&line, SMLM_RUN_LINE_FIELD_BEGIN_REASONS, reasons);
	return (line_close(&line));
}

bool
smlm_run_make_out(smlm_run_text_t *text, const char *message)
{
	line_t line = line_open(text, SMLM_RUN_LINE_KIND_OUT);

	put_text(&line, SMLM_RUN_LINE_FIELD_OUT_TEXT, message);
	return (line_close(&line));
}

bool
smlm_run_make_trace(smlm_run_text_t *text, const uint8_t *record,
    size_t count)
{
	smlm_run_form_t form = 0;
	line_t line = line_open(text, SMLM_RUN_LINE_KIND_TRACE);

	(void)open_field(&line, SMLM_RUN_LINE_FIELD_TRACE_RECORD, &form);
	if (form != SMLM_RUN_FORM_RECORD || count == 0)
		line.ok = false;
	for (size_t i = 0; line.ok && i < count; i++) {
		put(&line, hex_digits[record[i] >> 4]);
		put(&line, hex_digits[record[i] & 0xfu]);
	}
	return (line_close(&line));
}

/*
 * The end line's checksum is the CRC-32 of every byte of the block before
 * its digits: block, the bytes sent since the begin line, then this line's
 * own bytes up to the checksum.
 */
bool
smlm_run_make_end(smlm_run_text_t *text, uint64_t execution,
    smlm_run_result_t result, uint32_t status, smlm_run_crc_t block)
{
	smlm_run_result_info_t info;
	smlm_run_form_t form = 0;
	smlm_run_form_info_t sum;
	line_t line = line_open(text, SMLM_RUN_LINE_KIND_END);

	if (!smlm_run_result_lookup(result, &info) ||
	    (!info.status && status != 0))
		line.ok = false;
	else {
		put_value(&line, SMLM_RUN_LINE_FIELD_END_EXECUTION, execution);
		put_word(&line, SMLM_RUN_LINE_FIELD_END_RESULT,
		    SMLM_RUN_FORM_RESULT, info.word);
		put_value(&line, SMLM_RUN_LINE_FIELD_END_STATUS, status);
	}
	sum = open_field(&line, SMLM_RUN_LINE_FIELD_END_CHECKSUM, &form);
	if (line.ok && form == SMLM_RUN_FORM_WORD)
		put_hex(&line, smlm_run_crc_end(smlm_run_crc_add(block,
		    (const uint8_t *)text->bytes, text->length)), sum.digits);
	else
		line.ok = false;
	return (line_close(&line));
}
