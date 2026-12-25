/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The fuzz target of smlm's readers of text about a board (fuzz_board_text.h). */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fuzz_board_text.h"
#include "picotool.h"
#include "project.h"
#include "usb_text.h"

#define	REQUIRE(cond)	do {						\
	if (!(cond)) {							\
		fprintf(stderr, "fuzz_board_text: not so: %s\n", #cond);	\
		abort();						\
	}								\
} while (0)

/* The answer lies at the end of its own block, so a read past it is seen. */
static void
run_picotool(const uint8_t *text, size_t size)
{
	tool_output_t *const answer = malloc(sizeof(*answer));
	const size_t count = size < TOOL_OUTPUT_BYTES ? size :
	    TOOL_OUTPUT_BYTES;
	char line[40];
	size_t length;

	REQUIRE(answer != NULL);
	memset(answer->untrusted, '9', TOOL_OUTPUT_BYTES);
	memcpy(answer->untrusted, text, count);
	answer->length = count;
	if (picotool_version_fits(answer))
		REQUIRE(count > strlen("picotool v2.3.1") &&
		    memcmp(text, "picotool v", 10) == 0);
	picotool_last_line(answer, line, sizeof(line));
	length = strnlen(line, sizeof(line));
	REQUIRE(length < sizeof(line));
	REQUIRE(strchr(line, '\n') == NULL && strchr(line, '\r') == NULL);
	free(answer);
}

static void
run_usb(const uint8_t *text, size_t size)
{
	char *const copy = malloc(size + 1);
	uint16_t vendor, product;
	uint8_t bus, address;
	char again[64];

	REQUIRE(copy != NULL);
	if (size > 0)
		memcpy(copy, text, size);
	copy[size] = '\0';
	if (usb_text_identity(copy, &vendor, &product)) {
		snprintf(again, sizeof(again),
		    "vendor=0x%04x product=0x%04x ", vendor, product);
		REQUIRE(strncmp(copy, again, strlen(again)) == 0);
	}
	if (usb_text_location(copy, &bus, &address))
		REQUIRE(strstr(copy, " ugen=ugen") != NULL);
	free(copy);
}

/* The places that are taken point into their own text alone. */
static void
run_places(const uint8_t *text, size_t size)
{
	project_t project = { .text = NULL };
	char *const copy = malloc(size + 1);

	REQUIRE(copy != NULL);
	if (size > 0)
		memcpy(copy, text, size);
	copy[size] = '\0';
	if (project_take_places(&project, copy, size)) {
		for (size_t i = 0; i < project.need_count; i++)
			REQUIRE(project.needs[i].asked_untrusted > copy &&
			    project.needs[i].asked_untrusted < copy + size);
		for (size_t i = 0; i < project.class_count; i++)
			REQUIRE(project.classes[i].name_untrusted > copy &&
			    project.classes[i].name_untrusted < copy + size);
	}
	project_release(&project);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	if (size == 0)
		return (0);
	switch ((smlm_fuzz_board_text_t)(data[0] %
	    SMLM_FUZZ_BOARD_TEXT_COUNT)) {
	case SMLM_FUZZ_BOARD_TEXT_PICOTOOL:
		run_picotool(data + 1, size - 1);
		break;
	case SMLM_FUZZ_BOARD_TEXT_PLACES:
		run_places(data + 1, size - 1);
		break;
	case SMLM_FUZZ_BOARD_TEXT_USB:
	case SMLM_FUZZ_BOARD_TEXT_COUNT:
		run_usb(data + 1, size - 1);
		break;
	}
	return (0);
}
