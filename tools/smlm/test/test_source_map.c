/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Tests of the reader of an image's debug section and of the words on a fault
 * (source_map.h, fault_words.h): on a section laid out by hand, on that section
 * with one number changed to one that no writer gives, and on it cut short.
 */

#include <stdio.h>
#include <string.h>

#include "fault_words.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "unit.h"

/*
 * Three runs of four places and five names.  PC 0 is in main, on line 3 of the
 * program; PC 8 in nth, line 181 of the library, in a copy for the call on line
 * 4; PC 16 in map of the library, in no copy.
 */
#define	WORD(n)	(n) & 0xff, (n) >> 8 & 0xff, 0, 0
#define	HEAD	0
#define	RUNS	12
#define	PLACES	(RUNS + 3 * 8)
#define	ENDS	(PLACES + 4 * 24)
#define	NAMES	(ENDS + 5 * 4)

static const uint8_t	section[] = {
	WORD(3), WORD(4), WORD(5),
	WORD(0), WORD(0), WORD(8), WORD(2), WORD(16), WORD(3),
	WORD(0), WORD(1), WORD(1), WORD(3), WORD(5), WORD(0),
	WORD(0), WORD(1), WORD(1), WORD(4), WORD(7), WORD(0),
	WORD(2), WORD(2), WORD(3), WORD(181), WORD(1), WORD(2),
	WORD(2), WORD(2), WORD(4), WORD(72), WORD(1), WORD(0),
	WORD(5), WORD(9), WORD(15), WORD(18), WORD(21),
	'b', '\\', 's', 'm', 'l', 'm', 'a', 'i', 'n',
	'l', '/', 'l', 's', 'm', 'l', 'n', 't', 'h', 'm', 'a', 'p',
};

static_assert(sizeof(section) == NAMES + 21);

static bool
names(source_name_t name, const char *text)
{
	return (name.length == strlen(text) &&
	    memcmp(name.untrusted, text, name.length) == 0);
}

static void
test_places(smlm_unit_t *unit)
{
	const uint32_t callers[] = { 17, 1 };
	source_place_t place, call;
	source_stop_t stop;
	source_map_t map;

	SMLM_CHECK(unit, source_map_read(&map, section, sizeof(section)));
	SMLM_CHECK(unit, source_map_at(&map, 7, &place) && place.line == 3 &&
	    place.column == 5 && !place.in_library &&
	    names(place.file, "b\\sml") && names(place.function, "main"));
	SMLM_CHECK(unit, !source_map_entered_at(&map, &place, &call));
	SMLM_CHECK(unit, source_map_at(&map, 8, &place) && place.line == 181 &&
	    place.in_library && names(place.function, "nth"));
	SMLM_CHECK(unit, source_map_entered_at(&map, &place, &call) &&
	    call.line == 4);
	SMLM_CHECK(unit, source_map_at(&map, UINT32_MAX, &place) &&
	    names(place.function, "map"));

	SMLM_CHECK(unit, source_map_stop(&map, 8, NULL, 0, &stop) &&
	    stop.has_own && stop.own.line == 4 && stop.at.line == 181);
	/* A caller's place is its call, before where it goes on. */
	SMLM_CHECK(unit, source_map_stop(&map, 16, callers, 2, &stop) &&
	    stop.has_own && stop.own.line == 3 && stop.at.line == 72);
	SMLM_CHECK(unit, source_map_stop(&map, 16, callers, 1, &stop) &&
	    !stop.has_own);
	map = (source_map_t){ .run_count = 0 };
	SMLM_CHECK(unit, !source_map_stop(&map, 0, NULL, 0, &stop));
}

/* Each promise of the layout, broken alone. */
static void
test_refused(smlm_unit_t *unit)
{
	static const struct {
		size_t	at;
		uint8_t	value;
	} changes[] = {
		{ HEAD, 0 }, { HEAD, 4 }, { HEAD + 3, 0xff }, { HEAD + 4, 5 },
		{ HEAD + 7, 0xff }, { HEAD + 8, 4 }, { HEAD + 11, 0xff },
		{ RUNS, 1 }, { RUNS + 4, 4 }, { RUNS + 16, 8 }, { RUNS + 16, 7 },
		{ PLACES, 5 }, { PLACES + 4, 0 }, { PLACES + 4, 3 },
		{ PLACES + 8, 5 }, { PLACES + 20, 1 }, { PLACES + 68, 3 },
		{ ENDS, 10 }, { ENDS + 16, 22 }, { ENDS + 16, 20 },
		{ NAMES, 0x1f }, { NAMES + 20, 0x7f }, { NAMES + 3, 0xc3 },
	};
	uint8_t bytes[sizeof(section)];
	source_map_t map;

	for (size_t i = 0; i < sizeof(changes) / sizeof(changes[0]); i++) {
		memcpy(bytes, section, sizeof(section));
		bytes[changes[i].at] = changes[i].value;
		SMLM_CHECK(unit, !source_map_read(&map, bytes, sizeof(bytes)));
		SMLM_CHECK(unit, map.run_count == 0);
	}
	for (size_t size = 0; size < sizeof(section); size++)
		SMLM_CHECK(unit, !source_map_read(&map, section, size));
}

/* Whether fault, of the class of index 0 with the project, is said so. */
static bool
says_of(uint32_t heap, smlm_isa_fault_t kind, uint32_t offset,
    const project_t *project, const char *words)
{
	uint8_t class[SMLM_IMAGE_PROCESS_CLASS_SIZE] = {
	    [SMLM_IMAGE_PROCESS_CLASS_STACK_BYTES_OFFSET] = WORD(4096),
	    [SMLM_IMAGE_PROCESS_CLASS_SCRATCH_BYTES_OFFSET] = WORD(1024) };
	fault_image_t image = { .has_debug = true, .classes = class,
	    .class_count = 1 };
	const fault_told_t fault = { .name_untrusted =
	    kind == SMLM_ISA_FAULT_HEAP_LIMIT ? "heap_limit" :
	    kind == SMLM_ISA_FAULT_STACK_LIMIT ? "stack_limit" :
	    kind == SMLM_ISA_FAULT_REGION_LIMIT ? "region_limit" : "bounds",
	    .process = 2, .offset = offset };
	char text[600] = "";
	FILE *const f = tmpfile();

	if (f == NULL ||
	    !source_map_read(&image.lines, section, sizeof(section)))
		return (false);
	for (int i = 0; i < 4; i++)
		class[SMLM_IMAGE_PROCESS_CLASS_HEAP_SPACE_BYTES_OFFSET + i] =
		    (uint8_t)(heap >> 8 * i);
	fault_say(f, &image, project, &fault);
	fputc('\n', f);
	fault_say_more(f, &image, project, &fault);
	rewind(f);
	text[fread(text, 1, sizeof(text) - 1, f)] = '\0';
	fclose(f);
	if (strcmp(text, words) != 0)
		printf("said:\n%snot:\n%s", text, words);
	return (strcmp(text, words) == 0);
}

/* The same, of a class whose heap is the least. */
static bool
says(smlm_isa_fault_t kind, uint32_t offset, const project_t *project,
    const char *words)
{
	return (says_of(8192, kind, offset, project, words));
}

/*
 * A heap that the file leaves out is the default for every slot of every class
 * that states none, whatever class faulted.
 */
static void
test_shared_heap(smlm_unit_t *unit)
{
#define	STOPPED	"b\\\\sml:3: the process main stopped: it ran out of heap "	\
	"(HeapLimit).\n"
	project_class_t classes[] = {
		{ .slots = 1, .name_untrusted = "main" },
		{ .slots = 3, .line = 7, .name_untrusted = "worker" },
		{ .slots = 2, .line = 9, .name_untrusted = "log" },
	};
	project_t project = { .file_untrusted = "blink.toml",
	    .classes = classes, .class_count = 1 };

	SMLM_CHECK(unit, says_of(88480, SMLM_ISA_FAULT_HEAP_LIMIT, 0, &project,
	    STOPPED "Its heap is 88480 bytes, the default for 1 process. "
	    "To try more, if the board has room, add to blink.toml:\n"
	    "    [[process]]\n    heap_space_bytes = 176960\n"));
	project.class_count = 2;
	classes[0].line = 2;
	SMLM_CHECK(unit, says_of(16868, SMLM_ISA_FAULT_HEAP_LIMIT, 0, &project,
	    STOPPED "Its heap is 16868 bytes, the default for each of 4 "
	    "processes. To try more, if the board has room, add to the table "
	    "on line 2 of blink.toml:\n    heap_space_bytes = 33736\n"));
	/* A class that states its heap shares nothing. */
	project.class_count = 3;
	classes[1].sizes[PROJECT_HEAP].line = 8;
	SMLM_CHECK(unit, says_of(8192, SMLM_ISA_FAULT_HEAP_LIMIT, 0, &project,
	    STOPPED "Its heap is 8192 bytes, the default for each of 3 "
	    "processes. To try more, if the board has room, add to the table "
	    "on line 2 of blink.toml:\n    heap_space_bytes = 16384\n"));
	classes[0].sizes[PROJECT_HEAP].line = 3;
	SMLM_CHECK(unit, says_of(8192, SMLM_ISA_FAULT_HEAP_LIMIT, 0, &project,
	    STOPPED "Its heap is 8192 bytes. To try more, if the board has "
	    "room, change line 3 of blink.toml:\n"
	    "    heap_space_bytes = 16384\n"));
#undef STOPPED
}

static void
test_words(smlm_unit_t *unit)
{
	project_class_t class = { .slots = 1, .name_untrusted = "main" };
	const project_t project = { .file_untrusted = "blink.toml",
	    .classes = &class, .class_count = 1 };

	SMLM_CHECK(unit, says(SMLM_ISA_FAULT_BOUNDS, 8, &project,
	    "b\\\\sml:4: the process main stopped: it went past the end of "
	    "something (Bounds), in nth, l/lsml:181, reached from main.\n"));
	SMLM_CHECK(unit, says(SMLM_ISA_FAULT_HEAP_LIMIT, 0, &project,
	    "b\\\\sml:3: the process main stopped: it ran out of heap "
	    "(HeapLimit).\nIts heap is 8192 bytes, the default for 1 process. "
	    "To try more, if the board has room, add to blink.toml:\n"
	    "    [[process]]\n    heap_space_bytes = "
	    "16384\n"));
	class.line = 3;
	SMLM_CHECK(unit, says(SMLM_ISA_FAULT_STACK_LIMIT, 0, &project,
	    "b\\\\sml:3: the process main stopped: it ran out of stack "
	    "(StackLimit).\nIts stack is 4096 bytes, the default. To try more, "
	    "add to the table on line 3 of blink.toml:\n    stack_bytes = "
	    "8192\n"));
	class.sizes[PROJECT_SCRATCH].line = 5;
	SMLM_CHECK(unit, says(SMLM_ISA_FAULT_REGION_LIMIT, 0, &project,
	    "b\\\\sml:3: the process main stopped: a region was full "
	    "(RegionLimit).\nIts scratch is 1024 bytes. That may be what ran "
	    "out, or the limit that the program gave the region. To try more, "
	    "change line 5 of blink.toml:\n    scratch_bytes = 2048\n"));
	SMLM_CHECK(unit, says(SMLM_ISA_FAULT_HEAP_LIMIT, 0, NULL,
	    "b\\\\sml:3: the process 2 stopped: it ran out of heap "
	    "(HeapLimit).\nIts heap is 8192 bytes. To try more, if the board "
	    "has room, write in the project file:\n    [[process]]\n    heap_space_bytes = 16384\n"));
}

static const smlm_unit_case_t	cases[] = {
	SMLM_UNIT_CASE(test_places),
	SMLM_UNIT_CASE(test_refused),
	SMLM_UNIT_CASE(test_words),
	SMLM_UNIT_CASE(test_shared_heap),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
