/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The container reader (container.h): every sample of container_samples.h
 * gets exactly its answer, every rule has a forbidden sample, the empty
 * base is the fixture of M0.6, the CRC covers every byte of a section, an
 * accepted image's sections are ranges of its own bytes (the reader copies
 * nothing), and the fuzz target's corpus and committed findings run clean.
 */

#define	_POSIX_C_SOURCE	200809L

#include <dirent.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "container.h"
#include "container_samples.h"
#include "fuzz_container.h"
#include "unit.h"

static size_t
encode(const char *name, uint8_t image[SMLM_SAMPLE_MAX])
{
	const smlm_named_sample_t *samples;
	size_t count;

	samples = smlm_samples(&count);
	for (size_t i = 0; i < count; i++)
		if (strcmp(samples[i].name, name) == 0)
			return (smlm_sample_encode(&samples[i].sample, image));
	abort();
}

/* Each sample is accepted or refused for exactly its rule. */
static void
test_samples(smlm_unit_t *unit)
{
	const smlm_named_sample_t *samples;
	uint8_t image[SMLM_SAMPLE_MAX];
	smlm_container_t out;
	size_t count, size;

	samples = smlm_samples(&count);
	for (size_t i = 0; i < count; i++) {
		size = smlm_sample_encode(&samples[i].sample, image);
		if (smlm_container_read(image, size, &out) != samples[i].rule)
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    samples[i].name);
	}
}

/* Every rule has a forbidden sample. */
static void
test_every_rule_has_a_sample(smlm_unit_t *unit)
{
	const smlm_named_sample_t *samples;
	bool seen[SMLM_CONTAINER_RULE_LAST + 1] = { false };
	size_t count;

	samples = smlm_samples(&count);
	for (size_t i = 0; i < count; i++)
		seen[samples[i].rule] = true;
	for (int r = 0; r <= SMLM_CONTAINER_RULE_LAST; r++)
		SMLM_CHECK(unit, seen[r]);
}

/*
 * The sections of an accepted image are the ranges its records give, in
 * the image's own bytes; a missing debug section is empty at the end.
 */
static void
test_sections_are_ranges_of_the_image(smlm_unit_t *unit)
{
	uint8_t image[SMLM_SAMPLE_MAX];
	smlm_container_t c;
	smlm_container_section_t s;
	size_t size;

	size = encode("full", image);
	SMLM_CHECK_EQ(unit, smlm_container_read(image, size, &c),
	    SMLM_CONTAINER_ACCEPTED);
	s = smlm_container_section(&c, SMLM_IMAGE_SECTION_KIND_CODE);
	SMLM_CHECK(unit, s.bytes == image + 116 && s.size == 6);
	s = smlm_container_section(&c, SMLM_IMAGE_SECTION_KIND_FUNCTIONS);
	SMLM_CHECK(unit, s.bytes == image + 124 && s.size == 4);
	s = smlm_container_section(&c, SMLM_IMAGE_SECTION_KIND_ROOT_MAPS);
	SMLM_CHECK(unit, s.bytes == image + 128 && s.size == 0);
	s = smlm_container_section(&c,
	    SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA);
	SMLM_CHECK(unit, !c.debug && s.bytes == image + size && s.size == 0);

	size = encode("debug", image);
	SMLM_CHECK_EQ(unit, smlm_container_read(image, size, &c),
	    SMLM_CONTAINER_ACCEPTED);
	s = smlm_container_section(&c,
	    SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA);
	SMLM_CHECK(unit, c.debug && s.bytes == image + 140 && s.size == 2);
}

/* The empty base is byte for byte the fixture spec/bytes checks. */
static void
test_empty_base_is_the_fixture(smlm_unit_t *unit)
{
	uint8_t image[SMLM_SAMPLE_MAX], fixture[SMLM_SAMPLE_MAX];
	char line[256];
	size_t size, n = 0;
	FILE *file;

	size = encode("empty", image);
	file = fopen(SMLM_EMPTY_IMAGE_HEX, "r");
	SMLM_CHECK(unit, file != NULL);
	if (file == NULL)
		return;
	while (fgets(line, sizeof(line), file) != NULL) {
		char *end = strchr(line, '#'), *p = line;
		unsigned long byte;

		if (end != NULL)
			*end = '\0';
		for (;;) {
			char *next;

			byte = strtoul(p, &next, 16);
			if (next == p)
				break;
			if (n < sizeof(fixture))
				fixture[n] = (uint8_t)byte;
			n++;
			p = next;
		}
	}
	fclose(file);
	SMLM_CHECK(unit, n == size);
	SMLM_CHECK(unit, memcmp(image, fixture, n < size ? n : size) == 0);
}

/* A change to any byte of a section is refused by the CRC. */
static void
test_crc_covers_every_section_byte(smlm_unit_t *unit)
{
	uint8_t image[SMLM_SAMPLE_MAX];
	smlm_container_t c;
	size_t size;

	size = encode("full", image);
	for (size_t at = 116; at < size; at++) {
		if (at >= 122 && at < 124)
			continue;	/* padding: its own rule */
		image[at] ^= 0x01;
		if (smlm_container_read(image, size, &c) !=
		    SMLM_CONTAINER_CRC_MISMATCH)
			smlm_unit_fail(unit, __FILE__, __LINE__, "byte");
		image[at] ^= 0x01;
	}
}

/*
 * The fuzz target's corpus, every sample and every prefix of the accepted
 * ones, runs without breaking a promise and gets the samples' answers.
 */
static void
test_fuzz_corpus(smlm_unit_t *unit)
{
	const smlm_named_sample_t *samples;
	uint8_t image[SMLM_SAMPLE_MAX];
	size_t count, size;

	samples = smlm_samples(&count);
	for (size_t i = 0; i < count; i++) {
		size = smlm_sample_encode(&samples[i].sample, image);
		if (smlm_fuzz_container(image, size) != samples[i].rule)
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    samples[i].name);
		if (samples[i].rule != SMLM_CONTAINER_ACCEPTED)
			continue;
		for (size_t cut = 0; cut < size; cut++)
			if (smlm_fuzz_container(image, cut) ==
			    SMLM_CONTAINER_ACCEPTED)
				smlm_unit_fail(unit, __FILE__, __LINE__,
				    samples[i].name);
	}
}

/* Every committed finding replays without a crash or a report. */
static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[SMLM_FUZZ_CONTAINER_MAX_INPUT];
	char path[1024];
	struct dirent *entry;
	FILE *file;
	DIR *dir;
	size_t size;
	int n;

	dir = opendir(SMLM_FUZZ_CONTAINER_FINDINGS);
	SMLM_CHECK(unit, dir != NULL);
	if (dir == NULL)
		return;
	while ((entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.' ||
		    strcmp(entry->d_name, "README.md") == 0)
			continue;
		n = snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_CONTAINER_FINDINGS, entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(path) ||
		    (file = fopen(path, "rb")) == NULL) {
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    entry->d_name);
			continue;
		}
		size = fread(input, 1, sizeof(input), file);
		fclose(file);
		(void)smlm_fuzz_container(input, size);
	}
	closedir(dir);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_samples),
	SMLM_UNIT_CASE(test_every_rule_has_a_sample),
	SMLM_UNIT_CASE(test_sections_are_ranges_of_the_image),
	SMLM_UNIT_CASE(test_empty_base_is_the_fixture),
	SMLM_UNIT_CASE(test_crc_covers_every_section_byte),
	SMLM_UNIT_CASE(test_fuzz_corpus),
	SMLM_UNIT_CASE(test_findings_replay),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
