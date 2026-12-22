/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The run format's CRC-32 and the reader of the runner's line: the CRC's
 * check value, two lines the runners' Ruby wrote as byte fixtures, every
 * single-byte change of a line refused, a line of a kind the runner does
 * not send refused, and the fuzz target's promises over its fixtures and
 * every committed finding; and the writer of the firmware's lines, each
 * kind's bytes and the values it refuses.
 */

#include <dirent.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "fuzz_run_line.h"
#include "run_line.h"
#include "unit.h"

enum { LINE_BYTES = SMLM_RUN_RUNNER_LINE_BYTES };

/* Lines as the runners' Ruby writes them, newline included. */
static const char start_fixture[] = "start fedcba9876543210 cb8ca5b2\n";
static const char reset_fixture[] = "reset 0123456789abcdef 94b57553\n";

static_assert(sizeof(start_fixture) - 1 == LINE_BYTES);
static_assert(sizeof(reset_fixture) - 1 == LINE_BYTES);

static smlm_run_taken_t
take_text(const char *text)
{
	uint8_t line[LINE_BYTES];

	memcpy(line, text, LINE_BYTES);
	return (smlm_run_take(line));
}

/* The CRC of the nine bytes 123456789, whole and in two parts. */
static void
test_crc_check(smlm_unit_t *unit)
{
	const uint8_t *nine = (const uint8_t *)"123456789";
	smlm_run_crc_t crc = smlm_run_crc_add(smlm_run_crc_begin(), nine, 4);

	SMLM_CHECK(unit, smlm_run_crc_end(smlm_run_crc_add(
	    smlm_run_crc_begin(), nine, 9)) == SMLM_RUN_CRC_CHECK);
	SMLM_CHECK(unit, smlm_run_crc_end(smlm_run_crc_add(crc, nine + 4,
	    5)) == SMLM_RUN_CRC_CHECK);
}

/* The runner's lines are taken with their kind and value. */
static void
test_fixtures(smlm_unit_t *unit)
{
	smlm_run_taken_t start = take_text(start_fixture);
	smlm_run_taken_t reset = take_text(reset_fixture);
	uint8_t line[LINE_BYTES];

	SMLM_CHECK(unit, start.accepted);
	SMLM_CHECK(unit, start.kind == SMLM_RUN_LINE_KIND_START);
	SMLM_CHECK(unit, start.value == 0xfedcba9876543210u);
	SMLM_CHECK(unit, reset.accepted);
	SMLM_CHECK(unit, reset.kind == SMLM_RUN_LINE_KIND_RESET);
	SMLM_CHECK(unit, reset.value == 0x0123456789abcdefu);
	SMLM_CHECK(unit, smlm_fuzz_run_line_encode(SMLM_RUN_LINE_KIND_START,
	    0xfedcba9876543210u, line));
	SMLM_CHECK(unit, memcmp(line, start_fixture, LINE_BYTES) == 0);
}

/*
 * Every byte of a line changed, to its neighbor and to each byte the
 * format gives a meaning (space, newline, a digit, a letter), is refused.
 * A changed checksum digit is refused for the checksum.
 */
static void
test_each_byte_changed(smlm_unit_t *unit)
{
	static const uint8_t others[] = { ' ', '\n', '0', 'f', 'A', 0x00,
	    0xff };
	uint8_t line[LINE_BYTES];

	for (size_t at = 0; at < LINE_BYTES; at++) {
		for (size_t k = 0; k <= sizeof(others); k++) {
			smlm_run_taken_t taken;

			memcpy(line, start_fixture, LINE_BYTES);
			line[at] = k < sizeof(others) ? others[k] :
			    (uint8_t)(line[at] ^ 1u);
			if (line[at] == (uint8_t)start_fixture[at])
				continue;
			taken = smlm_run_take(line);
			SMLM_CHECK(unit, !taken.accepted);
		}
	}
	memcpy(line, start_fixture, LINE_BYTES);
	line[LINE_BYTES - 2] = '0';
	SMLM_CHECK(unit, smlm_run_take(line).why == SMLM_RUN_REFUSAL_CHECKSUM);
}

/*
 * A line of the runner's length that is not the runner's: another kind's
 * tag, upper-case digits, a missing newline, bytes ahead of the line.
 */
static void
test_not_a_runner_line(smlm_unit_t *unit)
{
	static const char *const lines[] = {
		"ready fedcba9876543210 cb8ca5b2\n",
		"start FEDCBA9876543210 cb8ca5b2\n",
		"start fedcba9876543210 cb8ca5b2 ",
		"xstart fedcba9876543210 cb8ca5b\n",
		"start  fedcba9876543210 cb8ca5b\n",
	};

	for (size_t i = 0; i < sizeof(lines) / sizeof(lines[0]); i++) {
		smlm_run_taken_t taken = take_text(lines[i]);

		SMLM_CHECK(unit, !taken.accepted);
		SMLM_CHECK(unit, taken.why == SMLM_RUN_REFUSAL_FORM);
	}
}

/* Every committed finding of the fuzz target replays without a crash. */
static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[1u << 12];
	char path[1024];
	struct dirent *entry;
	FILE *file;
	DIR *dir = opendir(SMLM_FUZZ_RUN_LINE_FINDINGS);
	int n;

	SMLM_CHECK(unit, dir != NULL);
	if (dir == NULL)
		return;
	while ((entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.' ||
		    strcmp(entry->d_name, "README.md") == 0)
			continue;
		n = snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_RUN_LINE_FINDINGS, entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(path) ||
		    (file = fopen(path, "rb")) == NULL) {
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    entry->d_name);
			continue;
		}
		smlm_fuzz_run_line(input, fread(input, 1, sizeof(input), file));
		fclose(file);
	}
	closedir(dir);
}

/* The fixtures and their one-byte changes keep the fuzz promises. */
static void
test_fixtures_fuzz(smlm_unit_t *unit)
{
	uint8_t line[LINE_BYTES];

	(void)unit;
	for (size_t at = 0; at < LINE_BYTES; at++) {
		memcpy(line, reset_fixture, LINE_BYTES);
		line[at] ^= 1u;
		smlm_fuzz_run_line(line, LINE_BYTES);
		smlm_fuzz_run_line(line, at);
	}
	smlm_fuzz_run_line((const uint8_t *)start_fixture, LINE_BYTES);
}

/* Whether the writer made text and it is expected, byte for byte. */
static bool
made_as(bool made, const smlm_run_text_t *text, const char *expected)
{
	return (made && text->length == strlen(expected) &&
	    memcmp(text->bytes, expected, text->length) == 0);
}

/*
 * Each kind the firmware sends, as the writer makes it.  The expected
 * lines are the runners' Ruby writer's (tools/board/run_format.rb) for
 * the same values, which its reader parses; the end line's checksum is
 * the CRC-32 of the whole block, its own bytes before the digits included.
 */
static void
test_writer_lines(smlm_unit_t *unit)
{
	static const uint8_t record[] = { 0x00, 0xff, 0x7f };
	const char *begin = "begin 1234abcd fedcba9876543210 00000004\n";
	const char *out = "out hello, board\n";
	smlm_run_text_t text;
	smlm_run_crc_t block;

	SMLM_CHECK(unit, made_as(smlm_run_make_ready(&text, 0x1234abcdu, 4,
	    true, 0x9e3779b97f4a7c15u), &text,
	    "ready 1234abcd 00000004 1 9e3779b97f4a7c15\n"));
	SMLM_CHECK(unit, made_as(smlm_run_make_ready(&text, 0x1234abcdu, 4,
	    false, SMLM_RUN_TOKEN_PLACEHOLDER), &text,
	    "ready 1234abcd 00000004 0 0000000000000000\n"));
	SMLM_CHECK(unit, made_as(smlm_run_make_ack(&text,
	    0x0123456789abcdefu), &text, "ack 0123456789abcdef\n"));
	SMLM_CHECK(unit, made_as(smlm_run_make_refused(&text,
	    SMLM_RUN_REFUSAL_CHECKSUM), &text, "refused checksum\n"));
	SMLM_CHECK(unit, made_as(smlm_run_make_out(&text, "hello, board"),
	    &text, out));
	SMLM_CHECK(unit, made_as(smlm_run_make_trace(&text, record,
	    sizeof(record)), &text, "00ff7f\n"));
	SMLM_CHECK(unit, made_as(smlm_run_make_begin(&text, 0x1234abcdu,
	    0xfedcba9876543210u, 4), &text, begin));

	block = smlm_run_crc_add(smlm_run_crc_begin(), (const uint8_t *)begin,
	    strlen(begin));
	block = smlm_run_crc_add(block, (const uint8_t *)out, strlen(out));
	SMLM_CHECK(unit, made_as(smlm_run_make_end(&text, 0xfedcba9876543210u,
	    SMLM_RUN_RESULT_FAILED, 42, block), &text,
	    "end fedcba9876543210 failed 0000002a 9c03c2e6\n"));
}

/* Values not of their field's form make no line, and leave text empty. */
static void
test_writer_refuses(smlm_unit_t *unit)
{
	static const uint8_t record[] = { 0x00 };
	char long_text[SMLM_RUN_LINE_BYTES];
	smlm_run_text_t text;

	memset(long_text, 'a', sizeof(long_text) - 1);
	long_text[sizeof(long_text) - 1] = '\0';
	SMLM_CHECK(unit, !smlm_run_make_out(&text, ""));
	SMLM_CHECK(unit, !smlm_run_make_out(&text, "tab\there"));
	SMLM_CHECK(unit, !smlm_run_make_out(&text, long_text));
	SMLM_CHECK(unit, text.length == 0);
	SMLM_CHECK(unit, !smlm_run_make_trace(&text, record, 0));
	SMLM_CHECK(unit, text.length == 0);
	SMLM_CHECK(unit, !smlm_run_make_refused(&text,
	    (smlm_run_refusal_t)0));
	SMLM_CHECK(unit, !smlm_run_make_end(&text, 1, SMLM_RUN_RESULT_PASSED,
	    1, smlm_run_crc_begin()));
	SMLM_CHECK(unit, text.length == 0);
}

/* A trace record of the most bytes a line carries fits; one more does not. */
static void
test_writer_line_bound(smlm_unit_t *unit)
{
	static const uint8_t record[SMLM_RUN_RECORD_BYTES + 1];
	smlm_run_text_t text;

	SMLM_CHECK(unit, smlm_run_make_trace(&text, record,
	    SMLM_RUN_RECORD_BYTES));
	SMLM_CHECK(unit, text.length == 2 * SMLM_RUN_RECORD_BYTES + 1);
	SMLM_CHECK(unit, !smlm_run_make_trace(&text, record,
	    SMLM_RUN_RECORD_BYTES + 1));
	SMLM_CHECK(unit, text.length == 0);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_crc_check),
	SMLM_UNIT_CASE(test_fixtures),
	SMLM_UNIT_CASE(test_each_byte_changed),
	SMLM_UNIT_CASE(test_not_a_runner_line),
	SMLM_UNIT_CASE(test_findings_replay),
	SMLM_UNIT_CASE(test_fixtures_fuzz),
	SMLM_UNIT_CASE(test_writer_lines),
	SMLM_UNIT_CASE(test_writer_refuses),
	SMLM_UNIT_CASE(test_writer_line_bound),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
