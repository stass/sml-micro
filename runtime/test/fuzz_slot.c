/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "fuzz_slot.h"

#include <inttypes.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "loader_line.h"

/* The report's text as it grows. */
typedef struct writer writer_t;

struct writer {
	char	*text;
	size_t	 length;
};

__attribute__((format(printf, 2, 3)))
static void
put(writer_t *w, const char *format, ...)
{
	size_t room = SMLM_FUZZ_SLOT_TEXT - w->length;
	va_list arguments;
	int n;

	va_start(arguments, format);
	n = vsnprintf(w->text + w->length, room, format, arguments);
	va_end(arguments);
	if (n < 0 || (size_t)n >= room)
		abort();
	w->length += (size_t)n;
}

static void
put_identity(writer_t *w, const smlm_slot_identity_t *identity)
{
	put(w, "smlmicro %08" PRIx32 " %s %s\n", identity->format,
	    identity->version.untrusted, identity->board.untrusted);
}

/* The line of a command's result, in the identity line's place. */
static void
put_result(writer_t *w, const smlm_slot_report_t *report)
{
	const char *version = report->identity.version.untrusted;
	const char *board = report->identity.board.untrusted;
	const size_t length = smlm_loader_line_write(&(smlm_loader_line_t){
	    .kind = SMLM_SLOT_LOADER_LINE_RESULT, .number = report->number,
	    .format = report->identity.format,
	    .version = { (const uint8_t *)version, strlen(version) },
	    .board = { (const uint8_t *)board, strlen(board) } },
	    (uint8_t *)w->text + w->length, SMLM_FUZZ_SLOT_TEXT - w->length);

	if (length == 0)
		abort();
	w->length += length;
	w->text[w->length] = '\0';
}

static const char *
app_state_word(smlm_slot_app_state_t state)
{
	switch (state) {
	case SMLM_SLOT_APP_STATE_ADMITTED:
		return ("admitted");
	case SMLM_SLOT_APP_STATE_RUNNING:
		return ("running");
	case SMLM_SLOT_APP_STATE_RESTARTING:
		return ("restarting");
	case SMLM_SLOT_APP_STATE_STOPPED:
		return ("stopped");
	case SMLM_SLOT_APP_STATE_ESCALATED:
		return ("escalated");
	}
	abort();
}

static const char *
process_state_word(smlm_slot_process_state_t state)
{
	switch (state) {
	case SMLM_SLOT_PROCESS_STATE_LIVE:
		return ("live");
	case SMLM_SLOT_PROCESS_STATE_RESTARTING:
		return ("restarting");
	case SMLM_SLOT_PROCESS_STATE_STOPPED:
		return ("stopped");
	}
	abort();
}

static void
put_process(writer_t *w, const smlm_slot_process_t *process)
{
	put(w, "process %08" PRIx32 " %08" PRIx32 " %s %08" PRIx32 "\n",
	    process->slot, process->class_number,
	    process_state_word(process->state), process->restarts);
	if (process->end == SMLM_SLOT_LINE_KIND_RETURNED)
		put(w, "returned\n");
	else if (process->end == SMLM_SLOT_LINE_KIND_FAULTED) {
		put(w, "faulted %s %08" PRIx32 "\n", process->fault.untrusted,
		    process->offset);
		for (uint32_t i = 0; i < process->caller_count; i++)
			put(w, "caller %08" PRIx32 "\n", process->callers[i]);
	} else if (process->end == SMLM_SLOT_LINE_KIND_ENDED)
		put(w, "ended\n");
	else if (process->end != 0)
		abort();
}

static void
put_refusal(writer_t *w, const smlm_slot_report_t *report)
{
	put(w, "refused %s\n", report->rule.untrusted);
	if (report->has_need)
		put(w, "need %08" PRIx32 "\n", report->need);
	if (report->held_by == SMLM_SLOT_LINE_KIND_HOLDER)
		put(w, "holder %08" PRIx32 "\n", report->holder);
	else if (report->held_by == SMLM_SLOT_LINE_KIND_RESERVED)
		put(w, "reserved\n");
	for (uint32_t i = 0; i < report->name_count; i++)
		put(w, "name %s\n", report->names[i].untrusted);
}

static void
put_app(writer_t *w, const smlm_slot_report_t *report)
{
	put(w, "app %s\n", app_state_word(report->app));
	for (uint32_t i = 0; i < report->process_count; i++)
		put_process(w, &report->processes[i]);
}

static void
put_present(writer_t *w, const smlm_slot_report_t *report)
{
	put(w, "present ");
	for (size_t i = 0; i < sizeof(report->digest); i++)
		put(w, "%02x", report->digest[i]);
	put(w, "\n");
	if (report->load == SMLM_SLOT_LINE_KIND_DAMAGED)
		put(w, "damaged\n");
	else if (report->load == SMLM_SLOT_LINE_KIND_REFUSED)
		put_refusal(w, report);
	else if (report->load == SMLM_SLOT_LINE_KIND_APP)
		put_app(w, report);
	else
		abort();
}

static void
put_radio(writer_t *w, const smlm_slot_radio_t *radio)
{
	if (radio->state == SMLM_SLOT_LINE_KIND_SILENT)
		put(w, "silent\n");
	else if (radio->state == SMLM_SLOT_LINE_KIND_STARTED)
		put(w, "started %04" PRIx32 " %08" PRIx32 "\n", radio->name_end,
		    radio->refused);
	else if (radio->state != 0)
		abort();
	if (radio->link == SMLM_SLOT_LINE_KIND_ADVERTISES)
		put(w, "advertises\n");
	else if (radio->link == SMLM_SLOT_LINE_KIND_CONNECTED)
		put(w, "connected\n");
	else if (radio->link != 0)
		abort();
	if (radio->outstanding)
		put(w, "outstanding\n");
}

size_t
smlm_fuzz_slot_write(const smlm_slot_report_t *report,
    char text[static SMLM_FUZZ_SLOT_TEXT])
{
	writer_t w = { .text = text };

	if (report->number != 0)
		put_result(&w, report);
	else
		put_identity(&w, &report->identity);
	if (report->slot == SMLM_SLOT_SLOT_STATE_NONE)
		put(&w, "none\n");
	else if (report->slot == SMLM_SLOT_SLOT_STATE_FOREIGN)
		put(&w, "foreign\n");
	else
		put_present(&w, report);
	/* No line but more says that slots were left out, and never of none. */
	if (report->left_out != 0)
		put(&w, "more %08" PRIx32 "\n", report->left_out);
	put_radio(&w, &report->radio);
	put(&w, "end\n");
	return (w.length);
}

/* Whether unit is erased from its byte first on. */
static bool
is_erased(const uint8_t *unit, size_t first, size_t size)
{
	while (first < size && unit[first] == 0xff)
		first++;
	return (first >= size);
}

/* Whether unit is what a writer makes for a program within the capacity. */
static bool
is_header(const uint8_t *unit, size_t size, uint32_t capacity,
    smlm_slot_header_fields_t *fields)
{
	uint8_t made[SMLM_SLOT_HEADER_SIZE];

	if (size < sizeof(made))
		return (false);
	*fields = (smlm_slot_header_fields_t){
		.magic = SMLM_SLOT_MAGIC,
		.format = SMLM_SLOT_FORMAT,
		.length = (uint32_t)unit[8] | (uint32_t)unit[9] << 8 |
		    (uint32_t)unit[10] << 16 | (uint32_t)unit[11] << 24,
	};
	memcpy(fields->digest, unit + 12, sizeof(fields->digest));
	smlm_slot_put_header(made, fields);
	return (memcmp(unit, made, sizeof(made)) == 0 &&
	    is_erased(unit, sizeof(made), size) && fields->length <= capacity);
}

static void
fuzz_header(const uint8_t *unit, size_t size)
{
	const uint32_t capacity = SMLM_SLOT_RP2040_CAPACITY;
	smlm_slot_program_t program = { 0 };
	smlm_slot_header_fields_t fields;
	bool header = is_header(unit, size, capacity, &fields);
	bool erased = size >= SMLM_SLOT_HEADER_SIZE && is_erased(unit, 0, size);

	switch (smlm_slot_read_header(unit, size, capacity, &program)) {
	case SMLM_SLOT_SLOT_STATE_NONE:
		if (!erased)
			abort();
		return;
	case SMLM_SLOT_SLOT_STATE_FOREIGN:
		if (erased || header)
			abort();
		return;
	case SMLM_SLOT_SLOT_STATE_PRESENT:
		if (!header || program.length != fields.length ||
		    memcmp(program.digest, fields.digest,
		    sizeof(fields.digest)) != 0)
			abort();
		return;
	}
	abort();
}

static void
fuzz_identity(const uint8_t *bytes, size_t size)
{
	static char text[SMLM_FUZZ_SLOT_TEXT];
	writer_t w = { .text = text };
	smlm_slot_identity_t identity;

	if (!smlm_slot_read_identity(bytes, size, &identity))
		return;
	put_identity(&w, &identity);
	if (w.length > size || w.length > SMLM_SLOT_LINE_BYTES ||
	    memcmp(bytes, text, w.length) != 0)
		abort();
}

/* A report taken whole is the text that ends at the byte that ended it. */
static void
check_report(const smlm_slot_report_t *report, const uint8_t *end, size_t taken)
{
	static char text[SMLM_FUZZ_SLOT_TEXT];
	size_t length = smlm_fuzz_slot_write(report, text);

	if (length > taken || memcmp(end - length, text, length) != 0)
		abort();
}

static void
fuzz_report(const uint8_t *bytes, size_t size)
{
	static smlm_slot_reader_t reader;

	smlm_slot_reader_begin(&reader);
	for (size_t i = 0; i < size; i++)
		if (smlm_slot_reader_take(&reader, bytes[i]) ==
		    SMLM_SLOT_READING_WHOLE)
			check_report(&reader.report, bytes + i + 1, i + 1);
}

void
smlm_fuzz_slot(const uint8_t *data, size_t size)
{
	if (size == 0)
		return;
	switch (data[0] % SMLM_FUZZ_SLOT_READERS) {
	case SMLM_FUZZ_SLOT_HEADER:
		fuzz_header(data + 1, size - 1);
		return;
	case SMLM_FUZZ_SLOT_IDENTITY:
		fuzz_identity(data + 1, size - 1);
		return;
	default:
		fuzz_report(data + 1, size - 1);
	}
}

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_fuzz_slot(data, size);
	return (0);
}
