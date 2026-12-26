/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The app slot's readers: every state of the header's unit; the identity line
 * in flash; and the report, whole, out of order, cut, over its bounds and of
 * another format.  Each input also goes through the fuzz target, which holds
 * the readers to their promises, as does every committed finding.
 */

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fuzz_slot.h"
#include "unit.h"

enum {
	UNIT_BYTES = SMLM_SLOT_RP2040_ERASE_BYTES,
	CAPACITY = SMLM_SLOT_RP2040_CAPACITY,
};

#define IDENTITY	"smlmicro 00000001 0.1.0-dev Raspberry Pi Pico\n"
#define DIGEST								\
	"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
#define PRESENT		IDENTITY "present " DIGEST "\n"

/* Fills unit with the header of a program of length bytes, the rest erased. */
static void
write_header(uint8_t unit[static UNIT_BYTES], uint32_t length)
{
	smlm_slot_header_fields_t fields = {
		.magic = SMLM_SLOT_MAGIC,
		.format = SMLM_SLOT_FORMAT,
		.length = length,
	};

	for (size_t i = 0; i < sizeof(fields.digest); i++)
		fields.digest[i] = (uint8_t)i;
	memset(unit, SMLM_SLOT_ERASED_BYTE, UNIT_BYTES);
	smlm_slot_put_header(unit, &fields);
}

static smlm_slot_slot_state_t
read_header(const uint8_t unit[static UNIT_BYTES], smlm_slot_program_t *out)
{
	return (smlm_slot_read_header(unit, UNIT_BYTES, CAPACITY, out));
}

/* The bytes of a header, for a writer that shares nothing with this one. */
static void
test_header_bytes(smlm_unit_t *unit)
{
	static const uint8_t expected[] = {
		's', 'm', 'L', 't', 1, 0, 0, 0, 0x34, 0x12, 0, 0, 0, 1, 2, 3
	};
	uint8_t header[UNIT_BYTES];
	smlm_slot_program_t program;

	write_header(header, 0x1234);
	SMLM_CHECK(unit, memcmp(header, expected, sizeof(expected)) == 0);
	SMLM_CHECK_EQ(unit, SMLM_SLOT_HEADER_SIZE, 44);
	SMLM_CHECK_EQ(unit, read_header(header, &program),
	    SMLM_SLOT_SLOT_STATE_PRESENT);
	SMLM_CHECK_EQ(unit, program.length, 0x1234);
	for (int i = 0; i < SMLM_SLOT_HEADER_DIGEST_SIZE; i++)
		SMLM_CHECK_EQ(unit, program.digest[i], i);
}

static void
test_header_length(smlm_unit_t *unit)
{
	uint8_t header[UNIT_BYTES];
	smlm_slot_program_t program = { .length = 7 };

	write_header(header, CAPACITY + 1);
	SMLM_CHECK_EQ(unit, read_header(header, &program),
	    SMLM_SLOT_SLOT_STATE_FOREIGN);
	write_header(header, UINT32_MAX);
	SMLM_CHECK_EQ(unit, read_header(header, &program),
	    SMLM_SLOT_SLOT_STATE_FOREIGN);
	SMLM_CHECK_EQ(unit, program.length, 7);
	write_header(header, CAPACITY);
	SMLM_CHECK_EQ(unit, read_header(header, &program),
	    SMLM_SLOT_SLOT_STATE_PRESENT);
	SMLM_CHECK_EQ(unit, program.length, CAPACITY);
}

/* A changed bit of the magic or the format makes the unit foreign. */
static void
test_header_fields(smlm_unit_t *unit)
{
	uint8_t header[UNIT_BYTES];
	smlm_slot_program_t program;

	for (size_t bit = 0; bit < 8 * SMLM_SLOT_HEADER_LENGTH_OFFSET; bit++) {
		write_header(header, 100);
		header[bit / 8] ^= (uint8_t)(1u << bit % 8);
		SMLM_CHECK_EQ(unit, read_header(header, &program),
		    SMLM_SLOT_SLOT_STATE_FOREIGN);
	}
}

/* The whole unit counts, up to its last byte, for a header and for none. */
static void
test_header_rest(smlm_unit_t *unit)
{
	uint8_t header[UNIT_BYTES];
	smlm_slot_program_t program;

	memset(header, SMLM_SLOT_ERASED_BYTE, sizeof(header));
	SMLM_CHECK_EQ(unit, read_header(header, &program),
	    SMLM_SLOT_SLOT_STATE_NONE);
	header[UNIT_BYTES - 1] = 0;
	SMLM_CHECK_EQ(unit, read_header(header, &program),
	    SMLM_SLOT_SLOT_STATE_FOREIGN);
	write_header(header, 100);
	header[SMLM_SLOT_HEADER_SIZE] = 0;
	SMLM_CHECK_EQ(unit, read_header(header, &program),
	    SMLM_SLOT_SLOT_STATE_FOREIGN);
}

/* A header cut after any byte is foreign, or none before the first. */
static void
test_header_cut(smlm_unit_t *unit)
{
	uint8_t header[UNIT_BYTES];
	smlm_slot_program_t program;

	for (size_t cut = 0; cut < SMLM_SLOT_HEADER_LENGTH_OFFSET; cut++) {
		write_header(header, 100);
		memset(header + cut, SMLM_SLOT_ERASED_BYTE, UNIT_BYTES - cut);
		SMLM_CHECK_EQ(unit, read_header(header, &program), cut == 0 ?
		    SMLM_SLOT_SLOT_STATE_NONE : SMLM_SLOT_SLOT_STATE_FOREIGN);
	}
	for (size_t size = 0; size < SMLM_SLOT_HEADER_SIZE; size++) {
		uint8_t *exact = smlm_unit_alloc(size);

		SMLM_CHECK_EQ(unit, smlm_slot_read_header(exact, size, CAPACITY,
		    &program), SMLM_SLOT_SLOT_STATE_FOREIGN);
		free(exact);
	}
}

static bool
read_identity(const char *text, smlm_slot_identity_t *identity)
{
	return (smlm_slot_read_identity((const uint8_t *)text, strlen(text),
	    identity));
}

static void
test_identity(smlm_unit_t *unit)
{
	smlm_slot_identity_t identity;

	SMLM_CHECK(unit, read_identity(IDENTITY "\xff\xff any bytes",
	    &identity));
	SMLM_CHECK_EQ(unit, identity.format, 1);
	SMLM_CHECK(unit, strcmp(identity.version.untrusted, "0.1.0-dev") == 0);
	SMLM_CHECK(unit, strcmp(identity.board.untrusted,
	    "Raspberry Pi Pico") == 0);
	/* Another release's line is read, so that a tool can name both. */
	SMLM_CHECK(unit, read_identity("smlmicro 0000abcd 9 B\n", &identity));
	SMLM_CHECK_EQ(unit, identity.format, 0xabcd);
}

static void
test_identity_refused(smlm_unit_t *unit)
{
	static const char *const refused[] = {
		"", "\n", "smlmicro\n", "none\n", "end\n",
		"smlmicro 00000001 0.1.0\n",
		"smlmicro 00000001 0.1.0 \n",
		"smlmicro 00000001  Pico\n",
		"smlmicro 0000001 0.1.0 Pico\n",
		"smlmicro 0000000g 0.1.0 Pico\n",
		"smlmicro 00000001 0.1.0 Pico",
		"smlmicro 00000001 0.1.0 Pi\x1b[2Jco\n",
		"smlmicro 00000001 0.1\x07 Pico\n",
		"smlmicro 00000001 0.1.0 Pic\xc3\xb3\n",
		" smlmicro 00000001 0.1.0 Pico\n",
		"smlmicros 00000001 0.1.0 Pico\n",
	};
	smlm_slot_identity_t identity;

	for (size_t i = 0; i < sizeof(refused) / sizeof(refused[0]); i++)
		SMLM_CHECK(unit, !read_identity(refused[i], &identity));
}

/* A name of the most characters is read, and the newline must have arrived. */
static void
test_identity_bound(smlm_unit_t *unit)
{
	const char *most = "smlmicro 00000001 "
	    "0123456789abcdef0123456789abcdef0123456789abcdef "
	    "0123456789abcdef0123456789abcdef0123456789abcdef\n";
	const char *longer = "smlmicro 00000001 "
	    "0123456789abcdef0123456789abcdef0123456789abcdefg Pico\n";
	smlm_slot_identity_t identity;
	uint8_t *flash;

	SMLM_CHECK(unit, read_identity(most, &identity));
	SMLM_CHECK(unit, !read_identity(longer, &identity));
	flash = smlm_unit_alloc(strlen(most) - 1);
	memcpy(flash, most, strlen(most) - 1);
	SMLM_CHECK(unit, !smlm_slot_read_identity(flash, strlen(most) - 1,
	    &identity));
	free(flash);
}

/* What the last byte of text gives a new reader that takes all of it. */
static smlm_slot_reading_t
read_report(smlm_slot_reader_t *reader, const char *text)
{
	smlm_slot_reading_t reading = SMLM_SLOT_READING_MORE;

	smlm_slot_reader_begin(reader);
	for (; *text != '\0'; text++)
		reading = smlm_slot_reader_take(reader, (uint8_t)*text);
	return (reading);
}

static bool
reads_whole(const char *text)
{
	static smlm_slot_reader_t reader;

	return (read_report(&reader, text) == SMLM_SLOT_READING_WHOLE);
}

/* Every state and outcome, as whole reports. */
static void
test_report_values(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_slot_report_t *report = &reader.report;

	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "none\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, report->slot, SMLM_SLOT_SLOT_STATE_NONE);
	SMLM_CHECK(unit, strcmp(report->identity.board.untrusted,
	    "Raspberry Pi Pico") == 0);
	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "foreign\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, report->slot, SMLM_SLOT_SLOT_STATE_FOREIGN);
	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT "damaged\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, report->slot, SMLM_SLOT_SLOT_STATE_PRESENT);
	SMLM_CHECK_EQ(unit, report->load, SMLM_SLOT_LINE_KIND_DAMAGED);
	for (int i = 0; i < SMLM_SLOT_HEADER_DIGEST_SIZE; i++)
		SMLM_CHECK_EQ(unit, report->digest[i], i);
	SMLM_CHECK(unit, !reads_whole(IDENTITY "present "
	    "000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F"
	    "\ndamaged\nend\n"));
	SMLM_CHECK(unit, !reads_whole(PRESENT "app sleeping\nend\n"));
	SMLM_CHECK(unit, !reads_whole(PRESENT "app running \nend\n"));
}

static void
test_report_refusal(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_slot_report_t *report = &reader.report;

	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT
	    "refused device_absent\nneed 00000002\nname GP0\nname GP1\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, report->load, SMLM_SLOT_LINE_KIND_REFUSED);
	SMLM_CHECK(unit, strcmp(report->rule.untrusted, "device_absent") == 0);
	SMLM_CHECK(unit, report->has_need);
	SMLM_CHECK_EQ(unit, report->need, 2);
	SMLM_CHECK_EQ(unit, report->held_by, 0);
	SMLM_CHECK_EQ(unit, report->name_count, 2);
	SMLM_CHECK(unit, strcmp(report->names[1].untrusted, "GP1") == 0);
	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT
	    "refused in_use\nneed 00000002\nholder 00000001\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, report->held_by, SMLM_SLOT_LINE_KIND_HOLDER);
	SMLM_CHECK_EQ(unit, report->holder, 1);
	SMLM_CHECK_EQ(unit, report->name_count, 0);
	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT
	    "refused in_use\nneed 00000002\nreserved\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, report->held_by, SMLM_SLOT_LINE_KIND_RESERVED);
	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT
	    "refused minor_version\nend\n"), SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK(unit, !report->has_need);
}

static void
test_report_processes(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_slot_report_t *report = &reader.report;
	const smlm_slot_process_t *process = &report->processes[1];

	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT "app escalated\n"
	    "process 00000000 00000003 live 00000000\n"
	    "process 00000001 00000004 stopped 00000005\n"
	    "faulted divide_by_zero 0000001c\ncaller 00000024\ncaller 00000008\n"
	    "process 00000002 00000004 stopped 00000000\nreturned\n"
	    "process 00000003 00000004 stopped 00000000\nended\n"
	    "end\n"), SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, report->load, SMLM_SLOT_LINE_KIND_APP);
	SMLM_CHECK_EQ(unit, report->app, SMLM_SLOT_APP_STATE_ESCALATED);
	SMLM_CHECK_EQ(unit, report->process_count, 4);
	SMLM_CHECK_EQ(unit, report->left_out, 0);
	SMLM_CHECK_EQ(unit, report->processes[0].end, 0);
	SMLM_CHECK_EQ(unit, process->slot, 1);
	SMLM_CHECK_EQ(unit, process->class_number, 4);
	SMLM_CHECK_EQ(unit, process->state, SMLM_SLOT_PROCESS_STATE_STOPPED);
	SMLM_CHECK_EQ(unit, process->restarts, 5);
	SMLM_CHECK_EQ(unit, process->end, SMLM_SLOT_LINE_KIND_FAULTED);
	SMLM_CHECK(unit, strcmp(process->fault.untrusted,
	    "divide_by_zero") == 0);
	SMLM_CHECK_EQ(unit, process->offset, 0x1c);
	SMLM_CHECK_EQ(unit, process->caller_count, 2);
	SMLM_CHECK_EQ(unit, process->callers[0], 0x24);
	SMLM_CHECK_EQ(unit, process->callers[1], 0x08);
	SMLM_CHECK_EQ(unit, report->processes[3].end,
	    SMLM_SLOT_LINE_KIND_ENDED);
	SMLM_CHECK(unit, !reads_whole(PRESENT "app running\n"
	    "process 00000000 00000000 stopped 00000000\n"
	    "faulted bounds 0000001c\ncaller 00000001\ncaller 00000002\n"
	    "caller 00000003\ncaller 00000004\ncaller 00000005\nend\n"));
	/* No slot stands twice, and none is left out of a report with room. */
	SMLM_CHECK(unit, !reads_whole(PRESENT "app running\n"
	    "process 00000001 00000000 live 00000000\n"
	    "process 00000001 00000000 live 00000000\nend\n"));
	SMLM_CHECK(unit, !reads_whole(PRESENT "app running\n"
	    "process 00000000 00000000 live 00000000\nmore 00000005\n"
	    "end\n"));
}

/* What a firmware with a radio says of it, whether or not a program is there. */
static void
test_report_radio(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_slot_radio_t *radio = &reader.report.radio;

	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT "app stopped\n"
	    "started 3f2a 00000102\nconnected\noutstanding\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, radio->state, SMLM_SLOT_LINE_KIND_STARTED);
	SMLM_CHECK_EQ(unit, radio->name_end, 0x3f2a);
	SMLM_CHECK_EQ(unit, radio->refused, 0x102);
	SMLM_CHECK_EQ(unit, radio->link, SMLM_SLOT_LINE_KIND_CONNECTED);
	SMLM_CHECK(unit, radio->outstanding);
	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "none\n"
	    "started 0007 00000000\nadvertises\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, radio->name_end, 7);
	SMLM_CHECK_EQ(unit, radio->link, SMLM_SLOT_LINE_KIND_ADVERTISES);
	SMLM_CHECK(unit, !radio->outstanding);
	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "none\nsilent\n"
	    "end\n"), SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, radio->state, SMLM_SLOT_LINE_KIND_SILENT);
	SMLM_CHECK_EQ(unit, radio->link, 0);
	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "none\nend\n"),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, radio->state, 0);
	/* A radio that did not start does nothing, and one thing is said once. */
	SMLM_CHECK(unit, !reads_whole(IDENTITY "none\nsilent\nadvertises\n"
	    "end\n"));
	SMLM_CHECK(unit, !reads_whole(IDENTITY "none\nstarted 3f2a 00000000\n"
	    "advertises\nconnected\nend\n"));
	SMLM_CHECK(unit, !reads_whole(IDENTITY "none\nstarted 00003f2a "
	    "00000000\nend\n"));
}

/* A line out of its place loses the report, up to the next identity line. */
static void
test_report_order(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;

	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "end\n"),
	    SMLM_SLOT_READING_BROKEN);
	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "none\napp running\n"),
	    SMLM_SLOT_READING_BROKEN);
	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT "end\n"),
	    SMLM_SLOT_READING_BROKEN);
	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT "end\nend\n"),
	    SMLM_SLOT_READING_MORE);
	SMLM_CHECK_EQ(unit, read_report(&reader, IDENTITY "a word\n"),
	    SMLM_SLOT_READING_BROKEN);
	SMLM_CHECK(unit, reads_whole(PRESENT "end\n" IDENTITY "none\nend\n"));
	/* A report that starts again says nothing of what it said before. */
	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT "refused r\n"
	    "need 00000001\n" IDENTITY "none\nend\n"), SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, reader.report.load, 0);
	SMLM_CHECK(unit, !reader.report.has_need);
	/* The newline before an identity line ends a line that was cut. */
	SMLM_CHECK_EQ(unit, read_report(&reader, "\nsmlmicro 00000001 0.1.0 Ras"
	    "\n" IDENTITY "none\nend\n"), SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK(unit, strcmp(reader.report.identity.board.untrusted,
	    "Raspberry Pi Pico") == 0);
	SMLM_CHECK(unit, reads_whole(IDENTITY "present 0001"
	    "\n" IDENTITY "none\nend\n"));
	/* A reader that opens the console late passes over the rest of a line. */
	SMLM_CHECK(unit, reads_whole("ght\nend\n" IDENTITY "none\nend\n"));
	SMLM_CHECK_EQ(unit, read_report(&reader,
	    "smlmicro 00000002 0.2.0 Pico\n"), SMLM_SLOT_READING_OTHER_FORMAT);
	SMLM_CHECK_EQ(unit, reader.report.identity.format, 2);
	SMLM_CHECK_EQ(unit, read_report(&reader,
	    "smlmicro 00000002 0.2.0 Pico\nnone\nend\n"),
	    SMLM_SLOT_READING_MORE);
}

/* A line past the reader's room is no line, though it starts as one. */
static void
test_report_line_bound(smlm_unit_t *unit)
{
	static const char start[] = "refused r";
	static smlm_slot_reader_t reader;

	SMLM_CHECK_EQ(unit, read_report(&reader, PRESENT),
	    SMLM_SLOT_READING_MORE);
	for (size_t i = 0; i < sizeof(start) - 1; i++)
		smlm_slot_reader_take(&reader, (uint8_t)start[i]);
	for (size_t i = 0; i < 100000; i++)
		SMLM_CHECK_EQ(unit, smlm_slot_reader_take(&reader, 'x'),
		    SMLM_SLOT_READING_MORE);
	SMLM_CHECK_EQ(unit, smlm_slot_reader_take(&reader, '\n'),
	    SMLM_SLOT_READING_BROKEN);
}

/* Adds to text, of length bytes, count process lines from slot 0 on. */
static size_t
add_processes(char *text, size_t length, unsigned count)
{
	for (unsigned slot = 0; slot < count; slot++)
		length += (size_t)snprintf(text + length,
		    SMLM_FUZZ_SLOT_TEXT - length,
		    "process %08x 00000000 live 00000000\nended\n", slot);
	return (length);
}

/* A report holds its most processes, then the count of the rest alone. */
static void
test_report_most_processes(smlm_unit_t *unit)
{
	static const char start[] = PRESENT "app running\n";
	static char text[SMLM_FUZZ_SLOT_TEXT];
	static smlm_slot_reader_t reader;
	size_t length;

	strcpy(text, start);
	length = add_processes(text, sizeof(start) - 1,
	    SMLM_SLOT_REPORT_PROCESSES);
	strcpy(text + length, "end\n");
	SMLM_CHECK(unit, reads_whole(text));
	strcpy(text + length, "more 00000009\nend\n");
	SMLM_CHECK_EQ(unit, read_report(&reader, text),
	    SMLM_SLOT_READING_WHOLE);
	SMLM_CHECK_EQ(unit, reader.report.left_out, 9);
	strcpy(text + length, "more 00000000\nend\n");
	SMLM_CHECK(unit, !reads_whole(text));
	length = add_processes(text, sizeof(start) - 1,
	    SMLM_SLOT_REPORT_PROCESSES + 1);
	strcpy(text + length, "end\n");
	SMLM_CHECK(unit, !reads_whole(text));
}

/* A report holds its most names, and not one more. */
static void
test_report_most_names(smlm_unit_t *unit)
{
	static char text[SMLM_FUZZ_SLOT_TEXT];

	for (unsigned extra = 0; extra < 2; extra++) {
		strcpy(text, PRESENT "refused r\nneed 00000000\n");
		for (unsigned n = 0; n < SMLM_SLOT_REPORT_NAMES + extra; n++)
			strcat(text, "name GP0\n");
		strcat(text, "end\n");
		SMLM_CHECK(unit, reads_whole(text) == (extra == 0));
	}
}

/* The fuzz target's promises over text and each one-bit change and cut. */
static void
fuzz_around(uint8_t reader, const void *text, size_t length)
{
	uint8_t *input = smlm_unit_alloc(length + 1);

	input[0] = reader;
	memcpy(input + 1, text, length);
	smlm_fuzz_slot(input, length + 1);
	for (size_t bit = 0; bit < 8 * length; bit++) {
		input[1 + bit / 8] ^= (uint8_t)(1u << bit % 8);
		smlm_fuzz_slot(input, length + 1);
		input[1 + bit / 8] ^= (uint8_t)(1u << bit % 8);
	}
	for (size_t cut = 0; cut < length; cut++)
		smlm_fuzz_slot(input, cut + 1);
	free(input);
}

static void
test_fuzz_promises(smlm_unit_t *unit)
{
	const char *report = PRESENT "app running\n"
	    "process 00000000 00000003 live 00000000\n"
	    "faulted bounds 0000001c\nend\n"
	    PRESENT "refused in_use\nneed 00000002\nname GP0\nend\n"
	    IDENTITY "none\nstarted 3f2a 00000001\nadvertises\noutstanding\n"
	    "end\n";
	uint8_t header[UNIT_BYTES];

	(void)unit;
	write_header(header, CAPACITY);
	fuzz_around(SMLM_FUZZ_SLOT_HEADER, header, SMLM_SLOT_HEADER_SIZE + 4);
	fuzz_around(SMLM_FUZZ_SLOT_IDENTITY, IDENTITY, strlen(IDENTITY));
	fuzz_around(SMLM_FUZZ_SLOT_REPORT, report, strlen(report));
}

/* Every committed finding of the fuzz target replays without a crash. */
static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[1u << 16];
	char path[1024];
	struct dirent *entry;
	FILE *file;
	DIR *dir = opendir(SMLM_FUZZ_SLOT_FINDINGS);
	int n;

	SMLM_CHECK(unit, dir != NULL);
	while (dir != NULL && (entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.' ||
		    strcmp(entry->d_name, "README.md") == 0)
			continue;
		n = snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_SLOT_FINDINGS, entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(path) ||
		    (file = fopen(path, "rb")) == NULL) {
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    entry->d_name);
			continue;
		}
		smlm_fuzz_slot(input, fread(input, 1, sizeof(input), file));
		fclose(file);
	}
	closedir(dir);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_header_bytes),
	SMLM_UNIT_CASE(test_header_length),
	SMLM_UNIT_CASE(test_header_fields),
	SMLM_UNIT_CASE(test_header_rest),
	SMLM_UNIT_CASE(test_header_cut),
	SMLM_UNIT_CASE(test_identity),
	SMLM_UNIT_CASE(test_identity_refused),
	SMLM_UNIT_CASE(test_identity_bound),
	SMLM_UNIT_CASE(test_report_values),
	SMLM_UNIT_CASE(test_report_refusal),
	SMLM_UNIT_CASE(test_report_processes),
	SMLM_UNIT_CASE(test_report_radio),
	SMLM_UNIT_CASE(test_report_order),
	SMLM_UNIT_CASE(test_report_line_bound),
	SMLM_UNIT_CASE(test_report_most_processes),
	SMLM_UNIT_CASE(test_report_most_names),
	SMLM_UNIT_CASE(test_fuzz_promises),
	SMLM_UNIT_CASE(test_findings_replay),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
