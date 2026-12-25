/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The project of a directory (project.h), and what a board's report says of its
 * program in the words of its project file (board.h): the reports are the text
 * that a board writes, read by the one reader of them.
 */

#define	_XOPEN_SOURCE	700
#ifdef __APPLE__
#define	_DARWIN_C_SOURCE	/* mkdtemp */
#endif

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "board.h"
#include "project.h"
#include "unit.h"

#define	OPENING	"\nsmlmicro 00000001 0.1 KB2040\npresent "			\
	"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n"
#define	NOT_UNTIL	"The board runs no program until this is put right.\n"

static char	words[2048];

/* Keeps what was written to the stream, and closes it. */
static void
keep(FILE *f)
{
	memset(words, 0, sizeof(words));
	rewind(f);
	(void)fread(words, 1, sizeof(words) - 1, f);
	fclose(f);
}

static bool
says(const char *text)
{
	if (strcmp(words, text) == 0)
		return (true);
	fprintf(stderr, "said: %s", words);
	return (false);
}

/* ---- the files ------------------------------------------------------------- */

/* Whether the current directory has a project once the file is made. */
static bool
finds_with(project_t *project, const char *file)
{
	FILE *f;
	bool found;

	if (file != NULL) {
		f = fopen(file, "w");
		if (f != NULL)
			fclose(f);
	}
	f = tmpfile();
	if (f == NULL)
		return (false);
	*project = (project_t){ .text = NULL };
	found = project_find(project, f);
	keep(f);
	return (found);
}

static void
test_find(smlm_unit_t *unit)
{
	static const char *const made[] = { "blink.toml", "other.sml",
	    "blink.sml", ".old.toml", "a\x1b[2J.toml" };
	char directory[] = "/tmp/smlm-project.XXXXXX";
	project_t project;

	SMLM_CHECK(unit, mkdtemp(directory) != NULL && chdir(directory) == 0);
	SMLM_CHECK(unit, !finds_with(&project, NULL));
	SMLM_CHECK(unit, says("There is no project file, a file NAME.toml, in "
	    "this directory. Run smlm run where the project is.\n"));
	SMLM_CHECK(unit, !finds_with(&project, made[0]) &&
	    !finds_with(&project, made[1]));
	SMLM_CHECK(unit, says("blink.toml needs its program, blink.sml, beside "
	    "it, and there is none.\n"));
	SMLM_CHECK(unit, finds_with(&project, made[2]) &&
	    finds_with(&project, made[3]));
	SMLM_CHECK(unit, strcmp(project.name_untrusted, "blink") == 0 &&
	    strcmp(project.file_untrusted, "blink.toml") == 0 &&
	    strcmp(project.program_untrusted, "blink.sml") == 0);
	SMLM_CHECK(unit, !finds_with(&project, made[4]));
	SMLM_CHECK(unit, says("There are 2 project files in this directory: "
	    "a\\x1b[2J.toml blink.toml. Keep one project in a directory.\n"));
	for (size_t i = 0; i < sizeof(made) / sizeof(made[0]); i++)
		(void)unlink(made[i]);
	(void)chdir("/");
	(void)rmdir(directory);
}

/* ---- the places ------------------------------------------------------------ */

static bool
takes(project_t *project, const char *text)
{
	char *const copy = malloc(strlen(text) + 1);
	bool taken;

	*project = (project_t){ .text = NULL };
	if (copy == NULL)
		return (false);
	memcpy(copy, text, strlen(text) + 1);
	taken = project_take_places(project, copy, strlen(text));
	return (taken);
}

static bool
refuses(const char *text)
{
	project_t project;
	const bool taken = takes(&project, text);

	project_release(&project);
	return (!taken);
}

static void
test_places(smlm_unit_t *unit)
{
	project_t p;

	SMLM_CHECK(unit, takes(&p, "need 2 Pin.output led D7\n"
	    "class 4 3 main\nsize 5 512 stack_bytes\nsize 0 1024 scratch_bytes\n"
	    "size 6 4294967295 heap_space_bytes\nsize 7 64 mailbox_bytes\n"
	    "class 0 1 other\n"));
	SMLM_CHECK(unit, p.need_count == 1);
	SMLM_CHECK(unit, p.needs[0].line == 2 &&
	    strcmp(p.needs[0].kind_untrusted, "Pin.output") == 0 &&
	    strcmp(p.needs[0].field_untrusted, "led") == 0 &&
	    strcmp(p.needs[0].asked_untrusted, "D7") == 0);
	SMLM_CHECK(unit, p.class_count == 2);
	SMLM_CHECK(unit, p.classes[0].slots == 3 &&
	    strcmp(p.classes[0].name_untrusted, "main") == 0 &&
	    p.classes[0].sizes[PROJECT_STACK].line == 5 &&
	    p.classes[0].sizes[PROJECT_HEAP].bytes == UINT32_MAX &&
	    p.classes[0].sizes[PROJECT_SCRATCH].line == 0 &&
	    p.classes[0].sizes[PROJECT_MAILBOX].bytes == 64);
	project_release(&p);
	SMLM_CHECK(unit, takes(&p, ""));
	project_release(&p);

	SMLM_CHECK(unit, refuses("need 2 Pin.output led D7"));
	SMLM_CHECK(unit, refuses("need 2 Pin.output led\n"));
	SMLM_CHECK(unit, refuses("need 2 Pin.output led D7 more\n"));
	SMLM_CHECK(unit, refuses("need  2 Pin.output led D7\n"));
	SMLM_CHECK(unit, refuses("need -2 Pin.output led D7\n"));
	SMLM_CHECK(unit, refuses("class 4294967296 1 main\n"));
	SMLM_CHECK(unit, refuses("size 0 1 stack_bytes\n"));
	SMLM_CHECK(unit, refuses("class 1 1 main\nsize 0 1 heap\n"));
	SMLM_CHECK(unit, refuses("\n"));
	SMLM_CHECK(unit, refuses("other 1\n"));
}

/* ---- the refusals ----------------------------------------------------------- */

/* A project file of three devices, the first two asking for one pin, and of two
   classes of processes. */
#define	PLACES									\
	"need 2 Pin.output led D7\n"						\
	"need 5 Pin.output lamp D7\n"						\
	"need 6 Bus.master bus I2C\x1b[2J\n"					\
	"class 0 1 main\nsize 0 96 stack_bytes\nsize 0 8192 heap_space_bytes\n"	\
	"size 0 1024 scratch_bytes\n"						\
	"class 8 4 worker\nsize 10 512 stack_bytes\n"				\
	"size 11 60000 heap_space_bytes\nsize 0 1024 scratch_bytes\n"

/* The words for a report of the lines after its opening, whatever smlm's release. */
static bool
refusal(const char *places, const char *lines, const char *release)
{
	project_t project = { .file_untrusted = "blink.toml" };
	smlm_slot_reader_t reader;
	bool whole = false;
	char text[1024];
	FILE *const f = tmpfile();

	if (f == NULL)
		return (false);
	if (places != NULL) {
		if (!takes(&project, places))
			return (false);
		memcpy(project.file_untrusted, "blink.toml",
		    sizeof("blink.toml"));
	}
	(void)snprintf(text, sizeof(text), OPENING "%send\n", lines);
	smlm_slot_reader_begin(&reader);
	for (const char *c = text; *c != '\0'; c++)
		whole = smlm_slot_reader_take(&reader, (uint8_t)*c) ==
		    SMLM_SLOT_READING_WHOLE;
	board_say_refusal(f, places != NULL ? &project : NULL, &reader.report, false,
	    release);
	keep(f);
	project_release(&project);
	return (whole);
}

static void
test_refused_device(smlm_unit_t *unit)
{
	SMLM_CHECK(unit, refusal(PLACES, "refused request_finds_no_entry\n"
	    "need 00000000\nname D0\nname D1\nname LED\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml:2: led = \"D7\": this board has no "
	    "output pin D7. It has: D0 D1 LED\n" NOT_UNTIL));
	SMLM_CHECK(unit, refusal(PLACES, "refused request_finds_no_entry\n"
	    "need 00000002\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml:6: bus = \"I2C\\x1b[2J\": this board "
	    "has no device of the kind Bus.master called I2C\\x1b[2J. It has "
	    "none.\n" NOT_UNTIL));
	SMLM_CHECK(unit, refusal(PLACES, "refused requested_pin_in_use\n"
	    "need 00000001\nholder 00000000\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml:5: lamp = \"D7\": led has D7 already, "
	    "on line 2. Give each its own.\n" NOT_UNTIL));
	SMLM_CHECK(unit, refusal(PLACES, "refused requested_pin_in_use\n"
	    "need 00000002\nholder 00000001\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml:6: bus = \"I2C\\x1b[2J\": lamp has D7 "
	    "already, on line 5, and the two are one pin or share a part of "
	    "the chip. Give "
	    "each its own.\n" NOT_UNTIL));
	SMLM_CHECK(unit, refusal(PLACES, "refused firmware_unit_requested\n"
	    "need 00000000\nreserved\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml:2: led = \"D7\": the board's firmware "
	    "uses it itself. Take another.\n" NOT_UNTIL));
	SMLM_CHECK(unit, refusal(PLACES, "refused requested_end_refused\n"
	    "need 00000000\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml:2: led = \"D7\": the board does not "
	    "admit what the line asks for (requested_end_refused).\n" NOT_UNTIL));
}

static void
test_refused_memory(smlm_unit_t *unit)
{
	SMLM_CHECK(unit, refusal(PLACES, "refused memory\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml:11: heap_space_bytes = 60000: the "
	    "program needs more memory than this board has, and this is its "
	    "largest size, for each of 4 processes.\n" NOT_UNTIL));
	SMLM_CHECK(unit, refusal("class 0 1 main\nsize 0 9000 stack_bytes\n",
	    "refused memory\n", "0.1"));
	SMLM_CHECK(unit, says("blink.toml: stack_bytes = 9000: the program needs "
	    "more memory than this board has, and this is its largest size. The "
	    "file leaves it out in the process main.\n" NOT_UNTIL));
	SMLM_CHECK(unit, refusal(NULL, "refused memory\n", "0.1"));
	SMLM_CHECK(unit, says("The program needs more memory than this board "
	    "has.\n" NOT_UNTIL));
}

/* Two releases that do not agree, and one that does not agree with itself. */
static void
test_refused_image(smlm_unit_t *unit)
{
	SMLM_CHECK(unit, refusal(PLACES, "refused image\n", "0.2"));
	SMLM_CHECK(unit, says("The board runs SMLMicro 0.1 and this smlm builds "
	    "for 0.2. Drag the file for your board, such as "
	    "smlmicro-0.2-kb2040.uf2, onto the board, or use smlm 0.1.\n"
	    NOT_UNTIL));
	SMLM_CHECK(unit, refusal(PLACES, "refused unsupported\n", "0.1"));
	SMLM_CHECK(unit, says("The board does not run what this smlm put on it, "
	    "though both are of SMLMicro 0.1. Please report it: unsupported.\n"
	    NOT_UNTIL));
}

static const smlm_unit_case_t	cases[] = {
	SMLM_UNIT_CASE(test_find),
	SMLM_UNIT_CASE(test_places),
	SMLM_UNIT_CASE(test_refused_device),
	SMLM_UNIT_CASE(test_refused_memory),
	SMLM_UNIT_CASE(test_refused_image),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
