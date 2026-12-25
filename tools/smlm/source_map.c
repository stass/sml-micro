/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "load.h"
#include "smlm_image.h"
#include "source_map.h"

/* The number of a record's field at offset. */
static uint32_t
field(const uint8_t *record, size_t offset)
{
	return (smlm_load_le(record + offset, sizeof(uint32_t)));
}

static const uint8_t *
run(const source_map_t *map, uint32_t index)
{
	return (map->runs + (size_t)index * SMLM_IMAGE_DEBUG_RUN_SIZE);
}

static const uint8_t *
place_record(const source_map_t *map, uint32_t index)
{
	return (map->places + (size_t)index * SMLM_IMAGE_DEBUG_PLACE_SIZE);
}

/* Where the name of the index ends; that before the first is at 0. */
static uint32_t
name_end(const source_map_t *map, uint32_t index)
{
	return (field(map->name_ends + (size_t)index *
	    SMLM_IMAGE_DEBUG_NAME_SIZE, SMLM_IMAGE_DEBUG_NAME_END_OFFSET));
}

/* ---- the section judged ---------------------------------------------------- */

/*
 * Cuts the size bytes into the head's tables and the names' bytes, whose count is
 * *left; false when the tables take more.
 */
static bool
cut(source_map_t *map, const uint8_t *bytes, size_t size, size_t *left)
{
	uint64_t runs, places, names;

	if (size < SMLM_IMAGE_DEBUG_HEAD_SIZE)
		return (false);
	map->run_count = field(bytes, SMLM_IMAGE_DEBUG_HEAD_RUNS_OFFSET);
	map->place_count = field(bytes, SMLM_IMAGE_DEBUG_HEAD_PLACES_OFFSET);
	map->name_count = field(bytes, SMLM_IMAGE_DEBUG_HEAD_NAMES_OFFSET);
	runs = (uint64_t)map->run_count * SMLM_IMAGE_DEBUG_RUN_SIZE;
	places = (uint64_t)map->place_count * SMLM_IMAGE_DEBUG_PLACE_SIZE;
	names = (uint64_t)map->name_count * SMLM_IMAGE_DEBUG_NAME_SIZE;
	size -= SMLM_IMAGE_DEBUG_HEAD_SIZE;
	if (runs + places + names > size)
		return (false);
	map->runs = bytes + SMLM_IMAGE_DEBUG_HEAD_SIZE;
	map->places = map->runs + runs;
	map->name_ends = map->places + places;
	map->names_untrusted = (const char *)(map->name_ends + names);
	*left = size - (size_t)(runs + places + names);
	return (true);
}

static bool
runs_hold(const source_map_t *map)
{
	uint32_t start, before = 0;

	if (map->run_count == 0)
		return (false);
	for (uint32_t i = 0; i < map->run_count; i++) {
		start = field(run(map, i), SMLM_IMAGE_DEBUG_RUN_START_OFFSET);
		if ((i == 0 ? start != 0 : start <= before) ||
		    field(run(map, i), SMLM_IMAGE_DEBUG_RUN_PLACE_OFFSET) >=
		    map->place_count)
			return (false);
		before = start;
	}
	return (true);
}

static bool
places_hold(const source_map_t *map)
{
	const uint8_t *p;
	uint32_t source;

	for (uint32_t i = 0; i < map->place_count; i++) {
		p = place_record(map, i);
		source = field(p, SMLM_IMAGE_DEBUG_PLACE_SOURCE_OFFSET);
		if (field(p, SMLM_IMAGE_DEBUG_PLACE_FILE_OFFSET) >=
		    map->name_count ||
		    field(p, SMLM_IMAGE_DEBUG_PLACE_FUNCTION_OFFSET) >=
		    map->name_count ||
		    (source != SMLM_IMAGE_DEBUG_SOURCE_PROGRAM &&
		    source != SMLM_IMAGE_DEBUG_SOURCE_LIBRARY))
			return (false);
#ifndef SMLM_BOARD_SEED_CALL_AFTER
		/* Seeded fault: without this, a chain of calls need not end. */
		if (field(p, SMLM_IMAGE_DEBUG_PLACE_ENTERED_AT_OFFSET) > i)
			return (false);
#endif
	}
	return (true);
}

static bool
names_hold(const source_map_t *map, size_t bytes)
{
	uint32_t end, before = 0;

	for (uint32_t i = 0; i < map->name_count; i++) {
		end = name_end(map, i);
		if (end < before || end > bytes)
			return (false);
		before = end;
	}
	for (size_t i = 0; i < bytes; i++) {
		if (map->names_untrusted[i] < 0x20 ||
		    map->names_untrusted[i] > 0x7e)
			return (false);
	}
	return (before == bytes);
}

bool
source_map_read(source_map_t *out, const uint8_t *bytes, size_t size)
{
	source_map_t map;
	size_t left;

	*out = (source_map_t){ .run_count = 0 };
	if (!cut(&map, bytes, size, &left) || !runs_hold(&map) ||
	    !places_hold(&map) || !names_hold(&map, left))
		return (false);
	*out = map;
	return (true);
}

/* ---- questions ------------------------------------------------------------- */

static source_name_t
name_at(const source_map_t *map, uint32_t index)
{
	const uint32_t start = index == 0 ? 0 : name_end(map, index - 1);

	return ((source_name_t){ .untrusted = map->names_untrusted + start,
	    .length = name_end(map, index) - start });
}

static source_place_t
place_at(const source_map_t *map, uint32_t index)
{
	const uint8_t *const p = place_record(map, index);

	return ((source_place_t){
	    .file = name_at(map, field(p, SMLM_IMAGE_DEBUG_PLACE_FILE_OFFSET)),
	    .function = name_at(map,
	    field(p, SMLM_IMAGE_DEBUG_PLACE_FUNCTION_OFFSET)),
	    .line = field(p, SMLM_IMAGE_DEBUG_PLACE_LINE_OFFSET),
	    .column = field(p, SMLM_IMAGE_DEBUG_PLACE_COLUMN_OFFSET),
	    .in_library = field(p, SMLM_IMAGE_DEBUG_PLACE_SOURCE_OFFSET) ==
	    SMLM_IMAGE_DEBUG_SOURCE_LIBRARY,
	    .entered_at = field(p, SMLM_IMAGE_DEBUG_PLACE_ENTERED_AT_OFFSET) });
}

bool
source_map_at(const source_map_t *map, uint32_t pc, source_place_t *out)
{
	uint32_t low = 0, high = map->run_count, middle;

	if (high == 0)
		return (false);
	/* The last run that starts at pc or before is in [low, high). */
	while (high - low > 1) {
		middle = low + (high - low) / 2;
		if (field(run(map, middle),
		    SMLM_IMAGE_DEBUG_RUN_START_OFFSET) <= pc)
			low = middle;
		else
			high = middle;
	}
#ifdef SMLM_BOARD_SEED_NEXT_RUN
	/* Seeded fault: the line is that of the code after it. */
	if (low + 1 < map->run_count)
		low++;
#endif
	*out = place_at(map, field(run(map, low),
	    SMLM_IMAGE_DEBUG_RUN_PLACE_OFFSET));
	return (true);
}

bool
source_map_entered_at(const source_map_t *map, const source_place_t *place,
    source_place_t *out)
{
	if (place->entered_at == 0)
		return (false);
	*out = place_at(map, place->entered_at - 1);
	return (true);
}

/* The innermost of place and the calls it was entered by that is the program's. */
static bool
own_of(const source_map_t *map, source_place_t place, source_place_t *out)
{
#ifndef SMLM_BOARD_SEED_LIBRARY_LINE
	while (place.in_library) {
		if (!source_map_entered_at(map, &place, &place))
			return (false);
	}
#else
	/* Seeded fault: the library's line passes for the program's. */
	(void)map;
#endif
	*out = place;
	return (true);
}

bool
source_map_stop(const source_map_t *map, uint32_t pc, const uint32_t *callers,
    uint32_t count, source_stop_t *out)
{
	source_place_t call;

	if (!source_map_at(map, pc, &out->at))
		return (false);
	out->has_own = own_of(map, out->at, &out->own);
	/* A caller's place is its call, which ends where the caller goes on. */
	for (uint32_t i = 0; i < count && !out->has_own; i++)
		out->has_own = callers[i] > 0 &&
		    source_map_at(map, callers[i] - 1, &call) &&
		    own_of(map, call, &out->own);
	return (true);
}
