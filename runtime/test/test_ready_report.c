/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the ready-made firmware says, over a board's own table: the bytes of the
 * report of each outcome, each read back whole by smlm's reader; the console that
 * takes few bytes at a time or none; and when a report is written.  The engine is
 * this file's, so that a process can be in any state.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "pins.h"
#include "report.h"
#include "slot_report.h"
#include "unit.h"

enum {
	PROCESSES = SMLM_SLOT_REPORT_PROCESSES + 5,
	SAID = 1 << 14,
	PAUSE = 500,
};

#define	IDENTITY	SMLM_SLOT_IDENTITY_START " 0.1 A Board\n"
#define	PRESENT		"\n" IDENTITY "present "			\
	"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n"

/* ---- the engine of this test -------------------------------------------- */

struct smlm_engine {
	smlm_health_report_t	report;
	smlm_app_health_t	app;
	smlm_process_health_t	processes[PROCESSES];
};

void
smlm_health(const smlm_engine_t *e, smlm_health_report_t *out)
{
	*out = e->report;
}

bool
smlm_health_app(const smlm_engine_t *e, smlm_app_id_t app,
    smlm_app_health_t *out)
{
	if (app.number != 1)
		return (false);
	*out = e->app;
	return (true);
}

bool
smlm_health_process(const smlm_engine_t *e, smlm_app_id_t app, uint32_t process,
    smlm_process_health_t *out)
{
	if (app.number != 1 || process >= e->app.processes)
		return (false);
	*out = e->processes[process];
	return (true);
}

/* ---- the console of this test ------------------------------------------- */

static struct {
	char	bytes[SAID];
	size_t	count;
} said;

/* Writes what there is to say at a time, at most piece bytes at a time. */
static void
hear(smlm_ready_report_t *r, uint64_t now, uint32_t opening, size_t piece)
{
	const char *bytes;
	size_t count;

	while ((bytes = smlm_ready_report_next(r, now, opening, &count)) !=
	    NULL) {
		if (count > piece)
			count = piece;
		if (count == 0 || count > SAID - said.count - 1)
			abort();
		memcpy(said.bytes + said.count, bytes, count);
		said.count += count;
		said.bytes[said.count] = '\0';
		smlm_ready_report_took(r, count);
	}
}

static void
forget(void)
{
	said.count = 0;
	said.bytes[0] = '\0';
}

/*
 * How many whole reports the reader finds in what was said, or UINT32_MAX for
 * more than cuts of them that broke off.
 */
static uint32_t
whole_reports(smlm_slot_reader_t *reader, uint32_t cuts)
{
	uint32_t whole = 0;

	smlm_slot_reader_begin(reader);
	for (size_t i = 0; i < said.count; i++) {
		switch (smlm_slot_reader_take(reader, (uint8_t)said.bytes[i])) {
		case SMLM_SLOT_READING_MORE:
			break;
		case SMLM_SLOT_READING_WHOLE:
			whole++;
			break;
		case SMLM_SLOT_READING_BROKEN:
			if (cuts-- == 0)
				return (UINT32_MAX);
			break;
		case SMLM_SLOT_READING_OTHER_FORMAT:
			return (UINT32_MAX);
		}
	}
	return (whole);
}

/* ---- the reports -------------------------------------------------------- */

static smlm_ready_start_t
found(smlm_slot_slot_state_t slot, bool whole)
{
	static const uint8_t image[1];
	smlm_ready_start_t start = { .slot = slot };

	for (size_t i = 0; i < sizeof(start.digest); i++)
		start.digest[i] = (uint8_t)i;
	if (whole)
		start.image = (smlm_image_t){ .bytes = image, .size = 1 };
	return (start);
}

static void
begin(smlm_ready_report_t *r, const smlm_ready_start_t *start,
    const smlm_engine_t *engine, smlm_err err)
{
	const smlm_config_t config = { .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .board = &smlm_board };

	smlm_ready_report_begin(r, IDENTITY, &config, PAUSE, start, engine, err);
	forget();
}

/* Whether the first report is text, and is whole to the reader. */
static bool
says(smlm_ready_report_t *r, const char *text)
{
	static smlm_slot_reader_t reader;

	hear(r, 0, 1, SAID);
	if (strcmp(said.bytes, text) != 0) {
		printf("said:\n%s\nnot:\n%s\n", said.bytes, text);
		return (false);
	}
	return (whole_reports(&reader, 0) == 1);
}

static void
test_no_program(smlm_unit_t *unit)
{
	smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_NONE, false);
	smlm_ready_report_t r;

	begin(&r, &start, NULL, SMLM_OK);
	SMLM_CHECK(unit, says(&r, "\n" IDENTITY "none\nend\n"));
	start = found(SMLM_SLOT_SLOT_STATE_FOREIGN, false);
	begin(&r, &start, NULL, SMLM_OK);
	SMLM_CHECK(unit, says(&r, "\n" IDENTITY "foreign\nend\n"));
	start = found(SMLM_SLOT_SLOT_STATE_PRESENT, false);
	begin(&r, &start, NULL, SMLM_OK);
	SMLM_CHECK(unit, says(&r, PRESENT "damaged\nend\n"));
}

/*
 * The refusals: by a code alone, of a need nothing binds, of a device in use by
 * the program itself and by the firmware.  A name of the image's stands in each
 * and is in none of the lines.
 */
static void
test_refused(smlm_unit_t *unit)
{
	const smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_PRESENT,
	    true);
	smlm_engine_t e = { .report.refusal.rule = SMLM_RULE_NONE };
	smlm_device_refusal_t *refusal = &e.report.refusal;
	smlm_ready_report_t r;

	begin(&r, &start, &e, SMLM_ERR_IMAGE);
	SMLM_CHECK(unit, says(&r, PRESENT "refused image\nend\n"));
	begin(&r, &start, &e, SMLM_ERR_MEMORY);
	SMLM_CHECK(unit, says(&r, PRESENT "refused memory\nend\n"));
	begin(&r, &start, &e, SMLM_ERR_UNSUPPORTED);
	SMLM_CHECK(unit, says(&r, PRESENT "refused unsupported\nend\n"));

	*refusal = (smlm_device_refusal_t){ .rule = SMLM_RULE_NEED_UNBOUND,
	    .need = 17, .field = { 4, "\x1b[2J" }, .asked = { 4, "\x1b[2J" } };
	begin(&r, &start, &e, SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, says(&r, PRESENT
	    "refused need_unbound\nneed 00000011\nend\n"));
	refusal->rule = SMLM_RULE_REQUESTED_PIN_IN_USE;
	refusal->holder = SMLM_HOLDER_THIS_APP;
	refusal->holder_need = 1;
	begin(&r, &start, &e, SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, says(&r, PRESENT "refused requested_pin_in_use\n"
	    "need 00000011\nholder 00000001\nend\n"));
	refusal->rule = SMLM_RULE_FIRMWARE_UNIT_REQUESTED;
	refusal->holder = SMLM_HOLDER_FIRMWARE;
	begin(&r, &start, &e, SMLM_ERR_CATALOG);
	SMLM_CHECK(unit, says(&r, PRESENT "refused firmware_unit_requested\n"
	    "need 00000011\nreserved\nend\n"));
}

/* Every rule has words that the format has room for. */
static void
test_every_rule(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_PRESENT,
	    true);
	smlm_engine_t e;
	smlm_ready_report_t r;

	for (uint32_t rule = 1; rule < SMLM_RULE_COUNT; rule++) {
		e = (smlm_engine_t){ .report.refusal.rule = rule };
		begin(&r, &start, &e, SMLM_ERR_CATALOG);
		hear(&r, 0, 1, SAID);
		SMLM_CHECK_EQ(unit, whole_reports(&reader, 0), 1);
		SMLM_CHECK(unit, strcmp(reader.report.rule.untrusted,
		    "load") != 0);
	}
}

/* A name the board lacks is answered with all of the board's own of the kind. */
static void
test_names(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_PRESENT,
	    true);
	const smlm_engine_t e = { .report.refusal = {
	    .rule = SMLM_RULE_REQUEST_FINDS_NO_ENTRY,
	    .kind = SMLM_KINDS_KIND_Pin_output, .entry = SMLM_NONE,
	    .asked = { 3, "D77" } } };
	smlm_ready_report_t r;
	uint32_t names = 0;

	begin(&r, &start, &e, SMLM_ERR_CATALOG);
	hear(&r, 0, 1, SAID);
	SMLM_CHECK_EQ(unit, whole_reports(&reader, 0), 1);
	SMLM_CHECK(unit, strstr(said.bytes, "D77") == NULL);
	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		if (smlm_board.units[smlm_board.devices[i].unit].firmware != 0 ||
		    smlm_board.devices[i].kind !=
		    &smlm_kinds_table[SMLM_KINDS_KIND_Pin_output])
			continue;
		SMLM_CHECK(unit, names < SMLM_SLOT_REPORT_NAMES);
		SMLM_CHECK(unit, strcmp(reader.report.names[names++].untrusted,
		    smlm_board.devices[i].name) == 0);
	}
	SMLM_CHECK(unit, names > 0);
	SMLM_CHECK_EQ(unit, reader.report.name_count, names);
}

/* Of a process that faulted, as many callers as its class is past 1. */
uint32_t
smlm_health_callers(const smlm_engine_t *e, smlm_app_id_t app,
    uint32_t process, uint32_t callers[SMLM_HEALTH_CALLERS])
{
	uint32_t count = 0;

	if (app.number != 1 || process >= e->app.processes ||
	    e->processes[process].end != SMLM_END_FAULTED)
		return (0);
	while (count + 1 < e->processes[process].class_index) {
		callers[count] = 0x40 + count;
		count++;
	}
	return (count);
}

/* An app of three processes, one of which returned and one faulted. */
static smlm_engine_t
three(void)
{
	return ((smlm_engine_t){
	    .app = { .state = SMLM_APP_RUNNING, .processes = 3 },
	    .processes = {
		{ .class_index = 1, .state = SMLM_PROCESS_LIVE },
		{ .class_index = 1, .state = SMLM_PROCESS_STOPPED,
		    .end = SMLM_END_RETURNED },
		{ .class_index = 2, .state = SMLM_PROCESS_STOPPED,
		    .end = SMLM_END_FAULTED, .fault = "divide_by_zero",
		    .fault_at = 0x1234 },
	    } });
}

#define	THREE	"app running\nprocess 00000000 00000001 live 00000000\n" \
	"process 00000001 00000001 stopped 00000000\nreturned\n"	\
	"process 00000002 00000002 stopped 00000000\n"			\
	"faulted divide_by_zero 00001234\ncaller 00000040\nend\n"

static void
test_processes(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_PRESENT,
	    true);
	smlm_engine_t e = three();
	smlm_ready_report_t r;

	begin(&r, &start, &e, SMLM_OK);
	SMLM_CHECK(unit, says(&r, PRESENT THREE));
	e = (smlm_engine_t){ .app = { .state = SMLM_APP_STOPPED } };
	begin(&r, &start, &e, SMLM_OK);
	SMLM_CHECK(unit, says(&r, PRESENT "app stopped\nend\n"));

	/* More processes than a report lists. */
	e.app.processes = PROCESSES;
	for (uint32_t i = 0; i < PROCESSES; i++)
		e.processes[i] = (smlm_process_health_t){
		    .state = SMLM_PROCESS_STOPPED, .end = SMLM_END_FAULTED,
		    .fault = "object_too_large", .fault_at = i };
	begin(&r, &start, &e, SMLM_OK);
	hear(&r, 0, 1, SAID);
	SMLM_CHECK_EQ(unit, whole_reports(&reader, 0), 1);
	SMLM_CHECK_EQ(unit, reader.report.process_count,
	    SMLM_SLOT_REPORT_PROCESSES);
	SMLM_CHECK_EQ(unit, reader.report.left_out, 5);
}

/* ---- the console -------------------------------------------------------- */

/* Whatever the console takes at a time, the bytes are the same. */
static void
test_pieces(smlm_unit_t *unit)
{
	const smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_PRESENT,
	    true);
	const smlm_engine_t e = three();
	smlm_ready_report_t r;

	for (size_t piece = 1; piece < SMLM_SLOT_LINE_BYTES; piece++) {
		begin(&r, &start, &e, SMLM_OK);
		hear(&r, 0, 1, piece);
		SMLM_CHECK(unit, strcmp(said.bytes, PRESENT THREE) == 0);
	}
}

/*
 * What a report says is read before its first line: a change while the console
 * has no room is in the next one, which comes after the pause; and what does not
 * change is said once.
 */
static void
test_change(smlm_unit_t *unit)
{
	const smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_PRESENT,
	    true);
	smlm_engine_t e = three();
	smlm_ready_report_t r;
	const char *bytes;
	size_t count;

	begin(&r, &start, &e, SMLM_OK);
	SMLM_CHECK(unit, smlm_ready_report_wake(&r, 0) == SMLM_NEVER);
	/* The console has no room: the firmware goes on, and comes back. */
	bytes = smlm_ready_report_next(&r, 0, 1, &count);
	SMLM_CHECK(unit, bytes != NULL);
	SMLM_CHECK(unit, smlm_ready_report_next(&r, 1, 1, &count) == bytes);
	SMLM_CHECK(unit, smlm_ready_report_wake(&r, 1) > 1);
	SMLM_CHECK(unit, smlm_ready_report_wake(&r, 1) < PAUSE);
	e.processes[0] = (smlm_process_health_t){ .class_index = 1,
	    .state = SMLM_PROCESS_STOPPED, .end = SMLM_END_RETURNED };
	e.app.state = SMLM_APP_STOPPED;
	hear(&r, 1, 1, SAID);
	SMLM_CHECK(unit, strcmp(said.bytes, PRESENT THREE) == 0);
	SMLM_CHECK(unit, smlm_ready_report_wake(&r, 1) == PAUSE);
	forget();
	hear(&r, PAUSE - 1, 1, SAID);
	SMLM_CHECK(unit, said.count == 0);
	hear(&r, PAUSE, 1, SAID);
	SMLM_CHECK(unit, strncmp(said.bytes, PRESENT "app stopped\n",
	    strlen(PRESENT "app stopped\n")) == 0);
	SMLM_CHECK(unit, smlm_ready_report_wake(&r, PAUSE) == SMLM_NEVER);
	forget();
	hear(&r, 10 * PAUSE, 1, SAID);
	SMLM_CHECK(unit, said.count == 0);
}

/*
 * A console opened anew gets a report from its first line, though the one before
 * it was cut; and while it is closed nothing is said.
 */
static void
test_opening(smlm_unit_t *unit)
{
	static smlm_slot_reader_t reader;
	const smlm_ready_start_t start = found(SMLM_SLOT_SLOT_STATE_PRESENT,
	    true);
	const smlm_engine_t e = three();
	smlm_ready_report_t r;
	const char *bytes;
	size_t count, cut;

	for (cut = 1; cut < strlen(PRESENT THREE); cut++) {
		begin(&r, &start, &e, SMLM_OK);
		hear(&r, 0, 0, SAID);
		SMLM_CHECK(unit, said.count == 0);
		while (said.count < cut) {
			bytes = smlm_ready_report_next(&r, 0, 1, &count);
			said.bytes[said.count++] = *bytes;
			smlm_ready_report_took(&r, 1);
		}
		hear(&r, 1, 2, SAID);
		SMLM_CHECK(unit, strcmp(said.bytes + cut, PRESENT THREE) == 0);
		/* A report that lacks its last newline has the next one's. */
		SMLM_CHECK_EQ(unit, whole_reports(&reader, 1),
		    cut == strlen(PRESENT THREE) - 1 ? 2 : 1);
		hear(&r, 2, 0, SAID);
		SMLM_CHECK(unit, smlm_ready_report_wake(&r, 2) == SMLM_NEVER);
	}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_no_program),
	SMLM_UNIT_CASE(test_refused),
	SMLM_UNIT_CASE(test_every_rule),
	SMLM_UNIT_CASE(test_names),
	SMLM_UNIT_CASE(test_processes),
	SMLM_UNIT_CASE(test_pieces),
	SMLM_UNIT_CASE(test_change),
	SMLM_UNIT_CASE(test_opening),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
