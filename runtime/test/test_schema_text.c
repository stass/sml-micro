/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of the schema section and its text (tools/smlm-inspect/
 * schema_text.h), on the image spec/bytes/schemas_every.hex, which holds
 * every word that a table has:
 *
 *   - the text of its section, line for line;
 *   - every cut of the section is refused but between two entries of the root
 *     run of the last table, which ends where the section does;
 *   - each seeded fault is refused with its reason;
 *   - every bit of the section changed, one at a time, and the committed
 *     findings, through the fuzz target.
 */

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "container.h"
#include "fixture_hex.h"
#include "fuzz_schemas.h"
#include "load.h"
#include "schema_text.h"
#include "smlm_codec.h"
#include "unit.h"

/* The fixture's schema section in section; gives its size, or 0. */
static size_t
fixture(uint8_t section[static SMLM_FUZZ_SCHEMAS_MAX_INPUT])
{
	static uint8_t image[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
	size_t size = smlm_fixture_hex(SMLM_SCHEMAS_EVERY_HEX, image,
	    sizeof(image));
	smlm_container_section_t s;
	smlm_container_t c;

	if (smlm_container_read(image, size, &c) != SMLM_CONTAINER_ACCEPTED)
		return (0);
	s = smlm_container_section(&c, SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS);
	memcpy(section, s.bytes, s.size);
	return (s.size);
}

/* Writes value at bytes, least significant byte first. */
static void
put(uint8_t *bytes, uint32_t value)
{
	for (int b = 0; b < 4; b++)
		bytes[b] = (uint8_t)(value >> 8 * b);
}

static void
test_text(smlm_unit_t *unit)
{
	static const char expected[] =
	    "message descriptors: 2\n"
	    "descriptor 0: 2 slots, 0 objects, 0 words, 6 to 6 bytes\n"
	    "  i32\n"
	    "  u16\n"
	    "descriptor 1: 4 slots, 2 objects, 19 words, 2 to 507 bytes\n"
	    "  boxed datatype, constructors: 3\n"
	    "    0: null\n"
	    "    1: singleton, constant word 0\n"
	    "    2: object, shape 5\n"
	    "      u32\n"
	    "      nullable datatype, constructors: 2\n"
	    "        0: null\n"
	    "        1: in place\n"
	    "          vector: object, shape 7\n"
	    "              u16\n"
	    "  flat datatype, constructors: 3, slots sss\n"
	    "    0: empty, slots unused: 2\n"
	    "    1: in place\n"
	    "      u8\n"
	    "      slots unused: 1\n"
	    "    2: in place\n"
	    "      u16\n"
	    "      u16\n";
	uint8_t section[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
	char text[sizeof(expected) + 1] = "";
	size_t size = fixture(section);
	schema_fault_t fault = { .what = "" };
	FILE *out = tmpfile();

	SMLM_CHECK(unit, out != NULL);
	if (out == NULL)
		return;
	SMLM_CHECK(unit, schema_text(section, size, out, &fault));
	rewind(out);
	text[fread(text, 1, sizeof(text) - 1, out)] = '\0';
	fclose(out);
	SMLM_CHECK(unit, strcmp(text, expected) == 0);
}

static void
test_every_cut_refused(smlm_unit_t *unit)
{
	uint8_t section[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
	size_t size = fixture(section);

	SMLM_CHECK(unit, size > 0);
	SMLM_CHECK(unit, smlm_fuzz_schemas(section, 0));
	for (size_t cut = 1; cut < size; cut++)
		SMLM_CHECK(unit, smlm_fuzz_schemas(section, cut) ==
		    (cut == 4 * 9 || cut == 4 * 26));
}

/*
 * The seeded faults, one or more for each refusal of a word: a value added to
 * a word of the section, and the refusal with the word it names.  The first
 * table is words 7 and 8.  The second starts at word 9 with its boxed
 * datatype, whose alternatives are words 11 to 13, whose object is word 14
 * and whose run ends at word 25, round a nullable datatype at word 16; its
 * flat one is word 26, with its layout at 28, its alternatives from 29 and
 * their runs from 32.
 */
static void
test_faults_refused(smlm_unit_t *unit)
{
	static const char elsewhere[] =
	    "a run that does not start where the one before it ends";
	static const char unused[] = "an unused field that is not zero";
	static const char other_null[] =
	    "a null constructor other than the null alternative";
	static const char table[] =
	    "a table that does not start where the one before it ends";
	static const struct {
		uint32_t word, added, refused;
		const char *what;
	} faults[] = {
		{ 0, 1, 1, table },
		{ 1, 1, 1, table },
		{ 4, UINT32_MAX, 13, elsewhere },
		{ 4, 1000, 4, "a table past the section" },
		{ 7, 1u << 8, 7, unused },
		{ 7, 1u << 24, 7, "a leaf of no type" },
		{ 7, 14, 7, "a word of no kind" },
		{ 7, 2, 7, "an object that no entry opens" },
		{ 7, 4, 7, "an end mark in the root run" },
		{ 9, UINT32_MAX - 0xffffu, 9, "an entry that ends elsewhere" },
		{ 9, UINT32_MAX - 0x2fu, 9, "a datatype of no representation" },
		{ 10, 1, 13, elsewhere },
		{ 10, 1u << 16, 11, other_null },
		{ 10, 3u << 16, 10, "a null constructor past the last" },
		{ 10, 1000, 10,
		    "more constructors than the table has words" },
		{ 11, 1u << 3, 11, unused },
		{ 11, 1, 11, other_null },
		{ 12, 1, 12,
		    "an empty alternative in a datatype that is not flat" },
		{ 12, 3, 12, "an alternative of no kind" },
		{ 13, 1u << 3, 13, elsewhere },
		{ 14, 1, 14, "a run that does not name its object" },
		{ 25, 1u << 6, 25, "an end mark of another run" },
		{ 25, 1u << 16, 25, "an end mark of another run" },
		{ 25, 1u << 8, 25, unused },
		{ 27, UINT32_MAX - 0x2ffffu, 27,
		    "a flat datatype without its tag" },
		{ 27, 1000, 27, "more constructors than the table has words" },
		{ 28, 1u << 3, 28, "a layout with bits past its slots" },
		{ 29, UINT32_MAX - 0x11u, 29, "null in a flat datatype" },
		{ 29, UINT32_MAX, 29,
		    "a singleton in a datatype that is not boxed" },
		{ 32, 0x00100044, 32, "a constructor's run without an entry" },
	};
	uint8_t section[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
	size_t size = fixture(section);

	SMLM_CHECK(unit, size > 0);
	for (size_t i = 0; i < sizeof(faults) / sizeof(faults[0]); i++) {
		uint8_t faulted[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
		uint8_t *at = faulted + 4 * faults[i].word;
		schema_fault_t fault = { .what = "" };

		memcpy(faulted, section, size);
		put(at, smlm_load_le(at, 4) + faults[i].added);
		SMLM_CHECK(unit, !schema_text(faulted, size, NULL, &fault));
		if (strcmp(fault.what, faults[i].what) != 0)
			smlm_unit_fail(unit, __FILE__, __LINE__, fault.what);
		SMLM_CHECK_EQ(unit, fault.word, faults[i].refused);
	}
}

/*
 * Descriptors of empty tables: as many as there are numbers for are read, and
 * one more is refused.
 */
static void
test_descriptor_bound(smlm_unit_t *unit)
{
	enum { MOST = SMLM_IMAGE_MAX_DESCRIPTORS, RECORD = 12 };
	uint8_t *section = smlm_unit_alloc(4 + (size_t)RECORD * (MOST + 1));
	schema_fault_t fault = { .what = "" };

	for (uint32_t n = MOST; n <= MOST + 1; n++) {
		memset(section, 0, 4 + (size_t)RECORD * n);
		put(section, n);
		for (uint32_t i = 0; i < n; i++)
			put(section + 4 + (size_t)RECORD * i, 1 + 3 * n);
		if (schema_text(section, 4 + (size_t)RECORD * n, NULL,
		    &fault) != (n == MOST))
			smlm_unit_fail(unit, __FILE__, __LINE__, fault.what);
	}
	free(section);
}

/*
 * A table of vectors one in another, which no type has: as many as the
 * reader has levels are read, and one more is refused.
 */
static void
test_level_bound(smlm_unit_t *unit)
{
	enum { LEVELS = SMLM_CODEC_TABLE_LEVELS, HEAD = 4 };
	static uint8_t section[4 * (HEAD + 3 * (LEVELS + 1))];
	schema_fault_t fault = { .what = "" };

	for (uint32_t n = LEVELS; n <= LEVELS + 1; n++) {
		uint8_t *table = section + 4 * HEAD;

		memset(section, 0, sizeof(section));
		put(section, 1);
		put(section + 4, HEAD);
		for (uint32_t i = 0; i < n; i++) {
			put(table + 8 * i, (3 * n - i) << 16 | 2);
			put(table + 8 * i + 4, 9u << 16 | 3);
			put(table + 4 * (3 * n - 1 - i), 2 * i << 16 | 0xc5);
		}
		SMLM_CHECK(unit, schema_text(section, 4 * (HEAD + 3 * n), NULL,
		    &fault) == (n == LEVELS));
	}
	SMLM_CHECK(unit,
	    strcmp(fault.what, "more levels than a table may have") == 0);
}

/* Any answer will do, given twice alike and without a fault of memory. */
static void
test_every_bit_changed(smlm_unit_t *unit)
{
	uint8_t section[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
	size_t size = fixture(section);

	for (size_t bit = 0; bit < 8 * size; bit++) {
		section[bit / 8] ^= (uint8_t)(1u << bit % 8);
		(void)smlm_fuzz_schemas(section, size);
		section[bit / 8] ^= (uint8_t)(1u << bit % 8);
	}
	SMLM_CHECK(unit, smlm_fuzz_schemas(section, size));
}

/* Every committed finding of the fuzz target replays without a crash. */
static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[SMLM_FUZZ_SCHEMAS_MAX_INPUT];
	DIR *dir = opendir(SMLM_FUZZ_SCHEMAS_FINDINGS);
	struct dirent *entry;
	char path[1024];
	FILE *file;
	int n;

	SMLM_CHECK(unit, dir != NULL);
	if (dir == NULL)
		return;
	while ((entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.' ||
		    strcmp(entry->d_name, "README.md") == 0)
			continue;
		n = snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_SCHEMAS_FINDINGS, entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(path) ||
		    (file = fopen(path, "rb")) == NULL) {
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    entry->d_name);
			continue;
		}
		(void)smlm_fuzz_schemas(input,
		    fread(input, 1, sizeof(input), file));
		fclose(file);
	}
	closedir(dir);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_text),
	SMLM_UNIT_CASE(test_every_cut_refused),
	SMLM_UNIT_CASE(test_faults_refused),
	SMLM_UNIT_CASE(test_descriptor_bound),
	SMLM_UNIT_CASE(test_level_bound),
	SMLM_UNIT_CASE(test_every_bit_changed),
	SMLM_UNIT_CASE(test_findings_replay),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
